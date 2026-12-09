use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

#[derive(Clone, Debug)]
pub struct BrowserRoots {
    pub program_files: PathBuf,
    pub program_files_x86: PathBuf,
    pub local_app_data: PathBuf,
}

impl BrowserRoots {
    pub fn from_env() -> Self {
        Self {
            program_files: std::env::var("ProgramFiles")
                .map(PathBuf::from)
                .unwrap_or_else(|_| PathBuf::from(r"C:\Program Files")),
            program_files_x86: std::env::var("ProgramFiles(x86)")
                .map(PathBuf::from)
                .unwrap_or_else(|_| PathBuf::from(r"C:\Program Files (x86)")),
            local_app_data: std::env::var("LOCALAPPDATA")
                .map(PathBuf::from)
                .unwrap_or_else(|_| PathBuf::from(r"C:\Users\Public\AppData\Local")),
        }
    }
}

pub fn browser_user_data_dir() -> PathBuf {
    if let Ok(home) = std::env::var("HOPRELAY_HOME") {
        return PathBuf::from(home).join("browser");
    }
    std::env::var("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from("."))
        .join("HopRelay")
        .join("browser")
}

pub fn browser_args(_executable: &Path, socks_port: u16, user_data_dir: &Path) -> Vec<String> {
    vec![
        format!("--proxy-server=socks5://127.0.0.1:{socks_port}"),
        "--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1".to_string(),
        format!("--user-data-dir={}", user_data_dir.to_string_lossy()),
    ]
}

pub fn find_browser(roots: &BrowserRoots) -> Option<PathBuf> {
    let chrome = Path::new("Google")
        .join("Chrome")
        .join("Application")
        .join("chrome.exe");
    let candidates = [
        roots.program_files.join(&chrome),
        roots.program_files_x86.join(&chrome),
        roots.local_app_data.join(&chrome),
    ];
    if let Some(path) = candidates.iter().find(|path| path.is_file()) {
        return Some(path.to_path_buf());
    }
    let edge = Path::new("Microsoft")
        .join("Edge")
        .join("Application")
        .join("msedge.exe");
    [
        roots.program_files.join(&edge),
        roots.program_files_x86.join(&edge),
    ]
    .into_iter()
    .find(|path| path.is_file())
}

pub fn open_browser(socks_port: u16) -> Result<(), String> {
    open_browser_with_roots(socks_port, &BrowserRoots::from_env())
}

pub fn open_browser_with_roots(socks_port: u16, roots: &BrowserRoots) -> Result<(), String> {
    let executable = find_browser(roots).ok_or_else(|| "No Chrome or Edge found".to_string())?;
    let args = browser_args(&executable, socks_port, &browser_user_data_dir());
    Command::new(executable)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map(|_| ())
        .map_err(|e| format!("Could not open the browser: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn argument_list_uses_socks_and_profile_directory() {
        let exe = Path::new(r"C:\browser\chrome.exe");
        let data = Path::new(r"D:\sandbox\browser");
        assert_eq!(
            browser_args(exe, 1080, data),
            vec![
                "--proxy-server=socks5://127.0.0.1:1080".to_string(),
                "--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1".to_string(),
                "--user-data-dir=D:\\sandbox\\browser".to_string(),
            ]
        );
    }

    #[test]
    fn lookup_prefers_program_files_chrome_then_x86_then_local_then_edge() {
        let dir = tempfile::tempdir().unwrap();
        let roots = BrowserRoots {
            program_files: dir.path().join("pf"),
            program_files_x86: dir.path().join("pfx86"),
            local_app_data: dir.path().join("local"),
        };
        assert_eq!(find_browser(&roots), None);

        let local_chrome = roots
            .local_app_data
            .join(r"Google\Chrome\Application\chrome.exe");
        fs::create_dir_all(local_chrome.parent().unwrap()).unwrap();
        fs::write(&local_chrome, "").unwrap();
        assert_eq!(find_browser(&roots), Some(local_chrome));

        let x86_chrome = roots
            .program_files_x86
            .join(r"Google\Chrome\Application\chrome.exe");
        fs::create_dir_all(x86_chrome.parent().unwrap()).unwrap();
        fs::write(&x86_chrome, "").unwrap();
        assert_eq!(find_browser(&roots), Some(x86_chrome));

        let chrome = roots
            .program_files
            .join(r"Google\Chrome\Application\chrome.exe");
        fs::create_dir_all(chrome.parent().unwrap()).unwrap();
        fs::write(&chrome, "").unwrap();
        assert_eq!(find_browser(&roots), Some(chrome));
    }

    #[test]
    fn edge_is_used_when_chrome_is_missing() {
        let dir = tempfile::tempdir().unwrap();
        let roots = BrowserRoots {
            program_files: dir.path().join("pf"),
            program_files_x86: dir.path().join("pfx86"),
            local_app_data: dir.path().join("local"),
        };
        let edge = roots
            .program_files_x86
            .join(r"Microsoft\Edge\Application\msedge.exe");
        fs::create_dir_all(edge.parent().unwrap()).unwrap();
        fs::write(&edge, "").unwrap();
        assert_eq!(find_browser(&roots), Some(edge));
    }
}
