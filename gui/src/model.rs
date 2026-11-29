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

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Target {
    pub name: String,
    pub host: String,
    pub port: u16,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user: Option<String>,
    #[serde(rename = "identityFile", skip_serializing_if = "Option::is_none")]
    pub identity_file: Option<String>,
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
    pub temperature_detail: Option<String>,
    #[serde(rename = "collectedAtUtc")]
    pub collected_at_utc: Option<String>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct CheckResult {
    pub gateway: String,
    pub target: Option<String>,
    pub check: String,
    pub status: String,
    pub detail: Option<String>,
    #[serde(rename = "likelyCause")]
    pub likely_cause: Option<String>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct ResetItem {
    pub path: String,
    pub kind: String,
    pub status: String,
    pub detail: Option<String>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct BundleResult {
    pub path: String,
    pub gateway: String,
    #[serde(rename = "allowedClientAddress")]
    pub allowed_client_address: String,
    #[serde(rename = "keepAwake")]
    pub keep_awake: bool,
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
    !value.is_empty() && !value.chars().any(char::is_whitespace)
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
        };
        let target_json = serde_json::to_value(&target).unwrap();
        assert!(target_json.get("user").is_none());
        assert!(target_json.get("identityFile").is_none());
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
}
