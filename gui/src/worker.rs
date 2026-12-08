use crate::bridge::Bridge;
use crate::hostkey;
use crate::keygen;
use crate::model::{BundleResult, Config, Gateway, GatewayStatus, ResetItem};
use crate::paths::AppPaths;
use std::path::PathBuf;
use std::sync::mpsc::{Receiver, Sender};
use std::sync::Arc;

#[allow(dead_code)]
pub enum Command {
    LoadConfig,
    SaveConfig(Config),
    GenerateKey(String),
    CreateBundle {
        gateway: Option<String>,
        client_address: String,
        output_path: String,
        keep_awake: bool,
    },
    PollStatus {
        gateway: Option<String>,
        detail: bool,
    },
    ScanHostKey {
        host: String,
        port: u16,
    },
    TrustHostKey {
        line: String,
    },
    PreviewReset {
        remove_keys: bool,
    },
    Reset {
        remove_keys: bool,
    },
    ShutdownGateway {
        gateway: Option<String>,
    },
}

pub struct LoadedConfig {
    pub exists: bool,
    pub config: Option<Config>,
}

pub struct HostKeyInfo {
    pub line: String,
    pub fingerprint: String,
}

#[allow(dead_code)]
pub enum Event {
    ConfigLoaded(Result<LoadedConfig, String>),
    ConfigSaved(Result<Vec<String>, String>),
    KeyGenerated(Result<(), String>),
    BundleCreated(Result<BundleResult, String>),
    StatusPolled {
        detail: bool,
        result: Result<Box<GatewayStatus>, String>,
    },
    HostKeyScanned(Result<HostKeyInfo, String>),
    HostKeyTrusted(Result<(), String>),
    ResetPreviewed(Result<Vec<ResetItem>, String>),
    ResetDone(Result<Vec<ResetItem>, String>),
    GatewayShutdown(Result<(), String>),
}

pub struct Worker {
    tx: Sender<Command>,
    rx: Receiver<Event>,
}

impl Worker {
    pub fn spawn(paths: AppPaths, psd1_path: PathBuf, wake: Arc<dyn Fn() + Send + Sync>) -> Self {
        let (command_tx, command_rx) = std::sync::mpsc::channel::<Command>();
        let (event_tx, event_rx) = std::sync::mpsc::channel::<Event>();
        std::thread::spawn(move || {
            let bridge = Bridge::new(psd1_path, paths.clone());
            while let Ok(command) = command_rx.recv() {
                let event = handle_command(&bridge, &paths, command);
                if event_tx.send(event).is_err() {
                    break;
                }
                wake();
            }
        });
        Self {
            tx: command_tx,
            rx: event_rx,
        }
    }

    pub fn send(&self, command: Command) -> Result<(), String> {
        self.tx
            .send(command)
            .map_err(|_| "The background worker is not running.".to_string())
    }

    pub fn try_recv(&self) -> Option<Event> {
        self.rx.try_recv().ok()
    }
}

fn handle_command(bridge: &Bridge, paths: &AppPaths, command: Command) -> Event {
    match command {
        Command::LoadConfig => Event::ConfigLoaded(load_config(bridge)),
        Command::SaveConfig(config) => Event::ConfigSaved(save_config(bridge, config)),
        Command::GenerateKey(path) => {
            Event::KeyGenerated(keygen::generate_key(&PathBuf::from(path)))
        }
        Command::CreateBundle {
            gateway,
            client_address,
            output_path,
            keep_awake,
        } => Event::BundleCreated(create_bundle(
            bridge,
            gateway,
            client_address,
            output_path,
            keep_awake,
        )),
        Command::PollStatus { gateway, detail } => Event::StatusPolled {
            detail,
            result: poll_status(bridge, gateway, detail).map(Box::new),
        },
        Command::ScanHostKey { host, port } => Event::HostKeyScanned(scan_host_key(host, port)),
        Command::TrustHostKey { line } => {
            Event::HostKeyTrusted(hostkey::trust(&paths.known_hosts_path, &line))
        }
        Command::PreviewReset { remove_keys } => {
            Event::ResetPreviewed(reset_client(bridge, remove_keys, true))
        }
        Command::Reset { remove_keys } => {
            Event::ResetDone(reset_client(bridge, remove_keys, false))
        }
        Command::ShutdownGateway { gateway } => {
            Event::GatewayShutdown(shutdown_gateway(bridge, gateway))
        }
    }
}

fn load_config(bridge: &Bridge) -> Result<LoadedConfig, String> {
    let data = bridge.call("GetConfig", serde_json::json!({}))?;
    let exists = data
        .get("exists")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false);
    if !exists {
        return Ok(LoadedConfig {
            exists,
            config: None,
        });
    }
    let gateways_value = data
        .get("gateways")
        .cloned()
        .unwrap_or_else(|| serde_json::json!([]));
    let gateways: Vec<Gateway> = serde_json::from_value(gateways_value)
        .map_err(|e| format!("Could not understand gateway config data: {e}"))?;
    Ok(LoadedConfig {
        exists,
        config: Some(Config {
            schema_version: 1,
            gateways,
        }),
    })
}

fn save_config(bridge: &Bridge, config: Config) -> Result<Vec<String>, String> {
    let value =
        serde_json::to_value(config).map_err(|e| format!("Could not serialize config: {e}"))?;
    let data = bridge.call("SaveConfig", serde_json::json!({ "config": value }))?;
    serde_json::from_value(
        data.get("generatedFiles")
            .cloned()
            .unwrap_or_else(|| serde_json::json!([])),
    )
    .map_err(|e| format!("Could not understand saved config data: {e}"))
}

fn create_bundle(
    bridge: &Bridge,
    gateway: Option<String>,
    client_address: String,
    output_path: String,
    keep_awake: bool,
) -> Result<BundleResult, String> {
    let mut params = serde_json::json!({
        "clientAddress": client_address,
        "outputPath": output_path,
        "keepAwake": keep_awake,
    });
    if let Some(gateway) = gateway {
        params["gateway"] = serde_json::Value::String(gateway);
    }
    let data = bridge.call("NewBundle", params)?;
    serde_json::from_value(data).map_err(|e| format!("Could not understand bundle data: {e}"))
}

fn status_params(gateway: Option<String>, detail: bool) -> serde_json::Value {
    let mut params = serde_json::json!({});
    if let Some(gateway) = gateway {
        params["gateway"] = serde_json::Value::String(gateway);
    }
    if !detail {
        params["quick"] = serde_json::Value::Bool(true);
    }
    params
}

fn poll_status(
    bridge: &Bridge,
    gateway: Option<String>,
    detail: bool,
) -> Result<GatewayStatus, String> {
    let data = bridge.call("GetStatus", status_params(gateway, detail))?;
    let statuses: Vec<GatewayStatus> = serde_json::from_value(
        data.get("gateways")
            .cloned()
            .unwrap_or_else(|| serde_json::json!([])),
    )
    .map_err(|e| format!("Could not understand status data: {e}"))?;
    statuses
        .into_iter()
        .next()
        .ok_or_else(|| "The engine returned no gateway status.".to_string())
}

fn scan_host_key(host: String, port: u16) -> Result<HostKeyInfo, String> {
    let line = hostkey::scan(&host, port)?;
    let fingerprint = hostkey::fingerprint(&line)?;
    Ok(HostKeyInfo { line, fingerprint })
}

fn reset_client(
    bridge: &Bridge,
    remove_keys: bool,
    what_if: bool,
) -> Result<Vec<ResetItem>, String> {
    let data = bridge.call(
        "ResetClient",
        serde_json::json!({ "removeKeys": remove_keys, "whatIf": what_if }),
    )?;
    serde_json::from_value(
        data.get("items")
            .cloned()
            .unwrap_or_else(|| serde_json::json!([])),
    )
    .map_err(|e| format!("Could not understand reset data: {e}"))
}

fn shutdown_gateway(bridge: &Bridge, gateway: Option<String>) -> Result<(), String> {
    let mut params = serde_json::json!({});
    if let Some(gateway) = gateway {
        params["gateway"] = serde_json::Value::String(gateway);
    }
    let data = bridge.call("ShutdownGateway", params)?;
    if data
        .get("requested")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false)
    {
        Ok(())
    } else {
        Err("The engine did not confirm the shutdown request.".to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::status_params;

    #[test]
    fn quick_poll_params_include_the_quick_flag() {
        let params = status_params(Some("hp-laptop".to_string()), false);
        assert_eq!(params["quick"], serde_json::json!(true));
        assert_eq!(params["gateway"], serde_json::json!("hp-laptop"));
    }

    #[test]
    fn detail_poll_params_omit_the_quick_flag() {
        let params = status_params(Some("hp-laptop".to_string()), true);
        assert!(params.get("quick").is_none());
        assert_eq!(params["gateway"], serde_json::json!("hp-laptop"));
    }

    #[test]
    fn params_omit_gateway_when_none() {
        assert!(status_params(None, false).get("gateway").is_none());
    }
}
