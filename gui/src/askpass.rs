use std::io::{BufRead, BufReader, Read, Write};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub const ENV_ASKPASS_MODE: &str = "HOPRELAY_ASKPASS_MODE";
pub const ENV_ASKPASS_PORT: &str = "HOPRELAY_ASKPASS_PORT";
pub const ENV_ASKPASS_TOKEN: &str = "HOPRELAY_ASKPASS_TOKEN";

const SERVER_TIMEOUT: Duration = Duration::from_secs(20);
const IO_TIMEOUT: Duration = Duration::from_secs(2);
const POLL_SLEEP: Duration = Duration::from_millis(20);
const MAX_LINE_BYTES: u64 = 512;

/// One-shot loopback server that hands a user-entered OTP to a single
/// self-invoked `SSH_ASKPASS` child process without ever placing the secret
/// on disk, in CLI arguments, or in environment variables.
pub struct OneShotAskpass {
    port: u16,
    token: String,
    exe_path: PathBuf,
    stop_flag: Arc<AtomicBool>,
}

impl OneShotAskpass {
    pub fn start(otp: String) -> Result<Self, String> {
        Self::start_with_timeout(otp, SERVER_TIMEOUT)
    }

    fn start_with_timeout(otp: String, timeout: Duration) -> Result<Self, String> {
        let exe_path = std::env::current_exe()
            .map_err(|e| format!("Could not resolve HopRelay executable path: {e}"))?;
        let token = generate_hex_token()?;
        let listener = TcpListener::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .map_err(|e| format!("Could not bind local askpass listener: {e}"))?;
        let port = listener
            .local_addr()
            .map_err(|e| format!("Could not read askpass listener port: {e}"))?
            .port();
        listener
            .set_nonblocking(true)
            .map_err(|e| format!("Could not configure askpass listener: {e}"))?;

        let stop_flag = Arc::new(AtomicBool::new(false));
        let thread_stop = Arc::clone(&stop_flag);
        let thread_token = token.clone();

        std::thread::Builder::new()
            .name("hoprelay-askpass".to_string())
            .spawn(move || {
                serve_one_shot(listener, thread_token, otp, timeout, thread_stop);
            })
            .map_err(|e| format!("Could not start askpass thread: {e}"))?;

        Ok(Self {
            port,
            token,
            exe_path,
            stop_flag,
        })
    }

    pub fn env_vars(&self) -> Vec<(String, String)> {
        vec![
            (
                "SSH_ASKPASS".to_string(),
                self.exe_path.to_string_lossy().into_owned(),
            ),
            ("SSH_ASKPASS_REQUIRE".to_string(), "force".to_string()),
            ("DISPLAY".to_string(), "hoprelay:0".to_string()),
            (ENV_ASKPASS_MODE.to_string(), "1".to_string()),
            (ENV_ASKPASS_PORT.to_string(), self.port.to_string()),
            (ENV_ASKPASS_TOKEN.to_string(), self.token.clone()),
        ]
    }
}

impl Drop for OneShotAskpass {
    fn drop(&mut self) {
        self.stop_flag.store(true, Ordering::Release);
        zeroize_string(std::mem::take(&mut self.token));
    }
}

fn serve_one_shot(
    listener: TcpListener,
    expected_token: String,
    otp: String,
    timeout: Duration,
    stop_flag: Arc<AtomicBool>,
) {
    let deadline = Instant::now() + timeout;
    loop {
        if stop_flag.load(Ordering::Acquire) || Instant::now() >= deadline {
            break;
        }
        match listener.accept() {
            Ok((mut stream, _)) => {
                // Close after handling the very first connection attempt (fail-closed one-shot).
                let _ = stream.set_nonblocking(false);
                let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
                let _ = stream.set_write_timeout(Some(IO_TIMEOUT));

                let mut line = String::new();
                let read_ok = BufReader::new(&stream)
                    .take(MAX_LINE_BYTES)
                    .read_line(&mut line)
                    .is_ok();
                if read_ok {
                    let received = line.trim_end_matches(['\r', '\n']);
                    if constant_time_eq(received.as_bytes(), expected_token.as_bytes()) {
                        let _ = stream.write_all(otp.as_bytes());
                        let _ = stream.write_all(b"\n");
                        let _ = stream.flush();
                    }
                }
                zeroize_string(line);
                break;
            }
            Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(POLL_SLEEP);
            }
            Err(_) => {
                break;
            }
        }
    }
    drop(listener);
    zeroize_string(otp);
    zeroize_string(expected_token);
}

/// Rejects host-key confirmation prompts so HopRelay never sends an OTP
/// in response to a "yes/no" host verification prompt.
pub fn is_safe_auth_prompt(prompt: &str) -> bool {
    let trimmed = prompt.trim();
    if trimmed.is_empty() {
        return false;
    }
    let lower = trimmed.to_ascii_lowercase();
    const FORBIDDEN: &[&str] = &[
        "yes/no",
        "authenticity of host",
        "continue connecting",
        "fingerprint",
        "host key",
        "known_hosts",
    ];
    !FORBIDDEN.iter().any(|needle| lower.contains(needle))
}

pub fn fetch_secret_from_server(port: u16, token: &str) -> Result<String, String> {
    let addr = SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port);
    let mut stream = TcpStream::connect_timeout(&addr, IO_TIMEOUT)
        .map_err(|e| format!("Could not connect to askpass server: {e}"))?;
    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
    let _ = stream.set_write_timeout(Some(IO_TIMEOUT));

    stream
        .write_all(token.as_bytes())
        .and_then(|()| stream.write_all(b"\n"))
        .and_then(|()| stream.flush())
        .map_err(|e| format!("Could not send askpass token: {e}"))?;

    let mut response = String::new();
    BufReader::new(&stream)
        .take(MAX_LINE_BYTES)
        .read_line(&mut response)
        .map_err(|e| format!("Could not read askpass response: {e}"))?;

    let trimmed = response.trim_end_matches(['\r', '\n']).to_string();
    zeroize_string(response);
    if trimmed.is_empty() {
        return Err("Askpass server returned no secret".to_string());
    }
    Ok(trimmed)
}

/// Entry point when `hoprelay.exe` is invoked by `ssh.exe` via `SSH_ASKPASS`.
pub fn run_askpass_client() -> i32 {
    let Some(prompt) = std::env::args().nth(1) else {
        return 1;
    };
    if !is_safe_auth_prompt(&prompt) {
        return 1;
    }
    let Ok(port_str) = std::env::var(ENV_ASKPASS_PORT) else {
        return 1;
    };
    let Ok(port) = port_str.parse::<u16>() else {
        return 1;
    };
    let Ok(token) = std::env::var(ENV_ASKPASS_TOKEN) else {
        return 1;
    };
    if token.is_empty() {
        return 1;
    }

    let secret = match fetch_secret_from_server(port, &token) {
        Ok(s) => s,
        Err(_) => {
            zeroize_string(token);
            return 1;
        }
    };
    zeroize_string(token);

    let mut stdout = std::io::stdout();
    let write_res = stdout
        .write_all(secret.as_bytes())
        .and_then(|()| stdout.write_all(b"\n"))
        .and_then(|()| stdout.flush());
    zeroize_string(secret);

    if write_res.is_ok() {
        0
    } else {
        1
    }
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

fn zeroize_string(s: String) {
    let mut bytes = s.into_bytes();
    for b in &mut bytes {
        // SAFETY: `b` is a valid mutable reference to an owned byte in `bytes`.
        unsafe {
            std::ptr::write_volatile(b, 0);
        }
    }
    std::sync::atomic::compiler_fence(Ordering::SeqCst);
}

fn generate_hex_token() -> Result<String, String> {
    let mut bytes = [0u8; 32];
    fill_os_random(&mut bytes)?;
    let mut out = String::with_capacity(bytes.len() * 2);
    const HEX: &[u8; 16] = b"0123456789abcdef";
    for b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    Ok(out)
}

#[cfg(windows)]
fn fill_os_random(buf: &mut [u8]) -> Result<(), String> {
    use windows_sys::Win32::Security::Cryptography::{
        BCryptGenRandom, BCRYPT_USE_SYSTEM_PREFERRED_RNG,
    };
    let status = unsafe {
        BCryptGenRandom(
            std::ptr::null_mut(),
            buf.as_mut_ptr(),
            buf.len() as u32,
            BCRYPT_USE_SYSTEM_PREFERRED_RNG,
        )
    };
    if status != 0 {
        return Err(format!("BCryptGenRandom failed with status 0x{status:08x}"));
    }
    Ok(())
}

#[cfg(not(windows))]
fn fill_os_random(buf: &mut [u8]) -> Result<(), String> {
    let mut file = std::fs::File::open("/dev/urandom")
        .map_err(|e| format!("Could not open /dev/urandom: {e}"))?;
    file.read_exact(buf)
        .map_err(|e| format!("Could not read random bytes: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn valid_token_returns_otp_once_and_closes_listener() {
        let server =
            OneShotAskpass::start_with_timeout("482913".to_string(), Duration::from_secs(5))
                .expect("server should start");

        let first = fetch_secret_from_server(server.port, &server.token)
            .expect("valid token must receive OTP");
        assert_eq!(first, "482913");

        // Give the server thread a brief moment to close the listener.
        let mut second_failed = false;
        for _ in 0..20 {
            if fetch_secret_from_server(server.port, &server.token).is_err() {
                second_failed = true;
                break;
            }
            std::thread::sleep(Duration::from_millis(15));
        }
        assert!(
            second_failed,
            "second askpass request must fail because the server is one-shot"
        );
    }

    #[test]
    fn wrong_token_is_rejected_and_receives_no_otp() {
        let server =
            OneShotAskpass::start_with_timeout("913405".to_string(), Duration::from_secs(5))
                .expect("server should start");

        let wrong_token = "0".repeat(server.token.len());
        assert_ne!(wrong_token, server.token);
        let result = fetch_secret_from_server(server.port, &wrong_token);
        assert!(
            result.is_err(),
            "wrong token must be rejected without receiving OTP"
        );
    }

    #[test]
    fn host_key_confirmation_prompts_are_rejected() {
        assert!(!is_safe_auth_prompt(
            "The authenticity of host 'bastion.example.com (192.0.2.10)' can't be established.\nAre you sure you want to continue connecting (yes/no/[fingerprint])?"
        ));
        assert!(!is_safe_auth_prompt(
            "Are you sure you want to continue connecting (yes/no)?"
        ));
        assert!(!is_safe_auth_prompt(
            "ED25519 key fingerprint is SHA256:abc"
        ));
        assert!(!is_safe_auth_prompt("Host key verification failed."));
        assert!(!is_safe_auth_prompt("   "));

        assert!(is_safe_auth_prompt("Verification code: "));
        assert!(is_safe_auth_prompt(
            "(ops@bastion.example.com) Verification code: "
        ));
        assert!(is_safe_auth_prompt("ops@bastion.example.com's password: "));
    }

    #[test]
    fn env_vars_never_contain_the_otp_secret() {
        let otp = "739201";
        let server = OneShotAskpass::start_with_timeout(otp.to_string(), Duration::from_secs(2))
            .expect("server should start");
        let vars = server.env_vars();
        assert!(vars
            .iter()
            .any(|(k, v)| k == "SSH_ASKPASS_REQUIRE" && v == "force"));
        assert!(vars.iter().any(|(k, v)| k == ENV_ASKPASS_MODE && v == "1"));
        assert!(vars
            .iter()
            .all(|(k, v)| !k.contains(otp) && !v.contains(otp)));
    }
}
