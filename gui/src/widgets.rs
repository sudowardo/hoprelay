use crate::theme::{self, Icon};
use egui::{Align2, Color32, Pos2, Rect, Response, Sense, Stroke, Ui, Vec2};

pub fn allocate_row(ui: &mut Ui, height: f32, sense: Sense, salt: &str) -> (Rect, Response) {
    let width = ui.available_width();
    let rect = Rect::from_min_size(ui.cursor().min, Vec2::new(width, height));
    let _allocated = ui.allocate_rect(rect, sense);
    let response = ui.interact(rect, ui.scope_id().with(salt), sense);
    (rect, response)
}

pub fn keycap_width(text: &str) -> f32 {
    10.0 + text.chars().count() as f32 * 6.7
}

pub fn paint_keycap(painter: &egui::Painter, rect: Rect, text: &str) {
    painter.rect_stroke(
        rect,
        4.0,
        Stroke::new(1.0, theme::OFF),
        egui::StrokeKind::Inside,
    );
    theme::paint_text(
        painter,
        rect.center(),
        Align2::CENTER_CENTER,
        text,
        theme::mono_font(10.5),
        theme::MID,
    );
}

pub fn footer_hint(ui: &mut Ui, salt: &str, key: &str, label: &str) -> Response {
    let width =
        keycap_width(key) + 7.0 + theme::text_width(ui.painter(), label, theme::text_font(13.0));
    let rect = Rect::from_min_size(ui.cursor().min, Vec2::new(width, 22.0));
    // allocate_rect only reserves the layout space; the interaction response is built separately below.
    let _ = ui.allocate_rect(rect, Sense::click());
    let response = ui.interact(rect, ui.scope_id().with(salt), Sense::click());
    let key_rect = Rect::from_min_size(
        Pos2::new(rect.left(), rect.top() + 2.5),
        Vec2::new(keycap_width(key), 17.0),
    );
    paint_keycap(ui.painter(), key_rect, key);
    theme::paint_text(
        ui.painter(),
        Pos2::new(key_rect.right() + 7.0, rect.center().y),
        Align2::LEFT_CENTER,
        label,
        theme::text_font(13.0),
        theme::DIM,
    );
    response
}

pub fn paint_tag(painter: &egui::Painter, pos: Pos2, text: &str, color: Color32) -> f32 {
    let font = theme::medium_font(11.5);
    painter.text(pos, Align2::LEFT_CENTER, text, font.clone(), color);
    theme::text_width(painter, text, font)
}

pub fn paint_switch(painter: &egui::Painter, center: Pos2, on: bool, color: Color32) {
    let rect = Rect::from_center_size(center, Vec2::new(26.0, 14.0));
    painter.rect_filled(
        rect,
        7.0,
        if on {
            color
        } else {
            Color32::from_rgb(0x26, 0x26, 0x2A)
        },
    );
    let knob_x = if on {
        rect.right() - 7.0
    } else {
        rect.left() + 7.0
    };
    painter.circle_filled(
        Pos2::new(knob_x, rect.center().y),
        5.0,
        if on {
            theme::BG
        } else {
            Color32::from_rgb(0x6A, 0x6A, 0x70)
        },
    );
}

pub fn switch_hit(ui: &mut Ui, rect: Rect, salt: &str, enabled: bool) -> Response {
    ui.interact(
        rect,
        ui.scope_id().with(salt),
        if enabled {
            Sense::click()
        } else {
            Sense::hover()
        },
    )
}

pub fn dotted_vline(
    painter: &egui::Painter,
    x: f32,
    top: f32,
    bottom: f32,
    color: Color32,
    animated: bool,
    time_seconds: f64,
) {
    if bottom <= top {
        return;
    }
    let phase = if animated {
        (time_seconds * 16.0) % 8.0
    } else {
        0.0
    } as f32;
    let mut y = top - phase;
    while y < bottom {
        let y0 = y.max(top);
        let y1 = (y + 2.0).min(bottom);
        if y1 > y0 {
            painter.line_segment(
                [Pos2::new(x, y0), Pos2::new(x, y1)],
                Stroke::new(2.0, color),
            );
        }
        y += 8.0;
    }
}

pub fn dotted_hline(
    painter: &egui::Painter,
    left: f32,
    right: f32,
    y: f32,
    color: Color32,
    animated: bool,
    time_seconds: f64,
) {
    dotted_hline_spaced(painter, left, right, y, color, animated, time_seconds, 6.0);
}

#[allow(clippy::too_many_arguments)]
fn dotted_hline_spaced(
    painter: &egui::Painter,
    left: f32,
    right: f32,
    y: f32,
    color: Color32,
    animated: bool,
    time_seconds: f64,
    spacing: f32,
) {
    if right <= left {
        return;
    }
    let phase = if animated {
        (time_seconds * 12.0) % f64::from(spacing)
    } else {
        0.0
    } as f32;
    let mut x = left - phase;
    while x < right {
        let x0 = x.max(left);
        let x1 = (x + 2.0).min(right);
        if x1 > x0 {
            painter.line_segment(
                [Pos2::new(x0, y), Pos2::new(x1, y)],
                Stroke::new(2.0, color),
            );
        }
        x += spacing;
    }
}

pub fn dotted_bar(painter: &egui::Painter, rect: Rect, fraction: f32, color: Color32) {
    dotted_hline_spaced(
        painter,
        rect.left(),
        rect.right(),
        rect.center().y,
        Color32::from_rgb(0x23, 0x23, 0x26),
        false,
        0.0,
        4.0,
    );
    let width = rect.width() * fraction.clamp(0.0, 1.0);
    if width > 0.0 {
        dotted_hline_spaced(
            painter,
            rect.left(),
            rect.left() + width,
            rect.center().y,
            color,
            false,
            0.0,
            4.0,
        );
    }
}

pub fn attention_line(ui: &mut Ui, salt: &str, text: &str, color: Color32) -> Rect {
    let (rect, _) = allocate_row(ui, 19.0, Sense::hover(), salt);
    theme::paint_icon(
        ui.painter(),
        Icon::Alert,
        Rect::from_min_size(
            Pos2::new(rect.left(), rect.top() + 3.0),
            Vec2::new(13.0, 13.0),
        ),
        color,
    );
    theme::paint_text(
        ui.painter(),
        Pos2::new(rect.left() + 20.0, rect.center().y),
        Align2::LEFT_CENTER,
        text,
        theme::medium_font(12.5),
        color,
    );
    rect
}

pub fn button(
    ui: &mut Ui,
    salt: &str,
    icon: Option<Icon>,
    label: &str,
    color: Color32,
    enabled: bool,
) -> Response {
    let font = theme::medium_font(13.0);
    let text_width = theme::text_width(ui.painter(), label, font.clone());
    let width = text_width + if icon.is_some() { 25.0 } else { 0.0 } + 22.0;
    let (rect, _) = ui.allocate_exact_size(
        Vec2::new(width, 28.0),
        if enabled {
            Sense::click()
        } else {
            Sense::hover()
        },
    );
    let response = ui.interact(
        rect,
        ui.scope_id().with(salt),
        if enabled {
            Sense::click()
        } else {
            Sense::hover()
        },
    );
    let border = if enabled && color == theme::PINK {
        theme::PINK
    } else {
        theme::OFF
    };
    ui.painter().rect_stroke(
        rect,
        7.0,
        Stroke::new(1.0, border),
        egui::StrokeKind::Inside,
    );
    let mut x = rect.left() + 11.0;
    if let Some(icon) = icon {
        theme::paint_icon(
            ui.painter(),
            icon,
            Rect::from_min_size(Pos2::new(x, rect.top() + 7.0), Vec2::new(14.0, 14.0)),
            if enabled { color } else { theme::DIM },
        );
        x += 19.0;
    }
    theme::paint_text(
        ui.painter(),
        Pos2::new(x, rect.center().y),
        Align2::LEFT_CENTER,
        label,
        font,
        if enabled { color } else { theme::DIM },
    );
    response
}

pub fn text_input(
    ui: &mut Ui,
    id: egui::Id,
    label: &str,
    value: &mut String,
    width: f32,
    error: Option<&'static str>,
) -> Response {
    ui.label(egui::RichText::new(label).color(theme::MID).size(12.0));
    let focused = ui.memory(|memory| memory.has_focus(id));
    let frame = egui::Frame::NONE
        .fill(theme::SEL)
        .stroke(Stroke::new(
            1.0,
            if focused { theme::FG } else { theme::OFF },
        ))
        .corner_radius(7.0)
        .inner_margin(egui::Margin::symmetric(8, 5));
    let response = ui.add(
        egui::TextEdit::singleline(value)
            .id(id)
            .desired_width(width)
            .frame(frame)
            .text_color(theme::FG),
    );
    if let Some(error) = error {
        ui.label(egui::RichText::new(error).color(theme::PINK).size(12.0));
    }
    response
}

pub fn checkbox(ui: &mut Ui, label: &str, checked: &mut bool) -> Response {
    ui.checkbox(
        checked,
        egui::RichText::new(label).color(theme::MID).size(13.0),
    )
}
