use crate::model::{Gateway, Target};
use crate::paths::{expand_home, AppPaths};
use std::collections::HashMap;
use std::io::Read;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpStream};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

const CREATE_NO_WINDOW: u32 = 0x08000000;
const START_TIMEOUT: Duration = Duration::from_secs(8);

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct TunnelKey {
    pub gateway: String,
    pub service: String,
}

impl TunnelKey {
    pub fn new(gateway: &str, service: &str) -> Self {
        Self {
            gateway: gateway.to_string(),
            service: service.to_string(),
        }
    }

    pub fn browser(gateway: &str) -> Self {
        Self::new(gateway, "browser")
    }
}

#[derive(Clone, Debug)]
pub enum TunnelSpec {
    Service { target: Target },
    Browser { socks_port: u16 },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TunnelState {
    Off,
    Starting,
    Running,
    Failed(String),
}

pub enum TunnelKind<'a> {
    Service { target: &'a Target, local_port: u16 },
    Browser { socks_port: u16 },
}

pub fn tunnel_args(gateway: &Gateway, kind: TunnelKind<'_>, paths: &AppPaths) -> Vec<String> {
    let home = std::env::var("HOPRELAY_HOME")
        .ok()
        .or_else(|| std::env::var("USERPROFILE").ok())
        .unwrap_or_else(|| "~".to_string());
    let identity = expand_home(&gateway.identity_file, std::path::Path::new(&home))
        .to_string_lossy()
        .into_owned();
    let mut args = vec![
        "-F".to_string(),
        "none".to_string(),
        "-N".to_string(),
        "-T".to_string(),
        "-o".to_string(),
        "BatchMode=yes".to_string(),
        "-o".to_string(),
        "ConnectTimeout=5".to_string(),
        "-o".to_string(),
        "IdentitiesOnly=yes".to_string(),
        "-o".to_string(),
        "ExitOnForwardFailure=yes".to_string(),
        "-o".to_string(),
        "ServerAliveInterval=15".to_string(),
        "-o".to_string(),
        "ServerAliveCountMax=2".to_string(),
        "-o".to_string(),
        format!(
            "UserKnownHostsFile={}",
            paths.known_hosts_path.to_string_lossy()
        ),
        "-i".to_string(),
        identity,
        "-p".to_string(),
        gateway.port.to_string(),
        "-l".to_string(),
        gateway.user.clone(),
    ];
    match kind {
        TunnelKind::Service { target, local_port } => {
            args.push("-L".to_string());
            args.push(format!(
                "127.0.0.1:{local_port}:{}:{}",
                target.host, target.port
            ));
        }
        TunnelKind::Browser { socks_port } => {
            args.push("-D".to_string());
            args.push(format!("127.0.0.1:{socks_port}"));
        }
    }
    args.push("--".to_string());
    args.push(gateway.host.clone());
    args
}

struct ChildEntry {
    child: Child,
    local_port: u16,
    started_at: Instant,
    running: bool,
}

pub struct TunnelManager {
    program: String,
    program_args: Vec<String>,
    children: HashMap<TunnelKey, ChildEntry>,
    failures: HashMap<TunnelKey, String>,
    #[cfg(windows)]
    job: Option<crate::job::Job>,
}

impl Default for TunnelManager {
    fn default() -> Self {
        Self::new()
    }
}

impl TunnelManager {
    pub fn new() -> Self {
        Self {
            program: "ssh".to_string(),
            program_args: Vec::new(),
            children: HashMap::new(),
            failures: HashMap::new(),
            #[cfg(windows)]
            job: crate::job::Job::create(),
        }
    }

    #[allow(dead_code)]
    pub fn with_program(program: impl Into<String>) -> Self {
        Self {
            program: program.into(),
            program_args: Vec::new(),
            children: HashMap::new(),
            failures: HashMap::new(),
            #[cfg(windows)]
            job: crate::job::Job::create(),
        }
    }

    #[allow(dead_code)]
    pub fn with_program_args(program: impl Into<String>, program_args: Vec<String>) -> Self {
        Self {
            program: program.into(),
            program_args,
            children: HashMap::new(),
            failures: HashMap::new(),
            #[cfg(windows)]
            job: crate::job::Job::create(),
        }
    }

    pub fn start(
        &mut self,
        key: TunnelKey,
        gateway: &Gateway,
        spec: TunnelSpec,
        paths: &AppPaths,
    ) -> Result<(), String> {
        self.stop(&key);
        self.failures.remove(&key);
        let (kind, local_port) = match &spec {
            TunnelSpec::Service { target } => {
                let local_port = target
                    .local_port
                    .ok_or_else(|| format!("{} has no local port.", target.name))?;
                (TunnelKind::Service { target, local_port }, local_port)
            }
            TunnelSpec::Browser { socks_port } => (
                TunnelKind::Browser {
                    socks_port: *socks_port,
                },
                *socks_port,
            ),
        };
        let args = tunnel_args(gateway, kind, paths);
        let mut command = Command::new(&self.program);
        command
            .args(&self.program_args)
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            command.creation_flags(CREATE_NO_WINDOW);
        }
        let child = command
            .spawn()
            .map_err(|e| format!("Could not start {}: {e}", self.program))?;
        #[cfg(windows)]
        if let Some(job) = &self.job {
            job.assign_process(child.id());
        }
        self.children.insert(
            key,
            ChildEntry {
                child,
                local_port,
                started_at: Instant::now(),
                running: false,
            },
        );
        Ok(())
    }

    pub fn stop(&mut self, key: &TunnelKey) {
        if let Some(mut entry) = self.children.remove(key) {
            // Best-effort cleanup: the process may already have exited on its own.
            let _ = entry.child.kill();
            let _ = entry.child.wait();
        }
        self.failures.remove(key);
    }

    pub fn stop_all(&mut self) {
        let keys: Vec<TunnelKey> = self.children.keys().cloned().collect();
        for key in keys {
            self.stop(&key);
        }
    }

    pub fn poll(&mut self) {
        let keys: Vec<TunnelKey> = self.children.keys().cloned().collect();
        for key in keys {
            let mut failure = None;
            let mut remove_dead = false;
            if let Some(entry) = self.children.get_mut(&key) {
                match entry.child.try_wait() {
                    Ok(Some(_)) => {
                        let mut text = String::new();
                        if let Some(mut stderr) = entry.child.stderr.take() {
                            // Best-effort diagnostic: a partial or missing stderr still leaves a useful fallback message.
                            let _ = stderr.read_to_string(&mut text);
                        }
                        let trimmed = text.trim().to_string();
                        let last = trimmed
                            .lines()
                            .last()
                            .unwrap_or("ssh exited")
                            .trim()
                            .to_string();
                        failure = Some(if last.is_empty() {
                            "ssh exited".to_string()
                        } else {
                            last
                        });
                        remove_dead = true;
                    }
                    Ok(None) => {
                        if !entry.running && local_port_accepts(entry.local_port) {
                            entry.running = true;
                        }
                        if !entry.running && entry.started_at.elapsed() >= START_TIMEOUT {
                            // Best-effort cleanup: the process is about to be reported as failed either way.
                            let _ = entry.child.kill();
                            let _ = entry.child.wait();
                            failure =
                                Some(format!("Timed out opening 127.0.0.1:{}", entry.local_port));
                            remove_dead = true;
                        }
                    }
                    Err(error) => {
                        failure = Some(format!("Could not watch ssh: {error}"));
                        remove_dead = true;
                    }
                }
            }
            if remove_dead {
                self.children.remove(&key);
                if let Some(error) = failure {
                    self.failures.insert(key, error);
                }
            }
        }
    }

    pub fn state(&self, key: &TunnelKey) -> TunnelState {
        if let Some(entry) = self.children.get(key) {
            return if entry.running {
                TunnelState::Running
            } else {
                TunnelState::Starting
            };
        }
        if let Some(error) = self.failures.get(key) {
            return TunnelState::Failed(error.clone());
        }
        TunnelState::Off
    }
}

impl Drop for TunnelManager {
    fn drop(&mut self) {
        self.stop_all();
    }
}

fn local_port_accepts(port: u16) -> bool {
    let address = SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port);
    TcpStream::connect_timeout(&address, Duration::from_millis(10)).is_ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn gateway() -> Gateway {
        Gateway {
            name: "hp-laptop".to_string(),
            host: "192.0.2.11".to_string(),
            port: 22,
            user: "dev".to_string(),
            identity_file: r"C:\Users\Alex Example\keys\hoprelay_ed25519".to_string(),
            socks_port: Some(1080),
            vpn_adapter_pattern: Some("Fortinet*".to_string()),
            targets: Vec::new(),
        }
    }

    fn paths() -> AppPaths {
        AppPaths::from_values(
            Some(r"C:\Users\me\AppData\Roaming"),
            Some(r"C:\Users\me"),
            Some(r"C:\Users\me\AppData\Local"),
            Some(r"D:\sandbox".to_string()),
        )
    }

    fn target() -> Target {
        Target {
            name: "bastion".to_string(),
            host: "bastion.example.com".to_string(),
            port: 22,
            user: None,
            identity_file: None,
            local_port: Some(2222),
        }
    }

    #[test]
    fn service_args_match_the_contract_and_keep_identity_one_argument() {
        let target = target();
        let args = tunnel_args(
            &gateway(),
            TunnelKind::Service {
                target: &target,
                local_port: 2222,
            },
            &paths(),
        );
        let expected = vec![
            "-F",
            "none",
            "-N",
            "-T",
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=5",
            "-o",
            "IdentitiesOnly=yes",
            "-o",
            "ExitOnForwardFailure=yes",
            "-o",
            "ServerAliveInterval=15",
            "-o",
            "ServerAliveCountMax=2",
            "-o",
            "UserKnownHostsFile=D:\\sandbox\\known_hosts",
            "-i",
            r"C:\Users\Alex Example\keys\hoprelay_ed25519",
            "-p",
            "22",
            "-l",
            "dev",
            "-L",
            "127.0.0.1:2222:bastion.example.com:22",
            "--",
            "192.0.2.11",
        ];
        assert_eq!(
            args.iter().map(String::as_str).collect::<Vec<_>>(),
            expected
        );
    }

    #[test]
    fn browser_args_match_the_contract() {
        let args = tunnel_args(
            &gateway(),
            TunnelKind::Browser { socks_port: 1080 },
            &paths(),
        );
        assert!(args.contains(&"-D".to_string()));
        assert!(args.contains(&"127.0.0.1:1080".to_string()));
        assert!(!args.contains(&"-L".to_string()));
    }

    fn write_script(dir: &tempfile::TempDir, name: &str, body: &str) -> String {
        let path = dir.path().join(name);
        let mut file = std::fs::File::create(&path).unwrap();
        file.write_all(body.as_bytes()).unwrap();
        path.to_string_lossy().into_owned()
    }

    fn powershell_manager(script: String) -> TunnelManager {
        TunnelManager::with_program_args(
            "powershell.exe",
            vec![
                "-NoProfile".to_string(),
                "-ExecutionPolicy".to_string(),
                "Bypass".to_string(),
                "-File".to_string(),
                script,
            ],
        )
    }

    #[test]
    fn immediately_exiting_program_becomes_failed_with_stderr_text() {
        let dir = tempfile::tempdir().unwrap();
        let script = write_script(
            &dir,
            "fail.ps1",
            "[Console]::Error.Write('tunnel failure from test'); exit 17\n",
        );
        let mut manager = powershell_manager(script);
        let key = TunnelKey::new("hp-laptop", "bastion");
        manager
            .start(
                key.clone(),
                &gateway(),
                TunnelSpec::Service { target: target() },
                &paths(),
            )
            .unwrap();
        for _ in 0..80 {
            manager.poll();
            if matches!(manager.state(&key), TunnelState::Failed(_)) {
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        assert_eq!(
            manager.state(&key),
            TunnelState::Failed("tunnel failure from test".to_string())
        );
    }

    #[test]
    fn stop_kills_a_long_running_program() {
        let dir = tempfile::tempdir().unwrap();
        let script = write_script(
            &dir,
            "wait.ps1",
            "while ($true) { Start-Sleep -Milliseconds 200 }\n",
        );
        let mut manager = powershell_manager(script);
        let key = TunnelKey::new("hp-laptop", "bastion");
        manager
            .start(
                key.clone(),
                &gateway(),
                TunnelSpec::Service { target: target() },
                &paths(),
            )
            .unwrap();
        std::thread::sleep(Duration::from_millis(150));
        manager.stop(&key);
        assert_eq!(manager.state(&key), TunnelState::Off);
    }
}
