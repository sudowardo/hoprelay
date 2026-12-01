use std::path::{Path, PathBuf};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AppPaths {
    pub config_path: PathBuf,
    pub ssh_output_dir: PathBuf,
    pub default_key_path: String,
    pub known_hosts_path: PathBuf,
    pub module_dir: PathBuf,
}

impl AppPaths {
    pub fn from_env() -> Self {
        let appdata = std::env::var("APPDATA").unwrap_or_default();
        let userprofile = std::env::var("USERPROFILE").unwrap_or_default();
        let localappdata = std::env::var("LOCALAPPDATA").unwrap_or_default();
        let hoprelay_home = std::env::var("HOPRELAY_HOME").ok();
        Self::from_values(
            non_empty(appdata).as_deref(),
            non_empty(userprofile).as_deref(),
            non_empty(localappdata).as_deref(),
            hoprelay_home,
        )
    }

    pub fn from_values(
        appdata: Option<&str>,
        userprofile: Option<&str>,
        localappdata: Option<&str>,
        hoprelay_home: Option<String>,
    ) -> Self {
        if let Some(home) = hoprelay_home {
            let home = PathBuf::from(home);
            return Self {
                config_path: home.join("config.json"),
                ssh_output_dir: home.join("hoprelay.d"),
                default_key_path: home
                    .join("keys")
                    .join("hoprelay_ed25519")
                    .to_string_lossy()
                    .into_owned(),
                known_hosts_path: home.join("known_hosts"),
                module_dir: home.join("module"),
            };
        }

        let appdata = appdata.unwrap_or_default();
        let userprofile = userprofile.unwrap_or_default();
        let localappdata = localappdata.unwrap_or_default();
        Self {
            config_path: Path::new(appdata).join("HopRelay").join("config.json"),
            ssh_output_dir: Path::new(userprofile).join(".ssh").join("hoprelay.d"),
            default_key_path: "~/.ssh/hoprelay_ed25519".to_string(),
            known_hosts_path: Path::new(userprofile).join(".ssh").join("known_hosts"),
            module_dir: Path::new(localappdata).join("HopRelay").join("module"),
        }
    }
}

fn non_empty(value: String) -> Option<String> {
    if value.is_empty() {
        None
    } else {
        Some(value)
    }
}

pub fn expand_home(path: &str, user_home: &Path) -> PathBuf {
    if path == "~" {
        return user_home.to_path_buf();
    }
    if let Some(rest) = path.strip_prefix("~/") {
        return user_home.join(rest.replace('/', "\\"));
    }
    if let Some(rest) = path.strip_prefix("~\\") {
        return user_home.join(rest);
    }
    PathBuf::from(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn production_layout_uses_windows_locations() {
        let paths = AppPaths::from_values(
            Some(r"C:\Users\me\AppData\Roaming"),
            Some(r"C:\Users\me"),
            Some(r"C:\Users\me\AppData\Local"),
            None,
        );
        assert_eq!(
            paths.config_path,
            PathBuf::from(r"C:\Users\me\AppData\Roaming\HopRelay\config.json")
        );
        assert_eq!(
            paths.ssh_output_dir,
            PathBuf::from(r"C:\Users\me\.ssh\hoprelay.d")
        );
        assert_eq!(paths.default_key_path, "~/.ssh/hoprelay_ed25519");
        assert_eq!(
            paths.known_hosts_path,
            PathBuf::from(r"C:\Users\me\.ssh\known_hosts")
        );
        assert_eq!(
            paths.module_dir,
            PathBuf::from(r"C:\Users\me\AppData\Local\HopRelay\module")
        );
    }

    #[test]
    fn sandbox_layout_stays_under_hoprelay_home() {
        let paths = AppPaths::from_values(
            Some(r"C:\Users\me\AppData\Roaming"),
            Some(r"C:\Users\me"),
            Some(r"C:\Users\me\AppData\Local"),
            Some(r"D:\sandbox".to_string()),
        );
        assert_eq!(paths.config_path, PathBuf::from(r"D:\sandbox\config.json"));
        assert_eq!(
            paths.ssh_output_dir,
            PathBuf::from(r"D:\sandbox\hoprelay.d")
        );
        assert_eq!(paths.default_key_path, r"D:\sandbox\keys\hoprelay_ed25519");
        assert_eq!(
            paths.known_hosts_path,
            PathBuf::from(r"D:\sandbox\known_hosts")
        );
        assert_eq!(paths.module_dir, PathBuf::from(r"D:\sandbox\module"));
    }

    #[test]
    fn expand_home_matches_powershell_module_cases() {
        let home = Path::new(r"C:\Users\me");
        assert_eq!(expand_home("~", home), home);
        assert_eq!(
            expand_home("~/x/y", home),
            PathBuf::from(r"C:\Users\me\x\y")
        );
        assert_eq!(
            expand_home(r"~\x\y", home),
            PathBuf::from(r"C:\Users\me\x\y")
        );
        assert_eq!(
            expand_home(r"C:\other\key", home),
            PathBuf::from(r"C:\other\key")
        );
    }
}
