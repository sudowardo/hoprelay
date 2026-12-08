#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SetupStep {
    Key,
    Laptop,
    Bundle,
    Services,
    Reset,
}

impl SetupStep {
    pub const ALL: [Self; 5] = [
        Self::Key,
        Self::Laptop,
        Self::Bundle,
        Self::Services,
        Self::Reset,
    ];

    pub fn index(self) -> usize {
        match self {
            Self::Key => 0,
            Self::Laptop => 1,
            Self::Bundle => 2,
            Self::Services => 3,
            Self::Reset => 4,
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

pub fn local_port_error(value: &str, used_ports: &[u16]) -> Option<&'static str> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return None;
    }
    let Ok(port) = trimmed.parse::<u16>() else {
        return Some("local port must be 1024-65535");
    };
    if !(1024..=65535).contains(&port) {
        return Some("local port must be 1024-65535");
    }
    if used_ports.contains(&port) {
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
        assert_eq!(local_port_error("", &[1080]), None);
        assert_eq!(
            local_port_error("1023", &[]),
            Some("local port must be 1024-65535")
        );
        assert_eq!(local_port_error("1024", &[]), None);
        assert_eq!(local_port_error("65535", &[]), None);
        assert_eq!(
            local_port_error("1080", &[1080]),
            Some("local port is already used")
        );
        assert_eq!(
            local_port_error("abc", &[]),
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
