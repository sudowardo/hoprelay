#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SetupStep {
    Key,
    Laptop,
    Bundle,
    Services,
    Domains,
    Reset,
}

impl SetupStep {
    pub const ALL: [Self; 6] = [
        Self::Key,
        Self::Laptop,
        Self::Bundle,
        Self::Services,
        Self::Domains,
        Self::Reset,
    ];

    pub fn index(self) -> usize {
        match self {
            Self::Key => 0,
            Self::Laptop => 1,
            Self::Bundle => 2,
            Self::Services => 3,
            Self::Domains => 4,
            Self::Reset => 5,
        }
    }

    pub fn from_index(index: usize) -> Self {
        Self::ALL[index.min(Self::ALL.len() - 1)]
    }
}

pub fn suggested_local_port(target_port: u16) -> u16 {
    if target_port == 22 {
        2222
    } else if target_port >= 1024 {
        target_port
    } else {
        2222
    }
}

pub fn local_port_error(
    value: &str,
    bind_address: &str,
    used_endpoints: &[(String, u16)],
) -> Option<&'static str> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return None;
    }
    let min_port = if bind_address == "127.0.0.1" { 1024 } else { 1 };
    let Ok(port) = trimmed.parse::<u16>() else {
        return Some(if min_port == 1024 {
            "local port must be 1024-65535"
        } else {
            "local port must be 1-65535"
        });
    };
    if port < min_port {
        return Some(if min_port == 1024 {
            "local port must be 1024-65535"
        } else {
            "local port must be 1-65535"
        });
    }
    if used_endpoints
        .iter()
        .any(|(addr, p)| addr == bind_address && *p == port)
    {
        return Some("local port is already used");
    }
    None
}

#[allow(dead_code)]
pub fn valid_optional_local_port(value: &str) -> bool {
    let trimmed = value.trim();
    trimmed.is_empty()
        || trimmed
            .parse::<u16>()
            .ok()
            .is_some_and(|port| (1024..=65535).contains(&port))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_port_validation_checks_range_and_duplicates() {
        let used = vec![("127.0.0.1".to_string(), 1080)];
        assert_eq!(local_port_error("", "127.0.0.1", &used), None);
        assert_eq!(
            local_port_error("1023", "127.0.0.1", &[]),
            Some("local port must be 1024-65535")
        );
        assert_eq!(local_port_error("443", "127.0.10.1", &[]), None);
        assert_eq!(
            local_port_error("0", "127.0.10.1", &[]),
            Some("local port must be 1-65535")
        );
        assert_eq!(local_port_error("1024", "127.0.0.1", &[]), None);
        assert_eq!(local_port_error("65535", "127.0.0.1", &[]), None);
        assert_eq!(
            local_port_error("1080", "127.0.0.1", &used),
            Some("local port is already used")
        );
        // Same port on a different loopback does not collide.
        let other = vec![("127.0.10.1".to_string(), 443)];
        assert_eq!(local_port_error("443", "127.0.10.2", &other), None);
        assert_eq!(
            local_port_error("443", "127.0.10.1", &other),
            Some("local port is already used")
        );
        assert_eq!(
            local_port_error("abc", "127.0.0.1", &[]),
            Some("local port must be 1024-65535")
        );
    }

    #[test]
    fn local_port_suggestion_matches_the_contract_cases() {
        assert_eq!(suggested_local_port(22), 2222);
        assert_eq!(suggested_local_port(5432), 5432);
        assert_eq!(suggested_local_port(80), 2222);
    }
}
