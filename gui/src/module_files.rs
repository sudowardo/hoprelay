use include_dir::{include_dir, Dir};
use std::path::{Path, PathBuf};

static HOPRELAY_MODULE: Dir<'_> = include_dir!("$CARGO_MANIFEST_DIR/../src/HopRelay");

pub fn prepare_module(module_dir: &Path) -> Result<PathBuf, String> {
    if let Ok(path) = std::env::var("HOPRELAY_MODULE_PATH") {
        if !path.is_empty() {
            return Ok(PathBuf::from(path));
        }
    }
    extract_module(module_dir)
}

pub fn extract_module(module_dir: &Path) -> Result<PathBuf, String> {
    let destination = module_dir.join("HopRelay");
    if destination.exists() {
        std::fs::remove_dir_all(&destination).map_err(|e| {
            format!(
                "Could not remove existing module directory {}: {e}",
                destination.display()
            )
        })?;
    }
    std::fs::create_dir_all(&destination).map_err(|e| {
        format!(
            "Could not create module directory {}: {e}",
            destination.display()
        )
    })?;
    HOPRELAY_MODULE.extract(&destination).map_err(|e| {
        format!(
            "Could not extract embedded module to {}: {e}",
            destination.display()
        )
    })?;
    let psd1 = destination.join("HopRelay.psd1");
    if !psd1.is_file() {
        return Err(format!(
            "Embedded module manifest was not written to {}",
            psd1.display()
        ));
    }
    Ok(psd1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extraction_writes_module_and_can_replace_existing_copy() {
        let dir = tempfile::tempdir().unwrap();
        let psd1 = extract_module(dir.path()).unwrap();
        assert!(psd1.is_file());
        assert!(dir
            .path()
            .join("HopRelay")
            .join("Resources")
            .join("Bundle")
            .join("Setup-Gateway.cmd")
            .is_file());
        std::fs::write(dir.path().join("HopRelay").join("stale.txt"), "stale").unwrap();
        let psd1_again = extract_module(dir.path()).unwrap();
        assert!(psd1_again.is_file());
        assert!(!dir.path().join("HopRelay").join("stale.txt").exists());
    }
}
