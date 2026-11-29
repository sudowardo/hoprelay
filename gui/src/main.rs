#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod app;
mod bridge;
mod hostkey;
mod keygen;
mod model;
mod module_files;
mod net;
mod paths;
mod worker;

use app::HopRelayApp;
use paths::AppPaths;

fn main() -> eframe::Result<()> {
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([780.0, 580.0])
            .with_min_inner_size([680.0, 480.0])
            .with_resizable(true),
        ..Default::default()
    };
    eframe::run_native(
        "HopRelay",
        options,
        Box::new(|creation_context| {
            let paths = AppPaths::from_env();
            let psd1 =
                module_files::prepare_module(&paths.module_dir).map_err(std::io::Error::other)?;
            let worker =
                worker::Worker::spawn(paths.clone(), psd1, creation_context.egui_ctx.clone());
            Ok(Box::new(HopRelayApp::new(paths, worker)))
        }),
    )
}
