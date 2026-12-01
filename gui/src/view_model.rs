use crate::model::{Gateway, GatewayStatus};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Headline {
    pub title: String,
    pub dim: Option<String>,
}

impl Headline {
    pub fn new(title: impl Into<String>, dim: Option<String>) -> Self {
        Self {
            title: title.into(),
            dim,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GaugeKind {
    Temperature,
    Processor,
    Memory,
    Disk,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GaugeTone {
    Green,
    Orange,
}

pub fn relay_headline(status: Option<&GatewayStatus>, gateway: Option<&Gateway>) -> Headline {
    let Some(status) = status else {
        return Headline::new("Checking", None);
    };
    match status.state.as_str() {
        "Unreachable" => Headline::new("Laptop off", None),
        "AuthFailed" => Headline::new("Key not accepted", None),
        "UntrustedHostKey" => Headline::new("Confirm laptop", None),
        "Error" => Headline::new("Problem", None),
        "Online" => {
            if gateway
                .and_then(|g| g.vpn_adapter_pattern.as_ref())
                .is_some()
                && status.vpn_adapters_up == Some(0)
            {
                return Headline::new("VPN down", None);
            }
            if status.on_ac_power == Some(false) {
                return Headline::new(
                    "On battery",
                    status.battery_minutes_remaining.map(battery_remaining_text),
                );
            }
            let mut attention = 0usize;
            if status.pending_restart == Some(true) {
                attention += 1;
            }
            let dim = if attention == 0 {
                Some("every link is up".to_string())
            } else if attention == 1 {
                Some("1 thing needs attention".to_string())
            } else {
                Some(format!("{attention} things need attention"))
            };
            Headline::new("Online", dim)
        }
        other => Headline::new(other, status.detail.clone()),
    }
}

pub fn laptop_attention_items(status: &GatewayStatus) -> Vec<String> {
    let mut items = Vec::new();
    if status.on_ac_power == Some(false) {
        items.push("On battery".to_string());
    }
    if status
        .temperature_celsius
        .is_some_and(|value| value >= 80.0)
    {
        items.push("Running hot".to_string());
    }
    if status.pending_restart == Some(true) {
        items.push("Restart pending".to_string());
    } else if status
        .uptime_seconds
        .is_some_and(|seconds| seconds > 7 * 24 * 3600)
    {
        items.push("Restart recommended".to_string());
    }
    if status
        .sleep_on_ac_seconds
        .is_some_and(|seconds| seconds > 0)
        || status.lid_action_on_ac.is_some_and(|action| action != 0)
    {
        items.push("Can fall asleep".to_string());
    }
    if status.sshd_running == Some(false) {
        items.push("SSH service stopped".to_string());
    }
    if disk_percent_used(status).is_some_and(|percent| percent >= 90.0) {
        items.push("Disk almost full".to_string());
    }
    items
}

pub fn laptop_headline(status: Option<&GatewayStatus>, gateway: Option<&Gateway>) -> Headline {
    let Some(status) = status else {
        return Headline::new("Checking", None);
    };
    if status.state != "Online" {
        return relay_headline(Some(status), gateway);
    }
    let items = laptop_attention_items(status);
    match items.len() {
        0 => Headline::new("Healthy", None),
        1 => Headline::new(
            items[0].clone(),
            Some("everything else is fine".to_string()),
        ),
        count => Headline::new(format!("{count} things to check"), None),
    }
}

pub fn service_tag(port: u16) -> String {
    match port {
        22 => "ssh".to_string(),
        3306 | 5432 | 1433 | 1521 | 27017 => "database".to_string(),
        80 | 443 | 8080 | 8443 => "web".to_string(),
        other => format!("port {other}"),
    }
}

pub fn gauge_tone(kind: GaugeKind, value: f64) -> GaugeTone {
    let threshold = match kind {
        GaugeKind::Temperature => 80.0,
        GaugeKind::Processor | GaugeKind::Memory | GaugeKind::Disk => 90.0,
    };
    if value >= threshold {
        GaugeTone::Orange
    } else {
        GaugeTone::Green
    }
}

pub fn format_uptime_spaced(seconds: i64) -> String {
    let minutes = seconds.max(0) / 60;
    let days = minutes / 1440;
    let hours = (minutes % 1440) / 60;
    let mins = minutes % 60;
    if days > 0 {
        format!("{days} d {hours} h")
    } else if hours > 0 {
        format!("{hours} h {mins} min")
    } else {
        format!("{mins} min")
    }
}

pub fn battery_remaining_text(minutes: u32) -> String {
    let hours = minutes / 60;
    let mins = minutes % 60;
    if hours > 0 {
        format!("about {hours} h {mins} min left")
    } else {
        format!("about {mins} min left")
    }
}

pub fn disk_percent_used(status: &GatewayStatus) -> Option<f64> {
    let total = status.disk_total_bytes? as f64;
    let free = status.disk_free_bytes? as f64;
    if total <= 0.0 {
        None
    } else {
        Some(((total - free) / total * 100.0).clamp(0.0, 100.0))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::ServiceStatus;

    fn status(state: &str) -> GatewayStatus {
        serde_json::from_value(serde_json::json!({
            "gateway": "hp-laptop",
            "state": state,
            "detail": null,
            "computerName": "HP-250-G9",
            "batteryPercent": null,
            "onAcPower": null,
            "lastBootUtc": null,
            "uptimeSeconds": null,
            "vpnAdaptersUp": null,
            "temperatureCelsius": null,
            "temperatureDetail": null,
            "collectedAtUtc": null
        }))
        .unwrap()
    }

    fn gateway() -> Gateway {
        Gateway {
            name: "hp-laptop".to_string(),
            host: "192.0.2.11".to_string(),
            port: 22,
            user: "dev".to_string(),
            identity_file: "key".to_string(),
            socks_port: Some(1080),
            vpn_adapter_pattern: Some("Fortinet*".to_string()),
            targets: Vec::new(),
        }
    }

    #[test]
    fn relay_headlines_cover_the_designed_states() {
        let gateway = gateway();
        let mut online = status("Online");
        online.vpn_adapters_up = Some(1);
        online.on_ac_power = Some(true);
        assert_eq!(
            relay_headline(Some(&online), Some(&gateway)).title,
            "Online"
        );
        assert_eq!(
            relay_headline(Some(&online), Some(&gateway)).dim.as_deref(),
            Some("every link is up")
        );

        online.pending_restart = Some(true);
        assert_eq!(
            relay_headline(Some(&online), Some(&gateway)).dim.as_deref(),
            Some("1 thing needs attention")
        );

        online.vpn_adapters_up = Some(0);
        assert_eq!(
            relay_headline(Some(&online), Some(&gateway)).title,
            "VPN down"
        );

        online.vpn_adapters_up = Some(1);
        online.on_ac_power = Some(false);
        online.battery_minutes_remaining = Some(130);
        assert_eq!(
            relay_headline(Some(&online), Some(&gateway)).title,
            "On battery"
        );
        assert_eq!(
            relay_headline(Some(&online), Some(&gateway)).dim.as_deref(),
            Some("about 2 h 10 min left")
        );

        let off = status("Unreachable");
        assert_eq!(
            relay_headline(Some(&off), Some(&gateway)).title,
            "Laptop off"
        );
        let auth = status("AuthFailed");
        assert_eq!(
            relay_headline(Some(&auth), Some(&gateway)).title,
            "Key not accepted"
        );
        let untrusted = status("UntrustedHostKey");
        assert_eq!(
            relay_headline(Some(&untrusted), Some(&gateway)).title,
            "Confirm laptop"
        );
        let error = status("Error");
        assert_eq!(
            relay_headline(Some(&error), Some(&gateway)).title,
            "Problem"
        );
    }

    #[test]
    fn laptop_headline_handles_zero_one_and_several_attention_items() {
        let mut online = status("Online");
        assert_eq!(laptop_headline(Some(&online), None).title, "Healthy");
        online.pending_restart = Some(true);
        assert_eq!(
            laptop_headline(Some(&online), None).title,
            "Restart pending"
        );
        online.on_ac_power = Some(false);
        assert_eq!(
            laptop_headline(Some(&online), None).title,
            "2 things to check"
        );
    }

    #[test]
    fn service_tags_come_from_target_ports() {
        assert_eq!(service_tag(22), "ssh");
        assert_eq!(service_tag(5432), "database");
        assert_eq!(service_tag(8080), "web");
        assert_eq!(service_tag(1234), "port 1234");
    }

    #[test]
    fn gauge_thresholds_switch_to_orange() {
        assert_eq!(gauge_tone(GaugeKind::Temperature, 79.9), GaugeTone::Green);
        assert_eq!(gauge_tone(GaugeKind::Temperature, 80.0), GaugeTone::Orange);
        assert_eq!(gauge_tone(GaugeKind::Processor, 90.0), GaugeTone::Orange);
        assert_eq!(gauge_tone(GaugeKind::Memory, 89.0), GaugeTone::Green);
        assert_eq!(gauge_tone(GaugeKind::Disk, 90.0), GaugeTone::Orange);
    }

    #[test]
    fn uptime_and_battery_text_match_the_design() {
        assert_eq!(format_uptime_spaced(3 * 86400 + 4 * 3600), "3 d 4 h");
        assert_eq!(battery_remaining_text(130), "about 2 h 10 min left");
        assert_eq!(battery_remaining_text(45), "about 45 min left");
    }

    #[test]
    fn unreachable_services_show_inline_but_do_not_count_as_relay_attention() {
        let gateway = gateway();
        let mut online = status("Online");
        online.on_ac_power = Some(true);
        online.vpn_adapters_up = Some(1);
        online.services = vec![
            ServiceStatus {
                name: "reports".to_string(),
                reachable: false,
            },
            ServiceStatus {
                name: "bastion".to_string(),
                reachable: true,
            },
        ];
        assert_eq!(
            relay_headline(Some(&online), Some(&gateway)).dim.as_deref(),
            Some("every link is up")
        );
    }
}

#[cfg(test)]
mod null_reading_tests {
    use super::*;

    fn online_status_with_no_readings() -> GatewayStatus {
        GatewayStatus {
            gateway: "hp-laptop".to_string(),
            state: "Online".to_string(),
            detail: None,
            computer_name: None,
            battery_percent: None,
            on_ac_power: None,
            last_boot_utc: None,
            uptime_seconds: None,
            vpn_adapters_up: None,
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

    #[test]
    fn online_status_with_every_reading_null_is_safe_for_both_tabs() {
        let status = online_status_with_no_readings();
        let relay = relay_headline(Some(&status), None);
        assert_eq!(relay.title, "Online");
        let laptop = laptop_headline(Some(&status), None);
        assert_eq!(
            laptop.title, "Healthy",
            "no readings means no attention items"
        );
        assert!(laptop_attention_items(&status).is_empty());
        assert_eq!(disk_percent_used(&status), None);
    }
}
