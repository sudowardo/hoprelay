use crate::browser;
use crate::demo::{self, DemoState};
use crate::keygen;
use crate::model::{
    merge_quick_status, valid_alias, valid_host, valid_optional_user, valid_port,
    valid_required_user, valid_socks_port, Config, Gateway, GatewayStatus, Target,
};
use crate::net;
use crate::paths::{expand_home, AppPaths};
use crate::tab_setup::{local_port_error, suggested_local_port, SetupStep};
use crate::tunnels::{TunnelKey, TunnelManager, TunnelSpec, TunnelState};
use crate::view_model::{
    battery_remaining_text, disk_percent_used, format_uptime_spaced, gauge_tone, laptop_headline,
    relay_headline, service_tag, GaugeKind, GaugeTone,
};
use crate::worker::{Command, Event, HostKeyInfo, LoadedConfig, Worker};
use crate::{
    GaugeData, MainWindow, RelayServiceItem, SetupServiceRow, SetupStepSummary, SubjectBlockData,
};
use slint::{Color, ComponentHandle, ModelRc, SharedString, VecModel};
use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::rc::Rc;
use std::time::{Duration, Instant};

const STATUS_POLL_INTERVAL: Duration = Duration::from_secs(60);

const COLOR_OFF: Color = Color::from_rgb_u8(0x2A, 0x2A, 0x2E);
const COLOR_MID: Color = Color::from_rgb_u8(0x8B, 0x8B, 0x92);
const COLOR_DIM: Color = Color::from_rgb_u8(0x55, 0x55, 0x5B);
const COLOR_GREEN: Color = Color::from_rgb_u8(0x34, 0xD1, 0x7A);
const COLOR_ORANGE: Color = Color::from_rgb_u8(0xFF, 0x9F, 0x2E);
const COLOR_PURPLE: Color = Color::from_rgb_u8(0xA9, 0x70, 0xFF);
const COLOR_PINK: Color = Color::from_rgb_u8(0xFF, 0x4F, 0x9A);
const COLOR_BLUE: Color = Color::from_rgb_u8(0x4A, 0xA8, 0xFF);
const COLOR_YELLOW: Color = Color::from_rgb_u8(0xFF, 0xD4, 0x3B);

const ICON_LAPTOP: &str = "\u{e1cd}";
const ICON_SHIELD: &str = "\u{e158}";
const ICON_SERVER: &str = "\u{e153}";
const ICON_ALERT: &str = "\u{e193}";
const ICON_BATTERY: &str = "\u{e053}";
const ICON_PLUG: &str = "\u{e37f}";
const ICON_CLOCK: &str = "\u{e087}";
const ICON_KEY: &str = "\u{e0fd}";
const ICON_WIFI: &str = "\u{e1ae}";
const ICON_GLOBE: &str = "\u{e0e8}";
const ICON_CPU: &str = "\u{e0a9}";
const ICON_HARD_DRIVE: &str = "\u{e0ed}";
const ICON_PACKAGE: &str = "\u{e129}";
const ICON_TRASH: &str = "\u{e18e}";
const ICON_THERMOMETER: &str = "\u{e186}";
const ICON_MEMORY: &str = "\u{e445}";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tab {
    Relay,
    Laptop,
    Setup,
}

impl Tab {
    fn index(self) -> i32 {
        match self {
            Self::Relay => 0,
            Self::Laptop => 1,
            Self::Setup => 2,
        }
    }

    fn from_index(index: i32) -> Self {
        match index {
            1 => Self::Laptop,
            2 => Self::Setup,
            _ => Self::Relay,
        }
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

pub struct AppState {
    paths: AppPaths,
    worker: Option<Worker>,
    poll_worker: Option<Worker>,
    demo: Option<DemoState>,
    tab: Tab,
    config_exists: bool,
    config: Config,
    selected_gateway: usize,
    gateway_status: Option<GatewayStatus>,
    status_updated_at: Option<Instant>,
    detail_updated_at: Option<Instant>,
    next_poll_at: Option<Instant>,
    polling: bool,
    busy: bool,
    footer_message: Option<(String, Color, Instant)>,

    // Relay state
    tunnels: TunnelManager,
    desired_tunnels: HashMap<String, bool>,
    relay_selected_index: usize,
    browser_open_pending: bool,
    host_key_info: Option<HostKeyInfo>,
    bundle_online_gateways: HashSet<String>,
    local_ip_cache: String,
    anim_started: Instant,

    // Laptop state
    shutdown_confirm: bool,

    // Setup state
    setup_selected_step: SetupStep,
    setup_open_step: Option<SetupStep>,
    reset_confirm: bool,
    reset_remove_keys: bool,
    form_initialized: bool,
    form_alias_error: String,
    form_host_error: String,
    form_port_error: String,
    form_user_error: String,
    form_socks_error: String,
    form_client_address_error: String,
    editing_service_index: Option<usize>,
    new_svc_error: String,

    #[cfg(windows)]
    tray: Option<crate::tray::Tray>,
}

impl AppState {
    pub fn new(paths: AppPaths, worker: Option<Worker>, poll_worker: Option<Worker>) -> Self {
        let demo = DemoState::from_env();
        let initial_tab = match demo::demo_tab() {
            Some("laptop") => Tab::Laptop,
            Some("setup") => Tab::Setup,
            _ => Tab::Relay,
        };
        let mut state = Self {
            paths,
            worker,
            poll_worker,
            demo,
            tab: initial_tab,
            config_exists: false,
            config: Config {
                schema_version: 1,
                gateways: Vec::new(),
            },
            selected_gateway: 0,
            gateway_status: None,
            status_updated_at: None,
            detail_updated_at: None,
            next_poll_at: None,
            polling: false,
            busy: false,
            footer_message: None,
            tunnels: TunnelManager::new(),
            desired_tunnels: HashMap::new(),
            relay_selected_index: 0,
            browser_open_pending: false,
            host_key_info: None,
            bundle_online_gateways: HashSet::new(),
            local_ip_cache: "192.0.2.20".to_string(),
            anim_started: Instant::now(),
            shutdown_confirm: std::env::var("HOPRELAY_DEMO_CONFIRM").is_ok(),
            setup_selected_step: SetupStep::Bundle,
            setup_open_step: if demo::setup_open_demo() {
                Some(SetupStep::Bundle)
            } else {
                None
            },
            reset_confirm: false,
            reset_remove_keys: false,
            form_initialized: false,
            form_alias_error: String::new(),
            form_host_error: String::new(),
            form_port_error: String::new(),
            form_user_error: String::new(),
            form_socks_error: String::new(),
            form_client_address_error: String::new(),
            editing_service_index: None,
            new_svc_error: String::new(),
            #[cfg(windows)]
            tray: None,
        };

        if let Some(demo_state) = demo {
            let cfg = demo::config();
            state.config = cfg;
            state.config_exists = true;
            state.gateway_status = Some(demo::status(demo_state));
            state.status_updated_at = Some(Instant::now() - Duration::from_secs(1));
            state.detail_updated_at = Some(Instant::now() - Duration::from_secs(1));
            state.desired_tunnels.insert("bastion".to_string(), true);
            state.desired_tunnels.insert("browser".to_string(), true);
            if demo_state == DemoState::Untrusted && std::env::var("HOPRELAY_DEMO_HOSTKEY").is_ok()
            {
                state.host_key_info = Some(HostKeyInfo {
                    line: "192.0.2.11 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexample=".to_string(),
                    fingerprint: "SHA256:4k ExampleFingerprintForDemoModeOnly890ab".to_string(),
                });
            }
        } else {
            state.start_command(Command::LoadConfig);
        }

        state
    }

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
    pub fn tray_is_hidden(&self) -> bool {
        self.tray.as_ref().is_some_and(crate::tray::Tray::is_hidden)
    }

    #[cfg(not(windows))]
    pub fn tray_is_hidden(&self) -> bool {
        false
    }

    #[cfg(windows)]
    pub fn mark_tray_hidden(&self) {
        if let Some(tray) = &self.tray {
            tray.mark_hidden();
        }
    }

    #[cfg(not(windows))]
    pub fn mark_tray_hidden(&self) {}

    pub fn should_hide_on_close(&self) -> bool {
        let screenshot_mode = self.demo.is_some() && demo::screenshot_path().is_some();
        let (has_tray, quit_requested) = if screenshot_mode {
            (false, false)
        } else {
            self.tray_state()
        };
        close_action(true, has_tray, quit_requested) == CloseAction::HideToTray
    }

    #[allow(dead_code)]
    pub fn switch_gateway(&mut self, index: usize) {
        if index >= self.config.gateways.len() || index == self.selected_gateway {
            return;
        }
        self.tunnels.stop_all();
        self.desired_tunnels.clear();
        self.selected_gateway = index;
        self.relay_selected_index = 0;
        self.gateway_status = None;
        self.status_updated_at = None;
        self.detail_updated_at = None;
        self.host_key_info = None;
        self.editing_service_index = None;
        self.form_initialized = false;
        self.refresh_now();
    }

    fn selected_gateway(&self) -> Option<&Gateway> {
        self.config.gateways.get(self.selected_gateway)
    }

    fn selected_gateway_cloned(&self) -> Option<Gateway> {
        self.selected_gateway().cloned()
    }

    fn set_error(&mut self, error: String) {
        self.footer_message = Some((error, COLOR_PINK, Instant::now()));
    }

    fn show_message(&mut self, message: impl Into<String>, color: Color) {
        self.footer_message = Some((message.into(), color, Instant::now()));
    }

    fn start_command(&mut self, command: Command) {
        if self.demo.is_some() {
            self.handle_demo_command(command);
            return;
        }
        let is_poll = matches!(command, Command::PollStatus { .. });
        if is_poll {
            if self.polling {
                return;
            }
            if let Some(worker) = &self.poll_worker {
                if let Err(err) = worker.send(command) {
                    self.set_error(err);
                } else {
                    self.polling = true;
                }
            }
        } else {
            if self.busy {
                return;
            }
            if let Some(worker) = &self.worker {
                if let Err(err) = worker.send(command) {
                    self.set_error(err);
                } else {
                    self.busy = true;
                }
            }
        }
    }

    fn handle_demo_command(&mut self, command: Command) {
        match command {
            Command::PollStatus { .. } => {
                self.status_updated_at = Some(Instant::now());
                self.detail_updated_at = Some(Instant::now());
                self.show_message("Refreshed demo status", COLOR_MID);
            }
            Command::ScanHostKey { .. } => {
                self.host_key_info = Some(HostKeyInfo {
                    line: "192.0.2.11 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexample=".to_string(),
                    fingerprint: "SHA256:4kExampleFingerprintForDemoModeOnly890ab".to_string(),
                });
            }
            Command::TrustHostKey { .. } => {
                self.host_key_info = None;
                self.demo = Some(DemoState::Good);
                self.gateway_status = Some(demo::status(DemoState::Good));
                self.show_message("Laptop trusted", COLOR_GREEN);
            }
            Command::ShutdownGateway { .. } => {
                self.shutdown_confirm = false;
                self.tunnels.stop_all();
                self.desired_tunnels.clear();
                self.demo = Some(DemoState::Off);
                self.gateway_status = Some(demo::status(DemoState::Off));
                self.show_message("Laptop is shutting down", COLOR_MID);
            }
            Command::GenerateKey(_) => {
                self.show_message("Generated key (demo)", COLOR_GREEN);
            }
            Command::CreateBundle { output_path, .. } => {
                self.show_message(format!("Created {output_path} (demo)"), COLOR_GREEN);
            }
            Command::SaveConfig(cfg) => {
                self.config = cfg;
                self.config_exists = true;
                self.show_message("Saved configuration (demo)", COLOR_GREEN);
            }
            Command::Reset { .. } => {
                self.reset_confirm = false;
                self.show_message("Client reset complete (demo)", COLOR_MID);
            }
            Command::LoadConfig | Command::PreviewReset { .. } => {}
        }
    }

    pub fn tick(&mut self) {
        if let Some((_, _, at)) = &self.footer_message {
            if at.elapsed() > Duration::from_secs(6) {
                self.footer_message = None;
            }
        }
        self.handle_events();
        self.poll_tunnels();
        if self.demo.is_none() {
            let due = self.next_poll_at.is_some_and(|next| Instant::now() >= next);
            if should_poll_now(self.config_exists, self.polling, self.tray_is_hidden(), due) {
                self.refresh_now();
            }
        }
    }

    pub fn advance_animation(&mut self) -> Option<f32> {
        if self.tray_is_hidden() || !self.is_animating() {
            return None;
        }
        let secs = self.anim_started.elapsed().as_secs_f32();
        Some((secs * 2.0).fract())
    }

    fn is_animating(&self) -> bool {
        if self.tab != Tab::Relay {
            return false;
        }
        let Some(status) = &self.gateway_status else {
            return false;
        };
        if status.state == "Unreachable" {
            return true;
        }
        if status.state == "Online" {
            if let Some(gw) = self.selected_gateway() {
                return !self.vpn_down(gw);
            }
            return true;
        }
        false
    }

    fn handle_events(&mut self) {
        let mut events = Vec::new();
        if let Some(worker) = &self.worker {
            while let Some(ev) = worker.try_recv() {
                events.push(ev);
            }
        }
        if let Some(worker) = &self.poll_worker {
            while let Some(ev) = worker.try_recv() {
                events.push(ev);
            }
        }
        for event in events {
            self.apply_event(event);
        }
    }

    fn apply_event(&mut self, event: Event) {
        match event {
            Event::ConfigLoaded(result) => {
                self.busy = false;
                self.on_config_loaded(result);
            }
            Event::ConfigSaved(result) => {
                self.busy = false;
                match result {
                    Ok(_) => {
                        self.config_exists = true;
                        self.show_message("Saved configuration", COLOR_GREEN);
                        self.refresh_now();
                    }
                    Err(err) => self.set_error(err),
                }
            }
            Event::KeyGenerated(result) => {
                self.busy = false;
                match result {
                    Ok(()) => self.show_message("Generated SSH key pair", COLOR_GREEN),
                    Err(err) => self.set_error(err),
                }
            }
            Event::BundleCreated(result) => {
                self.busy = false;
                match result {
                    Ok(bundle) => {
                        self.show_message(format!("Created {}", bundle.path), COLOR_GREEN)
                    }
                    Err(err) => self.set_error(err),
                }
            }
            Event::StatusPolled { detail, result } => {
                self.polling = false;
                match result {
                    Ok(status) => {
                        let status = *status;
                        self.status_updated_at = Some(Instant::now());
                        self.next_poll_at = Some(Instant::now() + STATUS_POLL_INTERVAL);
                        if status.state == "Online" {
                            self.bundle_online_gateways.insert(status.gateway.clone());
                        }
                        if detail {
                            self.detail_updated_at = Some(Instant::now());
                            self.gateway_status = Some(status);
                        } else {
                            let merged = merge_quick_status(self.gateway_status.as_ref(), status);
                            self.gateway_status = Some(merged);
                        }
                    }
                    Err(err) => {
                        self.next_poll_at = Some(Instant::now() + STATUS_POLL_INTERVAL);
                        self.set_error(err);
                    }
                }
            }
            Event::HostKeyScanned(result) => {
                self.busy = false;
                match result {
                    Ok(info) => {
                        self.host_key_info = Some(info);
                    }
                    Err(err) => self.set_error(err),
                }
            }
            Event::HostKeyTrusted(result) => {
                self.busy = false;
                match result {
                    Ok(()) => {
                        self.host_key_info = None;
                        self.show_message("Laptop host key trusted", COLOR_GREEN);
                        self.refresh_now();
                    }
                    Err(err) => self.set_error(err),
                }
            }
            Event::ResetPreviewed(_) => {
                self.busy = false;
            }
            Event::ResetDone(result) => {
                self.busy = false;
                self.reset_confirm = false;
                match result {
                    Ok(_) => {
                        self.tunnels.stop_all();
                        self.desired_tunnels.clear();
                        self.config_exists = false;
                        self.config.gateways.clear();
                        self.gateway_status = None;
                        self.show_message("HopRelay files removed", COLOR_MID);
                    }
                    Err(err) => self.set_error(err),
                }
            }
            Event::GatewayShutdown(result) => {
                self.busy = false;
                self.shutdown_confirm = false;
                match result {
                    Ok(()) => {
                        self.tunnels.stop_all();
                        self.desired_tunnels.clear();
                        self.show_message("Shutdown requested on laptop", COLOR_MID);
                    }
                    Err(err) => self.set_error(err),
                }
            }
        }
    }

    fn on_config_loaded(&mut self, result: Result<LoadedConfig, String>) {
        match result {
            Ok(loaded) => {
                self.config_exists = loaded.exists;
                if let Some(cfg) = loaded.config {
                    self.config = cfg;
                    if self.selected_gateway >= self.config.gateways.len() {
                        self.selected_gateway = 0;
                    }
                    if let Some(gw) = self.selected_gateway() {
                        if let Some(ip) = net::local_ipv4_towards(&gw.host, gw.port) {
                            self.local_ip_cache = ip.to_string();
                        }
                    }
                    self.form_initialized = false;
                    self.refresh_now();
                } else {
                    self.tab = Tab::Setup;
                }
            }
            Err(err) => self.set_error(err),
        }
    }

    pub fn refresh_now(&mut self) {
        let gateway = self.selected_gateway().map(|g| g.name.clone());
        let detail = poll_kind(self.detail_updated_at.is_some(), self.tab == Tab::Laptop)
            == PollKind::Detail;
        self.start_command(Command::PollStatus { gateway, detail });
    }

    pub fn switch_tab(&mut self, tab: Tab) {
        self.tab = tab;
        self.shutdown_confirm = false;
        self.reset_confirm = false;
        if tab == Tab::Laptop && !self.polling && self.demo.is_none() {
            let detail_age = self.detail_updated_at.map(|at| at.elapsed());
            if laptop_detail_poll_due(detail_age, STATUS_POLL_INTERVAL) {
                self.refresh_now();
            }
        }
    }

    fn vpn_down(&self, gateway: &Gateway) -> bool {
        gateway.vpn_adapter_pattern.is_some()
            && self
                .gateway_status
                .as_ref()
                .is_some_and(|s| s.vpn_adapters_up == Some(0))
    }

    fn service_unreachable(&self, service: &str) -> bool {
        self.gateway_status.as_ref().is_some_and(|status| {
            status
                .services
                .iter()
                .any(|item| item.name == service && !item.reachable)
        })
    }

    fn running_tunnel_count(&self) -> usize {
        let Some(gw) = self.selected_gateway() else {
            return 0;
        };
        if self.demo.is_some() {
            return self.desired_tunnels.values().filter(|v| **v).count();
        }
        let mut count = 0;
        for target in &gw.targets {
            let key = TunnelKey::new(&gw.name, &target.name);
            if matches!(
                self.tunnels.state(&key),
                TunnelState::Running | TunnelState::Starting
            ) {
                count += 1;
            }
        }
        if matches!(
            self.tunnels.state(&TunnelKey::browser(&gw.name)),
            TunnelState::Running | TunnelState::Starting
        ) {
            count += 1;
        }
        count
    }

    fn relay_service_ids(&self) -> Vec<String> {
        let Some(gw) = self.selected_gateway() else {
            return Vec::new();
        };
        let mut ids: Vec<String> = gw.targets.iter().map(|t| t.name.clone()).collect();
        if gw.socks_port.is_some() {
            ids.push("browser".to_string());
        }
        ids
    }

    fn poll_tunnels(&mut self) {
        self.tunnels.poll();
        let gw_name = self
            .selected_gateway()
            .map(|g| g.name.clone())
            .unwrap_or_default();
        let failed_keys: Vec<String> = self
            .desired_tunnels
            .keys()
            .filter(|service| {
                let key = if service.as_str() == "browser" {
                    TunnelKey::browser(&gw_name)
                } else {
                    TunnelKey::new(&gw_name, service)
                };
                matches!(self.tunnels.state(&key), TunnelState::Failed(_))
            })
            .cloned()
            .collect();
        for service in failed_keys {
            self.desired_tunnels.insert(service, false);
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
                if let Err(err) = self.tunnels.start(
                    TunnelKey::new(&gateway.name, &target.name),
                    &gateway,
                    TunnelSpec::Service {
                        target: target.clone(),
                    },
                    &self.paths,
                ) {
                    self.desired_tunnels.insert(target.name.clone(), false);
                    self.set_error(err);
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
                if let Err(err) = self.tunnels.start(
                    TunnelKey::browser(&gateway.name),
                    &gateway,
                    TunnelSpec::Browser { socks_port: port },
                    &self.paths,
                ) {
                    self.desired_tunnels.insert("browser".to_string(), false);
                    self.set_error(err);
                }
            }
            if self.browser_open_pending
                && self.tunnels.state(&TunnelKey::browser(&gateway.name)) == TunnelState::Running
            {
                self.browser_open_pending = false;
                match browser::open_browser(port) {
                    Ok(()) => self.show_message("Browser opened through the laptop", COLOR_MID),
                    Err(err) => self.set_error(err),
                }
            }
        }
    }

    pub fn toggle_service(&mut self, service: &str) {
        let Some(gateway) = self.selected_gateway_cloned() else {
            return;
        };
        let desired = !self.desired_tunnels.get(service).copied().unwrap_or(false);
        self.desired_tunnels.insert(service.to_string(), desired);
        if self.demo.is_some() {
            return;
        }
        let key = if service == "browser" {
            TunnelKey::browser(&gateway.name)
        } else {
            TunnelKey::new(&gateway.name, service)
        };
        if !desired {
            self.tunnels.stop(&key);
            return;
        }
        if service == "browser" {
            if let Some(socks_port) = gateway.socks_port {
                if let Err(err) = self.tunnels.start(
                    key,
                    &gateway,
                    TunnelSpec::Browser { socks_port },
                    &self.paths,
                ) {
                    self.desired_tunnels.insert(service.to_string(), false);
                    self.set_error(err);
                }
            }
        } else if let Some(target) = gateway.targets.iter().find(|t| t.name == service) {
            if let Err(err) = self.tunnels.start(
                key,
                &gateway,
                TunnelSpec::Service {
                    target: target.clone(),
                },
                &self.paths,
            ) {
                self.desired_tunnels.insert(service.to_string(), false);
                self.set_error(err);
            }
        }
    }

    pub fn copy_selected_address(&mut self) {
        let Some(gw) = self.selected_gateway() else {
            return;
        };
        let ids = self.relay_service_ids();
        let Some(id) = ids.get(self.relay_selected_index) else {
            return;
        };
        let address = if id == "browser" {
            gw.socks_port.map(|p| format!("127.0.0.1:{p}"))
        } else {
            gw.targets
                .iter()
                .find(|t| &t.name == id)
                .and_then(|t| t.local_port.map(|p| format!("127.0.0.1:{p}")))
        };
        let Some(addr) = address else {
            self.show_message("No local port configured for this service", COLOR_MID);
            return;
        };
        if self.demo.is_some() {
            self.show_message(format!("Copied {addr}"), COLOR_MID);
            return;
        }
        match arboard::Clipboard::new().and_then(|mut cb| cb.set_text(addr.clone())) {
            Ok(()) => self.show_message(format!("Copied {addr}"), COLOR_MID),
            Err(err) => self.set_error(format!("Could not copy address: {err}")),
        }
    }

    pub fn open_browser_through_proxy(&mut self) {
        let Some(gw) = self.selected_gateway_cloned() else {
            return;
        };
        let Some(port) = gw.socks_port else {
            return;
        };
        if self.demo.is_some() {
            self.desired_tunnels.insert("browser".to_string(), true);
            self.show_message("Browser opened through the laptop", COLOR_MID);
            return;
        }
        let key = TunnelKey::browser(&gw.name);
        if self.tunnels.state(&key) == TunnelState::Running {
            match browser::open_browser(port) {
                Ok(()) => self.show_message("Browser opened through the laptop", COLOR_MID),
                Err(err) => self.set_error(err),
            }
        } else {
            self.browser_open_pending = true;
            self.desired_tunnels.insert("browser".to_string(), true);
            if let Err(err) = self.tunnels.start(
                key,
                &gw,
                TunnelSpec::Browser { socks_port: port },
                &self.paths,
            ) {
                self.browser_open_pending = false;
                self.desired_tunnels.insert("browser".to_string(), false);
                self.set_error(err);
            }
        }
    }

    fn freshness_text(&self) -> String {
        if self.polling {
            return if self.tab == Tab::Laptop {
                "reading...".to_string()
            } else {
                "checking...".to_string()
            };
        }
        let verb = if self.tab == Tab::Laptop {
            "read"
        } else {
            "checked"
        };
        let Some(at) = self.status_updated_at else {
            return "not checked yet".to_string();
        };
        let secs = at.elapsed().as_secs();
        if secs < 60 {
            format!("{verb} {} s ago", secs.max(1))
        } else {
            format!("{verb} {} min ago", secs / 60)
        }
    }

    fn user_home_dir(&self) -> PathBuf {
        std::env::var("HOPRELAY_HOME")
            .or_else(|_| std::env::var("USERPROFILE"))
            .map(PathBuf::from)
            .unwrap_or_else(|_| PathBuf::from("."))
    }

    fn key_done(&self, key_path: &str) -> bool {
        if self.demo.is_some() {
            return true;
        }
        let expanded = expand_home(key_path, &self.user_home_dir());
        keygen::key_exists(&expanded)
    }

    fn bundle_done(&self) -> bool {
        if self.demo.is_some() {
            return false;
        }
        self.selected_gateway()
            .is_some_and(|g| self.bundle_online_gateways.contains(&g.name))
    }

    fn populate_setup_forms(&mut self, ui: &MainWindow) {
        if self.form_initialized {
            return;
        }
        self.form_initialized = true;
        if let Some(gw) = self.selected_gateway() {
            ui.set_form_key_path(SharedString::from(&gw.identity_file));
            ui.set_form_alias(SharedString::from(&gw.name));
            ui.set_form_host(SharedString::from(&gw.host));
            ui.set_form_port(SharedString::from(gw.port.to_string()));
            ui.set_form_user(SharedString::from(&gw.user));
            ui.set_form_vpn_pattern(SharedString::from(
                gw.vpn_adapter_pattern.as_deref().unwrap_or(""),
            ));
            ui.set_form_socks_port(SharedString::from(
                gw.socks_port.map(|p| p.to_string()).unwrap_or_default(),
            ));
            ui.set_form_client_address(SharedString::from(&self.local_ip_cache));
            let bundle_path = self
                .user_home_dir()
                .join(format!("hoprelay-{}-bundle.zip", gw.name));
            ui.set_form_bundle_output(SharedString::from(bundle_path.to_string_lossy().as_ref()));
        } else {
            ui.set_form_key_path(SharedString::from(&self.paths.default_key_path));
            ui.set_form_alias(SharedString::from("laptop"));
            ui.set_form_port(SharedString::from("22"));
            ui.set_form_socks_port(SharedString::from("1080"));
            ui.set_form_client_address(SharedString::from(&self.local_ip_cache));
        }
        ui.set_new_svc_port(SharedString::from("22"));
        ui.set_new_svc_local_port(SharedString::from(suggested_local_port(22).to_string()));
    }

    pub fn sync_ui(&self, ui: &MainWindow) {
        ui.set_active_tab(self.tab.index());
        ui.set_freshness_text(SharedString::from(self.freshness_text()));
        ui.set_busy(self.busy);
        if let Some((msg, color, _)) = &self.footer_message {
            ui.set_footer_message(SharedString::from(msg));
            ui.set_footer_message_color(*color);
        } else {
            ui.set_footer_message(SharedString::default());
        }

        self.sync_relay_tab(ui);
        self.sync_laptop_tab(ui);
        self.sync_setup_tab(ui);
    }

    fn sync_relay_tab(&self, ui: &MainWindow) {
        let gw = self.selected_gateway();
        let status = self.gateway_status.as_ref();
        let headline = relay_headline(status, gw);

        ui.set_relay_gateway_label(SharedString::from(
            gw.map(|g| g.name.as_str()).unwrap_or("No gateway"),
        ));
        ui.set_relay_headline_title(SharedString::from(&headline.title));
        ui.set_relay_headline_dim(SharedString::from(headline.dim.as_deref().unwrap_or("")));
        ui.set_relay_pc_address(SharedString::from(&self.local_ip_cache));

        let state_str = status.map(|s| s.state.as_str()).unwrap_or("Checking");
        let is_online = state_str == "Online";
        let is_off = state_str == "Unreachable";
        let is_auth_fail = state_str == "AuthFailed";
        let is_untrusted = state_str == "UntrustedHostKey";

        let (pc_link_color, pc_link_anim, laptop_icon_color, laptop_dimmed) = if is_online {
            (COLOR_GREEN, true, COLOR_GREEN, false)
        } else if is_off {
            (COLOR_ORANGE, true, COLOR_OFF, true)
        } else if is_auth_fail {
            (COLOR_PINK, false, COLOR_PINK, false)
        } else if is_untrusted {
            (COLOR_ORANGE, false, COLOR_ORANGE, false)
        } else {
            (COLOR_OFF, false, COLOR_OFF, true)
        };

        ui.set_relay_pc_link_color(pc_link_color);
        ui.set_relay_pc_link_animated(pc_link_anim);
        ui.set_relay_laptop_icon_color(laptop_icon_color);
        ui.set_relay_laptop_dimmed(laptop_dimmed);

        let laptop_name = status
            .and_then(|s| s.computer_name.as_deref())
            .or_else(|| gw.map(|g| g.name.as_str()))
            .unwrap_or("Laptop");
        ui.set_relay_laptop_name(SharedString::from(laptop_name));
        ui.set_relay_laptop_address(SharedString::from(
            gw.map(|g| g.host.as_str()).unwrap_or(""),
        ));

        // Right-side power + uptime
        if is_online {
            let on_battery = status.and_then(|s| s.on_ac_power) == Some(false);
            if on_battery {
                ui.set_relay_laptop_right_icon(SharedString::from(ICON_BATTERY));
                ui.set_relay_laptop_right_icon_color(COLOR_ORANGE);
            } else {
                ui.set_relay_laptop_right_icon(SharedString::from(ICON_PLUG));
                ui.set_relay_laptop_right_icon_color(COLOR_DIM);
            }
            if let Some(secs) = status.and_then(|s| s.uptime_seconds) {
                ui.set_relay_laptop_uptime(SharedString::from(format!(
                    "up {}",
                    format_uptime_spaced(secs)
                )));
            } else {
                ui.set_relay_laptop_uptime(SharedString::default());
            }
        } else {
            ui.set_relay_laptop_right_icon(SharedString::default());
            ui.set_relay_laptop_uptime(SharedString::default());
        }

        // Laptop attention / hints / battery / untrusted
        if is_online && status.and_then(|s| s.pending_restart) == Some(true) {
            ui.set_relay_laptop_attention(SharedString::from(
                "Windows wants to restart to finish an update",
            ));
            ui.set_relay_laptop_attention_color(COLOR_YELLOW);
        } else if is_auth_fail {
            ui.set_relay_laptop_attention(SharedString::from(
                "Key not accepted — run the bundle on the laptop",
            ));
            ui.set_relay_laptop_attention_color(COLOR_PINK);
        } else {
            ui.set_relay_laptop_attention(SharedString::default());
        }

        if is_off {
            ui.set_relay_laptop_hint(SharedString::from(
                "Turn on the laptop and connect the VPN.",
            ));
        } else {
            ui.set_relay_laptop_hint(SharedString::default());
        }

        let on_battery = is_online && status.and_then(|s| s.on_ac_power) == Some(false);
        ui.set_relay_laptop_show_battery_bar(on_battery);
        if on_battery {
            let pct = status.and_then(|s| s.battery_percent).unwrap_or(0) as f32;
            ui.set_relay_laptop_battery_fraction((pct / 100.0).clamp(0.0, 1.0));
            let label = match status.and_then(|s| s.battery_minutes_remaining) {
                Some(mins) => format!("{}% · {}", pct as u32, battery_remaining_text(mins)),
                None => format!("{}%", pct as u32),
            };
            ui.set_relay_laptop_battery_label(SharedString::from(label));
        }

        ui.set_relay_show_untrusted(is_untrusted);
        ui.set_relay_untrusted_fingerprint(SharedString::from(
            self.host_key_info
                .as_ref()
                .map(|i| i.fingerprint.as_str())
                .unwrap_or(""),
        ));

        // VPN row
        let has_vpn = gw.and_then(|g| g.vpn_adapter_pattern.as_ref()).is_some();
        ui.set_relay_show_vpn(has_vpn);
        let vpn_down = gw.is_some_and(|g| self.vpn_down(g));
        let vpn_alive = is_online && !vpn_down;

        ui.set_relay_vpn_link_color(if vpn_alive { COLOR_PURPLE } else { COLOR_OFF });
        ui.set_relay_vpn_link_animated(vpn_alive);
        ui.set_relay_vpn_pattern(SharedString::from(
            gw.and_then(|g| g.vpn_adapter_pattern.as_deref())
                .unwrap_or(""),
        ));
        if is_online && vpn_down {
            ui.set_relay_vpn_icon(SharedString::from(ICON_ALERT));
            ui.set_relay_vpn_icon_color(COLOR_ORANGE);
            ui.set_relay_vpn_tag(SharedString::from("down"));
            ui.set_relay_vpn_tag_color(COLOR_ORANGE);
            ui.set_relay_vpn_dimmed(false);
            ui.set_relay_vpn_attention(SharedString::from(
                "Connect the VPN on the laptop to reach services",
            ));
        } else if is_online {
            ui.set_relay_vpn_icon(SharedString::from(ICON_SHIELD));
            ui.set_relay_vpn_icon_color(COLOR_PURPLE);
            ui.set_relay_vpn_tag(SharedString::from("connected"));
            ui.set_relay_vpn_tag_color(COLOR_PURPLE);
            ui.set_relay_vpn_dimmed(false);
            ui.set_relay_vpn_attention(SharedString::default());
        } else {
            ui.set_relay_vpn_icon(SharedString::from(ICON_SHIELD));
            ui.set_relay_vpn_icon_color(COLOR_OFF);
            ui.set_relay_vpn_tag(SharedString::default());
            ui.set_relay_vpn_dimmed(true);
            ui.set_relay_vpn_attention(SharedString::default());
        }

        // Trunk + Services + Browser
        let link_up = is_online && !vpn_down;
        ui.set_relay_trunk_color(if link_up { COLOR_BLUE } else { COLOR_OFF });
        ui.set_relay_trunk_animated(link_up);
        ui.set_relay_has_browser(gw.and_then(|g| g.socks_port).is_some());

        let mut items = Vec::new();
        if let Some(gateway) = gw {
            for target in &gateway.targets {
                let unreachable = is_online && self.service_unreachable(&target.name);
                let tunnel_state = if self.demo.is_some() {
                    if self
                        .desired_tunnels
                        .get(&target.name)
                        .copied()
                        .unwrap_or(false)
                        && link_up
                        && !unreachable
                    {
                        TunnelState::Running
                    } else {
                        TunnelState::Off
                    }
                } else {
                    self.tunnels
                        .state(&TunnelKey::new(&gateway.name, &target.name))
                };
                let on = matches!(tunnel_state, TunnelState::Running | TunnelState::Starting);
                let failed_detail = match &tunnel_state {
                    TunnelState::Failed(msg) => msg.clone(),
                    _ => String::new(),
                };
                let (icon, icon_color, tag, tag_color) = if unreachable {
                    (
                        ICON_ALERT,
                        COLOR_PINK,
                        "the laptop cannot reach it".to_string(),
                        COLOR_PINK,
                    )
                } else if !link_up {
                    (ICON_SERVER, COLOR_OFF, service_tag(target.port), COLOR_DIM)
                } else {
                    (
                        ICON_SERVER,
                        COLOR_BLUE,
                        service_tag(target.port),
                        COLOR_BLUE,
                    )
                };
                items.push(RelayServiceItem {
                    id: SharedString::from(&target.name),
                    name: SharedString::from(&target.name),
                    tag: SharedString::from(tag),
                    tag_color,
                    subtitle: SharedString::from(format!("{}:{}", target.host, target.port)),
                    address: SharedString::from(
                        target
                            .local_port
                            .map(|p| format!("127.0.0.1:{p}"))
                            .unwrap_or_default(),
                    ),
                    icon: SharedString::from(icon),
                    icon_color,
                    switch_on: on,
                    switch_enabled: link_up && !unreachable && target.local_port.is_some(),
                    switch_color: COLOR_BLUE,
                    branch_animated: link_up && on,
                    branch_color: if link_up && on { COLOR_BLUE } else { COLOR_OFF },
                    dimmed: !link_up,
                    failed_detail: SharedString::from(failed_detail),
                });
            }

            if let Some(socks_port) = gateway.socks_port {
                let tunnel_state = if self.demo.is_some() {
                    if self
                        .desired_tunnels
                        .get("browser")
                        .copied()
                        .unwrap_or(false)
                        && link_up
                    {
                        TunnelState::Running
                    } else {
                        TunnelState::Off
                    }
                } else {
                    self.tunnels.state(&TunnelKey::browser(&gateway.name))
                };
                let on = matches!(tunnel_state, TunnelState::Running | TunnelState::Starting);
                let failed_detail = match &tunnel_state {
                    TunnelState::Failed(msg) => msg.clone(),
                    _ => String::new(),
                };
                items.push(RelayServiceItem {
                    id: SharedString::from("browser"),
                    name: SharedString::from("Browser"),
                    tag: SharedString::from("proxy"),
                    tag_color: if link_up { COLOR_BLUE } else { COLOR_DIM },
                    subtitle: SharedString::from("Sites open as if you were on the laptop"),
                    address: SharedString::from(format!("127.0.0.1:{socks_port}")),
                    icon: SharedString::from(ICON_GLOBE),
                    icon_color: if link_up { COLOR_BLUE } else { COLOR_OFF },
                    switch_on: on,
                    switch_enabled: link_up,
                    switch_color: COLOR_BLUE,
                    branch_animated: link_up && on,
                    branch_color: if link_up && on { COLOR_BLUE } else { COLOR_OFF },
                    dimmed: !link_up,
                    failed_detail: SharedString::from(failed_detail),
                });
            }
        }

        ui.set_relay_services(ModelRc::new(VecModel::from(items)));
        ui.set_relay_selected_index(self.relay_selected_index as i32);
    }

    fn sync_laptop_tab(&self, ui: &MainWindow) {
        let gw = self.selected_gateway();
        let status = self.gateway_status.as_ref();
        let headline = laptop_headline(status, gw);
        let online = status.is_some_and(|s| s.state == "Online");

        let computer = status
            .and_then(|s| s.computer_name.as_deref())
            .or_else(|| gw.map(|g| g.name.as_str()))
            .unwrap_or("Laptop");
        ui.set_laptop_computer_label(SharedString::from(computer));
        ui.set_laptop_headline_title(SharedString::from(&headline.title));
        ui.set_laptop_headline_dim(SharedString::from(headline.dim.as_deref().unwrap_or("")));
        ui.set_laptop_online(online);
        ui.set_laptop_shutdown_confirm(self.shutdown_confirm);

        let running = self.running_tunnel_count();
        let confirm_label = if running == 0 {
            "Shut down".to_string()
        } else if running == 1 {
            "Shut down and stop 1 service".to_string()
        } else {
            format!("Shut down and stop {running} services")
        };
        ui.set_laptop_shutdown_confirm_label(SharedString::from(confirm_label));

        let Some(st) = status.filter(|s| s.state == "Online") else {
            return;
        };

        // Gauges
        let tone_to_color = |t: GaugeTone| match t {
            GaugeTone::Green => COLOR_GREEN,
            GaugeTone::Orange => COLOR_ORANGE,
        };

        ui.set_laptop_gauge_temp(match st.temperature_celsius {
            Some(v) => GaugeData {
                icon: SharedString::from(ICON_THERMOMETER),
                label: SharedString::from("Temperature"),
                detail: SharedString::default(),
                value_text: SharedString::from(format!("{v:.0} °C")),
                fraction: (v as f32 / 100.0).clamp(0.0, 1.0),
                tone_color: tone_to_color(gauge_tone(GaugeKind::Temperature, v)),
                available: true,
            },
            None => GaugeData {
                icon: SharedString::from(ICON_THERMOMETER),
                label: SharedString::from("Temperature"),
                detail: SharedString::default(),
                value_text: SharedString::from("—"),
                fraction: 0.0,
                tone_color: COLOR_OFF,
                available: false,
            },
        });

        ui.set_laptop_gauge_cpu(match st.cpu_percent {
            Some(v) => GaugeData {
                icon: SharedString::from(ICON_CPU),
                label: SharedString::from("Processor"),
                detail: SharedString::default(),
                value_text: SharedString::from(format!("{v}%")),
                fraction: (v as f32 / 100.0).clamp(0.0, 1.0),
                tone_color: tone_to_color(gauge_tone(GaugeKind::Processor, f64::from(v))),
                available: true,
            },
            None => GaugeData {
                icon: SharedString::from(ICON_CPU),
                label: SharedString::from("Processor"),
                detail: SharedString::default(),
                value_text: SharedString::from("—"),
                fraction: 0.0,
                tone_color: COLOR_OFF,
                available: false,
            },
        });

        let mem_gauge = match (st.memory_total_bytes, st.memory_used_bytes) {
            (Some(total), Some(used)) if total > 0 => {
                let pct = (used as f64 / total as f64 * 100.0).clamp(0.0, 100.0);
                let used_gb = used as f64 / (1024.0 * 1024.0 * 1024.0);
                let total_gb = total as f64 / (1024.0 * 1024.0 * 1024.0);
                GaugeData {
                    icon: SharedString::from(ICON_MEMORY),
                    label: SharedString::from("Memory"),
                    detail: SharedString::from(format!("{used_gb:.1} of {total_gb:.0} GB")),
                    value_text: SharedString::from(format!("{pct:.0}%")),
                    fraction: (pct as f32 / 100.0).clamp(0.0, 1.0),
                    tone_color: tone_to_color(gauge_tone(GaugeKind::Memory, pct)),
                    available: true,
                }
            }
            _ => GaugeData {
                icon: SharedString::from(ICON_MEMORY),
                label: SharedString::from("Memory"),
                detail: SharedString::default(),
                value_text: SharedString::from("—"),
                fraction: 0.0,
                tone_color: COLOR_OFF,
                available: false,
            },
        };
        ui.set_laptop_gauge_mem(mem_gauge);

        let disk_gauge = match (disk_percent_used(st), st.disk_free_bytes) {
            (Some(pct), Some(free)) => {
                let free_gb = free as f64 / (1024.0 * 1024.0 * 1024.0);
                GaugeData {
                    icon: SharedString::from(ICON_HARD_DRIVE),
                    label: SharedString::from("Disk"),
                    detail: SharedString::from(format!("{free_gb:.0} GB free")),
                    value_text: SharedString::from(format!("{pct:.0}%")),
                    fraction: (pct as f32 / 100.0).clamp(0.0, 1.0),
                    tone_color: tone_to_color(gauge_tone(GaugeKind::Disk, pct)),
                    available: true,
                }
            }
            _ => GaugeData {
                icon: SharedString::from(ICON_HARD_DRIVE),
                label: SharedString::from("Disk"),
                detail: SharedString::default(),
                value_text: SharedString::from("—"),
                fraction: 0.0,
                tone_color: COLOR_OFF,
                available: false,
            },
        };
        ui.set_laptop_gauge_disk(disk_gauge);

        // Power subject block
        let on_battery = st.on_ac_power == Some(false);
        let power_state = if on_battery {
            match st.battery_percent {
                Some(p) => format!("On battery ({p}%)"),
                None => "On battery".to_string(),
            }
        } else {
            "Plugged in".to_string()
        };
        let sleep_fact = match st.sleep_on_ac_seconds {
            Some(0) => "Never sleeps".to_string(),
            Some(s) => format!("Sleeps after {} min on power", s / 60),
            None => String::new(),
        };
        let lid_fact = match st.lid_action_on_ac {
            Some(0) => "Closing the lid does nothing".to_string(),
            Some(_) => "Closing the lid sleeps the laptop".to_string(),
            None => String::new(),
        };
        let health_fact = st
            .battery_health_percent
            .map(|h| format!("Battery holds {h}% of its original charge"))
            .unwrap_or_default();
        ui.set_laptop_block_power(SubjectBlockData {
            icon: SharedString::from(if on_battery { ICON_BATTERY } else { ICON_PLUG }),
            icon_color: if on_battery {
                COLOR_ORANGE
            } else {
                COLOR_GREEN
            },
            label: SharedString::from("Power"),
            state_text: SharedString::from(power_state),
            state_secondary: SharedString::default(),
            attention_text: SharedString::from(if on_battery {
                st.battery_minutes_remaining
                    .map(battery_remaining_text)
                    .unwrap_or_default()
            } else {
                String::new()
            }),
            attention_color: COLOR_ORANGE,
            fact1: SharedString::from(sleep_fact),
            fact2: SharedString::from(lid_fact),
            fact3: SharedString::from(health_fact),
        });

        // Windows subject block
        let pending_restart = st.pending_restart == Some(true);
        let win_state = st
            .uptime_seconds
            .map(|s| format!("On for {}", format_uptime_spaced(s)))
            .unwrap_or_else(|| "Running".to_string());
        let boot_fact = st
            .last_boot_utc
            .as_deref()
            .and_then(|s| chrono::DateTime::parse_from_rfc3339(s).ok())
            .map(|dt| {
                let local = dt.with_timezone(&chrono::Local);
                format!("Started on {}", local.format("%A at %H:%M"))
            })
            .unwrap_or_default();
        ui.set_laptop_block_windows(SubjectBlockData {
            icon: SharedString::from(ICON_CLOCK),
            icon_color: if pending_restart {
                COLOR_YELLOW
            } else {
                COLOR_GREEN
            },
            label: SharedString::from("Windows"),
            state_text: SharedString::from(win_state),
            state_secondary: SharedString::default(),
            attention_text: SharedString::from(if pending_restart {
                "Wants to restart to finish an update"
            } else {
                ""
            }),
            attention_color: COLOR_YELLOW,
            fact1: SharedString::from(boot_fact),
            fact2: SharedString::default(),
            fact3: SharedString::default(),
        });

        // Network subject block
        let net_kind = st.network_kind.as_deref().unwrap_or("Connected");
        let wifi_pct = st
            .wifi_signal_percent
            .map(|p| format!("{p}%"))
            .unwrap_or_default();
        let delay_fact = st
            .connect_ms
            .map(|ms| format!("{ms} ms from this PC"))
            .unwrap_or_default();
        ui.set_laptop_block_network(SubjectBlockData {
            icon: SharedString::from(ICON_WIFI),
            icon_color: COLOR_PURPLE,
            label: SharedString::from("Network"),
            state_text: SharedString::from(net_kind),
            state_secondary: SharedString::from(wifi_pct),
            attention_text: SharedString::default(),
            attention_color: COLOR_ORANGE,
            fact1: SharedString::from(delay_fact),
            fact2: SharedString::default(),
            fact3: SharedString::default(),
        });

        // HopRelay subject block
        let sshd_running = st.sshd_running != Some(false);
        let sshd_fact = match st.sshd_automatic {
            Some(true) => "SSH service starts with Windows",
            Some(false) => "SSH service is set to manual start",
            None => "",
        };
        let fw_fact = match st.firewall_allowed_address.as_deref() {
            Some(addr) if !addr.is_empty() => "Firewall allows only this PC",
            _ => "",
        };
        ui.set_laptop_block_hoprelay(SubjectBlockData {
            icon: SharedString::from(ICON_SHIELD),
            icon_color: if sshd_running {
                COLOR_GREEN
            } else {
                COLOR_PINK
            },
            label: SharedString::from("HopRelay"),
            state_text: SharedString::from(if sshd_running { "Running" } else { "Stopped" }),
            state_secondary: SharedString::default(),
            attention_text: SharedString::from(if sshd_running {
                ""
            } else {
                "SSH service is stopped"
            }),
            attention_color: COLOR_PINK,
            fact1: SharedString::from(sshd_fact),
            fact2: SharedString::from(fw_fact),
            fact3: SharedString::default(),
        });
    }

    fn sync_setup_tab(&self, ui: &MainWindow) {
        let gw = self.selected_gateway();
        let key_path = gw
            .map(|g| g.identity_file.as_str())
            .unwrap_or(&self.paths.default_key_path);
        let key_done = self.key_done(key_path);
        let laptop_done = gw.is_some();
        let bundle_done = self.bundle_done();
        let services_done = gw.is_some_and(|g| !g.targets.is_empty());

        let steps_left = [!key_done, !laptop_done, !bundle_done, !services_done]
            .into_iter()
            .filter(|pending| *pending)
            .count();
        let headline = match steps_left {
            0 => "Ready".to_string(),
            1 => "1 step left".to_string(),
            n => format!("{n} steps left"),
        };
        ui.set_setup_gateway_label(SharedString::from(
            gw.map(|g| g.name.as_str()).unwrap_or("New gateway"),
        ));
        ui.set_setup_headline_title(SharedString::from(headline));
        ui.set_setup_selected_step(self.setup_selected_step.index() as i32);
        ui.set_setup_open_step(self.setup_open_step.map(|s| s.index() as i32).unwrap_or(-1));

        let key_name = std::path::Path::new(key_path)
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or(key_path);
        ui.set_setup_step_key(SetupStepSummary {
            title: SharedString::from("Key for this PC"),
            tag: SharedString::from(if key_done { "" } else { "missing" }),
            tag_color: COLOR_ORANGE,
            subtitle: SharedString::from(key_name),
            icon: SharedString::from(ICON_KEY),
            icon_color: if key_done { COLOR_GREEN } else { COLOR_ORANGE },
            done: key_done,
            rail_color: if key_done { COLOR_GREEN } else { COLOR_OFF },
        });

        let laptop_sub = gw
            .map(|g| {
                let mut parts = vec![g.host.clone(), format!("user {}", g.user)];
                if let Some(vpn) = &g.vpn_adapter_pattern {
                    parts.push(format!("VPN adapter {vpn}"));
                }
                parts.join(", ")
            })
            .unwrap_or_else(|| "Enter the laptop address, account and optional VPN".to_string());
        ui.set_setup_step_laptop(SetupStepSummary {
            title: SharedString::from("Laptop"),
            tag: SharedString::default(),
            tag_color: COLOR_ORANGE,
            subtitle: SharedString::from(laptop_sub),
            icon: SharedString::from(ICON_LAPTOP),
            icon_color: if laptop_done {
                COLOR_GREEN
            } else {
                COLOR_ORANGE
            },
            done: laptop_done,
            rail_color: if laptop_done { COLOR_GREEN } else { COLOR_OFF },
        });

        ui.set_setup_step_bundle(SetupStepSummary {
            title: SharedString::from("Laptop bundle"),
            tag: SharedString::from(if bundle_done { "" } else { "not run yet" }),
            tag_color: COLOR_ORANGE,
            subtitle: SharedString::from(
                "Create the zip, copy it to the laptop and run Setup-Gateway there.",
            ),
            icon: SharedString::from(ICON_PACKAGE),
            icon_color: if bundle_done {
                COLOR_GREEN
            } else {
                COLOR_ORANGE
            },
            done: bundle_done,
            rail_color: if bundle_done {
                COLOR_GREEN
            } else {
                COLOR_ORANGE
            },
        });

        let svc_sub = gw
            .map(|g| {
                if g.targets.is_empty() {
                    "Add targets behind the laptop's VPN.".to_string()
                } else {
                    g.targets
                        .iter()
                        .map(|t| t.name.as_str())
                        .collect::<Vec<_>>()
                        .join(", ")
                }
            })
            .unwrap_or_else(|| "Add targets behind the laptop's VPN.".to_string());
        ui.set_setup_step_services(SetupStepSummary {
            title: SharedString::from("Services"),
            tag: SharedString::default(),
            tag_color: COLOR_BLUE,
            subtitle: SharedString::from(svc_sub),
            icon: SharedString::from(ICON_SERVER),
            icon_color: COLOR_BLUE,
            done: services_done,
            rail_color: COLOR_OFF,
        });

        ui.set_setup_step_reset(SetupStepSummary {
            title: SharedString::from("Reset this PC"),
            tag: SharedString::default(),
            tag_color: COLOR_PINK,
            subtitle: SharedString::from("Removes the config and the files HopRelay created."),
            icon: SharedString::from(ICON_TRASH),
            icon_color: COLOR_PINK,
            done: false,
            rail_color: COLOR_OFF,
        });

        ui.set_form_key_exists(key_done);
        ui.set_form_alias_error(SharedString::from(&self.form_alias_error));
        ui.set_form_host_error(SharedString::from(&self.form_host_error));
        ui.set_form_port_error(SharedString::from(&self.form_port_error));
        ui.set_form_user_error(SharedString::from(&self.form_user_error));
        ui.set_form_socks_error(SharedString::from(&self.form_socks_error));
        ui.set_form_client_address_error(SharedString::from(&self.form_client_address_error));
        ui.set_editing_service_index(self.editing_service_index.map(|i| i as i32).unwrap_or(-1));
        ui.set_new_svc_error(SharedString::from(&self.new_svc_error));
        ui.set_form_reset_confirm(self.reset_confirm);

        let svc_rows: Vec<SetupServiceRow> = gw
            .map(|g| {
                g.targets
                    .iter()
                    .map(|t| SetupServiceRow {
                        name: SharedString::from(&t.name),
                        host: SharedString::from(&t.host),
                        port: SharedString::from(t.port.to_string()),
                        local_port: SharedString::from(
                            t.local_port.map(|p| p.to_string()).unwrap_or_default(),
                        ),
                        user: SharedString::from(t.user.as_deref().unwrap_or("")),
                        local_port_error: SharedString::default(),
                    })
                    .collect()
            })
            .unwrap_or_default();
        ui.set_form_services(ModelRc::new(VecModel::from(svc_rows)));
    }
}

pub fn wire_callbacks(ui: &MainWindow, state: &Rc<RefCell<AppState>>) {
    state.borrow_mut().populate_setup_forms(ui);

    // Tab switching
    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_switch_tab(move |idx| {
            let mut s = st.borrow_mut();
            s.switch_tab(Tab::from_index(idx));
            if let Some(win) = ui_weak.upgrade() {
                s.populate_setup_forms(&win);
                s.sync_ui(&win);
            }
        });
    }

    // Refresh
    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_refresh_clicked(move || {
            let mut s = st.borrow_mut();
            s.refresh_now();
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    // Relay selection & actions
    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_relay_select(move |idx| {
            let mut s = st.borrow_mut();
            let count = s.relay_service_ids().len();
            if count > 0 {
                s.relay_selected_index = (idx.max(0) as usize).min(count - 1);
            }
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_relay_move_selection(move |delta| {
            let mut s = st.borrow_mut();
            let count = s.relay_service_ids().len();
            if count > 0 {
                let next = (s.relay_selected_index as isize + delta as isize)
                    .rem_euclid(count as isize) as usize;
                s.relay_selected_index = next;
            }
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_relay_toggle(move |id| {
            let mut s = st.borrow_mut();
            s.toggle_service(id.as_str());
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_relay_toggle_selected(move || {
            let mut s = st.borrow_mut();
            let ids = s.relay_service_ids();
            if let Some(id) = ids.get(s.relay_selected_index).cloned() {
                s.toggle_service(&id);
            }
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_relay_copy_selected(move || {
            let mut s = st.borrow_mut();
            s.copy_selected_address();
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_relay_open_browser(move || {
            let mut s = st.borrow_mut();
            s.open_browser_through_proxy();
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_scan_host_key(move || {
            let mut s = st.borrow_mut();
            if let Some(gw) = s.selected_gateway_cloned() {
                s.start_command(Command::ScanHostKey {
                    host: gw.host,
                    port: gw.port,
                });
            }
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_trust_host_key(move || {
            let mut s = st.borrow_mut();
            if let Some(info) = s.host_key_info.as_ref() {
                let line = info.line.clone();
                s.start_command(Command::TrustHostKey { line });
            }
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    // Laptop shutdown
    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_request_shutdown(move || {
            let mut s = st.borrow_mut();
            s.shutdown_confirm = true;
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_cancel_shutdown(move || {
            let mut s = st.borrow_mut();
            s.shutdown_confirm = false;
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_confirm_shutdown(move || {
            let mut s = st.borrow_mut();
            let gw = s.selected_gateway().map(|g| g.name.clone());
            s.start_command(Command::ShutdownGateway { gateway: gw });
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    // Setup navigation & forms
    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_select(move |idx| {
            let mut s = st.borrow_mut();
            s.setup_selected_step = SetupStep::from_index(idx.max(0) as usize);
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_toggle(move |idx| {
            let mut s = st.borrow_mut();
            let step = SetupStep::from_index(idx.max(0) as usize);
            s.setup_selected_step = step;
            s.setup_open_step = if s.setup_open_step == Some(step) {
                None
            } else {
                Some(step)
            };
            if let Some(win) = ui_weak.upgrade() {
                s.populate_setup_forms(&win);
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_move_selection(move |delta| {
            let mut s = st.borrow_mut();
            let cur = s.setup_selected_step.index() as isize;
            let len = SetupStep::ALL.len() as isize;
            let next = (cur + delta as isize).rem_euclid(len) as usize;
            s.setup_selected_step = SetupStep::from_index(next);
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_open_add_service(move || {
            let mut s = st.borrow_mut();
            s.setup_selected_step = SetupStep::Services;
            s.setup_open_step = Some(SetupStep::Services);
            if let Some(win) = ui_weak.upgrade() {
                s.populate_setup_forms(&win);
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_generate_key(move || {
            let Some(win) = ui_weak.upgrade() else {
                return;
            };
            let mut s = st.borrow_mut();
            let key_path = win.get_form_key_path().to_string();
            let expanded = expand_home(&key_path, &s.user_home_dir());
            s.start_command(Command::GenerateKey(
                expanded.to_string_lossy().into_owned(),
            ));
            s.sync_ui(&win);
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_save_laptop(move || {
            let Some(win) = ui_weak.upgrade() else {
                return;
            };
            let mut s = st.borrow_mut();
            let alias = win.get_form_alias().trim().to_string();
            let host = win.get_form_host().trim().to_string();
            let port_str = win.get_form_port().trim().to_string();
            let user = win.get_form_user().trim().to_string();
            let vpn = win.get_form_vpn_pattern().trim().to_string();
            let socks_str = win.get_form_socks_port().trim().to_string();
            let key_path = win.get_form_key_path().trim().to_string();

            s.form_alias_error = if valid_alias(&alias) {
                String::new()
            } else {
                "lowercase letters, digits and hyphens".to_string()
            };
            s.form_host_error = if valid_host(&host) && !host.starts_with('-') {
                String::new()
            } else {
                "invalid host".to_string()
            };
            s.form_port_error = if port_str.parse::<u16>().ok().is_some_and(valid_port) {
                String::new()
            } else {
                "1-65535".to_string()
            };
            s.form_user_error = if valid_required_user(&user) && !user.starts_with('-') {
                String::new()
            } else {
                "invalid user".to_string()
            };
            s.form_socks_error = if socks_str.is_empty()
                || socks_str.parse::<u16>().ok().is_some_and(valid_socks_port)
            {
                String::new()
            } else {
                "1024-65535 or blank".to_string()
            };

            if s.form_alias_error.is_empty()
                && s.form_host_error.is_empty()
                && s.form_port_error.is_empty()
                && s.form_user_error.is_empty()
                && s.form_socks_error.is_empty()
            {
                let existing_targets = s
                    .selected_gateway()
                    .map(|g| g.targets.clone())
                    .unwrap_or_default();
                let gw = Gateway {
                    name: alias,
                    host,
                    port: port_str.parse().unwrap_or(22),
                    user,
                    identity_file: if key_path.is_empty() {
                        s.paths.default_key_path.clone()
                    } else {
                        key_path
                    },
                    socks_port: if socks_str.is_empty() {
                        None
                    } else {
                        socks_str.parse().ok()
                    },
                    vpn_adapter_pattern: if vpn.is_empty() { None } else { Some(vpn) },
                    targets: existing_targets,
                };
                let mut cfg = s.config.clone();
                if s.selected_gateway < cfg.gateways.len() {
                    cfg.gateways[s.selected_gateway] = gw;
                } else {
                    cfg.gateways.push(gw);
                    s.selected_gateway = cfg.gateways.len() - 1;
                }
                s.start_command(Command::SaveConfig(cfg));
            }
            s.sync_ui(&win);
        });
    }

    {
        let ui_weak = ui.as_weak();
        ui.on_setup_browse_bundle(move || {
            let Some(win) = ui_weak.upgrade() else {
                return;
            };
            if let Some(path) = rfd::FileDialog::new()
                .add_filter("Zip archive", &["zip"])
                .set_file_name("hoprelay-bundle.zip")
                .save_file()
            {
                win.set_form_bundle_output(SharedString::from(path.to_string_lossy().as_ref()));
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_create_bundle(move || {
            let Some(win) = ui_weak.upgrade() else {
                return;
            };
            let mut s = st.borrow_mut();
            let client_addr = win.get_form_client_address().trim().to_string();
            let output_path = win.get_form_bundle_output().trim().to_string();
            let keep_awake = win.get_form_keep_awake();
            if client_addr.parse::<std::net::Ipv4Addr>().is_err() {
                s.form_client_address_error = "enter a valid IPv4 address".to_string();
                s.sync_ui(&win);
                return;
            }
            s.form_client_address_error.clear();
            let gateway = s.selected_gateway().map(|g| g.name.clone());
            s.start_command(Command::CreateBundle {
                gateway,
                client_address: client_addr,
                output_path,
                keep_awake,
            });
            s.sync_ui(&win);
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_add_service(move || {
            let Some(win) = ui_weak.upgrade() else {
                return;
            };
            let mut s = st.borrow_mut();
            let name = win.get_new_svc_name().trim().to_string();
            let host = win.get_new_svc_host().trim().to_string();
            let port_str = win.get_new_svc_port().trim().to_string();
            let local_str = win.get_new_svc_local_port().trim().to_string();
            let user = win.get_new_svc_user().trim().to_string();

            if !valid_alias(&name) {
                s.new_svc_error = "name must use lowercase letters, digits and hyphens".to_string();
                s.sync_ui(&win);
                return;
            }
            if !valid_host(&host) || host.starts_with('-') {
                s.new_svc_error = "invalid remote host".to_string();
                s.sync_ui(&win);
                return;
            }
            if !port_str.parse::<u16>().ok().is_some_and(valid_port) {
                s.new_svc_error = "port must be 1-65535".to_string();
                s.sync_ui(&win);
                return;
            }
            if !valid_optional_user(&user) || user.starts_with('-') {
                s.new_svc_error = "invalid user".to_string();
                s.sync_ui(&win);
                return;
            }
            let editing_idx = s.editing_service_index;
            let selected_gw = s.selected_gateway;
            let used_ports: Vec<u16> = s
                .config
                .gateways
                .iter()
                .enumerate()
                .flat_map(|(gi, g)| {
                    g.socks_port.into_iter().chain(
                        g.targets
                            .iter()
                            .enumerate()
                            .filter(move |(ti, _)| !(gi == selected_gw && editing_idx == Some(*ti)))
                            .filter_map(|(_, t)| t.local_port),
                    )
                })
                .collect();
            if let Some(err) = local_port_error(&local_str, &used_ports) {
                s.new_svc_error = err.to_string();
                s.sync_ui(&win);
                return;
            }
            s.new_svc_error.clear();

            let target = Target {
                name,
                host,
                port: port_str.parse().unwrap_or(22),
                user: if user.is_empty() { None } else { Some(user) },
                identity_file: None,
                local_port: if local_str.is_empty() {
                    None
                } else {
                    local_str.parse().ok()
                },
            };
            let mut cfg = s.config.clone();
            if let Some(gw) = cfg.gateways.get_mut(s.selected_gateway) {
                if let Some(idx) = editing_idx.filter(|i| *i < gw.targets.len()) {
                    gw.targets[idx] = target;
                } else {
                    gw.targets.push(target);
                }
                s.editing_service_index = None;
                win.set_new_svc_name(SharedString::default());
                win.set_new_svc_host(SharedString::default());
                win.set_new_svc_port(SharedString::from("22"));
                win.set_new_svc_local_port(SharedString::from(
                    suggested_local_port(22).to_string(),
                ));
                win.set_new_svc_user(SharedString::default());
                s.start_command(Command::SaveConfig(cfg));
            } else {
                s.new_svc_error = "Save the laptop step first.".to_string();
            }
            s.sync_ui(&win);
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_edit_service(move |idx| {
            let Some(win) = ui_weak.upgrade() else {
                return;
            };
            let mut s = st.borrow_mut();
            let i = idx.max(0) as usize;
            let target_opt = s.selected_gateway().and_then(|g| g.targets.get(i)).cloned();
            if let Some(target) = target_opt {
                s.editing_service_index = Some(i);
                s.new_svc_error.clear();
                win.set_new_svc_name(SharedString::from(&target.name));
                win.set_new_svc_host(SharedString::from(&target.host));
                win.set_new_svc_port(SharedString::from(target.port.to_string()));
                win.set_new_svc_local_port(SharedString::from(
                    target.local_port.map(|p| p.to_string()).unwrap_or_default(),
                ));
                win.set_new_svc_user(SharedString::from(target.user.as_deref().unwrap_or("")));
            }
            s.sync_ui(&win);
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_cancel_edit_service(move || {
            let Some(win) = ui_weak.upgrade() else {
                return;
            };
            let mut s = st.borrow_mut();
            s.editing_service_index = None;
            s.new_svc_error.clear();
            win.set_new_svc_name(SharedString::default());
            win.set_new_svc_host(SharedString::default());
            win.set_new_svc_port(SharedString::from("22"));
            win.set_new_svc_local_port(SharedString::from(suggested_local_port(22).to_string()));
            win.set_new_svc_user(SharedString::default());
            s.sync_ui(&win);
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_remove_service(move |idx| {
            let Some(win) = ui_weak.upgrade() else {
                return;
            };
            let mut s = st.borrow_mut();
            let mut cfg = s.config.clone();
            if let Some(gw) = cfg.gateways.get_mut(s.selected_gateway) {
                let i = idx as usize;
                if i < gw.targets.len() {
                    gw.targets.remove(i);
                    if s.editing_service_index == Some(i) {
                        s.editing_service_index = None;
                    }
                    s.start_command(Command::SaveConfig(cfg));
                }
            }
            s.sync_ui(&win);
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_request_reset(move || {
            let mut s = st.borrow_mut();
            s.reset_confirm = true;
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_cancel_reset(move || {
            let mut s = st.borrow_mut();
            s.reset_confirm = false;
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_setup_confirm_reset(move || {
            let Some(win) = ui_weak.upgrade() else {
                return;
            };
            let mut s = st.borrow_mut();
            s.reset_remove_keys = win.get_form_reset_remove_keys();
            let remove_keys = s.reset_remove_keys;
            s.start_command(Command::Reset { remove_keys });
            s.sync_ui(&win);
        });
    }

    {
        let st = Rc::clone(state);
        let ui_weak = ui.as_weak();
        ui.on_escape_pressed(move || {
            let mut s = st.borrow_mut();
            s.shutdown_confirm = false;
            s.reset_confirm = false;
            s.editing_service_index = None;
            s.setup_open_step = None;
            if let Some(win) = ui_weak.upgrade() {
                s.sync_ui(&win);
            }
        });
    }
}

pub fn save_png_buffer(path: &str, width: u32, height: u32, rgba: &[u8]) -> Result<(), String> {
    let dest = PathBuf::from(path);
    if let Some(parent) = dest.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("Could not create screenshot directory: {e}"))?;
        }
    }
    let file = std::fs::File::create(&dest)
        .map_err(|e| format!("Could not create screenshot file: {e}"))?;
    let mut encoder = png::Encoder::new(file, width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let mut writer = encoder
        .write_header()
        .map_err(|e| format!("Could not write PNG header: {e}"))?;
    writer
        .write_image_data(rgba)
        .map_err(|e| format!("Could not write PNG data: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn poll_kind_is_detail_without_detail_data_or_on_laptop_tab() {
        assert_eq!(poll_kind(false, false), PollKind::Detail);
        assert_eq!(poll_kind(true, false), PollKind::Quick);
        assert_eq!(poll_kind(true, true), PollKind::Detail);
    }

    #[test]
    fn should_poll_now_covers_the_decision_table() {
        assert!(should_poll_now(true, false, false, true));
        assert!(!should_poll_now(false, false, false, true));
        assert!(!should_poll_now(true, true, false, true));
        assert!(!should_poll_now(true, false, true, true));
        assert!(!should_poll_now(true, false, false, false));
    }

    #[test]
    fn laptop_detail_poll_due_table() {
        let interval = Duration::from_secs(60);
        assert!(laptop_detail_poll_due(None, interval));
        assert!(!laptop_detail_poll_due(
            Some(Duration::from_secs(30)),
            interval
        ));
        assert!(laptop_detail_poll_due(
            Some(Duration::from_secs(60)),
            interval
        ));
    }

    #[test]
    fn close_action_hides_when_a_tray_is_present() {
        assert_eq!(close_action(true, true, false), CloseAction::HideToTray);
        assert_eq!(close_action(true, true, true), CloseAction::Proceed);
        assert_eq!(close_action(true, false, false), CloseAction::Proceed);
        assert_eq!(close_action(false, true, false), CloseAction::None);
    }

    #[test]
    fn palette_colors_match_design_tokens() {
        assert_eq!(COLOR_OFF.red(), 0x2A);
        assert_eq!(COLOR_MID.green(), 0x8B);
    }

    fn test_paths(dir: &tempfile::TempDir) -> AppPaths {
        AppPaths::from_values(None, None, None, Some(dir.path().to_string_lossy().into()))
    }

    fn target_with_port(name: &str, local_port: Option<u16>) -> Target {
        Target {
            name: name.to_string(),
            host: format!("{name}.example.com"),
            port: 22,
            user: None,
            identity_file: None,
            local_port,
        }
    }

    fn test_status(state: &str, vpn_adapters_up: Option<u32>) -> GatewayStatus {
        serde_json::from_value(serde_json::json!({
            "gateway": "hp-laptop",
            "state": state,
            "detail": null,
            "computerName": "HP-250-G9",
            "batteryPercent": 80,
            "onAcPower": true,
            "lastBootUtc": null,
            "uptimeSeconds": 3600,
            "vpnAdaptersUp": vpn_adapters_up,
            "temperatureCelsius": null,
            "temperatureDetail": null,
            "collectedAtUtc": null,
            "connectMs": 12,
            "services": []
        }))
        .unwrap()
    }

    fn state_with_script(
        dir: &tempfile::TempDir,
        targets: Vec<Target>,
        script_body: &str,
    ) -> AppState {
        let script_path = dir.path().join("fake-ssh.ps1");
        std::fs::write(&script_path, script_body).unwrap();
        let mut state = AppState::new(test_paths(dir), None, None);
        state.demo = None;
        state.config_exists = true;
        state.config = Config {
            schema_version: 1,
            gateways: vec![Gateway {
                name: "hp-laptop".to_string(),
                host: "192.0.2.11".to_string(),
                port: 22,
                user: "dev".to_string(),
                identity_file: "~/.ssh/hoprelay_ed25519".to_string(),
                socks_port: Some(1080),
                vpn_adapter_pattern: Some("Fortinet*".to_string()),
                targets,
            }],
        };
        state.tunnels = TunnelManager::with_program_args(
            "powershell.exe",
            vec![
                "-NoProfile".to_string(),
                "-ExecutionPolicy".to_string(),
                "Bypass".to_string(),
                "-File".to_string(),
                script_path.to_string_lossy().into_owned(),
            ],
        );
        state
    }

    #[test]
    fn online_status_starts_desired_tunnels() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(
            &dir,
            vec![target_with_port("bastion", Some(2222))],
            "while ($true) { Start-Sleep -Milliseconds 200 }\n",
        );
        state.desired_tunnels.insert("bastion".to_string(), true);
        state.gateway_status = Some(test_status("Online", Some(1)));
        state.poll_tunnels();
        assert_eq!(
            state.tunnels.state(&TunnelKey::new("hp-laptop", "bastion")),
            TunnelState::Starting
        );
    }

    #[test]
    fn unreachable_status_neither_stops_nor_starts_tunnels() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(
            &dir,
            vec![target_with_port("bastion", Some(2222))],
            "while ($true) { Start-Sleep -Milliseconds 200 }\n",
        );
        state.desired_tunnels.insert("bastion".to_string(), true);
        state.gateway_status = Some(test_status("Unreachable", None));
        state.poll_tunnels();
        assert_eq!(
            state.tunnels.state(&TunnelKey::new("hp-laptop", "bastion")),
            TunnelState::Off
        );
    }

    #[test]
    fn vpn_down_status_neither_stops_nor_starts_tunnels() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(
            &dir,
            vec![target_with_port("bastion", Some(2222))],
            "while ($true) { Start-Sleep -Milliseconds 200 }\n",
        );
        state.desired_tunnels.insert("bastion".to_string(), true);
        state.gateway_status = Some(test_status("Online", Some(0)));
        state.poll_tunnels();
        assert_eq!(
            state.tunnels.state(&TunnelKey::new("hp-laptop", "bastion")),
            TunnelState::Off
        );
    }

    #[test]
    fn target_without_local_port_is_never_started() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(
            &dir,
            vec![target_with_port("bastion", None)],
            "while ($true) { Start-Sleep -Milliseconds 200 }\n",
        );
        state.desired_tunnels.insert("bastion".to_string(), true);
        state.gateway_status = Some(test_status("Online", Some(1)));
        state.poll_tunnels();
        assert_eq!(
            state.tunnels.state(&TunnelKey::new("hp-laptop", "bastion")),
            TunnelState::Off
        );
    }

    #[test]
    fn switching_gateway_stops_tunnels() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(
            &dir,
            vec![target_with_port("bastion", Some(2222))],
            "while ($true) { Start-Sleep -Milliseconds 200 }\n",
        );
        let mut second = state.config.gateways[0].clone();
        second.name = "second-gw".to_string();
        state.config.gateways.push(second);
        state.desired_tunnels.insert("bastion".to_string(), true);
        state.gateway_status = Some(test_status("Online", Some(1)));
        state.poll_tunnels();
        assert_eq!(
            state.tunnels.state(&TunnelKey::new("hp-laptop", "bastion")),
            TunnelState::Starting
        );
        state.switch_gateway(1);
        assert_eq!(state.selected_gateway, 1);
        assert_eq!(
            state.tunnels.state(&TunnelKey::new("hp-laptop", "bastion")),
            TunnelState::Off
        );
    }

    #[test]
    fn toggle_after_failure_restarts_the_tunnel() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(
            &dir,
            vec![target_with_port("bastion", Some(2222))],
            "[Console]::Error.Write('boom'); exit 1\n",
        );
        state.gateway_status = Some(test_status("Online", Some(1)));
        state.toggle_service("bastion");
        let key = TunnelKey::new("hp-laptop", "bastion");
        for _ in 0..80 {
            state.poll_tunnels();
            if matches!(state.tunnels.state(&key), TunnelState::Failed(_)) {
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        assert!(matches!(state.tunnels.state(&key), TunnelState::Failed(_)));
        assert_eq!(state.desired_tunnels.get("bastion"), Some(&false));

        let wait_script = dir.path().join("wait.ps1");
        std::fs::write(
            &wait_script,
            "while ($true) { Start-Sleep -Milliseconds 200 }\n",
        )
        .unwrap();
        state.tunnels = TunnelManager::with_program_args(
            "powershell.exe",
            vec![
                "-NoProfile".to_string(),
                "-ExecutionPolicy".to_string(),
                "Bypass".to_string(),
                "-File".to_string(),
                wait_script.to_string_lossy().into_owned(),
            ],
        );
        state.toggle_service("bastion");
        assert_eq!(state.tunnels.state(&key), TunnelState::Starting);
    }

    #[test]
    fn polling_does_not_block_action_commands() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(&dir, vec![], "");
        state.polling = true;
        state.busy = false;
        assert!(!state.busy);
        state.apply_event(Event::StatusPolled {
            detail: false,
            result: Ok(Box::new(test_status("Online", Some(1)))),
        });
        assert!(!state.polling);
        assert!(!state.busy);
    }

    #[test]
    fn status_polled_clears_polling_but_not_busy() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(&dir, vec![], "");
        state.polling = true;
        state.busy = true;
        state.apply_event(Event::StatusPolled {
            detail: false,
            result: Ok(Box::new(test_status("Online", Some(1)))),
        });
        assert!(!state.polling);
        assert!(state.busy);
    }

    #[test]
    fn next_poll_is_scheduled_at_the_poll_interval() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(&dir, vec![], "");
        state.polling = true;
        let before = Instant::now();
        state.apply_event(Event::StatusPolled {
            detail: false,
            result: Ok(Box::new(test_status("Online", Some(1)))),
        });
        let next = state.next_poll_at.expect("a poll must be rescheduled");
        assert!(next >= before + STATUS_POLL_INTERVAL);
        assert!(next <= Instant::now() + STATUS_POLL_INTERVAL);
    }

    #[test]
    fn animation_stops_when_not_on_relay_tab() {
        let dir = tempfile::tempdir().unwrap();
        let mut state = state_with_script(&dir, vec![], "");
        state.gateway_status = Some(test_status("Online", Some(1)));
        state.tab = Tab::Relay;
        assert!(state.advance_animation().is_some());
        state.tab = Tab::Laptop;
        assert!(state.advance_animation().is_none());
        state.tab = Tab::Setup;
        assert!(state.advance_animation().is_none());
    }
}
