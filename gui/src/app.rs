use crate::keygen;
use crate::model::{
    format_uptime, valid_alias, valid_host, valid_optional_user, valid_port, valid_required_user,
    valid_socks_port, BundleResult, CheckResult, Config, Gateway, GatewayStatus, ResetItem, Target,
};
use crate::net;
use crate::paths::{expand_home, AppPaths};
use crate::worker::{Command, Event, HostKeyInfo, Worker};
use chrono::{DateTime, Local};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Tab {
    Dashboard,
    Setup,
    Bundle,
    Reset,
}

#[derive(Clone)]
struct TargetForm {
    name: String,
    host: String,
    user: String,
    port: String,
}

impl Default for TargetForm {
    fn default() -> Self {
        Self {
            name: String::new(),
            host: String::new(),
            user: String::new(),
            port: "22".to_string(),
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
                })
                .collect(),
        }
    }
}

pub struct HopRelayApp {
    paths: AppPaths,
    worker: Worker,
    tab: Tab,
    config: Option<Config>,
    config_exists: bool,
    selected_gateway: usize,
    form: SetupForm,
    form_gateway_index: Option<usize>,
    pending_save: Option<(Config, usize)>,
    busy: bool,
    busy_label: Option<String>,
    status_error: Option<String>,
    status_success: Option<String>,
    loaded_once: bool,
    gateway_status: Option<GatewayStatus>,
    status_updated_at: Option<Instant>,
    next_poll_at: Option<Instant>,
    diagnostics: Option<Vec<CheckResult>>,
    host_key: Option<HostKeyInfo>,
    bundle_client_address: String,
    bundle_keep_awake: bool,
    bundle_output_path: String,
    bundle_result: Option<BundleResult>,
    bundle_prefilled_gateway: Option<String>,
    reset_remove_keys: bool,
    reset_items: Option<Vec<ResetItem>>,
    reset_confirm: bool,
}

impl HopRelayApp {
    pub fn new(paths: AppPaths, worker: Worker) -> Self {
        let form = SetupForm::defaults(paths.default_key_path.clone());
        let mut app = Self {
            paths,
            worker,
            tab: Tab::Setup,
            config: None,
            config_exists: false,
            selected_gateway: 0,
            form,
            form_gateway_index: None,
            pending_save: None,
            busy: false,
            busy_label: None,
            status_error: None,
            status_success: None,
            loaded_once: false,
            gateway_status: None,
            status_updated_at: None,
            next_poll_at: None,
            diagnostics: None,
            host_key: None,
            bundle_client_address: String::new(),
            bundle_keep_awake: true,
            bundle_output_path: String::new(),
            bundle_result: None,
            bundle_prefilled_gateway: None,
            reset_remove_keys: false,
            reset_items: None,
            reset_confirm: false,
        };
        app.start_command(Command::LoadConfig, "Loading configuration");
        app
    }

    fn start_command(&mut self, command: Command, label: &str) {
        if self.busy {
            return;
        }
        match self.worker.send(command) {
            Ok(()) => {
                self.busy = true;
                self.busy_label = Some(label.to_string());
            }
            Err(error) => self.set_error(error),
        }
    }

    fn set_error(&mut self, error: String) {
        self.status_error = Some(error);
        self.status_success = None;
    }

    fn set_success(&mut self, message: String) {
        self.status_success = Some(message);
        self.status_error = None;
    }

    fn finish_busy(&mut self) {
        self.busy = false;
        self.busy_label = None;
    }

    fn handle_events(&mut self) {
        while let Some(event) = self.worker.try_recv() {
            self.finish_busy();
            match event {
                Event::ConfigLoaded(result) => self.on_config_loaded(result),
                Event::ConfigSaved(result) => self.on_config_saved(result),
                Event::KeyGenerated(result) => match result {
                    Ok(()) => self.set_success("Key pair generated.".to_string()),
                    Err(error) => self.set_error(error),
                },
                Event::BundleCreated(result) => match result {
                    Ok(bundle) => {
                        self.set_success(format!("Bundle created at {}", bundle.path));
                        self.bundle_result = Some(bundle);
                    }
                    Err(error) => self.set_error(error),
                },
                Event::StatusPolled(result) => match result {
                    Ok(status) => {
                        self.status_updated_at = Some(Instant::now());
                        self.next_poll_at = Some(Instant::now() + Duration::from_secs(15));
                        self.gateway_status = Some(status);
                    }
                    Err(error) => {
                        self.next_poll_at = Some(Instant::now() + Duration::from_secs(15));
                        self.set_error(error);
                    }
                },
                Event::DiagnosticsRun(result) => match result {
                    Ok(results) => {
                        self.diagnostics = Some(results);
                        self.set_success("Diagnostics finished.".to_string());
                    }
                    Err(error) => self.set_error(error),
                },
                Event::HostKeyScanned(result) => match result {
                    Ok(info) => {
                        self.host_key = Some(info);
                        self.set_success("Host key fingerprint received.".to_string());
                    }
                    Err(error) => self.set_error(error),
                },
                Event::HostKeyTrusted(result) => match result {
                    Ok(()) => {
                        self.host_key = None;
                        self.set_success(
                            "Laptop trusted. Checking the connection again.".to_string(),
                        );
                        let gateway = self.selected_gateway().map(|gateway| gateway.name.clone());
                        self.start_command(
                            Command::PollStatus { gateway },
                            "Refreshing gateway status",
                        );
                    }
                    Err(error) => self.set_error(error),
                },
                Event::ResetPreviewed(result) => match result {
                    Ok(items) => {
                        self.reset_items = Some(items);
                        self.set_success("Reset preview ready.".to_string());
                    }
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
                        self.next_poll_at = None;
                        self.tab = Tab::Setup;
                        self.reset_confirm = false;
                        self.set_success(
                            "This PC was reset. Start setup again when ready.".to_string(),
                        );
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
                        self.tab = Tab::Dashboard;
                    }
                    self.next_poll_at = Some(Instant::now());
                    self.set_success("Configuration loaded.".to_string());
                } else {
                    self.form = SetupForm::defaults(self.paths.default_key_path.clone());
                    self.form_gateway_index = None;
                    if !self.loaded_once {
                        self.tab = Tab::Setup;
                    }
                    self.set_success(
                        "No configuration yet. Fill in Setup to get started.".to_string(),
                    );
                }
                self.loaded_once = true;
            }
            Err(error) => self.set_error(error),
        }
    }

    fn on_config_saved(&mut self, result: Result<Vec<String>, String>) {
        match result {
            Ok(files) => {
                if let Some((config, edited_index)) = self.pending_save.take() {
                    self.config = Some(config);
                    self.config_exists = true;
                    self.selected_gateway = edited_index;
                    self.prepare_bundle_fields(true);
                    self.next_poll_at = Some(Instant::now());
                }
                self.tab = Tab::Bundle;
                self.set_success(format!(
                    "Configuration saved; {} ssh include file(s) generated.",
                    files.len()
                ));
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
        self.bundle_client_address = net::local_ipv4_towards(&gateway.host, gateway.port)
            .map(|ip| ip.to_string())
            .unwrap_or_default();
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

    fn maybe_poll(&mut self, ctx: &egui::Context) {
        if !self.config_exists || self.busy {
            ctx.request_repaint_after(Duration::from_secs(1));
            return;
        }
        let Some(next) = self.next_poll_at else {
            return;
        };
        if Instant::now() >= next {
            let gateway = self.selected_gateway().map(|gateway| gateway.name.clone());
            self.start_command(Command::PollStatus { gateway }, "Refreshing gateway status");
        }
        ctx.request_repaint_after(Duration::from_secs(1));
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
            .map(|(index, target)| Target {
                name: target.name.trim().to_string(),
                host: target.host.trim().to_string(),
                port: target.port.parse().unwrap_or(22),
                user: non_empty_string(&target.user),
                identity_file: existing_gateway
                    .and_then(|gateway| {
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
                    })
                    .and_then(|target| target.identity_file.clone()),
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
            && self.form.targets.iter().all(|target| {
                valid_alias(target.name.trim())
                    && valid_host(target.host.trim())
                    && valid_optional_user(target.user.trim())
                    && target.port.parse::<u16>().ok().is_some_and(valid_port)
            })
    }

    fn render_top_bar(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.heading("HopRelay");
            ui.separator();
            if self
                .config
                .as_ref()
                .is_some_and(|config| config.gateways.len() > 1)
            {
                let mut selected = self.selected_gateway;
                let names: Vec<String> = self
                    .config
                    .as_ref()
                    .map(|config| {
                        config
                            .gateways
                            .iter()
                            .map(|gateway| gateway.name.clone())
                            .collect()
                    })
                    .unwrap_or_default();
                egui::ComboBox::from_id_salt("gateway-selector")
                    .selected_text(names.get(selected).cloned().unwrap_or_default())
                    .show_ui(ui, |ui| {
                        for (index, name) in names.iter().enumerate() {
                            ui.selectable_value(&mut selected, index, name);
                        }
                    });
                if selected != self.selected_gateway {
                    self.selected_gateway = selected;
                    self.load_selected_gateway_into_form();
                    self.prepare_bundle_fields(true);
                    self.gateway_status = None;
                    self.host_key = None;
                    self.diagnostics = None;
                    self.next_poll_at = Some(Instant::now());
                }
            }
            ui.separator();
            for (tab, label) in [
                (Tab::Dashboard, "Dashboard"),
                (Tab::Setup, "Setup"),
                (Tab::Bundle, "Laptop bundle"),
                (Tab::Reset, "Reset"),
            ] {
                if ui.selectable_label(self.tab == tab, label).clicked() {
                    self.tab = tab;
                }
            }
            if self.busy {
                ui.separator();
                ui.spinner();
                ui.label(
                    self.busy_label
                        .clone()
                        .unwrap_or_else(|| "Working".to_string()),
                );
            }
        });
    }

    fn render_bottom_status(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            if let Some(error) = &self.status_error {
                ui.colored_label(egui::Color32::LIGHT_RED, "Error:");
                ui.add(egui::Label::new(error).selectable(true));
            } else if let Some(success) = &self.status_success {
                ui.add(egui::Label::new(success).selectable(true));
            } else {
                ui.label("Ready");
            }
        });
    }

    fn render_setup(&mut self, ui: &mut egui::Ui) {
        if !self.config_exists {
            ui.label("Setup has three steps: fill in this form, create the laptop bundle, then run that bundle on the laptop. After that the Dashboard will guide you through trusting the laptop and connecting.");
            ui.add_space(8.0);
        }
        egui::ScrollArea::vertical().show(ui, |ui| {
            egui::Grid::new("setup-grid")
                .num_columns(3)
                .spacing([12.0, 6.0])
                .show(ui, |ui| {
                    ui.label("Alias");
                    ui.text_edit_singleline(&mut self.form.alias);
                    validation_label(ui, alias_error(&self.form.alias));
                    ui.end_row();

                    ui.label("Laptop address");
                    ui.text_edit_singleline(&mut self.form.host);
                    validation_label(ui, host_error(&self.form.host));
                    ui.end_row();

                    ui.label("Laptop user");
                    ui.text_edit_singleline(&mut self.form.user);
                    validation_label(ui, user_error(&self.form.user));
                    ui.end_row();
                    ui.label("");
                    ui.small("run whoami on the laptop, e.g. DOMAIN\\user");
                    ui.label("");
                    ui.end_row();

                    ui.label("Private key path");
                    ui.text_edit_singleline(&mut self.form.key_path);
                    validation_label(ui, key_path_error(&self.form.key_path));
                    ui.end_row();
                });

            let key_exists = keygen::key_exists(&self.expanded_key_path());
            ui.horizontal(|ui| {
                if key_exists {
                    ui.colored_label(egui::Color32::LIGHT_GREEN, "Private key found");
                } else {
                    ui.colored_label(egui::Color32::YELLOW, "Private key missing");
                    if ui
                        .add_enabled(!self.busy, egui::Button::new("Generate key"))
                        .clicked()
                    {
                        let path = self.expanded_key_path().to_string_lossy().into_owned();
                        self.start_command(Command::GenerateKey(path), "Generating key pair");
                    }
                    ui.small("created without a passphrase");
                }
            });
            ui.add_space(8.0);
            ui.checkbox(&mut self.form.proxy_enabled, "Browser proxy (SOCKS)");
            ui.horizontal(|ui| {
                ui.label("Port");
                ui.add_enabled(
                    self.form.proxy_enabled,
                    egui::TextEdit::singleline(&mut self.form.proxy_port).desired_width(70.0),
                );
                if self.form.proxy_enabled {
                    validation_label(ui, socks_port_error(&self.form.proxy_port));
                }
            });
            ui.horizontal(|ui| {
                ui.label("VPN adapter pattern");
                ui.text_edit_singleline(&mut self.form.vpn_pattern);
                ui.small("optional, e.g. Fortinet*");
            });
            ui.add_space(8.0);
            ui.separator();
            ui.label("Targets");
            let mut remove_index = None;
            for (index, target) in self.form.targets.iter_mut().enumerate() {
                ui.horizontal(|ui| {
                    ui.label("alias");
                    ui.text_edit_singleline(&mut target.name);
                    ui.label("host");
                    ui.text_edit_singleline(&mut target.host);
                    ui.label("user");
                    ui.text_edit_singleline(&mut target.user);
                    ui.label("port");
                    ui.add(egui::TextEdit::singleline(&mut target.port).desired_width(55.0));
                    if ui.button("Remove").clicked() {
                        remove_index = Some(index);
                    }
                });
                ui.horizontal(|ui| {
                    validation_label(ui, target_error(target));
                });
            }
            if let Some(index) = remove_index {
                self.form.targets.remove(index);
            }
            if ui.button("Add target").clicked() {
                self.form.targets.push(TargetForm::default());
            }
            ui.add_space(12.0);
            let valid = self.form_is_valid();
            if ui
                .add_enabled(valid && !self.busy, egui::Button::new("Save"))
                .clicked()
            {
                self.save_form();
            }
            if !valid {
                ui.small("Fix the validation messages above to enable Save.");
            }
        });
    }

    fn render_bundle(&mut self, ui: &mut egui::Ui) {
        let Some(gateway) = self.selected_gateway_cloned() else {
            ui.label("Save a gateway configuration first.");
            return;
        };
        self.prepare_bundle_fields(false);
        egui::ScrollArea::vertical().show(ui, |ui| {
            ui.label(format!("Bundle for gateway '{}'.", gateway.name));
            ui.add_space(6.0);
            ui.horizontal(|ui| {
                ui.label("This PC's address");
                ui.text_edit_singleline(&mut self.bundle_client_address);
                if ui.button("Detect").clicked() {
                    self.bundle_client_address =
                        net::local_ipv4_towards(&gateway.host, gateway.port)
                            .map(|ip| ip.to_string())
                            .unwrap_or_default();
                }
            });
            ui.checkbox(
                &mut self.bundle_keep_awake,
                "Keep the laptop awake while plugged in",
            );
            ui.horizontal(|ui| {
                ui.label("Output path");
                ui.add(
                    egui::TextEdit::singleline(&mut self.bundle_output_path).desired_width(420.0),
                );
                if ui.button("Browse...").clicked() {
                    if let Some(path) = rfd::FileDialog::new()
                        .add_filter("Zip archive", &["zip"])
                        .set_file_name(format!("hoprelay-gateway-{}.zip", gateway.name))
                        .save_file()
                    {
                        self.bundle_output_path = path.to_string_lossy().into_owned();
                    }
                }
            });
            let public_key_path = self.public_key_path_for(&gateway.identity_file);
            let public_key_exists = public_key_path.is_file();
            if public_key_exists {
                ui.colored_label(egui::Color32::LIGHT_GREEN, "Public key found");
            } else {
                ui.colored_label(
                    egui::Color32::YELLOW,
                    format!(
                        "Public key missing at {}; generate the key in Setup first.",
                        public_key_path.display()
                    ),
                );
            }
            let enabled =
                public_key_exists && !self.bundle_client_address.trim().is_empty() && !self.busy;
            if ui
                .add_enabled(enabled, egui::Button::new("Create bundle"))
                .clicked()
            {
                self.bundle_result = None;
                self.start_command(
                    Command::CreateBundle {
                        gateway: Some(gateway.name.clone()),
                        client_address: self.bundle_client_address.trim().to_string(),
                        output_path: self.bundle_output_path.trim().to_string(),
                        keep_awake: self.bundle_keep_awake,
                    },
                    "Creating laptop bundle",
                );
            }
            if !enabled && !public_key_exists {
                ui.small("Create bundle is disabled because the public key is missing.");
            }
            if let Some(bundle) = &self.bundle_result {
                ui.add_space(10.0);
                ui.separator();
                ui.label(format!("Created: {}", bundle.path));
                ui.label(format!(
                    "Gateway: {} | allowed client: {} | keep awake: {}",
                    bundle.gateway, bundle.allowed_client_address, bundle.keep_awake
                ));
                if ui.button("Open folder").clicked() {
                    let _ = std::process::Command::new("explorer.exe")
                        .arg(format!("/select,{}", bundle.path))
                        .spawn();
                }
                ui.add_space(6.0);
                ui.label("Next steps:");
                ui.label("1. Copy the zip file to the laptop.");
                ui.label("2. Extract it on the laptop.");
                ui.label("3. Double-click Setup-Gateway.cmd and accept the elevation prompt.");
                ui.label("4. Note the host key fingerprint it prints.");
                ui.label("5. Come back to the Dashboard.");
                ui.label("To undo on the laptop: run Undo-Gateway.cmd.");
            }
        });
    }

    fn render_dashboard(&mut self, ui: &mut egui::Ui) {
        let Some(gateway) = self.selected_gateway_cloned() else {
            ui.label("No gateway is configured yet. Open Setup to create one.");
            return;
        };
        egui::ScrollArea::vertical().show(ui, |ui| {
            ui.horizontal(|ui| {
                if ui
                    .add_enabled(!self.busy, egui::Button::new("Refresh now"))
                    .clicked()
                {
                    self.start_command(
                        Command::PollStatus {
                            gateway: Some(gateway.name.clone()),
                        },
                        "Refreshing gateway status",
                    );
                }
                if let Some(updated) = self.status_updated_at {
                    let mut text = format!("updated {}s ago", updated.elapsed().as_secs());
                    if let Some(collected) = self
                        .gateway_status
                        .as_ref()
                        .and_then(|status| status.collected_at_utc.as_ref())
                    {
                        text.push_str(&format!(" (engine collected at {collected})"));
                    }
                    ui.small(text);
                }
                if ui
                    .add_enabled(!self.busy, egui::Button::new("Run diagnostics"))
                    .clicked()
                {
                    self.start_command(
                        Command::RunDiagnostics {
                            gateway: Some(gateway.name.clone()),
                        },
                        "Running diagnostics",
                    );
                }
            });
            ui.add_space(8.0);
            if let Some(status) = &self.gateway_status {
                ui.small(format!("Gateway: {}", status.gateway));
                match status.state.as_str() {
                    "Unreachable" => {
                        ui.heading("Waiting for the laptop...");
                        ui.label(format!(
                            "Trying {}",
                            status
                                .detail
                                .clone()
                                .unwrap_or_else(|| format!("{}:{}", gateway.host, gateway.port))
                        ));
                    }
                    "UntrustedHostKey" => self.render_untrusted(ui, &gateway),
                    "AuthFailed" => {
                        ui.heading("The laptop does not accept this PC's key yet.");
                        ui.label("Run the bundle on the laptop.");
                        if let Some(detail) = &status.detail {
                            ui.add(egui::Label::new(detail).selectable(true));
                        }
                    }
                    "Error" => {
                        ui.heading("Could not read laptop status");
                        if let Some(detail) = &status.detail {
                            ui.add(egui::Label::new(detail).selectable(true));
                        }
                    }
                    "Online" => render_online_status(ui, status, &gateway),
                    other => {
                        ui.label(format!("Unknown gateway state: {other}"));
                    }
                }
            } else {
                ui.label("No status yet.");
            }
            ui.add_space(12.0);
            ui.separator();
            render_connect_section(ui, &gateway);
            if let Some(results) = &self.diagnostics {
                ui.add_space(12.0);
                ui.separator();
                ui.label("Diagnostics");
                egui::Grid::new("diagnostics-grid")
                    .num_columns(5)
                    .striped(true)
                    .spacing([12.0, 5.0])
                    .show(ui, |ui| {
                        ui.strong("Check");
                        ui.strong("Target");
                        ui.strong("Status");
                        ui.strong("Detail");
                        ui.strong("Likely cause");
                        ui.end_row();
                        for result in results {
                            ui.label(&result.check)
                                .on_hover_text(format!("Gateway: {}", result.gateway));
                            ui.label(result.target.clone().unwrap_or_default());
                            ui.label(&result.status);
                            ui.add(
                                egui::Label::new(result.detail.clone().unwrap_or_default())
                                    .selectable(true),
                            );
                            ui.add(
                                egui::Label::new(result.likely_cause.clone().unwrap_or_default())
                                    .selectable(true),
                            );
                            ui.end_row();
                        }
                    });
            }
        });
    }

    fn render_untrusted(&mut self, ui: &mut egui::Ui, gateway: &Gateway) {
        ui.heading("Laptop found. Confirm its identity.");
        if ui
            .add_enabled(!self.busy, egui::Button::new("Show fingerprint"))
            .clicked()
        {
            self.start_command(
                Command::ScanHostKey {
                    host: gateway.host.clone(),
                    port: gateway.port,
                },
                "Scanning laptop host key",
            );
        }
        if let Some(info) = &self.host_key {
            ui.add_space(6.0);
            ui.label("SHA256 fingerprint:");
            ui.add(egui::Label::new(&info.fingerprint).selectable(true));
            ui.label("It must match the fingerprint printed by Setup-Gateway on the laptop.");
            let line = info.line.clone();
            ui.horizontal(|ui| {
                if ui
                    .add_enabled(!self.busy, egui::Button::new("Trust this laptop"))
                    .clicked()
                {
                    self.start_command(Command::TrustHostKey { line }, "Trusting laptop host key");
                }
                if ui.button("Cancel").clicked() {
                    self.host_key = None;
                }
            });
        }
    }

    fn render_reset(&mut self, ui: &mut egui::Ui) {
        egui::ScrollArea::vertical().show(ui, |ui| {
            ui.label("Reset removes HopRelay's generated ssh include files and this PC's HopRelay configuration. Optionally it also deletes the generated key pair.");
            ui.label("This does not change the laptop. To undo there, run Undo-Gateway.cmd from the bundle. It also leaves ~/.ssh/config and known_hosts untouched.");
            ui.add_space(8.0);
            ui.checkbox(&mut self.reset_remove_keys, "Also delete the key pair");
            ui.horizontal(|ui| {
                if ui.add_enabled(!self.busy, egui::Button::new("Preview")).clicked() {
                    self.start_command(Command::PreviewReset { remove_keys: self.reset_remove_keys }, "Previewing reset");
                }
                if !self.reset_confirm {
                    if ui.add_enabled(!self.busy, egui::Button::new("Reset this PC")).clicked() {
                        self.reset_confirm = true;
                    }
                } else if ui.add_enabled(!self.busy, egui::Button::new("Click again to confirm reset")).clicked() {
                    self.start_command(Command::Reset { remove_keys: self.reset_remove_keys }, "Resetting this PC");
                }
            });
            if self.reset_confirm {
                ui.colored_label(egui::Color32::YELLOW, "Click the reset button again to confirm.");
            }
            if let Some(items) = &self.reset_items {
                ui.add_space(10.0);
                egui::Grid::new("reset-grid").num_columns(4).striped(true).spacing([12.0, 5.0]).show(ui, |ui| {
                    ui.strong("Path");
                    ui.strong("Kind");
                    ui.strong("Status");
                    ui.strong("Detail");
                    ui.end_row();
                    for item in items {
                        ui.add(egui::Label::new(&item.path).selectable(true));
                        ui.label(&item.kind);
                        ui.label(&item.status);
                        ui.label(item.detail.clone().unwrap_or_default());
                        ui.end_row();
                    }
                });
            }
        });
    }
}

impl eframe::App for HopRelayApp {
    fn logic(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.handle_events();
        self.maybe_poll(ctx);
    }

    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        egui::Panel::top("top-bar").show(ui, |ui| self.render_top_bar(ui));
        egui::Panel::bottom("status-line").show(ui, |ui| self.render_bottom_status(ui));
        egui::CentralPanel::default().show(ui, |ui| match self.tab {
            Tab::Dashboard => self.render_dashboard(ui),
            Tab::Setup => self.render_setup(ui),
            Tab::Bundle => self.render_bundle(ui),
            Tab::Reset => self.render_reset(ui),
        });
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

fn validation_label(ui: &mut egui::Ui, error: Option<&'static str>) {
    if let Some(error) = error {
        ui.colored_label(egui::Color32::LIGHT_RED, error);
    } else {
        ui.label("");
    }
}

fn alias_error(value: &str) -> Option<&'static str> {
    if valid_alias(value.trim()) {
        None
    } else {
        Some("lowercase letters, digits and hyphens; start with a letter or digit")
    }
}

fn host_error(value: &str) -> Option<&'static str> {
    if valid_host(value.trim()) {
        None
    } else {
        Some("required, without whitespace")
    }
}

fn user_error(value: &str) -> Option<&'static str> {
    if valid_required_user(value.trim()) {
        None
    } else {
        Some("required, without whitespace")
    }
}

fn key_path_error(value: &str) -> Option<&'static str> {
    if value.trim().is_empty() {
        Some("required")
    } else {
        None
    }
}

fn socks_port_error(value: &str) -> Option<&'static str> {
    match value.parse::<u16>() {
        Ok(port) if valid_socks_port(port) => None,
        _ => Some("port must be 1024-65535"),
    }
}

fn target_error(target: &TargetForm) -> Option<&'static str> {
    if !valid_alias(target.name.trim()) {
        return Some("target alias is invalid");
    }
    if !valid_host(target.host.trim()) {
        return Some("target host is invalid");
    }
    if !valid_optional_user(target.user.trim()) {
        return Some("target user cannot contain whitespace");
    }
    match target.port.parse::<u16>() {
        Ok(port) if valid_port(port) => None,
        _ => Some("target port must be 1-65535"),
    }
}

fn render_online_status(ui: &mut egui::Ui, status: &GatewayStatus, gateway: &Gateway) {
    ui.heading(format!(
        "Online: {}",
        status
            .computer_name
            .clone()
            .unwrap_or_else(|| gateway.host.clone())
    ));
    match status.battery_percent {
        Some(percent) => {
            let power = match status.on_ac_power {
                Some(true) => "charging/plugged in",
                Some(false) => "on battery",
                None => "power source unknown",
            };
            ui.label(format!("Battery: {percent}% ({power})"));
        }
        None => {
            ui.label("Battery: no battery data");
        }
    }
    if let Some(seconds) = status.uptime_seconds {
        ui.label(format!("Uptime: {}", format_uptime(seconds)));
    }
    if let Some(last_boot) = &status.last_boot_utc {
        ui.label(format!("Last boot: {}", format_last_boot_local(last_boot)));
    }
    if gateway.vpn_adapter_pattern.is_none() {
        ui.label("VPN: not monitored");
    } else {
        match status.vpn_adapters_up.unwrap_or(0) {
            0 => {
                ui.label("VPN: disconnected");
            }
            count => {
                ui.label(format!("VPN: connected ({count} adapter(s) up)"));
            }
        }
    }
    match status.temperature_celsius {
        Some(temperature) => {
            ui.label(format!("Temperature: {temperature:.1} C"));
        }
        None => {
            let label = ui.label("Temperature: not available");
            if let Some(detail) = &status.temperature_detail {
                label.on_hover_text(detail);
            }
        }
    }
}

fn format_last_boot_local(value: &str) -> String {
    DateTime::parse_from_rfc3339(value)
        .map(|time| {
            time.with_timezone(&Local)
                .format("%Y-%m-%d %H:%M:%S")
                .to_string()
        })
        .unwrap_or_else(|_| value.to_string())
}

fn render_connect_section(ui: &mut egui::Ui, gateway: &Gateway) {
    ui.label("Connect");
    for target in &gateway.targets {
        ui.horizontal(|ui| {
            ui.label(&target.name);
            copy_button(ui, &format!("ssh {}", target.name));
            copy_button(ui, &format!("sftp {}", target.name));
        });
    }
    if let Some(port) = gateway.socks_port {
        ui.horizontal(|ui| {
            ui.label("SOCKS tunnel");
            copy_button(ui, &format!("ssh -N {}-socks", gateway.name));
        });
        let chrome = format!(
            "& \"C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe\" --proxy-server=\"socks5://127.0.0.1:{port}\" --user-data-dir=\"$env:TEMP\\hoprelay-chrome\""
        );
        ui.horizontal(|ui| {
            ui.label("Chrome through SOCKS");
            copy_button(ui, &chrome);
        });
    }
    ui.horizontal(|ui| {
        ui.label("Terminal aliases require this as the first line of ~/.ssh/config; the app does not need it and never edits that file:");
        copy_button(ui, "Include hoprelay.d/*.conf");
    });
}

fn copy_button(ui: &mut egui::Ui, text: &str) {
    if ui.button("Copy").clicked() {
        ui.ctx().copy_text(text.to_string());
    }
    ui.add(egui::Label::new(text).selectable(true));
}
