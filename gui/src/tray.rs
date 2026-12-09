#![cfg(windows)]

use crate::MainWindow;
use slint::{ComponentHandle, Weak};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tray_icon::menu::{Menu, MenuEvent, MenuItem};
use tray_icon::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};

pub struct Tray {
    _icon: tray_icon::TrayIcon,
    quit: Arc<AtomicBool>,
    hidden: Arc<AtomicBool>,
}

impl Tray {
    pub fn new(window_weak: Weak<MainWindow>) -> Option<Self> {
        let quit = Arc::new(AtomicBool::new(false));
        let hidden = Arc::new(AtomicBool::new(false));
        let icon = tray_icon::Icon::from_rgba(build_icon_rgba(), 32, 32).ok()?;
        let menu = Menu::new();
        let quit_item = MenuItem::new("Quit", true, None);
        let quit_id = quit_item.id().clone();
        if menu.append(&quit_item).is_err() {
            return None;
        }
        let icon = TrayIconBuilder::new()
            .with_tooltip("HopRelay")
            .with_menu(Box::new(menu))
            .with_menu_on_left_click(false)
            .with_icon(icon)
            .build()
            .ok()?;

        let click_weak = window_weak.clone();
        let click_hidden = Arc::clone(&hidden);
        TrayIconEvent::set_event_handler(Some(move |event: TrayIconEvent| {
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                ..
            } = event
            {
                click_hidden.store(false, Ordering::SeqCst);
                let _ = click_weak.upgrade_in_event_loop(|win| {
                    let _ = win.show();
                });
            }
        }));

        let menu_quit = Arc::clone(&quit);
        let menu_hidden = Arc::clone(&hidden);
        MenuEvent::set_event_handler(Some(move |event: MenuEvent| {
            if event.id == quit_id {
                menu_quit.store(true, Ordering::SeqCst);
                menu_hidden.store(false, Ordering::SeqCst);
                let _ = slint::quit_event_loop();
                // Last resort if the hidden window does not exit cleanly; Job Object kills ssh tunnels.
                std::thread::spawn(|| {
                    std::thread::sleep(Duration::from_secs(3));
                    std::process::exit(0);
                });
            }
        }));

        Some(Self {
            _icon: icon,
            quit,
            hidden,
        })
    }

    pub fn mark_hidden(&self) {
        self.hidden.store(true, Ordering::SeqCst);
    }

    pub fn mark_visible(&self) {
        self.hidden.store(false, Ordering::SeqCst);
    }

    pub fn is_hidden(&self) -> bool {
        self.hidden.load(Ordering::SeqCst)
    }

    pub fn quit_requested(&self) -> bool {
        self.quit.load(Ordering::SeqCst)
    }
}

fn build_icon_rgba() -> Vec<u8> {
    const SIZE: usize = 32;
    const RADIUS: f32 = 4.5;
    let dots: [(f32, [u8; 3]); 3] = [
        (6.0, [0x34, 0xD1, 0x7A]),
        (16.0, [0xA9, 0x70, 0xFF]),
        (26.0, [0x4A, 0xA8, 0xFF]),
    ];
    let mut rgba = vec![0u8; SIZE * SIZE * 4];
    for y in 0..SIZE {
        for x in 0..SIZE {
            let px = x as f32 + 0.5;
            let py = y as f32 + 0.5;
            for (cy, color) in dots {
                let dx = px - 16.0;
                let dy = py - cy;
                let dist = (dx * dx + dy * dy).sqrt();
                let coverage = (RADIUS + 0.5 - dist).clamp(0.0, 1.0);
                if coverage > 0.0 {
                    let offset = (y * SIZE + x) * 4;
                    rgba[offset] = color[0];
                    rgba[offset + 1] = color[1];
                    rgba[offset + 2] = color[2];
                    rgba[offset + 3] = (coverage * 255.0).round() as u8;
                    break;
                }
            }
        }
    }
    rgba
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn icon_has_three_opaque_dot_centers_on_transparent_background() {
        let rgba = build_icon_rgba();
        let alpha_at = |x: usize, y: usize| rgba[(y * 32 + x) * 4 + 3];
        assert_eq!(alpha_at(16, 6), 255);
        assert_eq!(alpha_at(16, 16), 255);
        assert_eq!(alpha_at(16, 26), 255);
        assert_eq!(alpha_at(0, 0), 0);
        assert_eq!(alpha_at(31, 31), 0);
        assert_eq!(
            alpha_at(8, 16),
            0,
            "background between ring and edge must stay transparent"
        );
    }

    #[test]
    fn icon_edges_are_antialiased() {
        let rgba = build_icon_rgba();
        let mut partial = false;
        for y in 0..32 {
            for x in 0..32 {
                let alpha = rgba[(y * 32 + x) * 4 + 3];
                if alpha > 0 && alpha < 255 {
                    partial = true;
                }
            }
        }
        assert!(partial, "circle edges must have partial-alpha pixels");
    }
}
