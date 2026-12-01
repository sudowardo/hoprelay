use std::net::{Ipv4Addr, UdpSocket};

pub fn local_ipv4_towards(host: &str, port: u16) -> Option<Ipv4Addr> {
    let socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).ok()?;
    socket.connect((host, port)).ok()?;
    match socket.local_addr().ok()? {
        std::net::SocketAddr::V4(addr) => Some(*addr.ip()),
        std::net::SocketAddr::V6(_) => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn loopback_route_reports_loopback() {
        assert_eq!(
            local_ipv4_towards("127.0.0.1", 22),
            Some(Ipv4Addr::LOCALHOST)
        );
    }
}
