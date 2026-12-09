use crate::paths::AppPaths;
use serde_json::Value;
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};

#[cfg(windows)]
use std::os::windows::process::CommandExt;

const CREATE_NO_WINDOW: u32 = 0x0800_0000;
const BRIDGE_SCRIPT: &str = "$ErrorActionPreference='Stop'; [Console]::InputEncoding = New-Object System.Text.UTF8Encoding $false; [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false; Import-Module $env:HOPRELAY_MODULE_PATH -Force; [Console]::Out.Write((Invoke-HopRelayBridgeRequest -RequestJson ([Console]::In.ReadToEnd())))";

pub struct Bridge {
    psd1_path: PathBuf,
    paths: AppPaths,
}

impl Bridge {
    pub fn new(psd1_path: PathBuf, paths: AppPaths) -> Self {
        Self { psd1_path, paths }
    }

    pub fn call(&self, action: &str, params: Value) -> Result<Value, String> {
        let mut params = params;
        if !params.is_object() {
            return Err("Bridge params must be a JSON object.".to_string());
        }
        let object = params.as_object_mut().expect("params object checked above");
        object.insert(
            "configPath".to_string(),
            Value::String(self.paths.config_path.to_string_lossy().into_owned()),
        );
        object.insert(
            "outputDirectory".to_string(),
            Value::String(self.paths.ssh_output_dir.to_string_lossy().into_owned()),
        );
        let request = serde_json::json!({ "action": action, "params": params });
        let request_json = serde_json::to_string(&request)
            .map_err(|e| format!("Could not serialize bridge request: {e}"))?;

        let mut command = Command::new("powershell.exe");
        command
            .arg("-NoProfile")
            .arg("-NonInteractive")
            .arg("-ExecutionPolicy")
            .arg("Bypass")
            .arg("-Command")
            .arg(BRIDGE_SCRIPT)
            .env("HOPRELAY_MODULE_PATH", &self.psd1_path)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        #[cfg(windows)]
        command.creation_flags(CREATE_NO_WINDOW);
        let mut child = command
            .spawn()
            .map_err(|e| format!("Could not start PowerShell: {e}"))?;
        if let Some(mut stdin) = child.stdin.take() {
            stdin
                .write_all(request_json.as_bytes())
                .map_err(|e| format!("Could not write bridge request to PowerShell: {e}"))?;
        }
        let output = child
            .wait_with_output()
            .map_err(|e| format!("Could not wait for PowerShell: {e}"))?;
        let stdout = String::from_utf8_lossy(&output.stdout);
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        let Some(last_line) = stdout.lines().rev().find(|line| !line.trim().is_empty()) else {
            return Err(nonzero_message(
                "PowerShell returned no bridge response",
                output.status.code(),
                &stderr,
            ));
        };
        let parsed: serde_json::Result<Value> = serde_json::from_str(last_line.trim());
        let Ok(envelope) = parsed else {
            return Err(format!(
                "PowerShell output was not valid bridge JSON: {}. {}",
                last_line.trim(),
                stderr_suffix(&stderr)
            ));
        };
        if !output.status.success() {
            return Err(nonzero_message(
                envelope
                    .get("error")
                    .and_then(Value::as_str)
                    .unwrap_or("PowerShell bridge failed"),
                output.status.code(),
                &stderr,
            ));
        }
        if envelope.get("ok").and_then(Value::as_bool) == Some(true) {
            return Ok(envelope.get("data").cloned().unwrap_or(Value::Null));
        }
        let error = envelope
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or("Unknown bridge error")
            .to_string();
        Err(error)
    }
}

fn nonzero_message(message: &str, code: Option<i32>, stderr: &str) -> String {
    format!("{message} (exit code {:?}){}", code, stderr_suffix(stderr))
}

fn stderr_suffix(stderr: &str) -> String {
    if stderr.is_empty() {
        String::new()
    } else {
        format!(" PowerShell stderr: {stderr}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Config, Gateway, Target};
    use std::path::Path;

    fn test_bridge(root: &Path) -> Bridge {
        let psd1 = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("src")
            .join("HopRelay")
            .join("HopRelay.psd1");
        let paths = AppPaths {
            config_path: root.join("config.json"),
            ssh_output_dir: root.join("hoprelay.d"),
            default_key_path: root
                .join("keys")
                .join("hoprelay_ed25519")
                .to_string_lossy()
                .into_owned(),
            known_hosts_path: root.join("known_hosts"),
            module_dir: root.join("module"),
        };
        Bridge::new(psd1, paths)
    }

    fn sample_config(root: &Path) -> Config {
        Config {
            schema_version: 1,
            gateways: vec![Gateway {
                name: "lab-gw".to_string(),
                host: "192.0.2.11".to_string(),
                port: 22,
                user: "EXAMPLE\\alice".to_string(),
                identity_file: root
                    .join("keys")
                    .join("hoprelay_ed25519")
                    .to_string_lossy()
                    .into_owned(),
                socks_port: Some(1080),
                vpn_adapter_pattern: None,
                targets: vec![Target {
                    name: "bastion".to_string(),
                    host: "bastion.example.com".to_string(),
                    port: 22,
                    user: Some("ubuntu".to_string()),
                    identity_file: None,
                    local_port: Some(2222),
                    bind_address: None,
                    map_host: false,
                    local_hostname: None,
                    via_bastion: None,
                }],
            }],
        }
    }

    #[test]
    fn ping_round_trips_non_ascii_byte_exactly() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let message = "cañón ñandú 日本";
        let data = bridge
            .call("Ping", serde_json::json!({ "message": message }))
            .unwrap();
        assert_eq!(data["message"], message);
        assert!(data["moduleVersion"].as_str().is_some());
    }

    #[test]
    fn get_config_missing_reports_exists_false_and_empty_array() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let data = bridge.call("GetConfig", serde_json::json!({})).unwrap();
        assert_eq!(data["exists"], false);
        assert_eq!(data["gateways"].as_array().unwrap().len(), 0);
    }

    #[test]
    fn save_then_get_config_round_trips_and_generates_include() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let config = sample_config(dir.path());
        let saved = bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        assert!(saved["configPath"]
            .as_str()
            .unwrap()
            .contains("config.json"));
        assert!(dir.path().join("hoprelay.d").join("lab-gw.conf").is_file());

        let data = bridge.call("GetConfig", serde_json::json!({})).unwrap();
        assert_eq!(data["exists"], true);
        let gateway = &data["gateways"][0];
        assert_eq!(gateway["name"], "lab-gw");
        assert_eq!(gateway["port"], 22);
        assert_eq!(gateway["socksPort"], 1080);
        assert_eq!(gateway["targets"].as_array().unwrap().len(), 1);
        assert_eq!(gateway["targets"][0]["port"], 22);
    }

    #[test]
    fn save_then_get_config_round_trips_target_local_port() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let mut config = sample_config(dir.path());
        config.gateways[0].targets[0].local_port = Some(2222);
        bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        let data = bridge.call("GetConfig", serde_json::json!({})).unwrap();
        assert_eq!(data["gateways"][0]["targets"][0]["localPort"], 2222);

        config.gateways[0].targets[0].local_port = None;
        bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        let data = bridge.call("GetConfig", serde_json::json!({})).unwrap();
        assert!(data["gateways"][0]["targets"][0]["localPort"].is_null());
    }

    #[test]
    fn save_then_get_config_round_trips_via_bastion_with_and_without_map_host() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let mut config = sample_config(dir.path());
        config.gateways[0].targets = vec![
            Target {
                name: "db-plain".to_string(),
                host: "192.0.2.50".to_string(),
                port: 5432,
                user: Some("migrator".to_string()),
                identity_file: None,
                local_port: Some(5433),
                bind_address: None,
                map_host: false,
                local_hostname: None,
                via_bastion: Some(crate::model::ViaBastion {
                    host: "bastion.example.com".to_string(),
                    port: 22,
                    user: "ops".to_string(),
                    identity_file: r"C:\Users\Alex Example\keys\bastion_rsa".to_string(),
                    forward_port: 5433,
                    remote_bind_host: "127.0.0.1".to_string(),
                    open_shell: false,
                }),
            },
            Target {
                name: "db-mapped".to_string(),
                host: "192.0.2.51".to_string(),
                port: 5432,
                user: Some("migrator".to_string()),
                identity_file: None,
                local_port: Some(5432),
                bind_address: Some("127.0.10.1".to_string()),
                map_host: true,
                local_hostname: Some("db.example.com".to_string()),
                via_bastion: Some(crate::model::ViaBastion {
                    host: "bastion.example.com".to_string(),
                    port: 22,
                    user: "ops".to_string(),
                    identity_file: r"C:\Users\Alex Example\keys\bastion_rsa".to_string(),
                    forward_port: 5434,
                    remote_bind_host: "127.0.0.1".to_string(),
                    open_shell: true,
                }),
            },
        ];
        bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        let data = bridge.call("GetConfig", serde_json::json!({})).unwrap();
        let gateways: Vec<Gateway> = serde_json::from_value(data["gateways"].clone()).unwrap();
        assert_eq!(gateways[0].targets.len(), 2);
        assert_eq!(gateways[0].targets[0].name, "db-plain");
        assert!(!gateways[0].targets[0].map_host);
        assert_eq!(
            gateways[0].targets[0].via_bastion.as_ref().unwrap().host,
            "bastion.example.com"
        );
        assert_eq!(gateways[0].targets[1].name, "db-mapped");
        assert!(gateways[0].targets[1].map_host);
        assert_eq!(
            gateways[0].targets[1].local_hostname.as_deref(),
            Some("db.example.com")
        );
        assert!(
            gateways[0].targets[1]
                .via_bastion
                .as_ref()
                .unwrap()
                .open_shell
        );
    }

    #[test]
    fn invalid_config_returns_validation_error() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let mut config = sample_config(dir.path());
        config.gateways[0].name = "Bad Name".to_string();
        let error = bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap_err();
        assert!(
            error.contains("failed validation"),
            "unexpected error: {error}"
        );
    }

    #[test]
    fn new_bundle_creates_zip_with_fake_public_key() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let config = sample_config(dir.path());
        std::fs::create_dir_all(dir.path().join("keys")).unwrap();
        std::fs::write(
            dir.path().join("keys").join("hoprelay_ed25519.pub"),
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client\n",
        )
        .unwrap();
        bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        let zip = dir.path().join("bundle.zip");
        let data = bridge
            .call(
                "NewBundle",
                serde_json::json!({
                    "clientAddress": "192.0.2.20",
                    "outputPath": zip.to_string_lossy(),
                    "keepAwake": true
                }),
            )
            .unwrap();
        assert!(zip.is_file());
        assert_eq!(data["gateway"], "lab-gw");
    }

    #[test]
    fn reset_client_whatif_leaves_files_in_place() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let config = sample_config(dir.path());
        bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        let data = bridge
            .call(
                "ResetClient",
                serde_json::json!({ "removeKeys": true, "whatIf": true }),
            )
            .unwrap();
        assert!(data["items"]
            .as_array()
            .unwrap()
            .iter()
            .any(|item| item["status"] == "WouldRemove"));
        assert!(dir.path().join("config.json").is_file());
        assert!(dir.path().join("hoprelay.d").join("lab-gw.conf").is_file());
    }

    #[test]
    fn new_bundle_without_public_key_fails_with_a_clear_error() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let config = sample_config(dir.path());
        bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        let zip = dir.path().join("bundle.zip");
        let error = bridge
            .call(
                "NewBundle",
                serde_json::json!({
                    "clientAddress": "192.0.2.20",
                    "outputPath": zip.to_string_lossy(),
                    "keepAwake": false
                }),
            )
            .unwrap_err();
        assert!(
            error.to_lowercase().contains("public key"),
            "the error must name the missing public key, got: {error}"
        );
        assert!(!zip.exists());
    }

    #[test]
    fn reset_client_removes_config_and_generated_files() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let config = sample_config(dir.path());
        bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        assert!(dir.path().join("config.json").is_file());
        bridge
            .call(
                "ResetClient",
                serde_json::json!({ "removeKeys": false, "whatIf": false }),
            )
            .unwrap();
        assert!(!dir.path().join("config.json").exists());
        assert!(!dir.path().join("hoprelay.d").join("lab-gw.conf").exists());
    }

    #[test]
    fn reset_client_honours_the_remove_keys_option() {
        let dir = tempfile::tempdir().unwrap();
        let bridge = test_bridge(dir.path());
        let config = sample_config(dir.path());
        std::fs::create_dir_all(dir.path().join("keys")).unwrap();
        let key_file = dir.path().join("keys").join("hoprelay_ed25519");
        std::fs::write(&key_file, "private key placeholder").unwrap();
        std::fs::write(
            dir.path().join("keys").join("hoprelay_ed25519.pub"),
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client
",
        )
        .unwrap();
        bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        bridge
            .call(
                "ResetClient",
                serde_json::json!({ "removeKeys": false, "whatIf": false }),
            )
            .unwrap();
        assert!(key_file.is_file(), "keys must survive without removeKeys");

        let bridge = test_bridge(dir.path());
        let config = sample_config(dir.path());
        bridge
            .call(
                "SaveConfig",
                serde_json::json!({ "config": serde_json::to_value(&config).unwrap() }),
            )
            .unwrap();
        bridge
            .call(
                "ResetClient",
                serde_json::json!({ "removeKeys": true, "whatIf": false }),
            )
            .unwrap();
        assert!(!key_file.exists(), "removeKeys must delete the private key");
    }
}
