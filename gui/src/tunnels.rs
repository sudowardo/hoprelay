use crate::askpass::OneShotAskpass;
use crate::model::{Gateway, Target, ViaBastion};
use crate::paths::{expand_home, AppPaths};
use std::collections::HashMap;
use std::io::Read;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

const CREATE_NO_WINDOW: u32 = 0x0800_0000;
const CREATE_NEW_CONSOLE: u32 = 0x0000_0010;
const START_TIMEOUT: Duration = Duration::from_secs(8);
const HEADLESS_BASTION_TIMEOUT: Duration = Duration::from_secs(20);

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
    Service {
        target: Box<Target>,
        otp: Option<String>,
    },
    Browser {
        socks_port: u16,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TunnelState {
    Off,
    Starting,
    WaitingForAuth,
    Running,
    Failed(String),
}

pub enum TunnelKind<'a> {
    Service { target: &'a Target, local_port: u16 },
    Browser { socks_port: u16 },
}

fn home_dir_str() -> String {
    std::env::var("HOPRELAY_HOME")
        .ok()
        .or_else(|| std::env::var("USERPROFILE").ok())
        .unwrap_or_else(|| "~".to_string())
}

fn gateway_base_args(gateway: &Gateway, paths: &AppPaths) -> Vec<String> {
    let home = home_dir_str();
    let identity = expand_home(&gateway.identity_file, std::path::Path::new(&home))
        .to_string_lossy()
        .into_owned();
    vec![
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
    ]
}

pub fn tunnel_args(gateway: &Gateway, kind: TunnelKind<'_>, paths: &AppPaths) -> Vec<String> {
    let mut args = gateway_base_args(gateway, paths);
    match kind {
        TunnelKind::Service { target, local_port } => {
            let bind_addr = target.effective_bind_address();
            args.push("-L".to_string());
            args.push(format!(
                "{bind_addr}:{local_port}:{}:{}",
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

pub fn via_bastion_hop0_args(
    gateway: &Gateway,
    bastion: &ViaBastion,
    ephemeral_port: u16,
    paths: &AppPaths,
) -> Vec<String> {
    let mut args = gateway_base_args(gateway, paths);
    args.push("-L".to_string());
    args.push(format!(
        "127.0.0.1:{ephemeral_port}:{}:{}",
        bastion.host, bastion.port
    ));
    args.push("--".to_string());
    args.push(gateway.host.clone());
    args
}

fn posix_single_quote(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\\''"))
}

pub fn via_bastion_inner_command(target: &Target, bastion: &ViaBastion) -> String {
    let forward = format!(
        "127.0.0.1:{}:{}:{}",
        bastion.forward_port, bastion.remote_bind_host, target.port
    );
    let destination = match target.user.as_deref().filter(|u| !u.trim().is_empty()) {
        Some(user) => format!("{user}@{}", target.host),
        None => target.host.clone(),
    };
    let mode_flag = if bastion.open_shell { "-t" } else { "-N" };
    format!(
        "ssh -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=2 -L {} {} -- {}",
        posix_single_quote(&forward),
        mode_flag,
        posix_single_quote(&destination)
    )
}

pub fn via_bastion_interactive_args(
    target: &Target,
    bastion: &ViaBastion,
    local_port: u16,
    ephemeral_port: u16,
) -> Vec<String> {
    let home = home_dir_str();
    let identity = expand_home(&bastion.identity_file, std::path::Path::new(&home))
        .to_string_lossy()
        .into_owned();
    let bind_addr = target.effective_bind_address();
    vec![
        "-F".to_string(),
        "none".to_string(),
        "-t".to_string(),
        "-o".to_string(),
        "IdentitiesOnly=yes".to_string(),
        "-o".to_string(),
        "ExitOnForwardFailure=yes".to_string(),
        "-o".to_string(),
        "ServerAliveInterval=15".to_string(),
        "-o".to_string(),
        "ServerAliveCountMax=2".to_string(),
        "-o".to_string(),
        format!("HostKeyAlias={}", bastion.host),
        "-i".to_string(),
        identity,
        "-p".to_string(),
        ephemeral_port.to_string(),
        "-l".to_string(),
        bastion.user.clone(),
        "-L".to_string(),
        format!(
            "{bind_addr}:{local_port}:127.0.0.1:{}",
            bastion.forward_port
        ),
        "--".to_string(),
        "127.0.0.1".to_string(),
        via_bastion_inner_command(target, bastion),
    ]
}

pub fn via_bastion_headless_args(
    target: &Target,
    bastion: &ViaBastion,
    local_port: u16,
    ephemeral_port: u16,
) -> Vec<String> {
    let home = home_dir_str();
    let identity = expand_home(&bastion.identity_file, std::path::Path::new(&home))
        .to_string_lossy()
        .into_owned();
    let bind_addr = target.effective_bind_address();
    vec![
        "-F".to_string(),
        "none".to_string(),
        "-T".to_string(),
        "-o".to_string(),
        "IdentitiesOnly=yes".to_string(),
        "-o".to_string(),
        "ExitOnForwardFailure=yes".to_string(),
        "-o".to_string(),
        "ServerAliveInterval=15".to_string(),
        "-o".to_string(),
        "ServerAliveCountMax=2".to_string(),
        "-o".to_string(),
        format!("HostKeyAlias={}", bastion.host),
        "-o".to_string(),
        "NumberOfPasswordPrompts=1".to_string(),
        "-o".to_string(),
        "ConnectTimeout=10".to_string(),
        "-i".to_string(),
        identity,
        "-p".to_string(),
        ephemeral_port.to_string(),
        "-l".to_string(),
        bastion.user.clone(),
        "-L".to_string(),
        format!(
            "{bind_addr}:{local_port}:127.0.0.1:{}",
            bastion.forward_port
        ),
        "--".to_string(),
        "127.0.0.1".to_string(),
        via_bastion_inner_command(target, bastion),
    ]
}

struct PendingBastion {
    target: Target,
    bastion: ViaBastion,
    local_port: u16,
    ephemeral_port: u16,
    otp: Option<String>,
}

enum NextBastion {
    Interactive(Vec<String>),
    Headless { args: Vec<String>, otp: String },
}

struct ChildEntry {
    child: Child,
    bastion_child: Option<Child>,
    bastion_headless: bool,
    bastion_started_at: Option<Instant>,
    askpass: Option<OneShotAskpass>,
    pending_bastion: Option<PendingBastion>,
    bind_addr: Ipv4Addr,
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

    fn spawn_silent(&self, args: Vec<String>) -> Result<Child, String> {
        self.spawn_silent_with_env(args, &[])
    }

    fn spawn_silent_with_env(
        &self,
        args: Vec<String>,
        env_vars: &[(String, String)],
    ) -> Result<Child, String> {
        let mut command = Command::new(&self.program);
        command
            .args(&self.program_args)
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped());
        for (key, value) in env_vars {
            command.env(key, value);
        }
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
        Ok(child)
    }

    fn spawn_interactive(&self, args: Vec<String>) -> Result<Child, String> {
        let mut command = Command::new(&self.program);
        command
            .args(&self.program_args)
            .args(args)
            .stdin(Stdio::inherit())
            .stdout(Stdio::inherit())
            .stderr(Stdio::inherit());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            command.creation_flags(CREATE_NEW_CONSOLE);
        }
        let child = command
            .spawn()
            .map_err(|e| format!("Could not open interactive {}: {e}", self.program))?;
        #[cfg(windows)]
        if let Some(job) = &self.job {
            job.assign_process(child.id());
        }
        Ok(child)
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
        match spec {
            TunnelSpec::Service { target, otp } => {
                let target = *target;
                let local_port = target
                    .local_port
                    .ok_or_else(|| format!("{} has no local port.", target.name))?;
                let bind_addr = target
                    .effective_bind_address()
                    .parse::<Ipv4Addr>()
                    .unwrap_or(Ipv4Addr::LOCALHOST);
                if let Some(bastion) = target.via_bastion.clone() {
                    let ephemeral_port = pick_ephemeral_port()?;
                    let args = via_bastion_hop0_args(gateway, &bastion, ephemeral_port, paths);
                    let child = self.spawn_silent(args)?;
                    let effective_otp = if bastion.open_shell { None } else { otp };
                    self.children.insert(
                        key,
                        ChildEntry {
                            child,
                            bastion_child: None,
                            bastion_headless: false,
                            bastion_started_at: None,
                            askpass: None,
                            pending_bastion: Some(PendingBastion {
                                target,
                                bastion,
                                local_port,
                                ephemeral_port,
                                otp: effective_otp,
                            }),
                            bind_addr,
                            local_port,
                            started_at: Instant::now(),
                            running: false,
                        },
                    );
                } else {
                    let args = tunnel_args(
                        gateway,
                        TunnelKind::Service {
                            target: &target,
                            local_port,
                        },
                        paths,
                    );
                    let child = self.spawn_silent(args)?;
                    self.children.insert(
                        key,
                        ChildEntry {
                            child,
                            bastion_child: None,
                            bastion_headless: false,
                            bastion_started_at: None,
                            askpass: None,
                            pending_bastion: None,
                            bind_addr,
                            local_port,
                            started_at: Instant::now(),
                            running: false,
                        },
                    );
                }
            }
            TunnelSpec::Browser { socks_port } => {
                let args = tunnel_args(gateway, TunnelKind::Browser { socks_port }, paths);
                let child = self.spawn_silent(args)?;
                self.children.insert(
                    key,
                    ChildEntry {
                        child,
                        bastion_child: None,
                        bastion_headless: false,
                        bastion_started_at: None,
                        askpass: None,
                        pending_bastion: None,
                        bind_addr: Ipv4Addr::LOCALHOST,
                        local_port: socks_port,
                        started_at: Instant::now(),
                        running: false,
                    },
                );
            }
        }
        Ok(())
    }

    pub fn stop(&mut self, key: &TunnelKey) {
        if let Some(mut entry) = self.children.remove(key) {
            if let Some(mut bastion) = entry.bastion_child.take() {
                // Best-effort cleanup: the interactive bastion session may already have exited.
                let _ = bastion.kill();
                let _ = bastion.wait();
            }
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
            let mut spawn_next: Option<NextBastion> = None;

            if let Some(entry) = self.children.get_mut(&key) {
                match entry.child.try_wait() {
                    Ok(Some(_)) => {
                        entry.askpass = None;
                        if let Some(mut bastion) = entry.bastion_child.take() {
                            let _ = bastion.kill();
                            let _ = bastion.wait();
                        }
                        failure = Some(read_stderr_last_line(&mut entry.child));
                        remove_dead = true;
                    }
                    Ok(None) => {
                        if let Some(pending) = entry.pending_bastion.as_mut() {
                            if endpoint_accepts(Ipv4Addr::LOCALHOST, pending.ephemeral_port) {
                                if let Some(otp) = pending.otp.take() {
                                    let args = via_bastion_headless_args(
                                        &pending.target,
                                        &pending.bastion,
                                        pending.local_port,
                                        pending.ephemeral_port,
                                    );
                                    spawn_next = Some(NextBastion::Headless { args, otp });
                                } else {
                                    let args = via_bastion_interactive_args(
                                        &pending.target,
                                        &pending.bastion,
                                        pending.local_port,
                                        pending.ephemeral_port,
                                    );
                                    spawn_next = Some(NextBastion::Interactive(args));
                                }
                            } else if entry.started_at.elapsed() >= START_TIMEOUT {
                                let _ = entry.child.kill();
                                let _ = entry.child.wait();
                                failure = Some(format!(
                                    "Timed out reaching bastion {}:{}",
                                    pending.bastion.host, pending.bastion.port
                                ));
                                remove_dead = true;
                            }
                        } else if let Some(bastion) = entry.bastion_child.as_mut() {
                            match bastion.try_wait() {
                                Ok(Some(status)) => {
                                    entry.askpass = None;
                                    let _ = entry.child.kill();
                                    let _ = entry.child.wait();
                                    if !entry.running && !status.success() {
                                        if entry.bastion_headless {
                                            failure = Some(read_headless_bastion_error(bastion));
                                        } else {
                                            failure = Some(
                                                "Bastion session closed before tunnel opened"
                                                    .to_string(),
                                            );
                                        }
                                    }
                                    remove_dead = true;
                                }
                                Ok(None) => {
                                    if !entry.running
                                        && endpoint_accepts(entry.bind_addr, entry.local_port)
                                    {
                                        entry.running = true;
                                        entry.askpass = None;
                                    } else if !entry.running
                                        && entry.bastion_headless
                                        && entry.bastion_started_at.is_some_and(|t| {
                                            t.elapsed() >= HEADLESS_BASTION_TIMEOUT
                                        })
                                    {
                                        entry.askpass = None;
                                        let _ = bastion.kill();
                                        let _ = bastion.wait();
                                        let _ = entry.child.kill();
                                        let _ = entry.child.wait();
                                        failure = Some(
                                            "Timed out authenticating with bastion".to_string(),
                                        );
                                        remove_dead = true;
                                    }
                                }
                                Err(error) => {
                                    entry.askpass = None;
                                    let _ = entry.child.kill();
                                    let _ = entry.child.wait();
                                    failure = Some(format!("Could not watch bastion ssh: {error}"));
                                    remove_dead = true;
                                }
                            }
                        } else {
                            if !entry.running && endpoint_accepts(entry.bind_addr, entry.local_port)
                            {
                                entry.running = true;
                            }
                            if !entry.running && entry.started_at.elapsed() >= START_TIMEOUT {
                                // Best-effort cleanup: the process is about to be reported as failed either way.
                                let _ = entry.child.kill();
                                let _ = entry.child.wait();
                                failure = Some(format!(
                                    "Timed out opening {}:{}",
                                    entry.bind_addr, entry.local_port
                                ));
                                remove_dead = true;
                            }
                        }
                    }
                    Err(error) => {
                        entry.askpass = None;
                        if let Some(mut bastion) = entry.bastion_child.take() {
                            let _ = bastion.kill();
                            let _ = bastion.wait();
                        }
                        failure = Some(format!("Could not watch ssh: {error}"));
                        remove_dead = true;
                    }
                }
            }

            if let Some(next) = spawn_next {
                match next {
                    NextBastion::Interactive(interactive_args) => {
                        match self.spawn_interactive(interactive_args) {
                            Ok(bastion_child) => {
                                if let Some(entry) = self.children.get_mut(&key) {
                                    entry.pending_bastion = None;
                                    entry.bastion_child = Some(bastion_child);
                                    entry.bastion_headless = false;
                                    entry.bastion_started_at = Some(Instant::now());
                                }
                            }
                            Err(err) => {
                                if let Some(entry) = self.children.get_mut(&key) {
                                    let _ = entry.child.kill();
                                    let _ = entry.child.wait();
                                }
                                failure = Some(err);
                                remove_dead = true;
                            }
                        }
                    }
                    NextBastion::Headless { args, otp } => match OneShotAskpass::start(otp) {
                        Ok(askpass) => {
                            let env_vars = askpass.env_vars();
                            match self.spawn_silent_with_env(args, &env_vars) {
                                Ok(bastion_child) => {
                                    if let Some(entry) = self.children.get_mut(&key) {
                                        entry.pending_bastion = None;
                                        entry.bastion_child = Some(bastion_child);
                                        entry.bastion_headless = true;
                                        entry.bastion_started_at = Some(Instant::now());
                                        entry.askpass = Some(askpass);
                                    }
                                }
                                Err(err) => {
                                    drop(askpass);
                                    if let Some(entry) = self.children.get_mut(&key) {
                                        let _ = entry.child.kill();
                                        let _ = entry.child.wait();
                                    }
                                    failure = Some(err);
                                    remove_dead = true;
                                }
                            }
                        }
                        Err(err) => {
                            if let Some(entry) = self.children.get_mut(&key) {
                                let _ = entry.child.kill();
                                let _ = entry.child.wait();
                            }
                            failure = Some(err);
                            remove_dead = true;
                        }
                    },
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
            if entry.running {
                return TunnelState::Running;
            }
            if entry.bastion_child.is_some() && !entry.bastion_headless {
                return TunnelState::WaitingForAuth;
            }
            return TunnelState::Starting;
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

fn read_stderr_last_line(child: &mut Child) -> String {
    let mut text = String::new();
    if let Some(mut stderr) = child.stderr.take() {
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
    if last.is_empty() {
        "ssh exited".to_string()
    } else {
        last
    }
}

fn read_headless_bastion_error(child: &mut Child) -> String {
    let mut text = String::new();
    if let Some(mut stderr) = child.stderr.take() {
        // Best-effort diagnostic: a partial or missing stderr still leaves a useful fallback message.
        let _ = stderr.read_to_string(&mut text);
    }
    format_bastion_stderr(&text)
}

fn format_bastion_stderr(stderr_text: &str) -> String {
    let lower = stderr_text.to_ascii_lowercase();
    if lower.contains("host key verification failed") {
        return "Bastion host key not trusted yet — trust it once via shell or ssh".to_string();
    }
    if lower.contains("permission denied") {
        return "Verification code rejected or permission denied".to_string();
    }
    stderr_text
        .lines()
        .rev()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .map(str::to_string)
        .unwrap_or_else(|| "Bastion session closed before tunnel opened".to_string())
}

fn pick_ephemeral_port() -> Result<u16, String> {
    let listener = TcpListener::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
        .map_err(|e| format!("Could not reserve a local port for bastion hop: {e}"))?;
    let port = listener
        .local_addr()
        .map_err(|e| format!("Could not read reserved local port: {e}"))?
        .port();
    drop(listener);
    Ok(port)
}

fn endpoint_accepts(bind_addr: Ipv4Addr, port: u16) -> bool {
    let address = SocketAddr::new(IpAddr::V4(bind_addr), port);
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
            bind_address: None,
            map_host: false,
            local_hostname: None,
            via_bastion: None,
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
    fn service_args_honor_custom_loopback_bind_address() {
        let mut t = target();
        t.host = "alfresco-dev.example.com".to_string();
        t.port = 443;
        t.local_port = Some(443);
        t.bind_address = Some("127.0.10.1".to_string());
        t.map_host = true;
        let args = tunnel_args(
            &gateway(),
            TunnelKind::Service {
                target: &t,
                local_port: 443,
            },
            &paths(),
        );
        assert!(args.contains(&"127.0.10.1:443:alfresco-dev.example.com:443".to_string()));
    }

    #[test]
    fn via_bastion_args_build_two_stage_hop_and_safe_inner_command() {
        let bastion = ViaBastion {
            host: "bastion.example.com".to_string(),
            port: 22,
            user: "ops".to_string(),
            identity_file: r"C:\Users\Alex Example\keys\bastion_rsa".to_string(),
            forward_port: 5433,
            remote_bind_host: "127.0.0.1".to_string(),
            open_shell: true,
        };
        let mut t = target();
        t.name = "postgres".to_string();
        t.host = "192.0.2.50".to_string();
        t.port = 5432;
        t.user = Some("migrator".to_string());
        t.local_port = Some(5432);
        t.bind_address = Some("127.0.10.2".to_string());
        t.via_bastion = Some(bastion.clone());

        let hop0 = via_bastion_hop0_args(&gateway(), &bastion, 49152, &paths());
        assert!(hop0.contains(&"127.0.0.1:49152:bastion.example.com:22".to_string()));
        assert_eq!(hop0.last().map(String::as_str), Some("192.0.2.11"));

        let hop1 = via_bastion_interactive_args(&t, &bastion, 5432, 49152);
        assert!(hop1.contains(&"HostKeyAlias=bastion.example.com".to_string()));
        assert!(hop1.contains(&"127.0.10.2:5432:127.0.0.1:5433".to_string()));
        assert!(hop1.contains(&"-t".to_string()));
        let remote_cmd = hop1.last().unwrap();
        assert!(remote_cmd.contains("'127.0.0.1:5433:127.0.0.1:5432'"));
        assert!(remote_cmd.contains(" -t -- 'migrator@192.0.2.50'"));

        let mut no_shell = bastion;
        no_shell.open_shell = false;
        let inner_no_shell = via_bastion_inner_command(&t, &no_shell);
        assert!(inner_no_shell.contains(" -N -- 'migrator@192.0.2.50'"));
    }

    #[test]
    fn via_bastion_headless_args_disable_pty_and_use_non_shell_inner_command() {
        let bastion = ViaBastion {
            host: "bastion.example.com".to_string(),
            port: 22,
            user: "ops".to_string(),
            identity_file: r"C:\Users\Alex Example\keys\bastion_rsa".to_string(),
            forward_port: 5433,
            remote_bind_host: "127.0.0.1".to_string(),
            open_shell: false,
        };
        let mut t = target();
        t.name = "postgres".to_string();
        t.host = "192.0.2.50".to_string();
        t.port = 5432;
        t.user = Some("migrator".to_string());
        t.local_port = Some(5432);
        t.bind_address = Some("127.0.10.2".to_string());
        t.via_bastion = Some(bastion.clone());

        let args = via_bastion_headless_args(&t, &bastion, 5432, 49152);
        assert!(args.contains(&"-T".to_string()));
        assert!(!args.contains(&"-t".to_string()));
        assert!(args.contains(&"HostKeyAlias=bastion.example.com".to_string()));
        assert!(args.contains(&"NumberOfPasswordPrompts=1".to_string()));
        assert!(args.contains(&"ConnectTimeout=10".to_string()));
        assert!(args.contains(&"127.0.10.2:5432:127.0.0.1:5433".to_string()));
        let remote_cmd = args.last().unwrap();
        assert!(remote_cmd.contains(" -N -- 'migrator@192.0.2.50'"));
        assert!(!remote_cmd.contains(" -t "));
    }

    #[test]
    fn headless_bastion_stderr_maps_known_errors() {
        assert_eq!(
            format_bastion_stderr("Host key verification failed.\r\n"),
            "Bastion host key not trusted yet — trust it once via shell or ssh"
        );
        assert_eq!(
            format_bastion_stderr("ops@127.0.0.1: Permission denied (keyboard-interactive).\n"),
            "Verification code rejected or permission denied"
        );
        assert_eq!(
            format_bastion_stderr(
                "line one\nchannel 0: open failed: administratively prohibited\n\n"
            ),
            "channel 0: open failed: administratively prohibited"
        );
        assert_eq!(
            format_bastion_stderr("   \n"),
            "Bastion session closed before tunnel opened"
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
                TunnelSpec::Service {
                    target: Box::new(target()),
                    otp: None,
                },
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
                TunnelSpec::Service {
                    target: Box::new(target()),
                    otp: None,
                },
                &paths(),
            )
            .unwrap();
        std::thread::sleep(Duration::from_millis(150));
        manager.stop(&key);
        assert_eq!(manager.state(&key), TunnelState::Off);
    }
}
