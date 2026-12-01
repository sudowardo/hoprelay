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
            let worker = if demo::DemoState::from_env().is_some() {
                None
            } else {
                let psd1 = module_files::prepare_module(&paths.module_dir)
                    .map_err(std::io::Error::other)?;
                Some(worker::Worker::spawn(
                    paths.clone(),
                    psd1,
                    creation_context.egui_ctx.clone(),
                ))
            };
            Ok(Box::new(HopRelayApp::new(paths, worker)))
        }),
    )
}
