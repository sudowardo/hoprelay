use egui::FontData;
use egui::{Align2, Color32, FontFamily, FontId, Painter, Pos2, Rect};

pub const BG: Color32 = Color32::from_rgb(0x00, 0x00, 0x00);
pub const SEL: Color32 = Color32::from_rgb(0x0E, 0x0E, 0x10);
pub const LINE: Color32 = Color32::from_rgb(0x1D, 0x1D, 0x20);
pub const OFF: Color32 = Color32::from_rgb(0x2A, 0x2A, 0x2E);
pub const FG: Color32 = Color32::WHITE;
pub const MID: Color32 = Color32::from_rgb(0x8B, 0x8B, 0x92);
pub const DIM: Color32 = Color32::from_rgb(0x55, 0x55, 0x5B);
pub const GREEN: Color32 = Color32::from_rgb(0x34, 0xD1, 0x7A);
pub const ORANGE: Color32 = Color32::from_rgb(0xFF, 0x9F, 0x2E);
pub const PURPLE: Color32 = Color32::from_rgb(0xA9, 0x70, 0xFF);
pub const PINK: Color32 = Color32::from_rgb(0xFF, 0x4F, 0x9A);
pub const BLUE: Color32 = Color32::from_rgb(0x4A, 0xA8, 0xFF);
pub const YELLOW: Color32 = Color32::from_rgb(0xFF, 0xD4, 0x3B);

const GEIST_REGULAR: &[u8] = include_bytes!("../assets/fonts/Geist-Regular.ttf");
const GEIST_MEDIUM: &[u8] = include_bytes!("../assets/fonts/Geist-Medium.ttf");
const GEIST_MONO: &[u8] = include_bytes!("../assets/fonts/GeistMono-Regular.ttf");
const LUCIDE: &[u8] = include_bytes!("../assets/icons/lucide.ttf");

pub fn install(ctx: &egui::Context) {
    install_fonts(ctx);
    ctx.all_styles_mut(|style| {
        style.visuals.dark_mode = true;
        style.visuals.panel_fill = BG;
        style.visuals.window_fill = BG;
        style.visuals.window_shadow = egui::Shadow::NONE;
        style.visuals.window_stroke = egui::Stroke::NONE;
        style.visuals.popup_shadow = egui::Shadow::NONE;
        style.visuals.extreme_bg_color = SEL;
        style.visuals.text_edit_bg_color = Some(SEL);
        style.visuals.faint_bg_color = SEL;
        style.visuals.button_frame = false;
        style.visuals.weak_text_color = Some(MID);
        style.visuals.warn_fg_color = ORANGE;
        style.visuals.error_fg_color = PINK;
        style.visuals.selection.bg_fill = BLUE;
    });
}

fn install_fonts(ctx: &egui::Context) {
    let mut fonts = egui::FontDefinitions::default();
    fonts.font_data.insert(
        "Geist".to_string(),
        std::sync::Arc::new(FontData::from_static(GEIST_REGULAR)),
    );
    fonts.font_data.insert(
        "Geist Medium".to_string(),
        std::sync::Arc::new(FontData::from_static(GEIST_MEDIUM)),
    );
    fonts.font_data.insert(
        "Geist Mono".to_string(),
        std::sync::Arc::new(FontData::from_static(GEIST_MONO)),
    );
    fonts
        .families
        .entry(FontFamily::Proportional)
        .or_default()
        .insert(0, "Geist".to_string());
    fonts
        .families
        .entry(FontFamily::Monospace)
        .or_default()
        .insert(0, "Geist Mono".to_string());
    fonts.families.insert(
        FontFamily::Name("Geist Medium".into()),
        vec!["Geist Medium".to_string(), "Geist".to_string()],
    );
    fonts.font_data.insert(
        "Lucide".to_string(),
        std::sync::Arc::new(FontData::from_static(LUCIDE)),
    );
    fonts.families.insert(
        FontFamily::Name("Lucide".into()),
        vec!["Lucide".to_string()],
    );
    ctx.set_fonts(fonts);
}

pub fn text_font(size: f32) -> FontId {
    FontId::new(size, FontFamily::Proportional)
}

pub fn medium_font(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("Geist Medium".into()))
}

pub fn mono_font(size: f32) -> FontId {
    FontId::new(size, FontFamily::Monospace)
}

#[allow(dead_code)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Icon {
    Monitor,
    Laptop,
    Shield,
    Server,
    Alert,
    Battery,
    Plug,
    Clock,
    Key,
    Refresh,
    Wifi,
    Globe,
    Moon,
    Zap,
    Cpu,
    HardDrive,
    Package,
    Check,
    Trash,
    Thermometer,
    Power,
    MemoryStick,
}

pub fn paint_icon(painter: &Painter, icon: Icon, rect: Rect, color: Color32) {
    painter.text(
        rect.center(),
        Align2::CENTER_CENTER,
        icon_glyph(icon).to_string(),
        lucide_font(rect.height() * 1.1),
        color,
    );
}

pub fn paint_text(
    painter: &Painter,
    pos: Pos2,
    anchor: Align2,
    text: impl ToString,
    font: FontId,
    color: Color32,
) -> Rect {
    painter.text(pos, anchor, text, font, color)
}

pub fn text_width(painter: &Painter, text: &str, font: FontId) -> f32 {
    painter.layout_no_wrap(text.to_string(), font, FG).size().x
}

pub fn lucide_font(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("Lucide".into()))
}

fn icon_glyph(icon: Icon) -> char {
    match icon {
        Icon::Monitor => '\u{e11d}',
        Icon::Laptop => '\u{e1cd}',
        Icon::Shield => '\u{e158}',
        Icon::Server => '\u{e153}',
        Icon::Alert => '\u{e193}',
        Icon::Battery => '\u{e053}',
        Icon::Plug => '\u{e37f}',
        Icon::Clock => '\u{e087}',
        Icon::Key => '\u{e0fd}',
        Icon::Refresh => '\u{e145}',
        Icon::Wifi => '\u{e1ae}',
        Icon::Globe => '\u{e0e8}',
        Icon::Moon => '\u{e11e}',
        Icon::Zap => '\u{e1b4}',
        Icon::Cpu => '\u{e0a9}',
        Icon::HardDrive => '\u{e0ed}',
        Icon::Package => '\u{e129}',
        Icon::Check => '\u{e06c}',
        Icon::Trash => '\u{e18e}',
        Icon::Thermometer => '\u{e186}',
        Icon::Power => '\u{e140}',
        Icon::MemoryStick => '\u{e445}',
    }
}
