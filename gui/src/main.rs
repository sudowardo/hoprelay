#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

slint::include_modules!();

mod app;
mod askpass;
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
#[cfg(windows)]
mod single_instance;
mod tab_setup;
mod tray;
mod tunnels;
mod view_model;
mod worker;

use paths::AppPaths;
use slint::ComponentHandle;
use std::cell::RefCell;
use std::rc::Rc;
use std::sync::Arc;
use std::time::Duration;

fn main() -> Result<(), slint::PlatformError> {
    if std::env::var(askpass::ENV_ASKPASS_MODE).as_deref() == Ok("1") {
        std::process::exit(askpass::run_askpass_client());
    }

    let is_demo = demo::DemoState::from_env().is_some();

    #[cfg(windows)]
    let wake_requested = Arc::new(std::sync::atomic::AtomicBool::new(false));
    #[cfg(windows)]
    let _instance_guard = if is_demo {
        None
    } else {
        let wake_flag = Arc::clone(&wake_requested);
        let Some(guard) = single_instance::SingleInstance::acquire_default(move || {
            wake_flag.store(true, std::sync::atomic::Ordering::SeqCst);
            let _ = slint::invoke_from_event_loop(|| {});
        }) else {
            return Ok(());
        };
        Some(guard)
    };

    let ui = MainWindow::new()?;
    let paths = AppPaths::from_env();

    let (worker, poll_worker) = if is_demo {
        (None, None)
    } else {
        let psd1 =
            module_files::prepare_module(&paths.module_dir).map_err(slint::PlatformError::Other)?;
        let wake_action: Arc<dyn Fn() + Send + Sync> = Arc::new(|| {
            let _ = slint::invoke_from_event_loop(|| {});
        });
        let wake_poll: Arc<dyn Fn() + Send + Sync> = Arc::new(|| {
            let _ = slint::invoke_from_event_loop(|| {});
        });
        (
            Some(worker::Worker::spawn(
                paths.clone(),
                psd1.clone(),
                wake_action,
            )),
            Some(worker::Worker::spawn(paths.clone(), psd1, wake_poll)),
        )
    };

    let state = Rc::new(RefCell::new(app::AppState::new(paths, worker, poll_worker)));

    #[cfg(windows)]
    {
        let tray_enabled =
            demo::DemoState::from_env().is_none() || std::env::var("HOPRELAY_DEMO_TRAY").is_ok();
        if tray_enabled {
            if let Some(tray) = tray::Tray::new(ui.as_weak()) {
                state.borrow_mut().attach_tray(tray);
            }
        }
    }

    app::wire_callbacks(&ui, &state);
    state.borrow().sync_ui(&ui);

    // Hide to tray on window close unless quit was requested or screenshot mode is active.
    {
        let state_close = Rc::clone(&state);
        ui.window().on_close_requested(move || {
            let s = state_close.borrow();
            if s.should_hide_on_close() {
                s.mark_tray_hidden();
            } else {
                let _ = slint::quit_event_loop();
            }
            slint::CloseRequestResponse::HideWindow
        });
    }

    // Periodic timer for worker events, tunnel polling, freshness text, and scheduled gateway polls.
    let tick_timer = slint::Timer::default();
    {
        let state_tick = Rc::clone(&state);
        let ui_weak = ui.as_weak();
        #[cfg(windows)]
        let wake_flag = Arc::clone(&wake_requested);
        tick_timer.start(
            slint::TimerMode::Repeated,
            Duration::from_millis(200),
            move || {
                if let Some(win) = ui_weak.upgrade() {
                    let mut s = state_tick.borrow_mut();
                    #[cfg(windows)]
                    if wake_flag.swap(false, std::sync::atomic::Ordering::SeqCst) {
                        s.mark_tray_visible();
                        let _ = win.show();
                    }
                    s.tick();
                    s.apply_pending_ui_updates(&win);
                    s.sync_ui(&win);
                }
            },
        );
    }

    // Animation timer: only updates anim_phase while visible and a rail link is alive.
    let anim_timer = slint::Timer::default();
    {
        let state_anim = Rc::clone(&state);
        let ui_weak = ui.as_weak();
        anim_timer.start(
            slint::TimerMode::Repeated,
            Duration::from_millis(40),
            move || {
                if let Some(win) = ui_weak.upgrade() {
                    let mut s = state_anim.borrow_mut();
                    if let Some(phase) = s.advance_animation() {
                        win.set_anim_phase(phase);
                    }
                }
            },
        );
    }

    // Optional demo screenshot timer: captures PNG via Window::take_snapshot() and exits cleanly.
    let shot_timer = slint::Timer::default();
    if let Some(shot_path) = demo::screenshot_path() {
        let ui_weak = ui.as_weak();
        shot_timer.start(
            slint::TimerMode::SingleShot,
            Duration::from_millis(800),
            move || {
                if let Some(win) = ui_weak.upgrade() {
                    if let Ok(buffer) = win.window().take_snapshot() {
                        let _ = app::save_png_buffer(
                            &shot_path,
                            buffer.width(),
                            buffer.height(),
                            buffer.as_bytes(),
                        );
                    }
                }
                let _ = slint::quit_event_loop();
            },
        );
    }

    ui.show()?;
    slint::run_event_loop_until_quit()
}
