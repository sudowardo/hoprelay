use crate::model::{Config, Gateway, GatewayStatus, Target};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DemoState {
    Good,
    Restart,
    Off,
    Vpn,
    Battery,
    ServiceDown,
    Untrusted,
}

impl DemoState {
    pub fn from_env() -> Option<Self> {
        match std::env::var("HOPRELAY_DEMO").ok()?.as_str() {
            "good" => Some(Self::Good),
            "restart" => Some(Self::Restart),
            "off" => Some(Self::Off),
            "vpn" => Some(Self::Vpn),
            "battery" => Some(Self::Battery),
            "service-down" => Some(Self::ServiceDown),
            "untrusted" => Some(Self::Untrusted),
            _ => None,
        }
    }
}

pub fn demo_tab() -> Option<&'static str> {
    match std::env::var("HOPRELAY_DEMO_TAB").ok()?.as_str() {
        "relay" => Some("relay"),
        "laptop" => Some("laptop"),
        "setup" => Some("setup"),
        _ => None,
    }
}

pub fn screenshot_path() -> Option<String> {
    std::env::var("HOPRELAY_SCREENSHOT").ok()
}

pub fn setup_open_demo() -> Option<String> {
    std::env::var("HOPRELAY_DEMO_SETUP_OPEN").ok()
}

pub fn otp_demo() -> bool {
    std::env::var("HOPRELAY_DEMO_OTP").is_ok()
}

pub fn config() -> Config {
    Config {
        schema_version: 1,
        gateways: vec![gateway()],
    }
}

pub fn gateway() -> Gateway {
    Gateway {
        name: "hp-laptop".to_string(),
        host: "192.0.2.11".to_string(),
        port: 22,
        user: "dev".to_string(),
        identity_file: "~/.ssh/hoprelay_ed25519".to_string(),
        socks_port: Some(1080),
        vpn_adapter_pattern: Some("Fortinet*".to_string()),
        targets: vec![
            Target {
                name: "bastion".to_string(),
                host: "bastion.example.com".to_string(),
                port: 22,
                user: None,
                identity_file: None,
                local_port: Some(22),
                bind_address: Some("127.0.10.1".to_string()),
                map_host: true,
                local_hostname: None,
                via_bastion: None,
            },
            Target {
                name: "records-db".to_string(),
                host: "192.0.2.50".to_string(),
                port: 5432,
                user: Some("migrator".to_string()),
                identity_file: None,
                local_port: Some(5432),
                bind_address: Some("127.0.10.2".to_string()),
                map_host: true,
                local_hostname: Some("db.example.com".to_string()),
                via_bastion: Some(crate::model::ViaBastion {
                    host: "bastion.example.com".to_string(),
                    port: 22,
                    user: "ops".to_string(),
                    identity_file: "~/.ssh/bastion_rsa".to_string(),
                    forward_port: 5433,
                    remote_bind_host: "127.0.0.1".to_string(),
                    open_shell: false,
                }),
            },
            Target {
                name: "reports".to_string(),
                host: "alfresco-dev.example.com".to_string(),
                port: 443,
                user: None,
                identity_file: None,
                local_port: Some(443),
                bind_address: Some("127.0.10.3".to_string()),
                map_host: true,
                local_hostname: None,
                via_bastion: None,
            },
        ],
    }
}

pub fn status(state: DemoState) -> GatewayStatus {
    if state == DemoState::Off || state == DemoState::Untrusted {
        let state_name = if state == DemoState::Off {
            "Unreachable"
        } else {
            "UntrustedHostKey"
        };
        return serde_json::from_value(serde_json::json!({
            "gateway": "hp-laptop",
            "state": state_name,
            "detail": "192.0.2.11:22",
            "computerName": null,
            "batteryPercent": null,
            "onAcPower": null,
            "lastBootUtc": null,
            "uptimeSeconds": null,
            "vpnAdaptersUp": null,
            "temperatureCelsius": null,
            "temperatureDetail": null,
            "collectedAtUtc": null,
            "connectMs": null,
            "services": []
        }))
        .expect("demo status must parse");
    }

    let battery = state == DemoState::Battery;
    let pending_restart = state == DemoState::Restart;
    let vpn_up = state != DemoState::Vpn;
    let services_reachable = state == DemoState::Good || state == DemoState::Vpn || battery;
    serde_json::from_value(serde_json::json!({
        "gateway": "hp-laptop",
        "state": "Online",
        "detail": null,
        "computerName": "HP-250-G9",
        "batteryPercent": (if battery { Some(64) } else { Some(86) }),
        "onAcPower": !battery,
        "lastBootUtc": "2026-11-23T14:12:00.0000000Z",
        "uptimeSeconds": 273600,
        "vpnAdaptersUp": (if vpn_up { 1 } else { 0 }),
        "temperatureCelsius": 47.0,
        "temperatureDetail": null,
        "collectedAtUtc": "2026-11-26T18:12:00.0000000Z",
        "connectMs": 12,
        "pendingRestart": pending_restart,
        "sleepOnAcSeconds": 0,
        "lidActionOnAc": 0,
        "networkKind": "Wi-Fi",
        "wifiSignalPercent": 78,
        "cpuPercent": 12,
        "memoryTotalBytes": 17179869184_u64,
        "memoryUsedBytes": 6549825126_u64,
        "diskTotalBytes": 512110190592_u64,
        "diskFreeBytes": 227633876992_u64,
        "batteryMinutesRemaining": (if battery { Some(130) } else { None::<u32> }),
        "batteryHealthPercent": 86,
        "sshdRunning": true,
        "sshdAutomatic": true,
        "firewallAllowedAddress": "192.0.2.20",
        "services": [
            { "name": "bastion", "reachable": true },
            { "name": "records-db", "reachable": true },
            { "name": "reports", "reachable": services_reachable }
        ]
    }))
    .expect("demo status must parse")
}
