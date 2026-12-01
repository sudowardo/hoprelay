#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod app;
mod bridge;
mod browser;
mod demo;
mod hostkey;
mod job;
mod keygen;
mod model;
mod module_files;
mod net;
mod paths;
mod tab_setup;
mod theme;
mod tray;
mod tunnels;
mod view_model;
mod widgets;
mod worker;

use app::HopRelayApp;
use paths::AppPaths;

fn main() -> eframe::Result<()> {
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([760.0, 560.0])
            .with_min_inner_size([640.0, 480.0])
            .with_resizable(true),
        ..Default::default()
    };
    eframe::run_native(
        "HopRelay",
        options,
        Box::new(|creation_context| {
            theme::install(&creation_context.egui_ctx);
            let paths = AppPaths::from_env();
            let (worker, poll_worker) = if demo::DemoState::from_env().is_some() {
                (None, None)
            } else {
                let psd1 = module_files::prepare_module(&paths.module_dir)
                    .map_err(std::io::Error::other)?;
                (
                    Some(worker::Worker::spawn(
                        paths.clone(),
                        psd1.clone(),
                        creation_context.egui_ctx.clone(),
                    )),
                    Some(worker::Worker::spawn(
                        paths.clone(),
                        psd1,
                        creation_context.egui_ctx.clone(),
                    )),
                )
            };
            let mut app = HopRelayApp::new(paths, worker, poll_worker);
            #[cfg(windows)]
            {
                let tray_enabled = demo::DemoState::from_env().is_none()
                    || std::env::var("HOPRELAY_DEMO_TRAY").is_ok();
                if tray_enabled {
                    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
                    let hwnd =
                        creation_context.window_handle().ok().and_then(|handle| {
                            match handle.as_raw() {
                                RawWindowHandle::Win32(win32) => {
                                    Some(win32.hwnd.get() as windows_sys::Win32::Foundation::HWND)
                                }
                                _ => None,
                            }
                        });
                    if let Some(hwnd) = hwnd {
                        if let Some(tray) = tray::Tray::new(hwnd, creation_context.egui_ctx.clone())
                        {
                            app.attach_tray(tray);
                        }
                    }
                }
            }
            Ok(Box::new(app))
        }),
    )
}
