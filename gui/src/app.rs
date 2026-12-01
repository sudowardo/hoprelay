use crate::browser;
use crate::demo::{self, DemoState};
use crate::model::{
    valid_alias, valid_host, valid_optional_user, valid_port, valid_required_user,
    valid_socks_port, BundleResult, Config, Gateway, GatewayStatus, ResetItem, Target,
};
use crate::net;
use crate::paths::{expand_home, AppPaths};
use crate::tab_setup::{
    local_port_error, suggested_local_port, valid_optional_local_port, SetupStep,
};
use crate::theme::{self, Icon};
use crate::tunnels::{TunnelKey, TunnelManager, TunnelSpec, TunnelState};
use crate::view_model::{self, GaugeKind, GaugeTone};
use crate::widgets;
use crate::worker::{Command, Event, HostKeyInfo, Worker};
use chrono::{DateTime, Local};
use egui::{Align2, Color32, Pos2, Rect, Sense, Stroke, Ui, Vec2};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const STATUS_POLL_INTERVAL: Duration = Duration::from_secs(60);

#[derive(Clone, Copy, PartialEq, Eq)]
enum Tab {
    Relay,
    Laptop,
    Setup,
}

#[derive(Clone)]
struct TargetForm {
    name: String,
    host: String,
    user: String,
    port: String,
    local_port: String,
}

impl Default for TargetForm {
    fn default() -> Self {
        Self {
            name: String::new(),
            host: String::new(),
            user: String::new(),
            port: "22".to_string(),
            local_port: "2222".to_string(),
        }
    }
}

#[derive(Clone)]
struct SetupForm {
    alias: String,
    host: String,
    user: String,
    key_path: String,
    proxy_enabled: bool,
    proxy_port: String,
    vpn_pattern: String,
    targets: Vec<TargetForm>,
}

impl SetupForm {
    fn defaults(key_path: String) -> Self {
        Self {
            alias: "gateway".to_string(),
            host: String::new(),
            user: String::new(),
            key_path,
            proxy_enabled: true,
            proxy_port: "1080".to_string(),
            vpn_pattern: String::new(),
            targets: Vec::new(),
        }
    }

    fn from_gateway(gateway: &Gateway) -> Self {
        Self {
            alias: gateway.name.clone(),
            host: gateway.host.clone(),
            user: gateway.user.clone(),
            key_path: gateway.identity_file.clone(),
            proxy_enabled: gateway.socks_port.is_some(),
            proxy_port: gateway.socks_port.unwrap_or(1080).to_string(),
            vpn_pattern: gateway.vpn_adapter_pattern.clone().unwrap_or_default(),
            targets: gateway
                .targets
                .iter()
                .map(|target| TargetForm {
                    name: target.name.clone(),
                    host: target.host.clone(),
                    user: target.user.clone().unwrap_or_default(),
                    port: target.port.to_string(),
                    local_port: target.local_port.map(|v| v.to_string()).unwrap_or_default(),
                })
                .collect(),
        }
    }
}

pub struct HopRelayApp {
    paths: AppPaths,
    worker: Option<Worker>,
    poll_worker: Option<Worker>,
    polling: bool,
    #[cfg(windows)]
    tray: Option<crate::tray::Tray>,
    detail_updated_at: Option<Instant>,
    demo: Option<DemoState>,
    demo_started: Instant,
    screenshot_requested: bool,
    screenshot_done: Arc<Mutex<bool>>,
    tab: Tab,
    config: Option<Config>,
    config_exists: bool,
    selected_gateway: usize,
    gateway_picker_open: bool,
    form: SetupForm,
    form_gateway_index: Option<usize>,
    pending_save: Option<(Config, usize)>,
    busy: bool,
    busy_label: Option<String>,
    footer_message: Option<(String, Instant, Color32)>,
    loaded_once: bool,
    gateway_status: Option<GatewayStatus>,
    status_updated_at: Option<Instant>,
    next_poll_at: Option<Instant>,
    last_refresh_manual: Instant,
    host_key: Option<HostKeyInfo>,
    bundle_client_address: String,
    bundle_keep_awake: bool,
    bundle_output_path: String,
    bundle_result: Option<BundleResult>,
    bundle_created_session: bool,
    bundle_online_gateways: HashSet<String>,
    bundle_prefilled_gateway: Option<String>,
    reset_remove_keys: bool,
    reset_items: Option<Vec<ResetItem>>,
    reset_confirm: bool,
    shutdown_confirm: bool,
    relay_selected: usize,
    setup_selected: usize,
    setup_open: Option<SetupStep>,
    tunnels: TunnelManager,
    desired_tunnels: HashMap<String, bool>,
    browser_open_pending: bool,
    gauge_seen: HashMap<&'static str, Instant>,
}

impl HopRelayApp {
    pub fn new(paths: AppPaths, worker: Option<Worker>, poll_worker: Option<Worker>) -> Self {
        let demo = DemoState::from_env();
        let form = SetupForm::defaults(paths.default_key_path.clone());
        let mut desired_tunnels = HashMap::new();
        if demo.is_some() {
            desired_tunnels.insert("bastion".to_string(), true);
            desired_tunnels.insert("browser".to_string(), true);
        }
        let mut app = Self {
            paths,
            worker,
            poll_worker,
            polling: false,
            #[cfg(windows)]
            tray: None,
            detail_updated_at: None,
            demo,
            demo_started: Instant::now(),
            screenshot_requested: false,
            screenshot_done: Arc::new(Mutex::new(false)),
            tab: match demo::demo_tab() {
                Some("laptop") => Tab::Laptop,
                Some("setup") => Tab::Setup,
                _ => Tab::Relay,
            },
            config: None,
            config_exists: false,
            selected_gateway: 0,
            gateway_picker_open: false,
            form,
            form_gateway_index: None,
            pending_save: None,
            busy: false,
            busy_label: None,
            footer_message: None,
            loaded_once: false,
            gateway_status: None,
            status_updated_at: None,
            next_poll_at: None,
            last_refresh_manual: Instant::now(),
            host_key: None,
            bundle_client_address: String::new(),
            bundle_keep_awake: true,
            bundle_output_path: String::new(),
            bundle_result: None,
            bundle_created_session: false,
            bundle_online_gateways: HashSet::new(),
            bundle_prefilled_gateway: None,
            reset_remove_keys: false,
            reset_items: None,
            reset_confirm: false,
            shutdown_confirm: demo.is_some() && std::env::var("HOPRELAY_DEMO_CONFIRM").is_ok(),
            relay_selected: 0,
            setup_selected: 2,
            setup_open: if demo.is_some() && demo::setup_open_demo() {
                Some(SetupStep::Bundle)
            } else {
                None
            },
            tunnels: TunnelManager::new(),
            desired_tunnels,
            browser_open_pending: false,
            gauge_seen: HashMap::new(),
        };
        if let Some(state) = demo {
            app.config = Some(demo::config());
            app.config_exists = true;
            app.gateway_status = Some(demo::status(state));
            app.status_updated_at = Some(Instant::now());
            // Demo statuses are always full detail readings.
            app.detail_updated_at = Some(Instant::now());
            app.last_refresh_manual = Instant::now();
            app.loaded_once = true;
            app.load_selected_gateway_into_form();
            if std::env::var("HOPRELAY_DEMO_HOSTKEY").is_ok() {
                app.host_key = Some(HostKeyInfo {
                    line: "192.0.2.11 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexample".to_string(),
                    fingerprint: "SHA256:aBcDeFgHiJkLmNoPqRsTuVwXyZ0123456789abcdEFG".to_string(),
                });
            }
        } else {
            app.tab = Tab::Setup;
            app.start_command(Command::LoadConfig, "Loading configuration");
        }
        app
    }

    fn start_command(&mut self, command: Command, label: &str) {
        if self.demo.is_some() {
            self.demo_command(command);
            return;
        }
        if matches!(command, Command::PollStatus { .. }) {
            if self.polling {
                return;
            }
            let Some(poll_worker) = &self.poll_worker else {
                return;
            };
            match poll_worker.send(command) {
                Ok(()) => self.polling = true,
                Err(error) => self.set_error(error),
            }
            return;
        }
        if self.busy {
            return;
        }
        let Some(worker) = &self.worker else {
            self.set_error("The background worker is not running.".to_string());
            return;
        };
        match worker.send(command) {
            Ok(()) => {
                self.busy = true;
                self.busy_label = Some(label.to_string());
            }
            Err(error) => self.set_error(error),
        }
    }

    fn demo_command(&mut self, command: Command) {
        match command {
            Command::PollStatus { .. } => {
                self.status_updated_at = Some(Instant::now());
                self.detail_updated_at = Some(Instant::now());
                self.last_refresh_manual = Instant::now();
            }
            Command::CreateBundle { output_path, .. } => {
                self.bundle_created_session = true;
                self.bundle_result = Some(BundleResult {
                    path: output_path,
                    gateway: "hp-laptop".to_string(),
                    allowed_client_address: self.bundle_client_address.clone(),
                    keep_awake: self.bundle_keep_awake,
                });
                self.show_message("Bundle created", theme::MID);
            }
            Command::GenerateKey(_) => self.show_message("Key pair generated", theme::MID),
            Command::SaveConfig(_) => self.show_message("Configuration saved", theme::MID),
            Command::PreviewReset { .. } => self.reset_items = Some(Vec::new()),
            Command::Reset { .. } => {}
            Command::ShutdownGateway { .. } => {
                self.desired_tunnels.clear();
                self.shutdown_confirm = false;
                self.show_message("Shutdown requested", theme::MID);
            }
            _ => {}
        }
    }

    fn set_error(&mut self, error: String) {
        self.show_message(error, theme::PINK);
    }

    fn show_message(&mut self, message: impl Into<String>, color: Color32) {
        self.footer_message = Some((message.into(), Instant::now(), color));
    }

    fn finish_busy(&mut self) {
        self.busy = false;
        self.busy_label = None;
    }

    fn handle_events(&mut self) {
        let mut events = Vec::new();
        if let Some(worker) = &self.worker {
            while let Some(event) = worker.try_recv() {
                events.push(event);
            }
        }
        if let Some(poll_worker) = &self.poll_worker {
            while let Some(event) = poll_worker.try_recv() {
                events.push(event);
            }
        }
        for event in events {
            self.apply_event(event);
        }
    }

    fn apply_event(&mut self, event: Event) {
        if matches!(event, Event::StatusPolled { .. }) {
            self.polling = false;
        } else {
            self.finish_busy();
        }
        {
            match event {
                Event::ConfigLoaded(result) => self.on_config_loaded(result),
                Event::ConfigSaved(result) => self.on_config_saved(result),
                Event::KeyGenerated(result) => match result {
                    Ok(()) => self.show_message("Key pair generated", theme::MID),
                    Err(error) => self.set_error(error),
                },
                Event::BundleCreated(result) => match result {
                    Ok(bundle) => {
                        self.bundle_created_session = true;
                        self.show_message("Bundle created", theme::MID);
                        self.bundle_result = Some(bundle);
                    }
                    Err(error) => self.set_error(error),
                },
                Event::StatusPolled { detail, result } => match result {
                    Ok(status) => {
                        self.status_updated_at = Some(Instant::now());
                        self.next_poll_at = Some(Instant::now() + STATUS_POLL_INTERVAL);
                        if status.state == "Online" {
                            self.bundle_online_gateways.insert(status.gateway.clone());
                        }
                        let merged = if detail {
                            self.detail_updated_at = Some(Instant::now());
                            *status
                        } else {
                            crate::model::merge_quick_status(self.gateway_status.as_ref(), *status)
                        };
                        self.gateway_status = Some(merged);
                    }
                    Err(error) => {
                        self.next_poll_at = Some(Instant::now() + STATUS_POLL_INTERVAL);
                        self.set_error(error);
                    }
                },
                Event::HostKeyScanned(result) => match result {
                    Ok(info) => {
                        self.host_key = Some(info);
                        self.show_message("Host key fingerprint received", theme::MID);
                    }
                    Err(error) => self.set_error(error),
                },
                Event::HostKeyTrusted(result) => match result {
                    Ok(()) => {
                        self.host_key = None;
                        self.show_message("Laptop trusted", theme::MID);
                        self.refresh_now();
                    }
                    Err(error) => self.set_error(error),
                },
                Event::ResetPreviewed(result) => match result {
                    Ok(items) => self.reset_items = Some(items),
                    Err(error) => self.set_error(error),
                },
                Event::ResetDone(result) => match result {
                    Ok(items) => {
                        self.reset_items = Some(items);
                        self.config = None;
                        self.config_exists = false;
                        self.selected_gateway = 0;
                        self.form = SetupForm::defaults(self.paths.default_key_path.clone());
                        self.form_gateway_index = None;
                        self.gateway_status = None;
                        self.detail_updated_at = None;
                        self.next_poll_at = None;
                        self.tab = Tab::Setup;
                        self.setup_open = Some(SetupStep::Key);
                        self.reset_confirm = false;
                        self.bundle_created_session = false;
                        self.bundle_online_gateways.clear();
                        self.tunnels.stop_all();
                        self.desired_tunnels.clear();
                        self.show_message("This PC was reset", theme::MID);
                    }
                    Err(error) => self.set_error(error),
                },
                Event::GatewayShutdown(result) => match result {
                    Ok(()) => {
                        self.tunnels.stop_all();
                        self.desired_tunnels.clear();
                        self.shutdown_confirm = false;
                        self.next_poll_at = Some(Instant::now() + Duration::from_secs(10));
                        self.show_message("Shutdown requested", theme::MID);
                    }
                    Err(error) => self.set_error(error),
                },
            }
        }
    }

    fn on_config_loaded(&mut self, result: Result<crate::worker::LoadedConfig, String>) {
        match result {
            Ok(loaded) => {
                self.config_exists = loaded.exists;
                self.config = loaded.config;
                if self.config_exists {
                    self.selected_gateway = 0;
                    self.load_selected_gateway_into_form();
                    self.prepare_bundle_fields(true);
                    if !self.loaded_once {
                        self.tab = Tab::Relay;
                    }
                    self.next_poll_at = Some(Instant::now());
                } else if !self.loaded_once {
                    self.tab = Tab::Setup;
                    self.setup_open = Some(SetupStep::Key);
                }
                self.loaded_once = true;
            }
            Err(error) => self.set_error(error),
        }
    }

    fn on_config_saved(&mut self, result: Result<Vec<String>, String>) {
        match result {
            Ok(_) => {
                if let Some((config, edited_index)) = self.pending_save.take() {
                    self.config = Some(config);
                    self.config_exists = true;
                    self.selected_gateway = edited_index;
                    self.prepare_bundle_fields(true);
                    self.next_poll_at = Some(Instant::now());
                }
                self.setup_open = Some(SetupStep::Bundle);
                self.setup_selected = SetupStep::Bundle.index();
                self.show_message("Configuration saved", theme::MID);
            }
            Err(error) => {
                self.pending_save = None;
                self.set_error(error);
            }
        }
    }

    fn selected_gateway(&self) -> Option<&Gateway> {
        self.config.as_ref()?.gateways.get(self.selected_gateway)
    }

    fn selected_gateway_cloned(&self) -> Option<Gateway> {
        self.selected_gateway().cloned()
    }

    fn switch_gateway(&mut self, index: usize) {
        if index != self.selected_gateway {
            self.tunnels.stop_all();
            self.desired_tunnels.clear();
        }
        self.selected_gateway = index;
        self.gateway_picker_open = false;
        self.load_selected_gateway_into_form();
        self.gateway_status = None;
        self.detail_updated_at = None;
        self.next_poll_at = Some(Instant::now());
    }

    fn load_selected_gateway_into_form(&mut self) {
        if let Some(gateway) = self.selected_gateway_cloned() {
            self.form = SetupForm::from_gateway(&gateway);
            self.form_gateway_index = Some(self.selected_gateway);
        }
    }

    fn prepare_bundle_fields(&mut self, force: bool) {
        let Some(gateway) = self.selected_gateway_cloned() else {
            return;
        };
        if !force && self.bundle_prefilled_gateway.as_deref() == Some(gateway.name.as_str()) {
            return;
        }
        self.bundle_prefilled_gateway = Some(gateway.name.clone());
        self.bundle_client_address = if self.demo.is_some() {
            "192.0.2.20".to_string()
        } else {
            net::local_ipv4_towards(&gateway.host, gateway.port)
                .map(|v| v.to_string())
                .unwrap_or_default()
        };
        self.bundle_output_path = self.default_bundle_output_path(&gateway.name);
    }

    fn default_bundle_output_path(&self, alias: &str) -> String {
        let base = std::env::var("HOPRELAY_HOME")
            .ok()
            .map(PathBuf::from)
            .or_else(|| std::env::var("USERPROFILE").ok().map(PathBuf::from))
            .unwrap_or_else(|| PathBuf::from("."));
        base.join("Desktop")
            .join(format!("hoprelay-gateway-{alias}.zip"))
            .to_string_lossy()
            .into_owned()
    }

    fn expand_app_path(&self, path: &str) -> PathBuf {
        let home = std::env::var("HOPRELAY_HOME")
            .ok()
            .or_else(|| std::env::var("USERPROFILE").ok())
            .unwrap_or_else(|| "~".to_string());
        expand_home(path, Path::new(&home))
    }

    fn expanded_key_path(&self) -> PathBuf {
        self.expand_app_path(&self.form.key_path)
    }

    fn public_key_path_for(&self, key_path: &str) -> PathBuf {
        PathBuf::from(format!(
            "{}.pub",
            self.expand_app_path(key_path).to_string_lossy()
        ))
    }

    fn refresh_now(&mut self) {
        self.last_refresh_manual = Instant::now();
        let gateway = self.selected_gateway().map(|gateway| gateway.name.clone());
        let detail = poll_kind(self.detail_updated_at.is_some(), self.tab == Tab::Laptop)
            == PollKind::Detail;
        self.start_command(
            Command::PollStatus { gateway, detail },
            "Refreshing gateway status",
        );
        if self.demo.is_some() {
            self.status_updated_at = Some(Instant::now());
        }
    }

    fn maybe_poll(&mut self, ctx: &egui::Context) {
        if self.demo.is_none() {
            let due = self.next_poll_at.is_some_and(|next| Instant::now() >= next);
            if should_poll_now(self.config_exists, self.polling, self.tray_is_hidden(), due) {
                self.refresh_now();
            }
        }
        if self.screenshot_pending() || self.is_animating() {
            ctx.request_repaint_after(Duration::from_millis(33));
        } else {
            ctx.request_repaint_after(Duration::from_secs(1));
        }
    }

    fn screenshot_pending(&self) -> bool {
        self.demo.is_some() && !self.screenshot_done()
    }

    fn screenshot_done(&self) -> bool {
        self.screenshot_done
            .lock()
            .map(|done| *done)
            .unwrap_or(false)
    }

    fn is_animating(&self) -> bool {
        if self.footer_message.is_some() || self.shutdown_confirm || self.reset_confirm {
            return true;
        }
        if self
            .gauge_seen
            .values()
            .any(|seen| seen.elapsed() < Duration::from_millis(900))
        {
            return true;
        }
        let any_starting = self.desired_tunnels.keys().any(|service| {
            let gateway = self
                .selected_gateway()
                .map(|g| g.name.clone())
                .unwrap_or_default();
            let key = if service == "browser" {
                TunnelKey::browser(&gateway)
            } else {
                TunnelKey::new(&gateway, service)
            };
            self.tunnels.state(&key) == TunnelState::Starting
        });
        if any_starting {
            return true;
        }
        if self.tab == Tab::Relay {
            if let Some(status) = &self.gateway_status {
                if status.state == "Online" {
                    if let Some(gateway) = self.selected_gateway() {
                        if !self.vpn_down(gateway) {
                            return true;
                        }
                    }
                }
                if status.state == "Unreachable" {
                    return true;
                }
            }
        }
        false
    }

    fn poll_tunnels(&mut self) {
        self.tunnels.poll();
        let keys: Vec<(String, TunnelState)> = self
            .desired_tunnels
            .keys()
            .map(|service| {
                let gateway = self
                    .selected_gateway()
                    .map(|g| g.name.clone())
                    .unwrap_or_default();
                let key = if service == "browser" {
                    TunnelKey::browser(&gateway)
                } else {
                    TunnelKey::new(&gateway, service)
                };
                (service.clone(), self.tunnels.state(&key))
            })
            .collect();
        for (service, state) in keys {
            if matches!(state, TunnelState::Failed(_)) {
                self.desired_tunnels.insert(service, false);
            }
        }
        if self.demo.is_some() {
            return;
        }
        let Some(gateway) = self.selected_gateway_cloned() else {
            return;
        };
        let Some(status) = self.gateway_status.clone() else {
            return;
        };
        let link_up = status.state == "Online"
            && !(gateway.vpn_adapter_pattern.is_some() && status.vpn_adapters_up == Some(0));
        if !link_up {
            return;
        }
        for target in &gateway.targets {
            if self
                .desired_tunnels
                .get(&target.name)
                .copied()
                .unwrap_or(false)
                && target.local_port.is_some()
                && self
                    .tunnels
                    .state(&TunnelKey::new(&gateway.name, &target.name))
                    == TunnelState::Off
            {
                if let Err(error) = self.tunnels.start(
                    TunnelKey::new(&gateway.name, &target.name),
                    &gateway,
                    TunnelSpec::Service {
                        target: target.clone(),
                    },
                    &self.paths,
                ) {
                    self.desired_tunnels.insert(target.name.clone(), false);
                    self.set_error(error);
                }
            }
        }
        if let Some(port) = gateway.socks_port {
            if self
                .desired_tunnels
                .get("browser")
                .copied()
                .unwrap_or(false)
                && self.tunnels.state(&TunnelKey::browser(&gateway.name)) == TunnelState::Off
            {
                if let Err(error) = self.tunnels.start(
                    TunnelKey::browser(&gateway.name),
                    &gateway,
                    TunnelSpec::Browser { socks_port: port },
                    &self.paths,
                ) {
                    self.desired_tunnels.insert("browser".to_string(), false);
                    self.set_error(error);
                }
            }
            if self.browser_open_pending
                && self.tunnels.state(&TunnelKey::browser(&gateway.name)) == TunnelState::Running
            {
                self.browser_open_pending = false;
                match browser::open_browser(port) {
                    Ok(()) => self.show_message("Browser opened through the laptop", theme::MID),
                    Err(error) => self.set_error(error),
                }
            }
        }
    }

    fn save_form(&mut self) {
        let Some((gateway, edited_index)) = self.build_gateway_from_form() else {
            return;
        };
        let mut gateways = self
            .config
            .as_ref()
            .map(|config| config.gateways.clone())
            .unwrap_or_default();
        if edited_index < gateways.len() {
            gateways[edited_index] = gateway;
        } else {
            gateways.push(gateway);
        }
        let config = Config {
            schema_version: 1,
            gateways,
        };
        self.pending_save = Some((config.clone(), edited_index));
        self.start_command(Command::SaveConfig(config), "Saving configuration");
    }

    fn build_gateway_from_form(&self) -> Option<(Gateway, usize)> {
        if !self.form_is_valid() {
            return None;
        }
        let socks_port = if self.form.proxy_enabled {
            self.form.proxy_port.parse::<u16>().ok()
        } else {
            None
        };
        let edited_index = self.form_gateway_index.unwrap_or_else(|| {
            self.config
                .as_ref()
                .and_then(|config| {
                    config
                        .gateways
                        .iter()
                        .position(|item| item.name == self.form.alias.trim())
                })
                .unwrap_or_else(|| {
                    self.config
                        .as_ref()
                        .map(|config| config.gateways.len())
                        .unwrap_or(0)
                })
        });
        let existing_gateway = self
            .config
            .as_ref()
            .and_then(|config| config.gateways.get(edited_index));
        let targets = self
            .form
            .targets
            .iter()
            .enumerate()
            .map(|(index, target)| {
                let existing = existing_gateway.and_then(|gateway| {
                    gateway
                        .targets
                        .get(index)
                        .filter(|existing| existing.name == target.name.trim())
                        .or_else(|| {
                            gateway
                                .targets
                                .iter()
                                .find(|existing| existing.name == target.name.trim())
                        })
                });
                Target {
                    name: target.name.trim().to_string(),
                    host: target.host.trim().to_string(),
                    port: target.port.parse().unwrap_or(22),
                    user: non_empty_string(&target.user),
                    identity_file: existing.and_then(|target| target.identity_file.clone()),
                    local_port: target.local_port.trim().parse::<u16>().ok(),
                }
            })
            .collect();
        let gateway = Gateway {
            name: self.form.alias.trim().to_string(),
            host: self.form.host.trim().to_string(),
            port: existing_gateway.map(|gateway| gateway.port).unwrap_or(22),
            user: self.form.user.trim().to_string(),
            identity_file: self.form.key_path.trim().to_string(),
            socks_port,
            vpn_adapter_pattern: non_empty_string(&self.form.vpn_pattern),
            targets,
        };
        Some((gateway, edited_index))
    }

    fn form_is_valid(&self) -> bool {
        valid_alias(self.form.alias.trim())
            && valid_host(self.form.host.trim())
            && valid_required_user(self.form.user.trim())
            && !self.form.key_path.trim().is_empty()
            && (!self.form.proxy_enabled
                || self
                    .form
                    .proxy_port
                    .parse::<u16>()
                    .ok()
                    .is_some_and(valid_socks_port))
            && self.local_ports_are_valid()
            && self.form.targets.iter().all(|target| {
                valid_alias(target.name.trim())
                    && valid_host(target.host.trim())
                    && valid_optional_user(target.user.trim())
                    && target.port.parse::<u16>().ok().is_some_and(valid_port)
                    && valid_optional_local_port(&target.local_port)
            })
    }

    fn local_ports_are_valid(&self) -> bool {
        let mut used = HashSet::new();
        if self.form.proxy_enabled {
            if let Ok(port) = self.form.proxy_port.parse::<u16>() {
                used.insert(port);
            }
        }
        for target in &self.form.targets {
            let trimmed = target.local_port.trim();
            if trimmed.is_empty() {
                continue;
            }
            let Ok(port) = trimmed.parse::<u16>() else {
                return false;
            };
            if !(1024..=65535).contains(&port) || !used.insert(port) {
                return false;
            }
        }
        true
    }

    fn freshness_text(&self) -> String {
        let base = if self.tab == Tab::Laptop {
            self.detail_updated_at.unwrap_or(self.last_refresh_manual)
        } else {
            self.status_updated_at.unwrap_or(self.last_refresh_manual)
        };
        let seconds = base.elapsed().as_secs();
        let noun = if self.tab == Tab::Laptop {
            "read"
        } else {
            "checked"
        };
        if seconds == 0 {
            format!("{noun} just now")
        } else {
            format!("{noun} {seconds} s ago")
        }
    }

    fn switch_tab(&mut self, tab: Tab) {
        self.tab = tab;
        // The Laptop tab shows detail readings, so entering it with stale or no detail data polls right away.
        if tab == Tab::Laptop && !self.polling {
            let detail_age = self.detail_updated_at.map(|at| at.elapsed());
            if laptop_detail_poll_due(detail_age, STATUS_POLL_INTERVAL) {
                self.refresh_now();
            }
        }
    }

    fn handle_keyboard(&mut self, ui: &mut Ui) {
        if ui.memory(|memory| memory.focused().is_some()) {
            if ui.input(|input| input.key_pressed(egui::Key::Escape)) {
                if self.shutdown_confirm {
                    self.shutdown_confirm = false;
                }
                if self.setup_open.is_some() {
                    self.setup_open = None;
                }
            }
            return;
        }
        if ui.input(|input| input.key_pressed(egui::Key::Num1)) {
            self.switch_tab(Tab::Relay);
        }
        if ui.input(|input| input.key_pressed(egui::Key::Num2)) {
            self.switch_tab(Tab::Laptop);
        }
        if ui.input(|input| input.key_pressed(egui::Key::Num3)) {
            self.switch_tab(Tab::Setup);
        }
        if self.shutdown_confirm && ui.input(|input| input.key_pressed(egui::Key::Escape)) {
            self.shutdown_confirm = false;
            return;
        }
        match self.tab {
            Tab::Relay => self.relay_keyboard(ui),
            Tab::Laptop => {
                if ui.input(|input| input.key_pressed(egui::Key::R)) {
                    self.refresh_now();
                }
            }
            Tab::Setup => self.setup_keyboard(ui),
        }
    }

    fn relay_keyboard(&mut self, ui: &mut Ui) {
        if ui.input(|input| input.key_pressed(egui::Key::R)) {
            self.refresh_now();
        }
        if self
            .gateway_status
            .as_ref()
            .is_some_and(|status| status.state == "Unreachable")
        {
            return;
        }
        let count = self.relay_row_count();
        if count == 0 {
            return;
        }
        if ui.input(|input| input.key_pressed(egui::Key::ArrowDown)) {
            self.relay_selected = (self.relay_selected + 1).min(count - 1);
        }
        if ui.input(|input| input.key_pressed(egui::Key::ArrowUp)) {
            self.relay_selected = self.relay_selected.saturating_sub(1);
        }
        if ui.input(|input| input.key_pressed(egui::Key::Space)) {
            self.toggle_selected_service();
        }
        if ui.input(|input| input.key_pressed(egui::Key::Enter)) {
            self.copy_selected_address(ui);
        }
        if ui.input(|input| input.key_pressed(egui::Key::B)) {
            self.open_browser_through_proxy();
        }
    }

    fn open_setup_step(&mut self, step: SetupStep) {
        self.setup_open = Some(step);
        if step == SetupStep::Reset && self.reset_items.is_none() && !self.busy {
            self.start_command(
                Command::PreviewReset {
                    remove_keys: self.reset_remove_keys,
                },
                "Previewing reset",
            );
        }
    }

    fn setup_keyboard(&mut self, ui: &mut Ui) {
        if ui.input(|input| input.key_pressed(egui::Key::ArrowDown)) {
            self.setup_selected = (self.setup_selected + 1).min(4);
        }
        if ui.input(|input| input.key_pressed(egui::Key::ArrowUp)) {
            self.setup_selected = self.setup_selected.saturating_sub(1);
        }
        if ui.input(|input| input.key_pressed(egui::Key::Enter)) {
            let step = SetupStep::from_index(self.setup_selected);
            self.open_setup_step(step);
        }
        if ui.input(|input| input.key_pressed(egui::Key::A)) {
            self.setup_selected = SetupStep::Services.index();
            self.setup_open = Some(SetupStep::Services);
            self.form.targets.push(TargetForm::default());
        }
        if ui.input(|input| input.key_pressed(egui::Key::Escape)) {
            self.setup_open = None;
        }
    }

    fn relay_row_count(&self) -> usize {
        self.selected_gateway()
            .map(|gateway| gateway.targets.len() + usize::from(gateway.socks_port.is_some()))
            .unwrap_or(0)
    }

    fn selected_service_name(&self) -> Option<String> {
        let gateway = self.selected_gateway()?;
        if self.relay_selected < gateway.targets.len() {
            Some(gateway.targets[self.relay_selected].name.clone())
        } else if gateway.socks_port.is_some() && self.relay_selected == gateway.targets.len() {
            Some("browser".to_string())
        } else {
            None
        }
    }

    fn toggle_selected_service(&mut self) {
        let Some(name) = self.selected_service_name() else {
            return;
        };
        self.toggle_service(&name);
    }

    fn toggle_service(&mut self, service: &str) {
        let Some(gateway) = self.selected_gateway_cloned() else {
            return;
        };
        if self.vpn_down(&gateway)
            || self
                .gateway_status
                .as_ref()
                .is_some_and(|s| s.state == "Unreachable")
        {
            self.show_message(
                if self.vpn_down(&gateway) {
                    "The VPN is down"
                } else {
                    "The laptop is off"
                },
                theme::ORANGE,
            );
            return;
        }
        if service != "browser" && self.service_unreachable(service) {
            self.show_message(
                format!("{service} cannot be reached from the laptop"),
                theme::PINK,
            );
            return;
        }
        if service != "browser"
            && gateway
                .targets
                .iter()
                .any(|target| target.name == service && target.local_port.is_none())
        {
            self.show_message(format!("{service} has no local port"), theme::MID);
            return;
        }
        let new_value = !self.desired_tunnels.get(service).copied().unwrap_or(false);
        self.desired_tunnels.insert(service.to_string(), new_value);
        if self.demo.is_some() {
            return;
        }
        let key = if service == "browser" {
            TunnelKey::browser(&gateway.name)
        } else {
            TunnelKey::new(&gateway.name, service)
        };
        self.tunnels.stop(&key);
    }

    fn copy_selected_address(&mut self, ui: &mut Ui) {
        let Some(gateway) = self.selected_gateway_cloned() else {
            return;
        };
        let Some(service) = self.selected_service_name() else {
            return;
        };
        let port = if service == "browser" {
            gateway.socks_port
        } else {
            gateway
                .targets
                .iter()
                .find(|target| target.name == service)
                .and_then(|target| target.local_port)
        };
        if let Some(port) = port {
            let text = format!("127.0.0.1:{port}");
            ui.ctx().copy_text(text.clone());
            self.show_message(format!("Copied {text}"), theme::MID);
        }
    }

    fn open_browser_through_proxy(&mut self) {
        let Some(gateway) = self.selected_gateway_cloned() else {
            return;
        };
        let Some(port) = gateway.socks_port else {
            return;
        };
        if self.vpn_down(&gateway) {
            self.show_message("The VPN is down", theme::ORANGE);
            return;
        }
        self.desired_tunnels.insert("browser".to_string(), true);
        if self.demo.is_some() {
            self.show_message("Browser opened through the laptop", theme::MID);
            return;
        }
        if self.tunnels.state(&TunnelKey::browser(&gateway.name)) == TunnelState::Running {
            match browser::open_browser(port) {
                Ok(()) => self.show_message("Browser opened through the laptop", theme::MID),
                Err(error) => self.set_error(error),
            }
        } else {
            self.browser_open_pending = true;
            self.show_message("Browser tunnel starting", theme::MID);
        }
    }

    fn vpn_down(&self, gateway: &Gateway) -> bool {
        gateway.vpn_adapter_pattern.is_some()
            && self
                .gateway_status
                .as_ref()
                .is_some_and(|status| status.state == "Online" && status.vpn_adapters_up == Some(0))
    }

    fn service_unreachable(&self, service: &str) -> bool {
        self.gateway_status.as_ref().is_some_and(|status| {
            status
                .services
                .iter()
                .any(|item| item.name == service && !item.reachable)
        })
    }

    fn service_visual_state(&self, gateway: &Gateway, service: &str) -> TunnelState {
        if self.demo.is_some() {
            return if self.desired_tunnels.get(service).copied().unwrap_or(false) {
                TunnelState::Running
            } else {
                TunnelState::Off
            };
        }
        let key = if service == "browser" {
            TunnelKey::browser(&gateway.name)
        } else {
            TunnelKey::new(&gateway.name, service)
        };
        self.tunnels.state(&key)
    }
}

fn non_empty_string(value: &str) -> Option<String> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

impl HopRelayApp {
    fn render_top_bar(&mut self, ui: &mut Ui) {
        ui.horizontal_centered(|ui| {
            ui.add_space(8.0);
            for (tab, label, number) in [
                (Tab::Relay, "Relay", "1"),
                (Tab::Laptop, "Laptop", "2"),
                (Tab::Setup, "Setup", "3"),
            ] {
                if tab_button(ui, label, number, self.tab == tab).clicked() {
                    self.switch_tab(tab);
                }
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                ui.add_space(14.0);
                let text = self.freshness_text();
                let width = theme::text_width(ui.painter(), &text, theme::text_font(13.0)) + 22.0;
                let (rect, response) =
                    ui.allocate_exact_size(Vec2::new(width, 22.0), Sense::click());
                theme::paint_icon(
                    ui.painter(),
                    Icon::Refresh,
                    Rect::from_min_size(
                        Pos2::new(rect.left(), rect.top() + 4.0),
                        Vec2::new(13.0, 13.0),
                    ),
                    theme::MID,
                );
                theme::paint_text(
                    ui.painter(),
                    Pos2::new(rect.left() + 19.0, rect.center().y),
                    Align2::LEFT_CENTER,
                    text,
                    theme::text_font(13.0),
                    theme::MID,
                );
                if response.clicked() {
                    self.refresh_now();
                }
            });
        });
    }

    fn render_footer(&mut self, ui: &mut Ui) {
        if let Some((_, at, _)) = &self.footer_message {
            if at.elapsed() > Duration::from_millis(1500) {
                self.footer_message = None;
            }
        }
        ui.horizontal_centered(|ui| {
            ui.add_space(16.0);
            let activity = if self.busy {
                self.busy_label.clone()
            } else if self.polling {
                Some("Refreshing gateway status".to_string())
            } else {
                None
            };
            if let Some(label) = activity {
                theme::paint_text(
                    ui.painter(),
                    ui.cursor().min + Vec2::new(0.0, 11.0),
                    Align2::LEFT_CENTER,
                    format!("{label}…"),
                    theme::text_font(13.0),
                    theme::MID,
                );
                return;
            }
            if let Some((message, _, color)) = self.footer_message.clone() {
                theme::paint_text(
                    ui.painter(),
                    ui.cursor().min + Vec2::new(0.0, 11.0),
                    Align2::LEFT_CENTER,
                    message,
                    theme::text_font(13.0),
                    color,
                );
                return;
            }
            match self.tab {
                Tab::Relay => self.relay_footer(ui),
                Tab::Laptop => {
                    let off = self
                        .gateway_status
                        .as_ref()
                        .is_some_and(|status| status.state == "Unreachable");
                    if widgets::footer_hint(
                        ui,
                        "refresh",
                        "r",
                        if off { "try now" } else { "read again" },
                    )
                    .clicked()
                    {
                        self.refresh_now();
                    }
                }
                Tab::Setup => {
                    if widgets::footer_hint(ui, "move", "↑↓", "move").clicked() {
                        self.setup_selected = (self.setup_selected + 1).min(4);
                    }
                    ui.add_space(16.0);
                    if widgets::footer_hint(ui, "open", "↵", "open step").clicked() {
                        let step = SetupStep::from_index(self.setup_selected);
                        self.open_setup_step(step);
                    }
                    ui.add_space(16.0);
                    if widgets::footer_hint(ui, "add", "a", "add service").clicked() {
                        self.setup_selected = SetupStep::Services.index();
                        self.setup_open = Some(SetupStep::Services);
                        self.form.targets.push(TargetForm::default());
                    }
                }
            }
        });
    }

    fn relay_footer(&mut self, ui: &mut Ui) {
        let off = self
            .gateway_status
            .as_ref()
            .is_some_and(|status| status.state == "Unreachable");
        let vpn_down = self
            .selected_gateway()
            .is_some_and(|gateway| self.vpn_down(gateway));
        if off {
            if widgets::footer_hint(ui, "refresh", "r", "try now").clicked() {
                self.refresh_now();
            }
            return;
        }
        if widgets::footer_hint(ui, "move", "↑↓", "move").clicked() {
            self.relay_selected =
                (self.relay_selected + 1).min(self.relay_row_count().saturating_sub(1));
        }
        if !vpn_down {
            ui.add_space(16.0);
            if widgets::footer_hint(ui, "switch", "space", "switch on or off").clicked() {
                self.toggle_selected_service();
            }
        }
        ui.add_space(16.0);
        if widgets::footer_hint(ui, "copy", "↵", "copy address").clicked() {
            self.copy_selected_address(ui);
        }
        if !vpn_down {
            ui.add_space(16.0);
            if self
                .selected_gateway()
                .is_some_and(|gateway| gateway.socks_port.is_some())
                && widgets::footer_hint(ui, "browser", "b", "open browser").clicked()
            {
                self.open_browser_through_proxy();
            }
        }
        if self
            .gateway_status
            .as_ref()
            .is_some_and(|status| status.state == "AuthFailed")
        {
            ui.add_space(16.0);
            if widgets::footer_hint(ui, "setup", "3", "setup").clicked() {
                self.tab = Tab::Setup;
            }
        }
        ui.add_space(16.0);
        if widgets::footer_hint(ui, "refresh", "r", "refresh").clicked() {
            self.refresh_now();
        }
    }

    fn render_header(&mut self, ui: &mut Ui, headline: &view_model::Headline, laptop_label: bool) {
        self.render_header_with_size(ui, headline, laptop_label, 44.0);
    }

    fn render_header_with_size(
        &mut self,
        ui: &mut Ui,
        headline: &view_model::Headline,
        laptop_label: bool,
        size: f32,
    ) {
        let label = if laptop_label {
            self.gateway_status
                .as_ref()
                .and_then(|status| status.computer_name.clone())
                .unwrap_or_else(|| {
                    self.selected_gateway()
                        .map(|g| g.host.clone())
                        .unwrap_or_else(|| "laptop".to_string())
                })
        } else {
            self.selected_gateway()
                .map(|g| g.name.clone())
                .unwrap_or_else(|| "gateway".to_string())
        };
        let response = ui.add(
            egui::Label::new(egui::RichText::new(label).color(theme::MID).size(13.0))
                .sense(Sense::click()),
        );
        if response.clicked()
            && self
                .config
                .as_ref()
                .is_some_and(|config| config.gateways.len() > 1)
        {
            self.gateway_picker_open = !self.gateway_picker_open;
        }
        if self.gateway_picker_open {
            if let Some(config) = self.config.clone() {
                for (index, gateway) in config.gateways.iter().enumerate() {
                    if ui
                        .selectable_label(index == self.selected_gateway, &gateway.name)
                        .clicked()
                    {
                        self.switch_gateway(index);
                    }
                }
            }
        }
        ui.horizontal(|ui| {
            ui.add(
                egui::Label::new(
                    egui::RichText::new(&headline.title)
                        .color(theme::FG)
                        .size(size),
                )
                .selectable(false),
            );
            if let Some(dim) = &headline.dim {
                ui.add_space(14.0);
                ui.add(
                    egui::Label::new(egui::RichText::new(dim).color(theme::DIM).size(13.0))
                        .selectable(false),
                );
            }
        });
        ui.add_space(12.0);
    }

    fn render_relay(&mut self, ui: &mut Ui) {
        let Some(gateway) = self.selected_gateway_cloned() else {
            self.render_header(ui, &view_model::Headline::new("Not ready", None), false);
            ui.label(egui::RichText::new("Open Setup to configure a laptop.").color(theme::MID));
            return;
        };
        let status = self.gateway_status.clone();
        let headline = view_model::relay_headline(status.as_ref(), Some(&gateway));
        self.render_header(ui, &headline, false);
        let time = ui.input(|input| input.time);
        let off = status.as_ref().is_some_and(|s| s.state == "Unreachable");
        let vpn_down = self.vpn_down(&gateway);
        let online = status.as_ref().is_some_and(|s| s.state == "Online");

        let local_address = self.local_address_text();
        draw_chain_row(
            ui,
            "pc",
            Icon::Monitor,
            theme::FG,
            "This PC",
            Some(local_address.as_str()),
            None,
            None,
            false,
            time,
            true,
            if off { theme::ORANGE } else { theme::GREEN },
            off,
        );
        self.draw_laptop_row(ui, &gateway, status.as_ref(), time);
        if !off {
            if let Some(pattern) = gateway.vpn_adapter_pattern.clone() {
                let vpn_known =
                    online && status.as_ref().is_some_and(|s| s.vpn_adapters_up.is_some());
                self.draw_vpn_row(ui, &pattern, vpn_down, vpn_known, time);
                self.draw_service_rows(
                    ui,
                    &gateway,
                    status.as_ref(),
                    (vpn_down && online) || !vpn_known,
                    time,
                );
            } else {
                self.draw_service_rows(ui, &gateway, status.as_ref(), false, time);
            }
        }
    }

    fn draw_laptop_row(
        &mut self,
        ui: &mut Ui,
        gateway: &Gateway,
        status: Option<&GatewayStatus>,
        time: f64,
    ) {
        let state = status.map(|s| s.state.as_str()).unwrap_or("checking");
        let off = state == "Unreachable";
        let auth = state == "AuthFailed";
        let untrusted = state == "UntrustedHostKey";
        let error = state == "Error";
        let battery = status.is_some_and(|s| s.on_ac_power == Some(false));
        let restart = status.is_some_and(|s| s.pending_restart == Some(true)) && !battery;
        let height = if off {
            74.0
        } else if auth || error {
            57.0
        } else if untrusted && self.host_key.is_some() {
            124.0
        } else if untrusted {
            80.0
        } else if battery || restart {
            58.0
        } else {
            40.0
        };
        let (rect, _) = widgets::allocate_row(ui, height, Sense::hover(), "laptop-row");
        let painter = ui.painter();
        let icon_color = if off {
            theme::DIM
        } else if auth {
            theme::PINK
        } else {
            theme::GREEN
        };
        theme::paint_icon(
            painter,
            Icon::Laptop,
            Rect::from_min_size(
                Pos2::new(rect.left() + 10.0, rect.top() + 3.0),
                Vec2::new(18.0, 18.0),
            ),
            icon_color,
        );
        if !off {
            widgets::dotted_vline(
                painter,
                rect.left() + 19.0,
                rect.top() + 25.0,
                rect.bottom(),
                theme::PURPLE,
                state == "Online",
                time,
            );
        }
        let name_color = if off {
            theme::DIM
        } else if auth {
            theme::PINK
        } else {
            theme::FG
        };
        let name = status
            .and_then(|s| s.computer_name.clone())
            .unwrap_or_else(|| gateway.name.clone());
        theme::paint_text(
            painter,
            Pos2::new(rect.left() + 38.0, rect.top() + 11.0),
            Align2::LEFT_CENTER,
            &name,
            theme::medium_font(15.0),
            name_color,
        );
        let name_w = theme::text_width(painter, &name, theme::medium_font(15.0));
        theme::paint_text(
            painter,
            Pos2::new(rect.left() + 48.0 + name_w, rect.top() + 11.0),
            Align2::LEFT_CENTER,
            gateway.host.clone(),
            theme::text_font(12.5),
            theme::MID,
        );
        if !off && state == "Online" {
            let uptime = status
                .and_then(|s| s.uptime_seconds)
                .map(view_model::format_uptime_spaced)
                .unwrap_or_default();
            let uptime_text = format!("up {uptime}");
            let uptime_w = theme::text_width(painter, &uptime_text, theme::text_font(12.5));
            let battery_text = if battery {
                format!("{}%", status.and_then(|s| s.battery_percent).unwrap_or(0))
            } else {
                String::new()
            };
            let battery_w = if battery {
                16.0 + theme::text_width(painter, &battery_text, theme::text_font(12.5)) + 8.0
            } else {
                19.0
            };
            let mut x = rect.right() - battery_w - 17.0 - uptime_w - 4.0;
            if battery {
                theme::paint_icon(
                    painter,
                    Icon::Battery,
                    Rect::from_min_size(Pos2::new(x, rect.top() + 4.0), Vec2::new(13.0, 13.0)),
                    theme::ORANGE,
                );
                theme::paint_text(
                    painter,
                    Pos2::new(x + 16.0, rect.top() + 11.0),
                    Align2::LEFT_CENTER,
                    battery_text,
                    theme::text_font(12.5),
                    theme::ORANGE,
                );
                x += battery_w;
            } else {
                theme::paint_icon(
                    painter,
                    Icon::Plug,
                    Rect::from_min_size(Pos2::new(x, rect.top() + 4.0), Vec2::new(13.0, 13.0)),
                    theme::DIM,
                );
                x += 19.0;
            }
            theme::paint_icon(
                painter,
                Icon::Clock,
                Rect::from_min_size(Pos2::new(x, rect.top() + 4.0), Vec2::new(13.0, 13.0)),
                theme::DIM,
            );
            theme::paint_text(
                painter,
                Pos2::new(x + 17.0, rect.top() + 11.0),
                Align2::LEFT_CENTER,
                uptime_text,
                theme::text_font(12.5),
                theme::DIM,
            );
        }
        if off {
            theme::paint_text(
                painter,
                Pos2::new(rect.left() + 38.0, rect.top() + 34.0),
                Align2::LEFT_CENTER,
                "Turn it on and connect the VPN. This screen updates by itself.",
                theme::text_font(12.5),
                theme::MID,
            );
            theme::paint_text(
                painter,
                Pos2::new(rect.left() + 38.0, rect.top() + 52.0),
                Align2::LEFT_CENTER,
                "Already on? Check that it is on the same network.",
                theme::text_font(12.5),
                theme::DIM,
            );
        } else if auth {
            theme::paint_text(
                painter,
                Pos2::new(rect.left() + 38.0, rect.top() + 34.0),
                Align2::LEFT_CENTER,
                "Run Setup-Gateway from the bundle on the laptop.",
                theme::text_font(12.5),
                theme::PINK,
            );
        } else if error {
            let detail = status
                .and_then(|s| s.detail.clone())
                .unwrap_or_else(|| "The laptop status could not be read.".to_string());
            theme::paint_text(
                painter,
                Pos2::new(rect.left() + 38.0, rect.top() + 34.0),
                Align2::LEFT_CENTER,
                detail,
                theme::text_font(12.5),
                theme::PINK,
            );
        } else if untrusted {
            self.render_untrusted_in_row(ui, rect, gateway);
        } else if battery {
            theme::paint_icon(
                painter,
                Icon::Alert,
                Rect::from_min_size(
                    Pos2::new(rect.left() + 38.0, rect.top() + 30.0),
                    Vec2::new(13.0, 13.0),
                ),
                theme::ORANGE,
            );
            theme::paint_text(
                painter,
                Pos2::new(rect.left() + 58.0, rect.top() + 36.0),
                Align2::LEFT_CENTER,
                "Unplugged. The relay stops when the battery runs out.",
                theme::medium_font(12.5),
                theme::ORANGE,
            );
        } else if restart {
            theme::paint_icon(
                painter,
                Icon::Alert,
                Rect::from_min_size(
                    Pos2::new(rect.left() + 38.0, rect.top() + 30.0),
                    Vec2::new(13.0, 13.0),
                ),
                theme::YELLOW,
            );
            theme::paint_text(
                painter,
                Pos2::new(rect.left() + 58.0, rect.top() + 36.0),
                Align2::LEFT_CENTER,
                "Windows wants to restart to finish an update",
                theme::medium_font(12.5),
                theme::YELLOW,
            );
        }
    }

    fn render_untrusted_in_row(&mut self, ui: &mut Ui, rect: Rect, gateway: &Gateway) {
        let painter = ui.painter();
        theme::paint_text(
            painter,
            Pos2::new(rect.left() + 38.0, rect.top() + 35.0),
            Align2::LEFT_CENTER,
            "Laptop found. Confirm its identity.",
            theme::text_font(12.5),
            theme::MID,
        );
        if let Some(info) = &self.host_key {
            theme::paint_text(
                painter,
                Pos2::new(rect.left() + 38.0, rect.top() + 57.0),
                Align2::LEFT_CENTER,
                info.fingerprint.clone(),
                theme::mono_font(12.0),
                theme::FG,
            );
            theme::paint_text(
                painter,
                Pos2::new(rect.left() + 38.0, rect.top() + 76.0),
                Align2::LEFT_CENTER,
                "It must match the fingerprint printed by Setup-Gateway on the laptop.",
                theme::text_font(12.0),
                theme::MID,
            );
        }
        let y = rect.top() + if self.host_key.is_some() { 92.0 } else { 48.0 };
        if self.host_key.is_none() {
            if painted_button_at(
                ui,
                Pos2::new(rect.left() + 38.0, y),
                "scan-hostkey",
                "Show fingerprint",
                theme::MID,
                !self.busy,
            ) {
                self.start_command(
                    Command::ScanHostKey {
                        host: gateway.host.clone(),
                        port: gateway.port,
                    },
                    "Scanning laptop host key",
                );
            }
        } else {
            let line = self
                .host_key
                .as_ref()
                .map(|info| info.line.clone())
                .unwrap_or_default();
            let trust_width = painted_button_width(ui, "Trust this laptop");
            if painted_button_at(
                ui,
                Pos2::new(rect.left() + 38.0, y),
                "trust-hostkey",
                "Trust this laptop",
                theme::GREEN,
                !self.busy,
            ) {
                self.start_command(Command::TrustHostKey { line }, "Trusting laptop host key");
            }
            if painted_button_at(
                ui,
                Pos2::new(rect.left() + 46.0 + trust_width, y),
                "cancel-hostkey",
                "Cancel",
                theme::MID,
                true,
            ) {
                self.host_key = None;
            }
        }
    }

    fn draw_vpn_row(&mut self, ui: &mut Ui, pattern: &str, down: bool, known: bool, time: f64) {
        let height = if down { 56.0 } else { 38.0 };
        let (rect, _) = widgets::allocate_row(ui, height, Sense::hover(), "vpn-row");
        let painter = ui.painter();
        let color = if !known {
            theme::DIM
        } else if down {
            theme::ORANGE
        } else {
            theme::PURPLE
        };
        theme::paint_icon(
            painter,
            if down { Icon::Alert } else { Icon::Shield },
            Rect::from_min_size(
                Pos2::new(rect.left() + 10.0, rect.top() + 3.0),
                Vec2::new(18.0, 18.0),
            ),
            color,
        );
        widgets::dotted_vline(
            painter,
            rect.left() + 19.0,
            rect.top() + 25.0,
            rect.bottom(),
            if down || !known {
                theme::OFF
            } else {
                theme::BLUE
            },
            !down && known,
            time,
        );
        theme::paint_text(
            painter,
            Pos2::new(rect.left() + 38.0, rect.top() + 11.0),
            Align2::LEFT_CENTER,
            "VPN",
            theme::medium_font(15.0),
            theme::FG,
        );
        if known {
            let tag = if down { "disconnected" } else { "connected" };
            widgets::paint_tag(
                painter,
                Pos2::new(rect.left() + 82.0, rect.top() + 11.0),
                tag,
                color,
            );
        }
        theme::paint_text(
            painter,
            Pos2::new(rect.right(), rect.top() + 11.0),
            Align2::RIGHT_CENTER,
            pattern,
            theme::text_font(12.5),
            theme::DIM,
        );
        if down {
            theme::paint_text(
                painter,
                Pos2::new(rect.left() + 38.0, rect.top() + 35.0),
                Align2::LEFT_CENTER,
                format!("No adapter matching {pattern} is up"),
                theme::text_font(12.5),
                theme::ORANGE,
            );
        }
    }

    fn draw_service_rows(
        &mut self,
        ui: &mut Ui,
        gateway: &Gateway,
        _status: Option<&GatewayStatus>,
        vpn_down: bool,
        time: f64,
    ) {
        let mut rows: Vec<(String, Option<Target>, bool)> = gateway
            .targets
            .iter()
            .map(|target| (target.name.clone(), Some(target.clone()), false))
            .collect();
        if gateway.socks_port.is_some() {
            rows.push(("browser".to_string(), None, true));
        }
        let row_count = rows.len();
        for (index, (name, target, is_browser)) in rows.iter().enumerate() {
            let action = self.draw_service_row(
                ui,
                gateway,
                index,
                name,
                target.as_ref(),
                *is_browser,
                index + 1 == row_count,
                vpn_down,
                time,
            );
            match action {
                ServiceAction::Select => self.relay_selected = index,
                ServiceAction::Toggle => {
                    self.relay_selected = index;
                    self.toggle_service(name);
                }
                ServiceAction::None => {}
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn draw_service_row(
        &mut self,
        ui: &mut Ui,
        gateway: &Gateway,
        index: usize,
        name: &str,
        target: Option<&Target>,
        is_browser: bool,
        is_last: bool,
        vpn_down: bool,
        time: f64,
    ) -> ServiceAction {
        let height = 48.0;
        let (rect, row_response) =
            widgets::allocate_row(ui, height, Sense::click(), &format!("service-{name}"));
        let painter_owned = ui.painter().clone();
        let painter = &painter_owned;
        if index == self.relay_selected {
            painter.rect_filled(
                Rect::from_min_max(
                    Pos2::new(rect.left() - 24.0, rect.top()),
                    Pos2::new(rect.right() + 24.0, rect.bottom()),
                ),
                0.0,
                theme::SEL,
            );
        }
        let unreachable = !is_browser && self.service_unreachable(name);
        let desired = self.desired_tunnels.get(name).copied().unwrap_or(false);
        let tunnel_state = self.service_visual_state(gateway, name);
        let running = matches!(tunnel_state, TunnelState::Running) && !vpn_down;
        let failed = if let TunnelState::Failed(error) = &tunnel_state {
            Some(error.clone())
        } else {
            None
        };
        let trunk_color = if vpn_down { theme::OFF } else { theme::BLUE };
        let trunk_bottom = if is_last {
            rect.top() + 12.0
        } else {
            rect.bottom()
        };
        widgets::dotted_vline(
            painter,
            rect.left() + 18.0,
            rect.top() - 5.0,
            trunk_bottom,
            trunk_color,
            !vpn_down,
            time,
        );
        let idle_blue =
            Color32::from_rgba_unmultiplied(theme::BLUE.r(), theme::BLUE.g(), theme::BLUE.b(), 115);
        let stub_color = if vpn_down || unreachable {
            theme::OFF
        } else if running {
            theme::BLUE
        } else {
            idle_blue
        };
        widgets::dotted_hline(
            painter,
            rect.left() + 22.0,
            rect.left() + 40.0,
            rect.top() + 12.0,
            stub_color,
            running,
            time,
        );
        let icon = if unreachable {
            Icon::Alert
        } else if is_browser {
            Icon::Globe
        } else {
            Icon::Server
        };
        let icon_color = if vpn_down {
            theme::DIM
        } else if unreachable {
            theme::PINK
        } else {
            theme::BLUE
        };
        theme::paint_icon(
            painter,
            icon,
            Rect::from_min_size(
                Pos2::new(rect.left() + 44.0, rect.top() + 3.0),
                Vec2::new(18.0, 18.0),
            ),
            icon_color,
        );
        let name_color = if vpn_down { theme::DIM } else { theme::FG };
        let display_name = if is_browser { "Browser" } else { name };
        theme::paint_text(
            painter,
            Pos2::new(rect.left() + 70.0, rect.top() + 11.0),
            Align2::LEFT_CENTER,
            display_name,
            theme::medium_font(15.0),
            name_color,
        );
        let name_w = theme::text_width(painter, display_name, theme::medium_font(15.0));
        let tag = if unreachable {
            "the laptop cannot reach it".to_string()
        } else if is_browser {
            "proxy".to_string()
        } else {
            target
                .map(|t| view_model::service_tag(t.port))
                .unwrap_or_default()
        };
        widgets::paint_tag(
            painter,
            Pos2::new(rect.left() + 79.0 + name_w, rect.top() + 11.0),
            &tag,
            if unreachable {
                theme::PINK
            } else if vpn_down {
                theme::DIM
            } else {
                theme::BLUE
            },
        );
        let local_port = if is_browser {
            gateway.socks_port
        } else {
            target.and_then(|t| t.local_port)
        };
        let switch_color = if desired && !vpn_down {
            theme::BLUE
        } else {
            theme::DIM
        };
        let switch_center = Pos2::new(rect.right() - 15.0, rect.top() + 11.0);
        if let Some(port) = local_port {
            let address = format!("127.0.0.1:{port}");
            let addr_color = if desired && !vpn_down {
                theme::FG
            } else {
                theme::DIM
            };
            theme::paint_text(
                painter,
                Pos2::new(switch_center.x - 22.0, rect.top() + 11.0),
                Align2::RIGHT_CENTER,
                address,
                theme::mono_font(12.0),
                addr_color,
            );
            widgets::paint_switch(painter, switch_center, desired && !vpn_down, switch_color);
            let switch_rect = Rect::from_center_size(switch_center, Vec2::new(28.0, 20.0));
            let hit = widgets::switch_hit(
                ui,
                switch_rect,
                &format!("switch-{name}"),
                !vpn_down && !unreachable,
            );
            if hit.clicked() {
                return ServiceAction::Toggle;
            }
        } else {
            theme::paint_text(
                painter,
                Pos2::new(rect.right(), rect.top() + 11.0),
                Align2::RIGHT_CENTER,
                "no local port",
                theme::text_font(12.5),
                theme::DIM,
            );
        }
        let second = if let Some(error) = failed {
            (error, theme::PINK)
        } else if is_browser {
            (
                "Sites open as if you were on the laptop".to_string(),
                theme::MID,
            )
        } else {
            (
                target
                    .map(|t| format!("{}:{}", t.host, t.port))
                    .unwrap_or_default(),
                theme::MID,
            )
        };
        theme::paint_text(
            painter,
            Pos2::new(rect.left() + 70.0, rect.top() + 34.0),
            Align2::LEFT_CENTER,
            second.0,
            theme::text_font(12.5),
            second.1,
        );
        if row_response.clicked() {
            ServiceAction::Select
        } else {
            ServiceAction::None
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ServiceAction {
    None,
    Select,
    Toggle,
}

fn tab_button(ui: &mut Ui, label: &str, number: &str, active: bool) -> egui::Response {
    let width = theme::text_width(ui.painter(), label, theme::medium_font(13.0))
        + widgets::keycap_width(number)
        + 22.0;
    let (rect, response) = ui.allocate_exact_size(Vec2::new(width, 26.0), Sense::click());
    if active {
        ui.painter()
            .rect_filled(rect, 7.0, Color32::from_rgb(0x17, 0x17, 0x1A));
    }
    let key_rect = Rect::from_min_size(
        Pos2::new(
            rect.right() - widgets::keycap_width(number) - 7.0,
            rect.top() + 5.0,
        ),
        Vec2::new(widgets::keycap_width(number), 17.0),
    );
    theme::paint_text(
        ui.painter(),
        Pos2::new(rect.left() + 9.0, rect.center().y),
        Align2::LEFT_CENTER,
        label,
        theme::medium_font(13.0),
        if active { theme::FG } else { theme::MID },
    );
    widgets::paint_keycap(ui.painter(), key_rect, number);
    response
}

#[allow(clippy::too_many_arguments)]
fn draw_chain_row(
    ui: &mut Ui,
    salt: &str,
    icon: Icon,
    icon_color: Color32,
    name: &str,
    inline: Option<&str>,
    right: Option<&str>,
    second: Option<(&str, Color32)>,
    selected: bool,
    time: f64,
    flow: bool,
    flow_color: Color32,
    fade: bool,
) {
    let height = if second.is_some() { 55.0 } else { 38.0 };
    let (rect, _) = widgets::allocate_row(ui, height, Sense::click(), salt);
    let painter = ui.painter();
    if selected {
        painter.rect_filled(rect, 0.0, theme::SEL);
    }
    theme::paint_icon(
        painter,
        icon,
        Rect::from_min_size(
            Pos2::new(rect.left() + 10.0, rect.top() + 3.0),
            Vec2::new(18.0, 18.0),
        ),
        icon_color,
    );
    if flow {
        if fade {
            for step in 0..4 {
                let alpha = 180 - step * 38;
                let color = Color32::from_rgba_unmultiplied(
                    flow_color.r(),
                    flow_color.g(),
                    flow_color.b(),
                    alpha as u8,
                );
                let y0 = rect.top() + 25.0 + step as f32 * 12.0;
                widgets::dotted_vline(
                    painter,
                    rect.left() + 19.0,
                    y0,
                    (y0 + 12.0).min(rect.bottom() + 24.0),
                    color,
                    true,
                    time,
                );
            }
        } else {
            widgets::dotted_vline(
                painter,
                rect.left() + 19.0,
                rect.top() + 25.0,
                rect.bottom() + 2.0,
                flow_color,
                true,
                time,
            );
        }
    }
    theme::paint_text(
        painter,
        Pos2::new(rect.left() + 38.0, rect.top() + 11.0),
        Align2::LEFT_CENTER,
        name,
        theme::medium_font(15.0),
        icon_color,
    );
    if let Some(inline) = inline {
        let name_w = theme::text_width(painter, name, theme::medium_font(15.0));
        theme::paint_text(
            painter,
            Pos2::new(rect.left() + 48.0 + name_w, rect.top() + 11.0),
            Align2::LEFT_CENTER,
            inline,
            theme::text_font(12.5),
            if fade { theme::DIM } else { theme::MID },
        );
    }
    if let Some(right) = right {
        theme::paint_text(
            painter,
            Pos2::new(rect.right(), rect.top() + 11.0),
            Align2::RIGHT_CENTER,
            right,
            theme::text_font(12.5),
            theme::DIM,
        );
    }
    if let Some((second, color)) = second {
        theme::paint_text(
            painter,
            Pos2::new(rect.left() + 38.0, rect.top() + 34.0),
            Align2::LEFT_CENTER,
            second,
            theme::text_font(12.5),
            color,
        );
    }
}

impl HopRelayApp {
    fn render_laptop(&mut self, ui: &mut Ui) {
        let Some(status) = self.gateway_status.clone() else {
            self.render_header(ui, &view_model::Headline::new("Checking", None), true);
            ui.label(egui::RichText::new("Readings appear when it is back.").color(theme::MID));
            return;
        };
        let mut headline = view_model::laptop_headline(Some(&status), self.selected_gateway());
        if self.demo == Some(DemoState::Off) && status.state == "Unreachable" {
            headline.dim = Some("last seen today at 18:42".to_string());
        }
        if status.state != "Online" {
            self.render_header(ui, &headline, true);
            ui.label(egui::RichText::new("Readings appear when it is back.").color(theme::MID));
            return;
        }
        self.render_laptop_header(ui, &headline);
        self.draw_gauge_strip(ui, &status);
        ui.add_space(13.0);
        ui.painter().hline(
            ui.cursor().min.x..=(ui.cursor().min.x + ui.available_width()),
            ui.cursor().min.y,
            Stroke::new(1.0, theme::LINE),
        );
        ui.add_space(16.0);
        ui.columns(2, |columns| {
            self.draw_power_block(&mut columns[0], &status);
            self.draw_windows_block(&mut columns[1], &status);
        });
        ui.add_space(18.0);
        ui.columns(2, |columns| {
            self.draw_network_block(&mut columns[0], &status);
            self.draw_hoprelay_block(&mut columns[1], &status);
        });
    }

    fn running_tunnel_count(&self) -> usize {
        if self.demo.is_some() {
            return self.desired_tunnels.values().filter(|on| **on).count();
        }
        let Some(gateway) = self.selected_gateway() else {
            return 0;
        };
        let services = gateway
            .targets
            .iter()
            .filter(|target| {
                self.desired_tunnels
                    .get(&target.name)
                    .copied()
                    .unwrap_or(false)
                    && self
                        .tunnels
                        .state(&TunnelKey::new(&gateway.name, &target.name))
                        == TunnelState::Running
            })
            .count();
        let browser = usize::from(
            gateway.socks_port.is_some()
                && self
                    .desired_tunnels
                    .get("browser")
                    .copied()
                    .unwrap_or(false)
                && self.tunnels.state(&TunnelKey::browser(&gateway.name)) == TunnelState::Running,
        );
        services + browser
    }

    fn render_laptop_header(&mut self, ui: &mut Ui, headline: &view_model::Headline) {
        let label = self
            .gateway_status
            .as_ref()
            .and_then(|status| status.computer_name.clone())
            .unwrap_or_else(|| "laptop".to_string());
        ui.label(egui::RichText::new(label).color(theme::MID).size(13.0));
        ui.horizontal(|ui| {
            ui.add(
                egui::Label::new(
                    egui::RichText::new(&headline.title)
                        .color(theme::FG)
                        .size(44.0),
                )
                .selectable(false),
            );
            if !self.shutdown_confirm {
                if let Some(dim) = &headline.dim {
                    ui.add_space(14.0);
                    ui.add(
                        egui::Label::new(egui::RichText::new(dim).color(theme::DIM).size(13.0))
                            .selectable(false),
                    );
                }
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                let running = self.running_tunnel_count();
                if self.shutdown_confirm {
                    if widgets::button(ui, "cancel-shutdown", None, "Cancel", theme::MID, true)
                        .clicked()
                    {
                        self.shutdown_confirm = false;
                    }
                    ui.add_space(8.0);
                    let label = if running == 0 {
                        "Shut down laptop".to_string()
                    } else {
                        format!("Shut down and stop {running} services")
                    };
                    if widgets::button(
                        ui,
                        "confirm-shutdown",
                        Some(Icon::Power),
                        &label,
                        theme::PINK,
                        !self.busy,
                    )
                    .clicked()
                    {
                        let gateway = self.selected_gateway().map(|gateway| gateway.name.clone());
                        self.start_command(
                            Command::ShutdownGateway { gateway },
                            "Requesting laptop shutdown",
                        );
                        if self.demo.is_some() {
                            self.shutdown_confirm = false;
                            self.tunnels.stop_all();
                        }
                    }
                } else if widgets::button(
                    ui,
                    "shutdown",
                    Some(Icon::Power),
                    "Shut down",
                    theme::MID,
                    !self.busy,
                )
                .clicked()
                {
                    self.shutdown_confirm = true;
                }
            });
        });
        ui.add_space(12.0);
    }

    fn draw_gauge_strip(&mut self, ui: &mut Ui, status: &GatewayStatus) {
        let (rect, _) = widgets::allocate_row(ui, 88.0, Sense::hover(), "gauges");
        let column_width = rect.width() / 4.0;
        let temperature = status.temperature_celsius;
        let processor = status.cpu_percent.map(|value| value as f64);
        let memory = status.memory_total_bytes.and_then(|total| {
            status
                .memory_used_bytes
                .map(|used| (used as f64 / total as f64 * 100.0, used, total))
        });
        let disk = view_model::disk_percent_used(status);
        self.draw_gauge(
            ui.painter(),
            rect,
            0,
            column_width,
            "Temperature",
            temperature.map(|v| (v, format!("{v:.0} °C"), "".to_string(), 100.0)),
            GaugeKind::Temperature,
        );
        self.draw_gauge(
            ui.painter(),
            rect,
            1,
            column_width,
            "Processor",
            processor.map(|v| (v, format!("{v:.0}%"), "".to_string(), 100.0)),
            GaugeKind::Processor,
        );
        self.draw_gauge(
            ui.painter(),
            rect,
            2,
            column_width,
            "Memory",
            memory.map(|(percent, used, total)| {
                (
                    percent,
                    format!("{percent:.0}%"),
                    format!("{} of {} GB", gb_text(used), gb_text(total)),
                    100.0,
                )
            }),
            GaugeKind::Memory,
        );
        self.draw_gauge(
            ui.painter(),
            rect,
            3,
            column_width,
            "Disk",
            disk.map(|percent| {
                (
                    percent,
                    format!("{percent:.0}%"),
                    format!(
                        "{:.0} GB free",
                        status.disk_free_bytes.unwrap_or(0) as f64 / 1_073_741_824.0
                    ),
                    100.0,
                )
            }),
            GaugeKind::Disk,
        );
    }

    #[allow(clippy::too_many_arguments)]
    fn draw_gauge(
        &mut self,
        painter: &egui::Painter,
        rect: Rect,
        index: usize,
        width: f32,
        title: &str,
        data: Option<(f64, String, String, f64)>,
        kind: GaugeKind,
    ) {
        let x = rect.left() + width * index as f32 + if index == 0 { 0.0 } else { 8.0 };
        let icon = match kind {
            GaugeKind::Temperature => Icon::Thermometer,
            GaugeKind::Processor => Icon::Cpu,
            GaugeKind::Memory => Icon::MemoryStick,
            GaugeKind::Disk => Icon::HardDrive,
        };
        theme::paint_icon(
            painter,
            icon,
            Rect::from_min_size(Pos2::new(x, rect.top() + 1.0), Vec2::new(16.0, 16.0)),
            theme::MID,
        );
        theme::paint_text(
            painter,
            Pos2::new(x + 21.0, rect.top() + 8.0),
            Align2::LEFT_CENTER,
            title,
            theme::medium_font(12.5),
            theme::MID,
        );
        if let Some((value, text, detail, max)) = data {
            if !detail.is_empty() {
                theme::paint_text(
                    painter,
                    Pos2::new(x + width - 18.0, rect.top() + 8.0),
                    Align2::RIGHT_CENTER,
                    detail,
                    theme::text_font(11.5),
                    theme::DIM,
                );
            }
            theme::paint_text(
                painter,
                Pos2::new(x, rect.top() + 38.0),
                Align2::LEFT_CENTER,
                text,
                theme::text_font(30.0),
                theme::FG,
            );
            let key = match kind {
                GaugeKind::Temperature => "temperature",
                GaugeKind::Processor => "processor",
                GaugeKind::Memory => "memory",
                GaugeKind::Disk => "disk",
            };
            let first = *self.gauge_seen.entry(key).or_insert_with(Instant::now);
            let growth = (first.elapsed().as_secs_f32() / 0.8).min(1.0);
            let fraction = (value / max).clamp(0.0, 1.0) as f32 * growth;
            let color = match view_model::gauge_tone(kind, value) {
                GaugeTone::Green => theme::GREEN,
                GaugeTone::Orange => theme::ORANGE,
            };
            widgets::dotted_bar(
                painter,
                Rect::from_min_size(
                    Pos2::new(x, rect.top() + 70.0),
                    Vec2::new(width - 18.0, 8.0),
                ),
                fraction,
                color,
            );
        } else {
            theme::paint_text(
                painter,
                Pos2::new(x, rect.top() + 38.0),
                Align2::LEFT_CENTER,
                "n/a",
                theme::text_font(30.0),
                theme::DIM,
            );
            widgets::dotted_bar(
                painter,
                Rect::from_min_size(
                    Pos2::new(x, rect.top() + 70.0),
                    Vec2::new(width - 18.0, 8.0),
                ),
                0.0,
                theme::GREEN,
            );
        }
    }

    fn draw_block_title(&self, ui: &mut Ui, icon: Icon, title: &str, color: Color32) {
        ui.horizontal(|ui| {
            theme::paint_icon(
                ui.painter(),
                icon,
                Rect::from_min_size(ui.cursor().min + Vec2::new(0.0, 1.0), Vec2::new(16.0, 16.0)),
                color,
            );
            ui.add_space(20.0);
            ui.label(egui::RichText::new(title).color(theme::MID).size(12.5));
        });
    }

    fn draw_power_block(&mut self, ui: &mut Ui, status: &GatewayStatus) {
        let battery = status.on_ac_power == Some(false);
        self.draw_block_title(
            ui,
            if battery { Icon::Battery } else { Icon::Plug },
            "Power",
            if battery { theme::ORANGE } else { theme::GREEN },
        );
        if battery {
            state_with_dim_dot(
                ui,
                "On battery",
                &format!("{}%", status.battery_percent.unwrap_or(0)),
            );
        } else {
            ui.label(
                egui::RichText::new("Plugged in")
                    .color(theme::FG)
                    .size(20.0),
            );
        }
        if let Some(minutes) = status.battery_minutes_remaining.filter(|_| battery) {
            let remaining =
                view_model::battery_remaining_text(minutes).replacen("about", "About", 1);
            widgets::attention_line(ui, "battery-time", &remaining, theme::ORANGE);
        }
        let sleep_attention = status
            .sleep_on_ac_seconds
            .is_some_and(|seconds| seconds != 0);
        if let Some(seconds) = status.sleep_on_ac_seconds {
            if seconds == 0 {
                fact(ui, "Never sleeps");
            } else {
                fact(ui, &format!("Sleeps after {} min", seconds / 60));
            }
        }
        let lid_attention = status.lid_action_on_ac.is_some_and(|action| action != 0);
        if let Some(action) = status.lid_action_on_ac {
            let text = match action {
                0 => "Closing the lid does nothing".to_string(),
                1 => "Closing the lid puts it to sleep".to_string(),
                2 => "Closing the lid hibernates it".to_string(),
                3 => "Closing the lid shuts it down".to_string(),
                _ => "Closing the lid changes power state".to_string(),
            };
            fact(ui, &text);
        }
        if sleep_attention || lid_attention {
            widgets::attention_line(
                ui,
                "sleep-warning",
                "It can fall asleep and drop the relay",
                theme::YELLOW,
            );
        }
        if let Some(health) = status.battery_health_percent {
            fact(
                ui,
                &format!("Battery holds {health}% of its original charge"),
            );
        }
    }

    fn draw_windows_block(&mut self, ui: &mut Ui, status: &GatewayStatus) {
        let windows_attention = status.pending_restart == Some(true)
            || status
                .uptime_seconds
                .is_some_and(|seconds| seconds > 7 * 24 * 3600);
        self.draw_block_title(
            ui,
            Icon::Clock,
            "Windows",
            if windows_attention {
                theme::YELLOW
            } else {
                theme::GREEN
            },
        );
        let uptime = status
            .uptime_seconds
            .map(view_model::format_uptime_spaced)
            .unwrap_or_else(|| "n/a".to_string());
        ui.label(
            egui::RichText::new(format!("On for {uptime}"))
                .color(theme::FG)
                .size(20.0),
        );
        if status.pending_restart == Some(true) {
            widgets::attention_line(
                ui,
                "restart-warning",
                "Wants to restart to finish an update",
                theme::YELLOW,
            );
        } else if status
            .uptime_seconds
            .is_some_and(|seconds| seconds > 7 * 24 * 3600)
        {
            widgets::attention_line(
                ui,
                "uptime-warning",
                "On for more than 7 days, restart it when you can",
                theme::YELLOW,
            );
        }
        if let Some(parsed) = status
            .last_boot_utc
            .as_ref()
            .and_then(|last_boot| DateTime::parse_from_rfc3339(last_boot).ok())
        {
            let local = parsed.with_timezone(&Local);
            fact(
                ui,
                &format!(
                    "Started on {} at {}",
                    local.format("%A"),
                    local.format("%H:%M")
                ),
            );
        }
    }

    fn draw_network_block(&mut self, ui: &mut Ui, status: &GatewayStatus) {
        self.draw_block_title(ui, Icon::Wifi, "Network", theme::PURPLE);
        let kind = status.network_kind.as_deref().map(str::to_ascii_lowercase);
        if kind
            .as_deref()
            .is_some_and(|kind| kind == "wifi" || kind == "wi-fi")
        {
            if let Some(percent) = status.wifi_signal_percent {
                state_with_dim_dot(ui, "Wi-Fi", &format!("{percent}%"));
            } else {
                ui.label(egui::RichText::new("Wi-Fi").color(theme::FG).size(20.0));
            }
        } else {
            let state = match kind.as_deref() {
                Some("ethernet") => "Ethernet".to_string(),
                Some(_) => status
                    .network_kind
                    .clone()
                    .unwrap_or_else(|| "n/a".to_string()),
                None => "n/a".to_string(),
            };
            ui.label(egui::RichText::new(state).color(theme::FG).size(20.0));
        }
        if let Some(ms) = status.connect_ms {
            fact(ui, &format!("{ms} ms from this PC"));
        }
    }

    fn draw_hoprelay_block(&mut self, ui: &mut Ui, status: &GatewayStatus) {
        self.draw_block_title(
            ui,
            Icon::Shield,
            "HopRelay",
            if status.sshd_running == Some(false) {
                theme::PINK
            } else {
                theme::GREEN
            },
        );
        let running = status.sshd_running != Some(false);
        ui.label(
            egui::RichText::new(if running {
                "Running"
            } else {
                "SSH service stopped"
            })
            .color(if running { theme::FG } else { theme::PINK })
            .size(20.0),
        );
        if let Some(automatic) = status.sshd_automatic {
            if automatic {
                fact(ui, "SSH service starts with Windows");
            } else {
                widgets::attention_line(
                    ui,
                    "sshd-auto-warning",
                    "SSH service will not start after a restart",
                    theme::YELLOW,
                );
            }
        }
        match &status.firewall_allowed_address {
            Some(address) if !address.is_empty() => {
                let local = if self.demo.is_some() {
                    Some("192.0.2.20".to_string())
                } else {
                    self.selected_gateway()
                        .and_then(|gateway| net::local_ipv4_towards(&gateway.host, gateway.port))
                        .map(|v| v.to_string())
                };
                if local.as_deref() == Some(address.as_str()) {
                    fact(ui, "Firewall allows only this PC");
                } else {
                    fact(ui, &format!("Firewall allows only {address}"));
                }
            }
            Some(_) | None => {
                widgets::attention_line(
                    ui,
                    "firewall-warning",
                    "Firewall rule not found",
                    theme::YELLOW,
                );
            }
        }
    }
}

fn gb_text(bytes: u64) -> String {
    let gb = bytes as f64 / 1_073_741_824.0;
    if (gb - gb.round()).abs() < 0.05 {
        format!("{gb:.0}")
    } else {
        format!("{gb:.1}")
    }
}

fn state_with_dim_dot(ui: &mut Ui, left: &str, right: &str) {
    ui.horizontal(|ui| {
        ui.label(egui::RichText::new(left).color(theme::FG).size(20.0));
        ui.label(egui::RichText::new("·").color(theme::DIM).size(20.0));
        ui.label(egui::RichText::new(right).color(theme::FG).size(20.0));
    });
}

fn fact(ui: &mut Ui, text: &str) {
    ui.label(egui::RichText::new(text).color(theme::MID).size(12.5));
}

fn painted_button_width(ui: &Ui, label: &str) -> f32 {
    theme::text_width(ui.painter(), label, theme::medium_font(13.0)) + 22.0
}

fn painted_button_at(
    ui: &mut Ui,
    pos: Pos2,
    salt: &str,
    label: &str,
    color: Color32,
    enabled: bool,
) -> bool {
    let rect = Rect::from_min_size(pos, Vec2::new(painted_button_width(ui, label), 24.0));
    let response = ui.interact(
        rect,
        ui.scope_id().with(salt),
        if enabled {
            Sense::click()
        } else {
            Sense::hover()
        },
    );
    ui.painter().rect_stroke(
        rect,
        7.0,
        Stroke::new(1.0, if enabled { color } else { theme::OFF }),
        egui::StrokeKind::Inside,
    );
    theme::paint_text(
        ui.painter(),
        Pos2::new(rect.left() + 11.0, rect.center().y),
        Align2::LEFT_CENTER,
        label,
        theme::medium_font(13.0),
        if enabled { color } else { theme::DIM },
    );
    response.clicked()
}

impl HopRelayApp {
    fn key_done(&self) -> bool {
        self.demo.is_some() || crate::keygen::key_exists(&self.expanded_key_path())
    }

    fn bundle_done(&self) -> bool {
        self.bundle_created_session
            || (self.demo.is_none()
                && self
                    .selected_gateway()
                    .is_some_and(|gateway| self.bundle_online_gateways.contains(&gateway.name)))
    }

    fn services_done(&self) -> bool {
        self.selected_gateway()
            .is_some_and(|gateway| !gateway.targets.is_empty())
    }

    fn setup_steps_left(&self) -> usize {
        usize::from(!self.key_done())
            + usize::from(!self.config_exists)
            + usize::from(!self.bundle_done())
            + usize::from(!self.services_done())
    }

    fn render_setup(&mut self, ui: &mut Ui) {
        let left = self.setup_steps_left();
        let title = if left == 0 {
            "Ready".to_string()
        } else if left == 1 {
            "1 step left".to_string()
        } else {
            format!("{left} steps left")
        };
        self.render_header_with_size(ui, &view_model::Headline::new(title, None), false, 36.0);
        for step in SetupStep::ALL {
            if step == SetupStep::Reset {
                ui.add_space(8.0);
                ui.painter().hline(
                    ui.cursor().min.x..=(ui.cursor().min.x + ui.available_width()),
                    ui.cursor().min.y,
                    Stroke::new(1.0, theme::LINE),
                );
                ui.add_space(8.0);
            }
            let selected = self.setup_selected == step.index();
            let open = self.setup_open == Some(step);
            if selected && open {
                let slot = ui.painter().add(egui::Shape::Noop);
                let row_rect = self.draw_setup_row(ui, step, false);
                self.draw_setup_form(ui, step);
                ui.painter().set(
                    slot,
                    egui::Shape::rect_filled(
                        Rect::from_min_max(
                            Pos2::new(row_rect.left() - 24.0, row_rect.top()),
                            Pos2::new(row_rect.right() + 24.0, ui.cursor().min.y),
                        ),
                        0.0,
                        theme::SEL,
                    ),
                );
            } else {
                self.draw_setup_row(ui, step, true);
                if open {
                    self.draw_setup_form(ui, step);
                }
            }
        }
    }

    fn draw_setup_row(&mut self, ui: &mut Ui, step: SetupStep, paint_band: bool) -> Rect {
        let (rect, response) = widgets::allocate_row(
            ui,
            48.0,
            Sense::click(),
            &format!("setup-row-{}", step.index()),
        );
        let selected = self.setup_selected == step.index();
        if selected && paint_band {
            ui.painter().rect_filled(
                Rect::from_min_max(
                    Pos2::new(rect.left() - 24.0, rect.top()),
                    Pos2::new(rect.right() + 24.0, rect.bottom()),
                ),
                0.0,
                theme::SEL,
            );
        }
        let (icon, name, done, pending, summary) = match step {
            SetupStep::Key => (
                Icon::Key,
                "Key for this PC",
                self.key_done(),
                "not created yet",
                if self.key_done() {
                    Path::new(&self.form.key_path)
                        .file_name()
                        .map(|name| name.to_string_lossy().into_owned())
                        .unwrap_or_else(|| self.form.key_path.clone())
                } else {
                    "Create a key pair for signing in".to_string()
                },
            ),
            SetupStep::Laptop => (
                Icon::Laptop,
                "Laptop",
                self.config_exists,
                "not saved yet",
                if self.config_exists {
                    let mut text = format!("{}, user {}", self.form.host, self.form.user);
                    if !self.form.vpn_pattern.trim().is_empty() {
                        text.push_str(", VPN adapter ");
                        text.push_str(self.form.vpn_pattern.trim());
                    }
                    text
                } else {
                    "Tell this PC where the laptop is".to_string()
                },
            ),
            SetupStep::Bundle => (
                Icon::Package,
                "Laptop bundle",
                self.bundle_done(),
                "not run yet",
                if self.bundle_done() {
                    "The laptop accepted this PC".to_string()
                } else {
                    "Create the zip, copy it to the laptop and run Setup-Gateway there.".to_string()
                },
            ),
            SetupStep::Services => (
                Icon::Server,
                "Services",
                self.services_done(),
                "not saved yet",
                if self.services_done() {
                    self.form
                        .targets
                        .iter()
                        .map(|target| target.name.trim())
                        .filter(|name| !name.is_empty())
                        .collect::<Vec<_>>()
                        .join(", ")
                } else {
                    "Choose what the laptop exposes".to_string()
                },
            ),
            SetupStep::Reset => (
                Icon::Trash,
                "Reset this PC",
                false,
                "",
                "Removes the config and the files HopRelay created.".to_string(),
            ),
        };
        let rail_color = match step {
            SetupStep::Key | SetupStep::Laptop | SetupStep::Bundle if done => theme::GREEN,
            SetupStep::Key | SetupStep::Laptop | SetupStep::Bundle => theme::ORANGE,
            SetupStep::Services => theme::BLUE,
            SetupStep::Reset => theme::PINK,
        };
        theme::paint_icon(
            ui.painter(),
            icon,
            Rect::from_min_size(
                Pos2::new(rect.left() + 10.0, rect.top() + 3.0),
                Vec2::new(17.0, 17.0),
            ),
            rail_color,
        );
        if matches!(step, SetupStep::Key | SetupStep::Laptop | SetupStep::Bundle) {
            widgets::dotted_vline(
                ui.painter(),
                rect.left() + 18.0,
                rect.top() + 24.0,
                rect.bottom() + 2.0,
                rail_color,
                false,
                0.0,
            );
        }
        theme::paint_text(
            ui.painter(),
            Pos2::new(rect.left() + 38.0, rect.top() + 11.0),
            Align2::LEFT_CENTER,
            name,
            theme::medium_font(15.0),
            theme::FG,
        );
        let name_width = theme::text_width(ui.painter(), name, theme::medium_font(15.0));
        theme::paint_text(
            ui.painter(),
            Pos2::new(rect.left() + 38.0, rect.top() + 33.0),
            Align2::LEFT_CENTER,
            summary,
            theme::text_font(12.5),
            theme::MID,
        );
        if step != SetupStep::Reset {
            if done {
                theme::paint_icon(
                    ui.painter(),
                    Icon::Check,
                    Rect::from_min_size(
                        Pos2::new(rect.right() - 18.0, rect.top() + 4.0),
                        Vec2::new(14.0, 14.0),
                    ),
                    theme::GREEN,
                );
            } else {
                widgets::paint_tag(
                    ui.painter(),
                    Pos2::new(rect.left() + 47.0 + name_width, rect.top() + 11.0),
                    pending,
                    theme::ORANGE,
                );
            }
        }
        if response.clicked() {
            self.setup_selected = step.index();
            if self.setup_open == Some(step) {
                self.setup_open = None;
            } else {
                self.open_setup_step(step);
            }
        }
        rect
    }

    fn draw_setup_form(&mut self, ui: &mut Ui, step: SetupStep) {
        ui.add_space(4.0);
        ui.indent(("setup-form", step.index()), |ui| match step {
            SetupStep::Key => self.draw_key_form(ui),
            SetupStep::Laptop => self.draw_laptop_form(ui),
            SetupStep::Bundle => self.draw_bundle_form(ui),
            SetupStep::Services => self.draw_services_form(ui),
            SetupStep::Reset => self.draw_reset_form(ui),
        });
        ui.add_space(10.0);
    }

    fn draw_key_form(&mut self, ui: &mut Ui) {
        let key_error = if self.form.key_path.trim().is_empty() {
            Some("key path is required")
        } else {
            None
        };
        widgets::text_input(
            ui,
            ui.scope_id().with("key-path"),
            "Key path",
            &mut self.form.key_path,
            420.0,
            key_error,
        );
        ui.horizontal(|ui| {
            if widgets::button(
                ui,
                "generate-key",
                None,
                "Generate key pair",
                theme::MID,
                !self.busy,
            )
            .clicked()
            {
                let path = self.form.key_path.trim().to_string();
                self.start_command(Command::GenerateKey(path), "Generating key pair");
            }
            if self.key_done() {
                ui.label(
                    egui::RichText::new("The private key exists")
                        .color(theme::GREEN)
                        .size(12.5),
                );
            }
        });
    }

    fn draw_laptop_form(&mut self, ui: &mut Ui) {
        let alias_error = if valid_alias(self.form.alias.trim()) {
            None
        } else {
            Some("use lowercase letters, numbers and dashes")
        };
        let host_error = if valid_host(self.form.host.trim()) {
            None
        } else {
            Some("host is required")
        };
        let user_error = if valid_required_user(self.form.user.trim()) {
            None
        } else {
            Some("user is required")
        };
        widgets::text_input(
            ui,
            ui.scope_id().with("alias"),
            "Gateway alias",
            &mut self.form.alias,
            220.0,
            alias_error,
        );
        widgets::text_input(
            ui,
            ui.scope_id().with("host"),
            "Laptop address",
            &mut self.form.host,
            280.0,
            host_error,
        );
        widgets::text_input(
            ui,
            ui.scope_id().with("user"),
            "Windows user",
            &mut self.form.user,
            220.0,
            user_error,
        );
        widgets::text_input(
            ui,
            ui.scope_id().with("vpn"),
            "VPN adapter pattern (optional)",
            &mut self.form.vpn_pattern,
            280.0,
            None,
        );
        ui.add_space(4.0);
        if widgets::button(
            ui,
            "save-laptop",
            None,
            "Save",
            theme::FG,
            !self.busy && self.form_is_valid(),
        )
        .clicked()
        {
            self.save_form();
        }
    }

    fn draw_bundle_form(&mut self, ui: &mut Ui) {
        if self.bundle_client_address.is_empty() || self.bundle_output_path.is_empty() {
            self.prepare_bundle_fields(false);
        }
        let address_error = if self.bundle_client_address.trim().is_empty() {
            Some("address is required")
        } else {
            None
        };
        let output_error = if self.bundle_output_path.trim().is_empty() {
            Some("output path is required")
        } else {
            None
        };
        widgets::text_input(
            ui,
            ui.scope_id().with("bundle-address"),
            "This PC's address",
            &mut self.bundle_client_address,
            220.0,
            address_error,
        );
        widgets::text_input(
            ui,
            ui.scope_id().with("bundle-output"),
            "Output zip",
            &mut self.bundle_output_path,
            460.0,
            output_error,
        );
        ui.horizontal(|ui| {
            if widgets::button(
                ui,
                "browse-output",
                None,
                "Choose location",
                theme::MID,
                true,
            )
            .clicked()
            {
                if let Some(path) = rfd::FileDialog::new()
                    .set_file_name("hoprelay-gateway.zip")
                    .save_file()
                {
                    self.bundle_output_path = path.to_string_lossy().into_owned();
                }
            }
            widgets::checkbox(
                ui,
                "Keep the laptop awake while plugged in",
                &mut self.bundle_keep_awake,
            );
        });
        ui.add_space(4.0);
        let public_key_exists = self.demo.is_some()
            || crate::keygen::key_exists(&self.public_key_path_for(&self.form.key_path));
        if !public_key_exists {
            ui.label(
                egui::RichText::new("Generate the key pair first.")
                    .color(theme::PINK)
                    .size(12.5),
            );
        }
        if widgets::button(
            ui,
            "create-bundle",
            None,
            "Create bundle",
            theme::FG,
            !self.busy && public_key_exists && !self.bundle_client_address.trim().is_empty(),
        )
        .clicked()
        {
            self.start_command(
                Command::CreateBundle {
                    gateway: Some(self.form.alias.trim().to_string()),
                    client_address: self.bundle_client_address.trim().to_string(),
                    output_path: self.bundle_output_path.trim().to_string(),
                    keep_awake: self.bundle_keep_awake,
                },
                "Creating laptop bundle",
            );
        }
        if let Some(bundle) = &self.bundle_result {
            ui.add_space(5.0);
            ui.label(
                egui::RichText::new(format!("Created {}", bundle.path))
                    .color(theme::GREEN)
                    .size(12.5),
            );
            ui.label(egui::RichText::new("Copy it to the laptop, run Setup-Gateway.cmd, then approve the fingerprint here.").color(theme::MID).size(12.5));
        }
    }

    fn draw_services_form(&mut self, ui: &mut Ui) {
        ui.horizontal(|ui| {
            widgets::checkbox(ui, "Browser proxy", &mut self.form.proxy_enabled);
            ui.add_space(8.0);
        });
        if self.form.proxy_enabled {
            let valid_proxy = self
                .form
                .proxy_port
                .parse::<u16>()
                .ok()
                .is_some_and(valid_socks_port);
            widgets::text_input(
                ui,
                ui.scope_id().with("proxy-port"),
                "Proxy local port",
                &mut self.form.proxy_port,
                120.0,
                if valid_proxy {
                    None
                } else {
                    Some("use 1024-65535")
                },
            );
        }
        ui.add_space(4.0);
        let mut remove_index = None;
        let proxy_port = self.form.proxy_port.trim().parse::<u16>().ok();
        for index in 0..self.form.targets.len() {
            ui.separator();
            let used: Vec<u16> = self
                .form
                .targets
                .iter()
                .enumerate()
                .filter(|(other, _)| *other != index)
                .filter_map(|(_, target)| target.local_port.trim().parse::<u16>().ok())
                .chain(proxy_port.filter(|_| self.form.proxy_enabled))
                .collect();
            let local_error = local_port_error(&self.form.targets[index].local_port, &used);
            let name_error = if valid_alias(self.form.targets[index].name.trim()) {
                None
            } else {
                Some("required")
            };
            let host_error = if valid_host(self.form.targets[index].host.trim()) {
                None
            } else {
                Some("required")
            };
            let port_error = if self.form.targets[index]
                .port
                .parse::<u16>()
                .ok()
                .is_some_and(valid_port)
            {
                None
            } else {
                Some("1-65535")
            };
            let user_error = if valid_optional_user(self.form.targets[index].user.trim()) {
                None
            } else {
                Some("invalid")
            };
            ui.horizontal(|ui| {
                ui.vertical(|ui| {
                    widgets::text_input(
                        ui,
                        ui.scope_id().with(("target-name", index)),
                        "Name",
                        &mut self.form.targets[index].name,
                        105.0,
                        name_error,
                    );
                });
                ui.vertical(|ui| {
                    widgets::text_input(
                        ui,
                        ui.scope_id().with(("target-host", index)),
                        "Host",
                        &mut self.form.targets[index].host,
                        145.0,
                        host_error,
                    );
                });
                ui.vertical(|ui| {
                    widgets::text_input(
                        ui,
                        ui.scope_id().with(("target-port", index)),
                        "Port",
                        &mut self.form.targets[index].port,
                        70.0,
                        port_error,
                    );
                });
                ui.vertical(|ui| {
                    widgets::text_input(
                        ui,
                        ui.scope_id().with(("target-local", index)),
                        "Local port",
                        &mut self.form.targets[index].local_port,
                        80.0,
                        local_error,
                    );
                });
                ui.vertical(|ui| {
                    widgets::text_input(
                        ui,
                        ui.scope_id().with(("target-user", index)),
                        "User (optional)",
                        &mut self.form.targets[index].user,
                        100.0,
                        user_error,
                    );
                });
                ui.add_space(8.0);
                if widgets::button(
                    ui,
                    &format!("remove-target-{index}"),
                    Some(Icon::Trash),
                    "Remove",
                    theme::MID,
                    true,
                )
                .clicked()
                {
                    remove_index = Some(index);
                }
            });
        }
        if let Some(index) = remove_index {
            self.form.targets.remove(index);
        }
        ui.add_space(5.0);
        ui.horizontal(|ui| {
            if widgets::button(
                ui,
                "save-services",
                None,
                "Save",
                theme::FG,
                !self.busy && self.form_is_valid(),
            )
            .clicked()
            {
                self.save_form();
            }
            ui.add_space(8.0);
            if widgets::button(ui, "add-target", None, "Add service", theme::MID, true).clicked() {
                self.form.targets.push(TargetForm {
                    local_port: suggested_local_port(22).to_string(),
                    ..TargetForm::default()
                });
            }
        });
    }

    fn draw_reset_form(&mut self, ui: &mut Ui) {
        ui.label(egui::RichText::new("This removes HopRelay files from this PC only. Laptop state, ssh config and known_hosts entries elsewhere are not changed.").color(theme::MID).size(12.5));
        widgets::checkbox(
            ui,
            "Also remove generated keys",
            &mut self.reset_remove_keys,
        );
        if widgets::button(ui, "preview-reset", None, "Preview", theme::MID, !self.busy).clicked() {
            self.start_command(
                Command::PreviewReset {
                    remove_keys: self.reset_remove_keys,
                },
                "Previewing reset",
            );
        }
        if let Some(items) = self.reset_items.clone() {
            ui.add_space(4.0);
            for item in &items {
                ui.label(
                    egui::RichText::new(format!("{} — {}", item.path, item.status))
                        .color(theme::MID)
                        .size(12.0),
                );
            }
            ui.add_space(5.0);
            if self.reset_confirm {
                ui.horizontal(|ui| {
                    if widgets::button(
                        ui,
                        "confirm-reset",
                        None,
                        &format!("Remove {} items", items.len()),
                        theme::PINK,
                        !self.busy,
                    )
                    .clicked()
                    {
                        self.start_command(
                            Command::Reset {
                                remove_keys: self.reset_remove_keys,
                            },
                            "Resetting this PC",
                        );
                    }
                    if widgets::button(ui, "cancel-reset", None, "Cancel", theme::MID, true)
                        .clicked()
                    {
                        self.reset_confirm = false;
                    }
                });
            } else if widgets::button(ui, "reset", None, "Reset", theme::MID, !self.busy).clicked()
            {
                self.reset_confirm = true;
            }
        }
    }

    fn local_address_text(&self) -> String {
        if self.demo.is_some() {
            return "192.0.2.20".to_string();
        }
        self.selected_gateway()
            .and_then(|gateway| net::local_ipv4_towards(&gateway.host, gateway.port))
            .map(|v| v.to_string())
            .unwrap_or_else(|| "this network".to_string())
    }

    fn write_demo_screenshot(&mut self, ctx: &egui::Context) {
        if self.demo.is_none() {
            return;
        }
        let Some(path) = demo::screenshot_path().filter(|path| !path.is_empty()) else {
            return;
        };
        if *self
            .screenshot_done
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
        {
            ctx.send_viewport_cmd(egui::ViewportCommand::Close);
            return;
        }
        ctx.request_repaint();
        if self.screenshot_requested || self.demo_started.elapsed() < Duration::from_millis(1500) {
            return;
        }
        self.screenshot_requested = true;
        let done = self.screenshot_done.clone();
        let ctx2 = ctx.clone();
        ctx.request_screenshot(move |image| {
            let mut bytes = Vec::with_capacity(image.pixels.len() * 4);
            for pixel in &image.pixels {
                bytes.extend_from_slice(&[pixel.r(), pixel.g(), pixel.b(), pixel.a()]);
            }
            let mut encoded = false;
            if let Ok(file) = std::fs::File::create(&path) {
                let mut encoder =
                    png::Encoder::new(file, image.size[0] as u32, image.size[1] as u32);
                encoder.set_color(png::ColorType::Rgba);
                encoder.set_depth(png::BitDepth::Eight);
                if let Ok(mut writer) = encoder.write_header() {
                    encoded = writer.write_image_data(&bytes).is_ok();
                }
            }
            if !encoded {
                eprintln!("Could not write HopRelay screenshot to {path}");
            }
            if let Ok(mut done) = done.lock() {
                *done = true;
            }
            ctx2.request_repaint();
        });
    }
}

#[derive(Debug, PartialEq, Eq)]
enum CloseAction {
    Proceed,
    HideToTray,
    None,
}

#[derive(Debug, PartialEq, Eq)]
enum PollKind {
    Quick,
    Detail,
}

fn poll_kind(has_detail: bool, on_laptop_tab: bool) -> PollKind {
    if !has_detail || on_laptop_tab {
        PollKind::Detail
    } else {
        PollKind::Quick
    }
}

fn should_poll_now(config_exists: bool, polling: bool, hidden: bool, poll_due: bool) -> bool {
    config_exists && !polling && !hidden && poll_due
}

fn laptop_detail_poll_due(detail_age: Option<Duration>, interval: Duration) -> bool {
    match detail_age {
        None => true,
        Some(age) => age >= interval,
    }
}

fn close_action(close_requested: bool, has_tray: bool, quit_requested: bool) -> CloseAction {
    if !close_requested {
        CloseAction::None
    } else if has_tray && !quit_requested {
        CloseAction::HideToTray
    } else {
        CloseAction::Proceed
    }
}

impl HopRelayApp {
    #[cfg(windows)]
    pub fn attach_tray(&mut self, tray: crate::tray::Tray) {
        self.tray = Some(tray);
    }

    #[cfg(windows)]
    fn tray_state(&self) -> (bool, bool) {
        match &self.tray {
            Some(tray) => (true, tray.quit_requested()),
            None => (false, false),
        }
    }

    #[cfg(not(windows))]
    fn tray_state(&self) -> (bool, bool) {
        (false, false)
    }

    #[cfg(windows)]
    fn tray_is_hidden(&self) -> bool {
        self.tray.as_ref().is_some_and(crate::tray::Tray::is_hidden)
    }

    #[cfg(not(windows))]
    fn tray_is_hidden(&self) -> bool {
        false
    }

    fn handle_close_request(&self, ctx: &egui::Context) {
        let close_requested = ctx.input(|input| input.viewport().close_requested());
        // In screenshot mode the app drives its own Close and must always exit.
        let screenshot_mode = self.demo.is_some() && demo::screenshot_path().is_some();
        let (has_tray, quit_requested) = if screenshot_mode {
            (false, false)
        } else {
            self.tray_state()
        };
        if close_action(close_requested, has_tray, quit_requested) == CloseAction::HideToTray {
            #[cfg(windows)]
            if let Some(tray) = &self.tray {
                tray.mark_hidden();
            }
            ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
            ctx.send_viewport_cmd(egui::ViewportCommand::Visible(false));
        }
    }
}

impl eframe::App for HopRelayApp {
    fn logic(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.handle_events();
        self.handle_close_request(ctx);
        self.poll_tunnels();
        self.maybe_poll(ctx);
        self.write_demo_screenshot(ctx);
    }

    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        egui::Panel::top("tabs")
            .show_separator_line(false)
            .exact_size(42.0)
            .frame(
                egui::Frame::NONE
                    .fill(theme::BG)
                    .inner_margin(egui::Margin::symmetric(18, 0)),
            )
            .show(ui, |ui| self.render_top_bar(ui));
        egui::Panel::bottom("footer")
            .show_separator_line(false)
            .exact_size(42.0)
            .frame(
                egui::Frame::NONE
                    .fill(theme::BG)
                    .inner_margin(egui::Margin::symmetric(18, 0)),
            )
            .show(ui, |ui| {
                ui.painter().hline(
                    (ui.max_rect().left() - 18.0)..=(ui.max_rect().right() + 18.0),
                    ui.cursor().min.y,
                    Stroke::new(1.0, theme::LINE),
                );
                self.render_footer(ui);
            });
        egui::CentralPanel::default()
            .frame(
                egui::Frame::NONE
                    .fill(theme::BG)
                    .inner_margin(egui::Margin::symmetric(24, 12)),
            )
            .show(ui, |ui| {
                ui.set_max_width(712.0);
                self.handle_keyboard(ui);
                egui::ScrollArea::vertical()
                    .auto_shrink([false, false])
                    .show(ui, |ui| match self.tab {
                        Tab::Relay => self.render_relay(ui),
                        Tab::Laptop => self.render_laptop(ui),
                        Tab::Setup => self.render_setup(ui),
                    });
            });
    }

    fn on_exit(&mut self, _gl: Option<&eframe::glow::Context>) {
        self.tunnels.stop_all();
    }
}

impl Drop for HopRelayApp {
    fn drop(&mut self) {
        self.tunnels.stop_all();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn test_paths(dir: &tempfile::TempDir) -> AppPaths {
        AppPaths::from_values(
            None,
            None,
            None,
            Some(dir.path().to_string_lossy().into_owned()),
        )
    }

    fn target(name: &str, local_port: Option<u16>) -> crate::model::Target {
        crate::model::Target {
            name: name.to_string(),
            host: format!("{name}.example.com"),
            port: 22,
            user: None,
            identity_file: None,
            local_port,
        }
    }

    fn gateway(targets: Vec<crate::model::Target>) -> Gateway {
        Gateway {
            name: "hp-laptop".to_string(),
            host: "192.0.2.11".to_string(),
            port: 22,
            user: "dev".to_string(),
            identity_file: "keys/hoprelay_ed25519".to_string(),
            socks_port: Some(1080),
            vpn_adapter_pattern: Some("Fortinet*".to_string()),
            targets,
        }
    }

    fn status(state: &str, vpn_adapters_up: Option<u32>) -> GatewayStatus {
        GatewayStatus {
            gateway: "hp-laptop".to_string(),
            state: state.to_string(),
            detail: None,
            computer_name: Some("HP-250-G9".to_string()),
            battery_percent: None,
            on_ac_power: Some(true),
            last_boot_utc: None,
            uptime_seconds: Some(3600),
            vpn_adapters_up,
            temperature_celsius: None,
            temperature_detail: None,
            collected_at_utc: None,
            connect_ms: None,
            pending_restart: None,
            sleep_on_ac_seconds: None,
            lid_action_on_ac: None,
            network_kind: None,
            wifi_signal_percent: None,
            cpu_percent: None,
            memory_total_bytes: None,
            memory_used_bytes: None,
            disk_total_bytes: None,
            disk_free_bytes: None,
            battery_minutes_remaining: None,
            battery_health_percent: None,
            sshd_running: None,
            sshd_automatic: None,
            firewall_allowed_address: None,
            services: Vec::new(),
        }
    }

    fn long_running_manager(dir: &tempfile::TempDir) -> TunnelManager {
        let script = dir.path().join("wait.ps1");
        let mut file = std::fs::File::create(&script).unwrap();
        file.write_all(b"while ($true) { Start-Sleep -Milliseconds 200 }\n")
            .unwrap();
        drop(file);
        TunnelManager::with_program_args(
            "powershell.exe",
            vec![
                "-NoProfile".to_string(),
                "-ExecutionPolicy".to_string(),
                "Bypass".to_string(),
                "-File".to_string(),
                script.to_string_lossy().into_owned(),
            ],
        )
    }

    fn app_with_config(dir: &tempfile::TempDir, targets: Vec<crate::model::Target>) -> HopRelayApp {
        let mut app = HopRelayApp::new(test_paths(dir), None, None);
        app.config = Some(Config {
            schema_version: 1,
            gateways: vec![gateway(targets)],
        });
        app.config_exists = true;
        app.tunnels = long_running_manager(dir);
        app
    }

    fn key(service: &str) -> TunnelKey {
        TunnelKey::new("hp-laptop", service)
    }

    #[test]
    fn unreachable_status_neither_stops_nor_starts_tunnels() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with_config(
            &dir,
            vec![target("bastion", Some(2222)), target("db", Some(5433))],
        );
        app.gateway_status = Some(status("Online", Some(1)));
        app.desired_tunnels.insert("bastion".to_string(), true);
        app.poll_tunnels();
        assert_ne!(app.tunnels.state(&key("bastion")), TunnelState::Off);

        app.desired_tunnels.insert("db".to_string(), true);
        app.gateway_status = Some(status("Unreachable", None));
        app.poll_tunnels();
        assert_ne!(
            app.tunnels.state(&key("bastion")),
            TunnelState::Off,
            "a slow or failed poll must never kill a live tunnel"
        );
        assert!(
            !matches!(app.tunnels.state(&key("bastion")), TunnelState::Failed(_)),
            "the tunnel process must still be alive"
        );
        assert_eq!(
            app.tunnels.state(&key("db")),
            TunnelState::Off,
            "no new tunnel may start while the link is down"
        );
    }

    #[test]
    fn vpn_down_status_neither_stops_nor_starts_tunnels() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with_config(
            &dir,
            vec![target("bastion", Some(2222)), target("db", Some(5433))],
        );
        app.gateway_status = Some(status("Online", Some(1)));
        app.desired_tunnels.insert("bastion".to_string(), true);
        app.poll_tunnels();
        assert_ne!(app.tunnels.state(&key("bastion")), TunnelState::Off);

        app.desired_tunnels.insert("db".to_string(), true);
        app.gateway_status = Some(status("Online", Some(0)));
        app.poll_tunnels();
        assert_ne!(app.tunnels.state(&key("bastion")), TunnelState::Off);
        assert!(!matches!(
            app.tunnels.state(&key("bastion")),
            TunnelState::Failed(_)
        ));
        assert_eq!(app.tunnels.state(&key("db")), TunnelState::Off);
    }

    #[test]
    fn switching_gateway_stops_tunnels() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with_config(&dir, vec![target("bastion", Some(2222))]);
        if let Some(config) = &mut app.config {
            config.gateways.push(gateway(Vec::new()));
        }
        app.gateway_status = Some(status("Online", Some(1)));
        app.desired_tunnels.insert("bastion".to_string(), true);
        app.poll_tunnels();
        assert_ne!(app.tunnels.state(&key("bastion")), TunnelState::Off);

        app.switch_gateway(1);
        assert_eq!(app.tunnels.state(&key("bastion")), TunnelState::Off);
        assert!(app.desired_tunnels.is_empty());
    }

    #[test]
    fn online_status_starts_desired_tunnels() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with_config(&dir, vec![target("bastion", Some(2222))]);
        app.gateway_status = Some(status("Online", Some(1)));
        app.desired_tunnels.insert("bastion".to_string(), true);
        app.poll_tunnels();
        assert_ne!(app.tunnels.state(&key("bastion")), TunnelState::Off);
    }

    #[test]
    fn toggle_after_failure_restarts_the_tunnel() {
        let dir = tempfile::tempdir().unwrap();
        let script = dir.path().join("fail.ps1");
        std::fs::write(
            &script,
            "Write-Error 'boom'
",
        )
        .unwrap();
        let mut app = app_with_config(&dir, vec![target("bastion", Some(2222))]);
        app.tunnels = TunnelManager::with_program_args(
            "powershell.exe",
            vec![
                "-NoProfile".to_string(),
                "-ExecutionPolicy".to_string(),
                "Bypass".to_string(),
                "-File".to_string(),
                script.to_string_lossy().into_owned(),
            ],
        );
        app.gateway_status = Some(status("Online", Some(1)));
        app.desired_tunnels.insert("bastion".to_string(), true);
        app.poll_tunnels();
        for _ in 0..50 {
            app.poll_tunnels();
            if matches!(app.tunnels.state(&key("bastion")), TunnelState::Failed(_)) {
                break;
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        assert!(
            matches!(app.tunnels.state(&key("bastion")), TunnelState::Failed(_)),
            "the failing program must surface as Failed"
        );
        assert_eq!(app.desired_tunnels.get("bastion"), Some(&false));

        app.tunnels = long_running_manager(&dir);
        app.toggle_service("bastion");
        app.poll_tunnels();
        assert_eq!(app.desired_tunnels.get("bastion"), Some(&true));
        assert_ne!(
            app.tunnels.state(&key("bastion")),
            TunnelState::Off,
            "toggling back on must restart the tunnel"
        );
        assert!(!matches!(
            app.tunnels.state(&key("bastion")),
            TunnelState::Failed(_)
        ));
    }

    #[test]
    fn target_without_local_port_is_never_started() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with_config(&dir, vec![target("plain", None)]);
        app.gateway_status = Some(status("Online", Some(1)));
        app.desired_tunnels.insert("plain".to_string(), true);
        app.poll_tunnels();
        assert_eq!(app.tunnels.state(&key("plain")), TunnelState::Off);
    }

    #[test]
    fn polling_does_not_block_action_commands() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with_config(&dir, vec![target("bastion", Some(2222))]);
        app.polling = true;
        assert!(!app.busy, "polling must never set busy");
        app.footer_message = None;
        app.start_command(
            Command::SaveConfig(app.config.clone().unwrap()),
            "Saving configuration",
        );
        // no worker in tests: the command must reach the worker check instead
        // of being silently dropped by the busy gate
        let message = app.footer_message.as_ref().map(|entry| entry.0.as_str());
        assert_eq!(message, Some("The background worker is not running."));
    }

    #[test]
    fn status_polled_clears_polling_but_not_busy() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with_config(&dir, vec![target("bastion", Some(2222))]);
        app.busy = true;
        app.busy_label = Some("Saving configuration".to_string());
        app.polling = true;
        app.apply_event(Event::StatusPolled {
            detail: true,
            result: Ok(Box::new(status("Online", Some(1)))),
        });
        assert!(!app.polling);
        assert!(app.busy, "an in-flight action must stay busy");
        assert_eq!(app.busy_label.as_deref(), Some("Saving configuration"));
    }

    #[test]
    fn poll_kind_is_detail_without_detail_data_or_on_laptop_tab() {
        assert_eq!(poll_kind(false, false), PollKind::Detail);
        assert_eq!(poll_kind(false, true), PollKind::Detail);
        assert_eq!(poll_kind(true, true), PollKind::Detail);
        assert_eq!(poll_kind(true, false), PollKind::Quick);
    }

    #[test]
    fn should_poll_now_covers_the_decision_table() {
        assert!(should_poll_now(true, false, false, true));
        assert!(!should_poll_now(false, false, false, true), "no config");
        assert!(!should_poll_now(true, true, false, true), "poll in flight");
        assert!(!should_poll_now(true, false, true, true), "hidden in tray");
        assert!(!should_poll_now(true, false, false, false), "not due yet");
    }

    #[test]
    fn laptop_detail_poll_due_table() {
        assert!(laptop_detail_poll_due(None, Duration::from_secs(60)));
        assert!(laptop_detail_poll_due(
            Some(Duration::from_secs(61)),
            Duration::from_secs(60)
        ));
        assert!(!laptop_detail_poll_due(
            Some(Duration::from_secs(30)),
            Duration::from_secs(60)
        ));
    }

    #[test]
    fn close_action_hides_when_a_tray_is_present() {
        assert_eq!(close_action(true, true, false), CloseAction::HideToTray);
    }

    #[test]
    fn close_action_proceeds_without_tray_or_when_quitting() {
        assert_eq!(close_action(true, false, false), CloseAction::Proceed);
        assert_eq!(close_action(true, true, true), CloseAction::Proceed);
    }

    #[test]
    fn close_action_is_none_without_a_close_request() {
        assert_eq!(close_action(false, true, false), CloseAction::None);
        assert_eq!(close_action(false, false, false), CloseAction::None);
    }

    #[test]
    fn next_poll_is_scheduled_at_the_poll_interval() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with_config(&dir, vec![target("bastion", Some(2222))]);
        app.polling = true;
        let before = Instant::now();
        app.apply_event(Event::StatusPolled {
            detail: true,
            result: Ok(Box::new(status("Online", Some(1)))),
        });
        let next = app.next_poll_at.expect("a poll must be rescheduled");
        assert!(next >= before + STATUS_POLL_INTERVAL);
        assert!(next <= Instant::now() + STATUS_POLL_INTERVAL);
    }
}
