use std::io::Write;
use std::path::Path;
use std::process::Command;

#[cfg(windows)]
use std::os::windows::process::CommandExt;

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

pub fn scan(host: &str, port: u16) -> Result<String, String> {
    let mut command = Command::new("ssh-keyscan");
    command
        .arg("-T")
        .arg("5")
        .arg("-t")
        .arg("ed25519")
        .arg("-p")
        .arg(port.to_string())
        .arg("--")
        .arg(host);
    #[cfg(windows)]
    command.creation_flags(CREATE_NO_WINDOW);
    let output = command
        .output()
        .map_err(|e| format!("Could not start ssh-keyscan: {e}"))?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        return Err(if stderr.is_empty() {
            format!(
                "ssh-keyscan failed with exit code {:?}",
                output.status.code()
            )
        } else {
            stderr
        });
    }
    String::from_utf8_lossy(&output.stdout)
        .lines()
        .map(str::trim)
        .find(|line| !line.is_empty() && !line.starts_with('#'))
        .map(str::to_string)
        .ok_or_else(|| "ssh-keyscan did not return an ed25519 host key.".to_string())
}

pub fn parse_fingerprint_output(output: &str) -> Option<String> {
    output
        .split_whitespace()
        .find(|token| token.starts_with("SHA256:"))
        .map(str::to_string)
}

pub fn fingerprint(line: &str) -> Result<String, String> {
    let mut file_path = std::env::temp_dir();
    file_path.push(format!(
        "hoprelay-hostkey-{}-{}.pub",
        std::process::id(),
        unique_suffix()
    ));
    std::fs::write(&file_path, format!("{line}\n"))
        .map_err(|e| format!("Could not write temporary host key file: {e}"))?;
    let result = fingerprint_file(&file_path);
    // Best-effort cleanup: the fingerprint result is already known and the file holds only a public key.
    let _ = std::fs::remove_file(&file_path);
    result
}

fn fingerprint_file(path: &Path) -> Result<String, String> {
    let mut command = Command::new("ssh-keygen");
    command.arg("-lf").arg(path);
    #[cfg(windows)]
    command.creation_flags(CREATE_NO_WINDOW);
    let output = command
        .output()
        .map_err(|e| format!("Could not start ssh-keygen: {e}"))?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        return Err(if stderr.is_empty() {
            "ssh-keygen could not read the scanned host key.".to_string()
        } else {
            stderr
        });
    }
    let stdout = String::from_utf8_lossy(&output.stdout);
    parse_fingerprint_output(&stdout)
        .ok_or_else(|| "ssh-keygen output did not contain a SHA256 fingerprint.".to_string())
}

fn unique_suffix() -> u128 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or_default()
}

pub fn trust(known_hosts_path: &Path, line: &str) -> Result<(), String> {
    if let Some(parent) = known_hosts_path.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| format!("Could not create {}: {e}", parent.display()))?;
    }
    let existing = if known_hosts_path.exists() {
        std::fs::read_to_string(known_hosts_path)
            .map_err(|e| format!("Could not read {}: {e}", known_hosts_path.display()))?
    } else {
        String::new()
    };
    if existing.lines().any(|existing_line| existing_line == line) {
        return Ok(());
    }
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(known_hosts_path)
        .map_err(|e| format!("Could not open {}: {e}", known_hosts_path.display()))?;
    if !existing.is_empty() && !existing.ends_with('\n') {
        file.write_all(b"\n")
            .map_err(|e| format!("Could not write newline: {e}"))?;
    }
    writeln!(file, "{line}").map_err(|e| format!("Could not append trusted host key: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_fingerprint_token_from_keygen_output() {
        let output = "256 SHA256:abc123XYZ/+/= comment (ED25519)\n";
        assert_eq!(
            parse_fingerprint_output(output),
            Some("SHA256:abc123XYZ/+/=".to_string())
        );
        assert_eq!(parse_fingerprint_output("no fingerprint"), None);
    }

    #[test]
    fn trust_creates_appends_newline_and_is_idempotent() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("ssh").join("known_hosts");
        let line = "gateway.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexample=";
        trust(&path, line).unwrap();
        assert_eq!(std::fs::read_to_string(&path).unwrap(), format!("{line}\n"));
        trust(&path, line).unwrap();
        assert_eq!(std::fs::read_to_string(&path).unwrap(), format!("{line}\n"));

        let second = dir.path().join("known_hosts2");
        std::fs::write(&second, "otherhost ssh-ed25519 AAAA").unwrap();
        trust(&second, line).unwrap();
        assert_eq!(
            std::fs::read_to_string(&second).unwrap(),
            format!("otherhost ssh-ed25519 AAAA\n{line}\n")
        );
    }
}
