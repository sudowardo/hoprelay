use std::path::Path;
use std::process::Command;

#[cfg(windows)]
use std::os::windows::process::CommandExt;

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

pub fn key_exists(path: &Path) -> bool {
    path.is_file()
}

pub fn generate_key(path: &Path) -> Result<(), String> {
    if path.exists() {
        return Err(format!("Private key already exists at {}", path.display()));
    }
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| format!("Could not create {}: {e}", parent.display()))?;
    }
    let mut command = Command::new("ssh-keygen");
    command
        .arg("-t")
        .arg("ed25519")
        .arg("-f")
        .arg(path)
        .arg("-N")
        .arg("")
        .arg("-C")
        .arg("hoprelay");
    #[cfg(windows)]
    command.creation_flags(CREATE_NO_WINDOW);
    let output = command
        .output()
        .map_err(|e| format!("Could not start ssh-keygen: {e}"))?;
    if output.status.success() {
        Ok(())
    } else {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        Err(if stderr.is_empty() {
            format!(
                "ssh-keygen failed with exit code {:?}",
                output.status.code()
            )
        } else {
            stderr
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generate_key_creates_keypair_in_the_target_dir_only() {
        let dir = tempfile::tempdir().unwrap();
        let key = dir.path().join("keys").join("hoprelay_ed25519");
        generate_key(&key).unwrap();
        assert!(key.is_file());
        assert!(
            key.with_extension("pub").is_file()
                || key.parent().unwrap().join("hoprelay_ed25519.pub").is_file()
        );
    }

    #[test]
    fn generate_key_refuses_to_overwrite_an_existing_key() {
        let dir = tempfile::tempdir().unwrap();
        let key = dir.path().join("hoprelay_ed25519");
        std::fs::write(&key, "existing").unwrap();
        let error = generate_key(&key).unwrap_err();
        assert!(error.contains("already exists"), "got: {error}");
        assert_eq!(std::fs::read_to_string(&key).unwrap(), "existing");
    }
}
