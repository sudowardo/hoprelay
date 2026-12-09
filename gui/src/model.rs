use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Config {
    #[serde(rename = "schemaVersion")]
    pub schema_version: u32,
    pub gateways: Vec<Gateway>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Gateway {
    pub name: String,
    pub host: String,
    pub port: u16,
    pub user: String,
    #[serde(rename = "identityFile")]
    pub identity_file: String,
    #[serde(rename = "socksPort", skip_serializing_if = "Option::is_none")]
    pub socks_port: Option<u16>,
    #[serde(rename = "vpnAdapterPattern", skip_serializing_if = "Option::is_none")]
    pub vpn_adapter_pattern: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub targets: Vec<Target>,
}

fn default_ssh_port() -> u16 {
    22
}

fn default_forward_port() -> u16 {
    5433
}

fn default_remote_bind_host() -> String {
    "127.0.0.1".to_string()
}

fn is_false(value: &bool) -> bool {
    !*value
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct ViaBastion {
    pub host: String,
    #[serde(default = "default_ssh_port")]
    pub port: u16,
    pub user: String,
    #[serde(rename = "identityFile")]
    pub identity_file: String,
    #[serde(rename = "forwardPort", default = "default_forward_port")]
    pub forward_port: u16,
    #[serde(rename = "remoteBindHost", default = "default_remote_bind_host")]
    pub remote_bind_host: String,
    #[serde(rename = "openShell", default, skip_serializing_if = "is_false")]
    pub open_shell: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Target {
    pub name: String,
    pub host: String,
    pub port: u16,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user: Option<String>,
    #[serde(rename = "identityFile", skip_serializing_if = "Option::is_none")]
    pub identity_file: Option<String>,
    #[serde(rename = "localPort", skip_serializing_if = "Option::is_none")]
    pub local_port: Option<u16>,
    #[serde(
        rename = "bindAddress",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub bind_address: Option<String>,
    #[serde(rename = "mapHost", default, skip_serializing_if = "is_false")]
    pub map_host: bool,
    #[serde(
        rename = "localHostname",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub local_hostname: Option<String>,
    #[serde(
        rename = "viaBastion",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub via_bastion: Option<ViaBastion>,
}

impl Target {
    pub fn effective_bind_address(&self) -> &str {
        self.bind_address
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or("127.0.0.1")
    }

    pub fn effective_hostname(&self) -> &str {
        self.local_hostname
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&self.host)
    }

    pub fn display_local_address(&self) -> Option<String> {
        let local_port = self.local_port?;
        if self.map_host {
            Some(format!("{}:{local_port}", self.effective_hostname()))
        } else {
            Some(format!("{}:{local_port}", self.effective_bind_address()))
        }
    }
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq)]
pub struct HostsEntry {
    pub ip: String,
    pub hostname: String,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq)]
pub struct HostsStatus {
    #[serde(rename = "hostsPath")]
    pub hosts_path: String,
    #[serde(rename = "inSync")]
    pub in_sync: bool,
    #[serde(default)]
    pub desired: Vec<HostsEntry>,
    #[serde(default)]
    pub current: Vec<HostsEntry>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq)]
pub struct ServiceStatus {
    pub name: String,
    pub reachable: bool,
}

#[derive(Clone, Debug, Deserialize)]
pub struct GatewayStatus {
    pub gateway: String,
    pub state: String,
    pub detail: Option<String>,
    #[serde(rename = "computerName")]
    pub computer_name: Option<String>,
    #[serde(rename = "batteryPercent")]
    pub battery_percent: Option<u8>,
    #[serde(rename = "onAcPower")]
    pub on_ac_power: Option<bool>,
    #[serde(rename = "lastBootUtc")]
    pub last_boot_utc: Option<String>,
    #[serde(rename = "uptimeSeconds")]
    pub uptime_seconds: Option<i64>,
    #[serde(rename = "vpnAdaptersUp")]
    pub vpn_adapters_up: Option<u32>,
    #[serde(rename = "temperatureCelsius")]
    pub temperature_celsius: Option<f64>,
    #[serde(rename = "temperatureDetail")]
    #[allow(dead_code)]
    pub temperature_detail: Option<String>,
    #[serde(rename = "collectedAtUtc")]
    #[allow(dead_code)]
    pub collected_at_utc: Option<String>,
    #[serde(rename = "connectMs", default)]
    pub connect_ms: Option<u32>,
    #[serde(rename = "pendingRestart", default)]
    pub pending_restart: Option<bool>,
    #[serde(rename = "sleepOnAcSeconds", default)]
    pub sleep_on_ac_seconds: Option<u32>,
    #[serde(rename = "lidActionOnAc", default)]
    pub lid_action_on_ac: Option<u32>,
    #[serde(rename = "networkKind", default)]
    pub network_kind: Option<String>,
    #[serde(rename = "wifiSignalPercent", default)]
    pub wifi_signal_percent: Option<u8>,
    #[serde(rename = "cpuPercent", default)]
    pub cpu_percent: Option<u8>,
    #[serde(rename = "memoryTotalBytes", default)]
    pub memory_total_bytes: Option<u64>,
    #[serde(rename = "memoryUsedBytes", default)]
    pub memory_used_bytes: Option<u64>,
    #[serde(rename = "diskTotalBytes", default)]
    pub disk_total_bytes: Option<u64>,
    #[serde(rename = "diskFreeBytes", default)]
    pub disk_free_bytes: Option<u64>,
    #[serde(rename = "batteryMinutesRemaining", default)]
    pub battery_minutes_remaining: Option<u32>,
    #[serde(rename = "batteryHealthPercent", default)]
    pub battery_health_percent: Option<u8>,
    #[serde(rename = "sshdRunning", default)]
    pub sshd_running: Option<bool>,
    #[serde(rename = "sshdAutomatic", default)]
    pub sshd_automatic: Option<bool>,
    #[serde(rename = "firewallAllowedAddress", default)]
    pub firewall_allowed_address: Option<String>,
    #[serde(default)]
    pub services: Vec<ServiceStatus>,
}

#[derive(Clone, Debug, Deserialize)]
#[allow(dead_code)]
pub struct ResetItem {
    pub path: String,
    #[allow(dead_code)]
    pub kind: String,
    pub status: String,
    #[allow(dead_code)]
    pub detail: Option<String>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct BundleResult {
    pub path: String,
    #[allow(dead_code)]
    pub gateway: String,
    #[serde(rename = "allowedClientAddress")]
    #[allow(dead_code)]
    pub allowed_client_address: String,
    #[serde(rename = "keepAwake")]
    #[allow(dead_code)]
    pub keep_awake: bool,
}

// Detail-only readings the quick status script leaves null; carried over from the last detail poll.
impl GatewayStatus {
    fn copy_detail_readings_from(&mut self, previous: &GatewayStatus) {
        self.last_boot_utc = previous.last_boot_utc.clone();
        self.uptime_seconds = previous.uptime_seconds;
        self.temperature_celsius = previous.temperature_celsius;
        self.temperature_detail = previous.temperature_detail.clone();
        self.sleep_on_ac_seconds = previous.sleep_on_ac_seconds;
        self.lid_action_on_ac = previous.lid_action_on_ac;
        self.network_kind = previous.network_kind.clone();
        self.wifi_signal_percent = previous.wifi_signal_percent;
        self.cpu_percent = previous.cpu_percent;
        self.memory_total_bytes = previous.memory_total_bytes;
        self.memory_used_bytes = previous.memory_used_bytes;
        self.disk_total_bytes = previous.disk_total_bytes;
        self.disk_free_bytes = previous.disk_free_bytes;
        self.battery_health_percent = previous.battery_health_percent;
        self.sshd_running = previous.sshd_running;
        self.sshd_automatic = previous.sshd_automatic;
        self.firewall_allowed_address = previous.firewall_allowed_address.clone();
    }
}

/// Merges a successful quick poll with the previous status: detail-only
/// readings carry over, and uptime keeps advancing from the last boot time.
pub fn merge_quick_status(
    previous: Option<&GatewayStatus>,
    mut new: GatewayStatus,
) -> GatewayStatus {
    if let Some(previous) = previous {
        if previous.state == "Online" && new.state == "Online" && previous.gateway == new.gateway {
            new.copy_detail_readings_from(previous);
            if let Some(last_boot) = new
                .last_boot_utc
                .as_deref()
                .and_then(|text| chrono::DateTime::parse_from_rfc3339(text).ok())
            {
                let uptime = (chrono::Utc::now() - last_boot.with_timezone(&chrono::Utc))
                    .num_seconds()
                    .max(0);
                new.uptime_seconds = Some(uptime);
            }
        }
    }
    new
}

pub fn valid_alias(value: &str) -> bool {
    let len = value.len();
    if len == 0 || len > 63 {
        return false;
    }
    let mut chars = value.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    (first.is_ascii_lowercase() || first.is_ascii_digit())
        && chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

pub fn valid_host(value: &str) -> bool {
    !value.is_empty()
        && !value.starts_with('-')
        && !value.chars().any(|c| c.is_whitespace() || c.is_control())
}

pub fn valid_required_user(value: &str) -> bool {
    valid_host(value)
}

pub fn valid_optional_user(value: &str) -> bool {
    value.is_empty() || valid_host(value)
}

pub fn valid_port(value: u16) -> bool {
    value >= 1
}

pub fn valid_socks_port(value: u16) -> bool {
    value >= 1024
}

pub fn valid_loopback_address(value: &str) -> bool {
    let Ok(ip) = value.parse::<std::net::Ipv4Addr>() else {
        return false;
    };
    let octets = ip.octets();
    octets[0] == 127 && octets[3] != 0 && octets[3] != 255
}

pub fn valid_hosts_domain(value: &str) -> bool {
    if !valid_host(value) || value.len() > 253 {
        return false;
    }
    if value.eq_ignore_ascii_case("localhost") {
        return false;
    }
    if value.parse::<std::net::IpAddr>().is_ok() {
        return false;
    }
    value.split('.').all(|label| {
        !label.is_empty()
            && !label.starts_with('-')
            && !label.ends_with('-')
            && label.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
    })
}

pub fn allocate_loopback_address(
    config: &Config,
    hostname: &str,
    exclude: Option<(usize, usize)>,
) -> String {
    let mut used = std::collections::HashSet::new();
    for (g_idx, gateway) in config.gateways.iter().enumerate() {
        for (t_idx, target) in gateway.targets.iter().enumerate() {
            if exclude == Some((g_idx, t_idx)) {
                continue;
            }
            if target.map_host && target.effective_hostname().eq_ignore_ascii_case(hostname) {
                if let Some(ip) = &target.bind_address {
                    if valid_loopback_address(ip) && ip != "127.0.0.1" {
                        return ip.clone();
                    }
                }
            }
            if let Some(ip) = &target.bind_address {
                used.insert(ip.clone());
            }
        }
    }
    for last in 1..=254u8 {
        let candidate = format!("127.0.10.{last}");
        if !used.contains(&candidate) {
            return candidate;
        }
    }
    "127.0.10.254".to_string()
}

#[allow(dead_code)]
pub fn format_uptime(seconds: i64) -> String {
    let minutes = seconds.max(0) / 60;
    let days = minutes / 1440;
    let hours = (minutes % 1440) / 60;
    let mins = minutes % 60;
    if days > 0 {
        format!("{days}d {hours}h {mins}m")
    } else if hours > 0 {
        format!("{hours}h {mins}m")
    } else {
        format!("{mins}m")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn serialization_omits_none_and_empty_values_and_keeps_numeric_ports() {
        let gateway = Gateway {
            name: "lab-gw".to_string(),
            host: "192.0.2.11".to_string(),
            port: 22,
            user: "EXAMPLE\\alice".to_string(),
            identity_file: "~/.ssh/hoprelay_ed25519".to_string(),
            socks_port: None,
            vpn_adapter_pattern: None,
            targets: Vec::new(),
        };
        let json = serde_json::to_value(&gateway).unwrap();
        assert!(json.get("socksPort").is_none());
        assert!(json.get("vpnAdapterPattern").is_none());
        assert!(json.get("targets").is_none());
        assert_eq!(json["port"], serde_json::json!(22));

        let target = Target {
            name: "bastion".to_string(),
            host: "bastion.example.com".to_string(),
            port: 22,
            user: None,
            identity_file: None,
            local_port: None,
            bind_address: None,
            map_host: false,
            local_hostname: None,
            via_bastion: None,
        };
        let target_json = serde_json::to_value(&target).unwrap();
        assert!(target_json.get("user").is_none());
        assert!(target_json.get("identityFile").is_none());
        assert!(target_json.get("bindAddress").is_none());
        assert!(target_json.get("mapHost").is_none());
        assert!(target_json.get("localHostname").is_none());
        assert!(target_json.get("viaBastion").is_none());
        assert_eq!(target_json["port"], serde_json::json!(22));
    }

    #[test]
    fn repository_example_deserializes() {
        let raw = include_str!("../../config/hoprelay.example.json");
        let config: Config = serde_json::from_str(raw).unwrap();
        assert_eq!(config.schema_version, 1);
        assert!(!config.gateways.is_empty());
    }

    #[test]
    fn validation_helpers_match_schema_rules() {
        assert!(valid_alias("gateway"));
        assert!(valid_alias("a-1"));
        assert!(!valid_alias(""));
        assert!(!valid_alias("-bad"));
        assert!(!valid_alias("Bad"));
        assert!(!valid_alias(&"a".repeat(64)));
        assert!(valid_host("192.0.2.11"));
        assert!(!valid_host(""));
        assert!(!valid_host("bad host"));
        assert!(valid_required_user("DOMAIN\\user"));
        assert!(!valid_required_user("bad user"));
        assert!(valid_optional_user(""));
        assert!(valid_optional_user("ubuntu"));
        assert!(!valid_optional_user("bad user"));
        assert!(valid_port(1));
        assert!(valid_port(65535));
        assert!(!valid_port(0));
        assert!(!valid_socks_port(1023));
        assert!(valid_socks_port(1024));
        assert!(valid_socks_port(65535));
    }

    #[test]
    fn format_uptime_covers_boundaries() {
        assert_eq!(format_uptime(0), "0m");
        assert_eq!(format_uptime(59 * 60), "59m");
        assert_eq!(format_uptime(24 * 3600 + 5 * 60), "1d 0h 5m");
        assert_eq!(format_uptime(3 * 86400 + 4 * 3600 + 12 * 60), "3d 4h 12m");
    }

    #[test]
    fn target_local_port_round_trips_and_omits_when_absent() {
        let without: Target = serde_json::from_value(serde_json::json!({
            "name": "bastion",
            "host": "bastion.example.com",
            "port": 22
        }))
        .unwrap();
        assert_eq!(without.local_port, None);
        assert!(serde_json::to_value(&without)
            .unwrap()
            .get("localPort")
            .is_none());

        let with: Target = serde_json::from_value(serde_json::json!({
            "name": "bastion",
            "host": "bastion.example.com",
            "port": 22,
            "localPort": 2222
        }))
        .unwrap();
        assert_eq!(with.local_port, Some(2222));
        assert_eq!(
            serde_json::to_value(&with).unwrap()["localPort"],
            serde_json::json!(2222)
        );
    }

    #[test]
    fn sparse_status_json_parses_with_none_and_empty_services() {
        let status: GatewayStatus = serde_json::from_value(serde_json::json!({
            "gateway": "hp-laptop",
            "state": "Unreachable",
            "detail": "192.0.2.11:22",
            "computerName": null,
            "batteryPercent": null,
            "onAcPower": null,
            "lastBootUtc": null,
            "uptimeSeconds": null,
            "vpnAdaptersUp": null,
            "temperatureCelsius": null,
            "temperatureDetail": null,
            "collectedAtUtc": null
        }))
        .unwrap();
        assert_eq!(status.pending_restart, None);
        assert_eq!(status.cpu_percent, None);
        assert!(status.services.is_empty());
    }

    #[test]
    fn full_contract_status_json_parses() {
        let status: GatewayStatus = serde_json::from_value(serde_json::json!({
            "gateway": "hp-laptop",
            "state": "Online",
            "detail": null,
            "computerName": "HP-250-G9",
            "batteryPercent": 64,
            "onAcPower": false,
            "lastBootUtc": "2026-11-23T09:12:00.0000000Z",
            "uptimeSeconds": 273600,
            "vpnAdaptersUp": 1,
            "temperatureCelsius": 47.0,
            "temperatureDetail": null,
            "collectedAtUtc": "2026-11-29T18:00:00.0000000Z",
            "connectMs": 12,
            "pendingRestart": true,
            "sleepOnAcSeconds": 0,
            "lidActionOnAc": 0,
            "networkKind": "Wi-Fi",
            "wifiSignalPercent": 78,
            "cpuPercent": 12,
            "memoryTotalBytes": 17179869184_u64,
            "memoryUsedBytes": 6549825126_u64,
            "diskTotalBytes": 512110190592_u64,
            "diskFreeBytes": 227633876992_u64,
            "batteryMinutesRemaining": 130,
            "batteryHealthPercent": 86,
            "sshdRunning": true,
            "sshdAutomatic": true,
            "firewallAllowedAddress": "192.0.2.20",
            "services": [{ "name": "reports", "reachable": false }]
        }))
        .unwrap();
        assert_eq!(status.connect_ms, Some(12));
        assert_eq!(status.pending_restart, Some(true));
        assert_eq!(status.network_kind.as_deref(), Some("Wi-Fi"));
        assert_eq!(status.services[0].name, "reports");
        assert!(!status.services[0].reachable);
    }
}

#[cfg(test)]
mod bridge_contract_tests {
    use super::*;

    // The fixture mirrors tests/Unit/StatusContract.Tests.ps1: both sides pin the same key set,
    // so a renamed field on either side of the bridge fails one of the two test suites.
    const FIXTURE: &str = include_str!("../../tests/Unit/Fixtures/status-bridge.json");

    #[test]
    fn bridge_fixture_keys_match_the_rust_model_exactly() {
        let value: serde_json::Value = serde_json::from_str(FIXTURE).unwrap();
        let object = value.as_object().unwrap();
        let mut json_keys: Vec<&str> = object.keys().map(String::as_str).collect();
        json_keys.sort_unstable();

        // GatewayStatus is deserialize-only, so the model side of the comparison is the
        // explicit key list below; it must match the struct field for field.
        let mut model_keys: Vec<&str> = vec![
            "gateway",
            "state",
            "detail",
            "computerName",
            "batteryPercent",
            "onAcPower",
            "lastBootUtc",
            "uptimeSeconds",
            "vpnAdaptersUp",
            "temperatureCelsius",
            "temperatureDetail",
            "collectedAtUtc",
            "connectMs",
            "pendingRestart",
            "sleepOnAcSeconds",
            "lidActionOnAc",
            "networkKind",
            "wifiSignalPercent",
            "cpuPercent",
            "memoryTotalBytes",
            "memoryUsedBytes",
            "diskTotalBytes",
            "diskFreeBytes",
            "batteryMinutesRemaining",
            "batteryHealthPercent",
            "sshdRunning",
            "sshdAutomatic",
            "firewallAllowedAddress",
            "services",
        ];
        model_keys.sort_unstable();

        assert_eq!(
            json_keys, model_keys,
            "the bridge fixture keys and the Rust GatewayStatus keys must be the same set"
        );

        let status: GatewayStatus = serde_json::from_str(FIXTURE).unwrap();
        assert_eq!(status.gateway, "hp-laptop");
    }

    #[test]
    fn bridge_fixture_deserializes_with_every_reading_populated() {
        let status: GatewayStatus = serde_json::from_str(FIXTURE).unwrap();
        assert_eq!(status.gateway, "hp-laptop");
        assert_eq!(status.state, "Online");
        assert_eq!(status.computer_name.as_deref(), Some("HP-250-G9"));
        assert_eq!(status.battery_percent, Some(64));
        assert_eq!(status.on_ac_power, Some(false));
        assert!(status.last_boot_utc.is_some());
        assert_eq!(status.uptime_seconds, Some(280800));
        assert_eq!(status.vpn_adapters_up, Some(1));
        assert!(status.temperature_detail.is_some());
        assert!(status.collected_at_utc.is_some());
        assert_eq!(status.connect_ms, Some(12));
        assert_eq!(status.pending_restart, Some(true));
        assert_eq!(status.sleep_on_ac_seconds, Some(0));
        assert_eq!(status.lid_action_on_ac, Some(0));
        assert_eq!(status.network_kind.as_deref(), Some("Wi-Fi"));
        assert_eq!(status.wifi_signal_percent, Some(78));
        assert_eq!(status.cpu_percent, Some(12));
        assert!(status.memory_total_bytes.unwrap_or(0) > 0);
        assert!(status.memory_used_bytes.unwrap_or(0) > 0);
        assert!(status.disk_total_bytes.unwrap_or(0) > 0);
        assert!(status.disk_free_bytes.unwrap_or(0) > 0);
        assert_eq!(status.battery_minutes_remaining, Some(130));
        assert_eq!(status.battery_health_percent, Some(86));
        assert_eq!(status.sshd_running, Some(true));
        assert_eq!(status.sshd_automatic, Some(true));
        assert_eq!(
            status.firewall_allowed_address.as_deref(),
            Some("192.0.2.20")
        );
        assert_eq!(status.services.len(), 2);
        assert_eq!(status.services[0].name, "bastion");
        assert!(status.services[0].reachable);
        assert!(!status.services[1].reachable);
    }
}

#[cfg(test)]
mod validation_tests {
    use super::*;

    #[test]
    fn field_validators_cover_every_setup_field() {
        assert!(valid_alias("hp-laptop"));
        assert!(valid_alias("a"));
        assert!(!valid_alias(""));
        assert!(!valid_alias("Bad-Name"));
        assert!(!valid_alias("-leading-dash"));
        assert!(!valid_alias("white space"));

        assert!(valid_host("192.0.2.11"));
        assert!(valid_host("bastion.example.com"));
        assert!(!valid_host(""));
        assert!(!valid_host("two words"));

        assert!(valid_required_user("EXAMPLE\\alice"));
        assert!(!valid_required_user(""));
        assert!(valid_optional_user(""));
        assert!(valid_optional_user("ubuntu"));
        assert!(!valid_optional_user("two words"));

        assert!(valid_port(1));
        assert!(valid_port(22));
        assert!(!valid_port(0));

        assert!(valid_socks_port(1024));
        assert!(valid_socks_port(1080));
        assert!(!valid_socks_port(1023));
    }

    fn detail_status(gateway: &str, state: &str) -> GatewayStatus {
        GatewayStatus {
            gateway: gateway.to_string(),
            state: state.to_string(),
            detail: None,
            computer_name: Some("LAPTOP".to_string()),
            battery_percent: Some(80),
            on_ac_power: Some(true),
            last_boot_utc: Some("2026-11-23T14:12:00.0000000Z".to_string()),
            uptime_seconds: Some(1000),
            vpn_adapters_up: Some(1),
            temperature_celsius: Some(43.0),
            temperature_detail: None,
            collected_at_utc: None,
            connect_ms: Some(100),
            pending_restart: Some(false),
            sleep_on_ac_seconds: Some(1800),
            lid_action_on_ac: Some(1),
            network_kind: Some("Wi-Fi".to_string()),
            wifi_signal_percent: Some(70),
            cpu_percent: Some(12),
            memory_total_bytes: Some(1000),
            memory_used_bytes: Some(500),
            disk_total_bytes: Some(2000),
            disk_free_bytes: Some(900),
            battery_minutes_remaining: None,
            battery_health_percent: Some(88),
            sshd_running: Some(true),
            sshd_automatic: Some(true),
            firewall_allowed_address: Some("192.0.2.20".to_string()),
            services: Vec::new(),
        }
    }

    fn quick_status(gateway: &str, state: &str) -> GatewayStatus {
        let mut status = detail_status(gateway, state);
        status.last_boot_utc = None;
        status.uptime_seconds = None;
        status.temperature_celsius = None;
        status.temperature_detail = None;
        status.sleep_on_ac_seconds = None;
        status.lid_action_on_ac = None;
        status.network_kind = None;
        status.wifi_signal_percent = None;
        status.cpu_percent = None;
        status.memory_total_bytes = None;
        status.memory_used_bytes = None;
        status.disk_total_bytes = None;
        status.disk_free_bytes = None;
        status.battery_health_percent = None;
        status.sshd_running = None;
        status.sshd_automatic = None;
        status.firewall_allowed_address = None;
        status
    }

    #[test]
    fn quick_merge_carries_detail_readings_when_both_online() {
        let previous = detail_status("hp-laptop", "Online");
        let merged = merge_quick_status(Some(&previous), quick_status("hp-laptop", "Online"));
        assert_eq!(merged.temperature_celsius, Some(43.0));
        assert_eq!(merged.cpu_percent, Some(12));
        assert_eq!(merged.network_kind.as_deref(), Some("Wi-Fi"));
        assert_eq!(merged.memory_total_bytes, Some(1000));
        assert_eq!(
            merged.firewall_allowed_address.as_deref(),
            Some("192.0.2.20")
        );
    }

    #[test]
    fn quick_merge_recomputes_uptime_from_last_boot() {
        let previous = detail_status("hp-laptop", "Online");
        let boot = (chrono::Utc::now() - chrono::Duration::seconds(7200))
            .to_rfc3339_opts(chrono::SecondsFormat::Nanos, true);
        let mut previous = previous;
        previous.last_boot_utc = Some(boot);
        let merged = merge_quick_status(Some(&previous), quick_status("hp-laptop", "Online"));
        let uptime = merged.uptime_seconds.expect("uptime must be recomputed");
        assert!((7195..=7210).contains(&uptime), "uptime was {uptime}");
    }

    #[test]
    fn quick_merge_does_not_carry_when_states_or_gateways_differ() {
        let previous = detail_status("hp-laptop", "Online");
        let offline = merge_quick_status(Some(&previous), quick_status("hp-laptop", "Unreachable"));
        assert_eq!(offline.cpu_percent, None);
        let other = merge_quick_status(Some(&previous), quick_status("other-gw", "Online"));
        assert_eq!(other.cpu_percent, None);
        let mut previous_error = detail_status("hp-laptop", "Error");
        previous_error.cpu_percent = Some(12);
        let carried =
            merge_quick_status(Some(&previous_error), quick_status("hp-laptop", "Online"));
        assert_eq!(carried.cpu_percent, None);
    }

    #[test]
    fn quick_merge_without_previous_keeps_null_details() {
        let merged = merge_quick_status(None, quick_status("hp-laptop", "Online"));
        assert_eq!(merged.cpu_percent, None);
        assert_eq!(merged.battery_percent, Some(80));
    }
}
