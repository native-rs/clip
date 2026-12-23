#[path = "more_keys.rs"]
pub(crate) mod more_keys;

use crate::desktop::Desktop;
use more_keys::{MenuKey, MoreItem, menu_key};
use base64::{Engine, engine::general_purpose::STANDARD};
use gpui::{prelude::*, *};
use native_ui::{Rgb, gpui_kit::gpui_rgb};
use serde_json::{Value, json};
use std::sync::Arc;

struct Hint(&'static str, native_ui::gpui_kit::NativeTheme);

impl Render for Hint {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        let c = self.1.tokens.colors;
        div()
            .px(px(8.))
            .py(px(4.))
            .rounded(px(6.))
            .border_1()
            .border_color(gpui_rgb(c.rule))
            .bg(gpui_rgb(c.raised))
            .text_size(px(12.))
            .text_color(gpui_rgb(c.ink))
            .child(self.0)
    }
}

// Use the same embedded Fluent paths as the reference. No filesystem reads in render().
macro_rules! glyph {
    ($name:literal) => {
        include_bytes!(concat!("../assets/clip-ui/", $name, ".svg")) as &'static [u8]
    };
}

fn icon(bytes: &'static [u8], side: f32, color: Rgb) -> Svg {
    svg()
        .data(bytes)
        .size(px(side))
        .flex_shrink_0()
        .text_color(gpui_rgb(color))
}

fn age(time: u64) -> String {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    match now.saturating_sub(time) {
        0..=59 => "сейчас".to_owned(),
        secs @ 60..=3599 => format!("{} мин", secs / 60),
        secs @ 3600..=86399 => format!("{} ч", secs / 3600),
        secs => format!("{} дн.", secs / 86400),
    }
}

fn describe(r: &Value) -> (&'static [u8], String, String) {
    let title = r["title"]
        .as_str()
        .unwrap_or("")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    let (path, mut detail) = match r["kind"].as_str() {
        Some("file") if r["folder"] == true => (glyph!("folder"), "Папка".to_owned()),
        Some("file") => (
            glyph!("document"),
            if r["many"] == true {
                "Файлы"
            } else {
                "Файл"
            }
            .to_owned(),
        ),
        Some("image") => {
            let bytes = r["bytes"].as_u64().unwrap_or_default();
            let size = if bytes >= 1_048_576 {
                format!("{:.1} МБ", bytes as f32 / 1_048_576.).replace('.', ",")
            } else {
                format!("{} КБ", bytes.div_ceil(1024))
            };
            (glyph!("image"), size)
        }
        _ if title.starts_with("https://") || title.starts_with("http://") => {
            return (
                glyph!("link"),
                title.split_once("://").unwrap().1.to_string(),
                "Ссылка".to_owned(),
            );
        }
        _ => (glyph!("document_text"), String::new()),
    };
    if let Some(subtitle) = r["detail"].as_str() {
        detail = subtitle.to_owned();
    }
    (path, title, detail)
}

fn focus_ring(theme: native_ui::gpui_kit::NativeTheme) -> Div {
    let t = theme.tokens;
    div()
        .absolute()
        .top_0()
        .right_0()
        .bottom_0()
        .left_0()
        .rounded(px(f32::from(t.metrics.control_radius)))
        .border(px(f32::from(t.metrics.focus_width)))
        .border_color(gpui_rgb(t.colors.focus))
}

impl MoreItem {
    fn action(self) -> Value {
        match self {
            Self::Text => json!({"action":"filter","view":"text"}),
            Self::Queue => json!({"action":"filter","view":"queue"}),
            Self::Pause => json!({"action":"change_setting","setting":"pause"}),
            Self::Clear => json!({"ui":"clear"}),
            Self::Preferences => json!({"ui":"prefs"}),
        }
    }
}

impl Desktop {
    fn focus_visible(handle: &FocusHandle, w: &Window) -> bool {
        w.is_window_active() && w.last_input_was_keyboard() && handle.is_focused(w)
    }

    pub(crate) fn dismiss_more(&mut self) {
        self.local["more"] = json!(false);
        self.more_selected = None;
    }

    fn open_more(&mut self, w: &mut Window, cx: &mut Context<Self>, item: Option<MoreItem>) {
        self.local["more"] = json!(true);
        self.more_selected = item;
        w.focus(&self.menu_focus, cx);
    }

    fn tool(
        &self,
        id: impl Into<SharedString>,
        path: &'static [u8],
        hint: &'static str,
        action: Value,
        cx: &mut Context<Self>,
    ) -> Stateful<Div> {
        let theme = self.theme;
        let c = theme.tokens.colors;
        div()
            .id(id.into())
            .size(px(32.))
            .flex_shrink_0()
            .flex()
            .items_center()
            .justify_center()
            .rounded(px(6.))
            .cursor_pointer()
            .hover(move |d| d.bg(gpui_rgb(c.hover)))
            .tooltip(move |_, cx| cx.new(|_| Hint(hint, theme)).into())
            .child(icon(path, 16., c.ink))
            .on_click(cx.listener(move |this, _, w, cx| {
                cx.stop_propagation();
                this.act(action.clone(), w, cx);
                cx.notify();
            }))
    }

    // The image filter lays entries out two per line.
    fn columns(&self) -> usize {
        if self.data["paint"]["view"] == "image" { 2 } else { 1 }
    }

    fn top_entry(&self) -> usize {
        self.scroll.top_item() * self.columns()
    }

    // A wide picture fills its frame; one smaller than the frame keeps its own size.
    fn picture(&self, id: u64, frame: Size<f32>) -> Option<Img> {
        let pic = self.previews.get(&id)?.clone();
        let fills = self.local["dimensions"][id.to_string()]
            .as_str()
            .and_then(|size| size.split_once(" × "))
            .and_then(|(width, height)| Some((width.parse::<f32>().ok()?, height.parse::<f32>().ok()?)))
            .is_none_or(|(width, height)| width >= frame.width && height >= frame.height);
        Some(img(pic).size_full().object_fit(if fills {
            ObjectFit::Cover
        } else {
            ObjectFit::ScaleDown
        }))
    }

    fn load_thumbnails(&mut self, top: usize, cx: &mut App) {
        let ids: Vec<_> = self.data["paint"]["rows"]
            .as_array()
            .into_iter()
            .flatten()
            .skip(top)
            .take(12)
            .filter(|r| r["kind"] == "image")
            .filter_map(|r| r["id"].as_u64())
            .collect();
        // GPUI keeps a decoded copy of every picture it has drawn until told to drop it.
        self.previews.retain(|id, picture| {
            let keep = ids.contains(id);
            if !keep {
                picture.clone().remove_asset(cx);
            }
            keep
        });
        if let Some(sizes) = self.local["dimensions"].as_object_mut() {
            sizes.retain(|key, _| key.parse::<u64>().is_ok_and(|id| ids.contains(&id)));
        }
        let request = json!(ids);
        if self.local["requested"] != request {
            self.local["requested"] = request;
            (self.send)(json!({"action":"previews","ids":ids}));
        }
    }
    pub(crate) fn receive(&mut self, mut v: Value, w: &mut Window, cx: &mut Context<Self>) {
        let data = v["data"].take();
        match v["method"].as_str() {
            Some("hidden") => {
                self.data = json!({});
                self.local = json!({});
                for picture in std::mem::take(&mut self.previews).into_values() {
                    picture.remove_asset(cx);
                }
                self.page = "main".into();
                self.reset(w, cx);
            }
            Some("appearance") => self.theme_name = data.as_str().unwrap_or("system").into(),
            Some("paint") => {
                if data["open"] == true {
                    self.local = json!({});
                    self.reset(w, cx);
                    self.page = "main".into();
                }
                if data["reset"] == true {
                    self.selected = 0;
                    self.scroll.set_offset(point(px(0.), px(0.)));
                }
                self.data["paint"] = data;
                self.load_thumbnails(self.top_entry(), cx);
            }
            Some("previews") => {
                for pair in data.as_array().into_iter().flatten() {
                    if !self.local["requested"]
                        .as_array()
                        .is_some_and(|ids| ids.contains(&pair[0]))
                    {
                        continue;
                    }
                    if let (Some(id), Some(s)) = (
                        pair[0].as_u64(),
                        pair[1]
                            .as_str()
                            .and_then(|v| v.strip_prefix("data:image/png;base64,")),
                    ) {
                        if let Ok(bytes) = STANDARD.decode(s) {
                            if let (Some(width), Some(height)) =
                                (pair[2].as_u64(), pair[3].as_u64())
                            {
                                self.local["dimensions"][id.to_string()] =
                                    json!(format!("{width} × {height}"));
                            }
                            let picture = Arc::new(Image::from_bytes(ImageFormat::Png, bytes));
                            if let Some(old) = self.previews.insert(id, picture) {
                                old.remove_asset(cx);
                            }
                        }
                    }
                }
            }
            Some(k @ ("settings" | "update")) => self.data[k] = data,
            _ => {}
        }
    }
    fn entry_action(row: &Value) -> &'static str {
        if row["paste"] == true {
            "paste"
        } else {
            "copy"
        }
    }

    pub(crate) fn act(&mut self, a: Value, w: &mut Window, cx: &mut Context<Self>) {
        let open = self.local["more"] == true;
        if open {
            self.dismiss_more();
            if self.menu_focus.is_focused(w) {
                w.focus(&self.more_focus, cx);
            }
        }
        if a["ui"] != "clear" {
            self.local["clear"] = json!(false);
        }
        match a["ui"].as_str() {
            Some("more") if !open => {
                let item = w.last_input_was_keyboard().then(MoreItem::first);
                self.open_more(w, cx, item);
            }
            Some("reset") => {
                self.reset(w, cx);
                (self.send)(json!({"action":"search","query":""}));
            }
            Some("all") => {
                self.reset(w, cx);
                (self.send)(json!({"action":"search","query":""}));
                (self.send)(json!({"action":"filter","view":"all"}));
            }
            Some("search") => (self.send)(json!({"action":"search","query":self.search})),
            Some("enter") if self.page == "main" => {
                let row = &self.data["paint"]["rows"][self.selected];
                if let Some(id) = row["id"].as_u64() {
                    (self.send)(json!({"action":Self::entry_action(row),"id":id}));
                }
            }
            Some("prefs") => {
                self.local["clear"] = json!(false);
                self.scroll.set_offset(point(px(0.), px(0.)));
                self.page = if self.page == "main" {
                    w.focus(&self.focus, cx);
                    (self.send)(json!({"action":"settings"}));
                    "settings"
                } else {
                    self.query.update(cx, |v, cx| v.focus(w, cx));
                    "main"
                }
                .into()
            }
            Some("menu") => {
                let pos = w.mouse_position();
                (self.send)(
                    json!({"action":"entry_menu","id":a["id"],"x":f32::from(pos.x) as i32,"y":f32::from(pos.y) as i32}),
                )
            }
            Some("clear") => {
                if self.page == "main" {
                    self.act(json!({"ui":"prefs"}), w, cx);
                }
                self.local["clear"] = json!(true);
            }
            None => {
                self.local["clear"] = json!(false);
                (self.send)(a)
            }
            _ => {}
        }
    }

    pub(crate) fn key(&mut self, e: &KeyDownEvent, w: &mut Window, cx: &mut Context<Self>) {
        let n = self.data["paint"]["rows"].as_array().map_or(0, Vec::len);
        let key = e.keystroke.key.as_str();
        let modifiers = e.keystroke.modifiers;
        let modified = modifiers.control || modifiers.alt || modifiers.platform;
        let in_search = self.query.read(cx).focus_handle(cx).is_focused(w);
        let in_more = self.more_focus.is_focused(w);
        if self.local["more"] == true {
            // Do not let any popup key fall through to history, or synthesize an
            // opener click on key-up after we restore focus.
            w.prevent_default();
            cx.stop_propagation();
            let modified = modified || (modifiers.shift && key != "tab");
            match menu_key(self.more_selected, key, modified, e.is_held) {
                MenuKey::Highlight(item) => self.more_selected = Some(item),
                MenuKey::Activate(item) => self.act(item.action(), w, cx),
                MenuKey::Dismiss => {
                    self.dismiss_more();
                    w.focus(&self.more_focus, cx);
                }
                MenuKey::FocusSearch => {
                    self.dismiss_more();
                    self.query.update(cx, |v, cx| v.focus(w, cx));
                }
                MenuKey::Consume => (),
            }
            return;
        }
        if self.page == "main" && key == "tab" && !modified {
            w.prevent_default();
            cx.stop_propagation();
            if in_search || (!in_more && modifiers.shift) {
                w.focus(&self.more_focus, cx);
            } else {
                self.query.update(cx, |v, cx| v.focus(w, cx));
            }
            return;
        }
        if self.page == "main" && in_more && !modified {
            match key {
                "up" | "down" => {
                    w.prevent_default();
                    cx.stop_propagation();
                    let item = if key == "up" { MoreItem::last() } else { MoreItem::first() };
                    self.open_more(w, cx, Some(item));
                    return;
                }
                // The focused GPUI button handles Enter/Space on release.
                // Keep it out of Clip's existing history selection shortcut.
                "enter" | "space" => return,
                _ => (),
            }
        }
        match key {
            "escape" if self.page != "main" => self.act(json!({"ui":"prefs"}), w, cx),
            "escape" if !self.search.is_empty() => self.act(json!({"ui":"reset"}), w, cx),
            "escape" => (self.send)(json!({"action":"close"})),
            _ if self.page != "main" => (),
            "up" | "down" | "left" | "right"
                if !modifiers.control && (!in_search || matches!(key, "up" | "down")) =>
            {
                let columns = self.columns() as isize;
                match key {
                    "up" | "down" if columns == 1 => self.select(n, if key == "up" { -1 } else { 1 }),
                    // In the grid a column ends at its last picture; the short last line is reached from either column.
                    "up" if self.selected >= 2 => self.select(n, -2),
                    "down" if self.selected / 2 < n.saturating_sub(1) / 2 => {
                        self.select(n, (n - 1 - self.selected).min(2) as isize)
                    }
                    "left" if columns > 1 && self.selected > 0 => self.select(n, -1),
                    "right" if columns > 1 && self.selected + 1 < n => self.select(n, 1),
                    // From search the arrows still enter the grid, where Left and Right work.
                    _ if in_search && n > 0 => (),
                    _ => return,
                }
                self.scroll.scroll_to_item(self.selected / columns as usize);
                w.focus(&self.focus, cx);
                self.load_thumbnails(self.selected.saturating_sub(4), cx);
            }
            "enter" if !in_search => self.act(json!({"ui":"enter"}), w, cx),
            "delete" if !in_search && !modifiers.control && !modifiers.shift && !modifiers.alt => {
                if let Some(id) = self.data["paint"]["rows"][self.selected]["id"].as_u64() {
                    (self.send)(json!({"action":"remove","id":id}));
                }
            }
            "z" if modifiers.control && (!in_search || self.search.is_empty()) => {
                (self.send)(json!({"action":"undo_remove"}))
            }
            _ if !in_search && !modifiers.control && !modifiers.alt && key.chars().count() == 1 => {
                self.query.update(cx, |v, cx| v.focus(w, cx));
            }
            _ => (),
        }
    }

    fn header(&self, w: &Window, cx: &mut Context<Self>) -> Div {
        let prefs = self.page == "settings";
        let c = self.theme.tokens.colors;
        let mut head = div()
            .flex()
            .items_center()
            .h(px(44.))
            .flex_shrink_0()
            .pr(px(10.))
            .gap(px(4.));
        if prefs {
            head = head.pl(px(8.)).child(self.tool(
                "back",
                glyph!("arrow_left"),
                "К истории",
                json!({"ui":"prefs"}),
                cx,
            ));
        }
        head = head.child(
            div()
                .flex()
                .items_center()
                .min_w_0()
                .flex_1()
                .h_full()
                .pl(px(if prefs { 4. } else { 16. }))
                // Let the OS provide the original nonclient mouse gesture.
                // Toolbar buttons are siblings, outside this caption hitbox.
                .window_control_area(WindowControlArea::Drag)
                .child(
                    div()
                        .text_size(px(15.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .truncate()
                        .child(if prefs { "Настройки" } else { "Буфер обмена" }),
                ),
        );
        if !prefs {
            if self.data["settings"]["capture"] == true {
                head = head.child(self.tool(
                    "capture",
                    glyph!("srez"),
                    "Сделать снимок в Срезе",
                    json!({"action":"capture"}),
                    cx,
                ));
            }
            head = head.child(
                self.tool(
                    "more",
                    glyph!("more_horizontal"),
                    "Ещё",
                    json!({"ui":"more"}),
                    cx,
                )
                .relative()
                .track_focus(&self.more_focus)
                .role(Role::Button)
                .aria_label("Ещё")
                .aria_expanded(self.local["more"] == true)
                .when(self.local["more"] == true, |d| d.bg(gpui_rgb(c.hover)))
                .when(Self::focus_visible(&self.more_focus, w), |d| d.child(focus_ring(self.theme))),
            );
        }
        let head = head.child(self.tool(
            "close",
            glyph!("dismiss"),
            "Закрыть · Esc",
            json!({"action":"close"}),
            cx,
        ));
        #[cfg(windows)]
        let head = {
            let hwnd = self.hwnd;
            let title_index = usize::from(prefs); // settings inserts Back immediately before the title
            let menu_open = self.local["more"] == true;
            head.on_children_prepainted(move |children, w, _| {
                let title = if menu_open { None } else { children.get(title_index).copied() };
                crate::desktop::set_caption_rect(hwnd, title, w.scale_factor());
            })
        };
        head
    }

    fn more_menu(&self, w: &Window, cx: &mut Context<Self>) -> Stateful<Div> {
        let c = self.theme.tokens.colors;
        let paused = self.data["settings"]["paused"] == true;
        let queue = self.data["paint"]["queue"].as_u64().unwrap_or_default();
        let mut menu = div()
            .id("clip-more-menu")
            .track_focus(&self.menu_focus)
            .role(Role::Menu)
            .absolute()
            .top(px(40.))
            .right(px(44.))
            .w(px(238.))
            .p(px(4.))
            .rounded(px(8.))
            .bg(gpui_rgb(c.raised))
            .border_1()
            .border_color(gpui_rgb(c.edge))
            .shadow_md()
            .occlude()
            .on_mouse_down_out(cx.listener(|this, e: &MouseDownEvent, window, cx| {
                let x = f32::from(e.position.x);
                let width = f32::from(window.viewport_size().width);
                if f32::from(e.position.y) <= 40. && (width - 78. ..width - 46.).contains(&x) {
                    return;
                }
                this.dismiss_more();
                if window.is_window_active() && this.menu_focus.is_focused(window) {
                    window.focus(&this.more_focus, cx);
                }
                cx.notify();
            }));
        for item in MoreItem::ITEMS {
            let (id, path, label) = match item {
                MoreItem::Text => ("more-text", glyph!("text_t"), "Только текст".to_owned()),
                MoreItem::Queue => ("more-queue", glyph!("list"), format!("Очередь · {queue}")),
                MoreItem::Pause => (
                    "more-pause",
                    if paused { glyph!("play") } else { glyph!("pause") },
                    if paused { "Возобновить историю" } else { "Приостановить историю" }.to_owned(),
                ),
                MoreItem::Clear => ("more-clear", glyph!("delete"), "Удалить незакреплённые…".to_owned()),
                MoreItem::Preferences => ("more-prefs", glyph!("settings"), "Настройки".to_owned()),
            };
            menu = menu.child(
                div()
                    .id(id)
                    .relative()
                    .role(Role::MenuItem)
                    .h(px(32.))
                    .flex()
                    .items_center()
                    .gap(px(10.))
                    .px(px(10.))
                    .rounded(px(6.))
                    .cursor_pointer()
                    .hover(move |d| d.bg(gpui_rgb(c.hover)))
                    .child(icon(path, 16., c.ink))
                    .child(label)
                    .when(self.more_selected == Some(item) && Self::focus_visible(&self.menu_focus, w), |d| {
                        d.bg(gpui_rgb(c.selected)).child(focus_ring(self.theme))
                    })
                    .on_click(cx.listener(move |this, _, w, cx| {
                        cx.stop_propagation();
                        this.act(item.action(), w, cx);
                        cx.notify();
                    })),
            );
        }
        menu
    }

    fn settings_page(&self, cx: &mut Context<Self>) -> Stateful<Div> {
        let settings = &self.data["settings"];
        let section = |name: &'static str| {
            div()
                .pt(px(6.))
                .pb(px(2.))
                .font_weight(FontWeight::SEMIBOLD)
                .child(name)
        };
        let line = |title: String, note: &'static str| {
            div()
                .flex()
                .items_center()
                .gap(px(12.))
                .py(px(4.))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .child(div().truncate().line_height(px(18.)).child(title))
                        .child(self.caption(note).line_height(px(16.))),
                )
        };
        let switch = |id: &'static str, key: &'static str, cx: &mut Context<Self>| {
            native_ui::gpui_kit::Switch::new(id, settings[key] == true).on_toggle(cx.listener(
                move |this, _: &bool, w, cx| {
                    this.act(json!({"action":"change_setting","setting":id}), w, cx);
                    cx.notify();
                },
            ))
        };
        let clear = self.local["clear"] == true;
        let mut pane = self
            .panel()
            .pt(px(0.))
            .px(px(16.))
            .pb(px(12.))
            .when(!cfg!(windows), |d| {
                d.rounded_b(px(f32::from(self.theme.tokens.metrics.window_radius)))
            })
            .child(section("Запуск"))
            .child(
                line(
                    "Открывать по Win + V".into(),
                    match settings["win_v_state"].as_str() {
                        Some("clip") => "Win + V назначено Clip",
                        Some("disabled") => "Win + V у Windows. Связь выключена в Hub",
                        Some("unknown") => "Состояние связи не читается. Win + V не назначено",
                        Some("unavailable") => "Не удалось включить. Открой Clip из меню «Пуск»",
                        _ => "Clip не перехватывает сочетание",
                    },
                )
                .child(switch("win_v", "win_v", cx)),
            )
            .child(
                line(
                    "Запускать при входе в Windows".into(),
                    "Clip работает в фоне и ведёт историю",
                )
                .child(switch("startup", "startup", cx)),
            )
            .child(section("История"))
            .child(
                line(
                    "Приостановить запись".into(),
                    "Новые копирования не сохраняются",
                )
                .child(switch("pause", "paused", cx)),
            )
            .child(
                line("Очистить историю".into(), "Закреплённые записи останутся").child(
                    self.button(
                        "clear",
                        if clear { "Удалить записи" } else { "Очистить" },
                        clear,
                        if clear {
                            json!({"action":"change_setting","setting":"clear"})
                        } else {
                            json!({"ui":"clear"})
                        },
                        cx,
                    ),
                ),
            )
            .child(section("О приложении"));
        let u = &self.data["update"];
        if let Some(label) = u["label"].as_str() {
            let hub = label.contains("Hub");
            pane = pane.child(
                line(
                    format!("Clip {} · native.", u["version"].as_str().unwrap_or("")),
                    if hub { "Обновления устанавливает Hub" } else { "Версия приложения" },
                )
                .child(self.button(
                    "update",
                    if hub { "Открыть Hub".to_owned() } else { label.to_owned() },
                    u["ready"] == true,
                    json!({"action":"update"}),
                    cx,
                )),
            )
        }
        pane.child(
            line("Выйти из Clip".into(), "Пока Clip закрыт, история не ведётся").child(
                self.button(
                    "exit",
                    "Выйти",
                    false,
                    json!({"action":"change_setting","setting":"exit"}),
                    cx,
                ),
            ),
        )
    }

    fn search_field(&self, w: &Window, cx: &mut Context<Self>) -> Div {
        let c = self.theme.tokens.colors;
        let keyboard = Self::focus_visible(&self.query.read(cx).focus_handle(cx), w);
        div()
            .relative()
            .flex()
            .mx(px(12.))
            .h(px(32.))
            .flex_shrink_0()
            .items_center()
            .pl(px(10.))
            .pr(px(2.))
            .rounded(px(6.))
            .bg(gpui_rgb(c.canvas))
            .border_1()
            .border_color(gpui_rgb(c.edge))
            .child(icon(glyph!("search"), 16., c.muted))
            .child(div().min_w_0().flex_1().h_full().child(self.query.clone()))
            .when(keyboard, |d| d.child(focus_ring(self.theme)))
            .when(!self.search.is_empty(), |d| {
                d.child(
                    self.tool(
                        "clear-query",
                        glyph!("dismiss"),
                        "Очистить поиск",
                        json!({"ui":"reset"}),
                        cx,
                    )
                    .size(px(28.)),
                )
            })
    }

    fn tabs(&self, cx: &mut Context<Self>) -> Div {
        let c = self.theme.tokens.colors;
        let mut tabs = div()
            .flex()
            .flex_wrap()
            .gap(px(3.))
            .mx(px(12.))
            .mt(px(10.))
            .mb(px(6.))
            .flex_shrink_0();
        for (id, label) in [
            ("all", "Все"),
            ("pinned", "Важное"),
            ("image", "Изображения"),
            ("file", "Файлы"),
        ] {
            let active = self.data["paint"]["view"] == id;
            tabs = tabs.child(
                div()
                    .id(id)
                    .flex()
                    .h(px(28.))
                    .px(px(9.))
                    .items_center()
                    .text_size(px(12.))
                    .rounded(px(6.))
                    .cursor_pointer()
                    .when(active, |d| d.bg(gpui_rgb(c.selected)))
                    .when(!active, |d| d.hover(move |s| s.bg(gpui_rgb(c.hover))))
                    .child(label)
                    .on_click(cx.listener(move |this, _, w, cx| {
                        this.act(json!({"action":"filter","view":id}), w, cx);
                        cx.notify();
                    })),
            );
        }
        tabs
    }

    fn entries(&mut self, cx: &mut Context<Self>) -> Stateful<Div> {
        let c = self.theme.tokens.colors;
        let rows = self.data["paint"]["rows"]
            .as_array()
            .map(Vec::as_slice)
            .unwrap_or_default();
        let mut pane =
            self.panel().pt(px(4.)).pb(px(8.)).px(px(8.)).on_scroll(
                cx.listener(|this, _, _, cx| this.load_thumbnails(this.top_entry(), cx)),
            );
        self.selected = self.selected.min(rows.len().saturating_sub(1));
        if rows.is_empty() {
            let view = self.data["paint"]["view"].as_str().unwrap_or("");
            let filtered = !self.search.is_empty() || view != "all";
            let label = if !self.search.is_empty() {
                "Ничего не найдено"
            } else {
                match view {
                    "pinned" => "Закрепите запись булавкой",
                    "queue" => "Очередь пуста",
                    "image" => "Здесь появятся изображения",
                    "text" => "Здесь появится текст",
                    "file" => "Здесь появятся файлы",
                    _ => "Здесь появятся скопированные элементы",
                }
            };
            return pane.child(
                div()
                    .flex()
                    .flex_col()
                    .items_center()
                    .justify_center()
                    .size_full()
                    .gap(px(10.))
                    .child(icon(
                        if self.search.is_empty() {
                            glyph!("clip")
                        } else {
                            glyph!("search")
                        },
                        24.,
                        c.muted,
                    ))
                    .child(self.caption(label))
                    .when(filtered, |d| {
                        d.child(self.button(
                            "show-all",
                            "Показать всё",
                            false,
                            json!({"ui":"all"}),
                            cx,
                        ))
                    }),
            );
        }
        let rule = c.rule;
        let frame = move |height: f32, picture: Option<Img>| {
            div()
                .h(px(height))
                .flex()
                .items_center()
                .justify_center()
                .rounded(px(6.))
                .overflow_hidden()
                .border_1()
                .border_color(gpui_rgb(rule))
                .bg(gpui_rgb(c.canvas))
                .child(match picture {
                    Some(picture) => picture.into_any_element(),
                    None => icon(glyph!("image"), 20., c.muted).into_any_element(),
                })
        };
        if self.columns() == 2 {
            let width = (f32::from(self.scroll.bounds().size.width) - 32.) / 2.;
            for (line, pair) in rows.chunks(2).enumerate() {
                let mut cells = div().flex().gap(px(4.)).flex_shrink_0();
                for (n, r) in pair.iter().enumerate() {
                    let id = r["id"].as_u64().unwrap_or_default();
                    let size = self.local["dimensions"][id.to_string()]
                        .as_str()
                        .map_or_else(|| describe(r).2, str::to_owned);
                    let when = age(r["time"].as_u64().unwrap_or_default());
                    cells = cells.child(
                        self.row(
                            format!("entry-{id}"),
                            self.selected == line * 2 + n,
                            json!({"action":Self::entry_action(r),"id":id}),
                            cx,
                        )
                        .flex_col()
                        .items_stretch()
                        .flex_1()
                        .flex_basis(px(0.))
                        .min_w_0()
                        .p(px(4.))
                        .gap(px(4.))
                        .rounded(px(8.))
                        .on_mouse_down(
                            MouseButton::Right,
                            cx.listener(move |this, _, w, cx| {
                                this.act(json!({"ui":"menu","id":id}), w, cx)
                            }),
                        )
                        .child(frame(96., self.picture(id, gpui::size(width, 96.))))
                        .child(self.caption(format!("{size} · {when}")).px(px(2.))),
                    );
                }
                if pair.len() == 1 {
                    cells = cells.child(div().flex_1().flex_basis(px(0.)));
                }
                pane = pane.child(cells);
            }
            return pane;
        }
        let width = f32::from(self.scroll.bounds().size.width) - 36.;
        for (i, r) in rows.iter().enumerate() {
            let id = r["id"].as_u64().unwrap_or_default();
            let pinned = r["pinned"] == true;
            let chosen = self.selected == i;
            let (path, title, mut detail) = describe(r);
            let is_image = r["kind"] == "image";
            let is_file = r["kind"] == "file";
            if is_image {
                if let Some(size) = self.local["dimensions"][id.to_string()].as_str() {
                    detail = size.to_owned();
                }
                if r["detail"].is_null() {
                    detail = format!("Изображение · {detail}");
                }
            } else if detail.is_empty() && pinned {
                detail = "Важное".to_owned();
            }
            let when = age(r["time"].as_u64().unwrap_or_default());
            let detail = if detail.is_empty() {
                when
            } else {
                format!("{detail} · {when}")
            };
            let hint = if pinned {
                "Открепить"
            } else {
                "Закрепить"
            };
            let theme = self.theme;
            let group = SharedString::from(format!("entry-{id}"));
            // The pin stays out of the way until its entry is chosen, hovered or pinned.
            let pin = div()
                .id(SharedString::from(format!("pin-{id}")))
                .size(px(24.))
                .flex_shrink_0()
                .flex()
                .items_center()
                .justify_center()
                .rounded(px(6.))
                .cursor_pointer()
                .when(!pinned && !chosen, |d| {
                    d.opacity(0.).group_hover(group.clone(), |d| d.opacity(1.))
                })
                .hover(move |d| d.bg(gpui_rgb(c.pressed)))
                .tooltip(move |_, cx| cx.new(|_| Hint(hint, theme)).into())
                .child(icon(
                    glyph!("pin"),
                    16.,
                    if pinned { c.ink } else { c.muted },
                ))
                .on_click(cx.listener(move |this, _, w, cx| {
                    cx.stop_propagation();
                    this.act(json!({"action":"toggle_pin","id":id}), w, cx);
                    cx.notify();
                }));
            let row = self
                .row(
                    group.clone(),
                    chosen,
                    json!({"action":Self::entry_action(r),"id":id}),
                    cx,
                )
                .group(group)
                .flex_shrink_0()
                .pl(px(12.))
                .pr(px(8.))
                .gap(px(12.))
                .on_mouse_down(
                    MouseButton::Right,
                    cx.listener(move |this, _, w, cx| {
                        this.act(json!({"ui":"menu","id":id}), w, cx)
                    }),
                );
            let row = if is_image {
                row.flex_col()
                    .items_stretch()
                    .gap(px(4.))
                    .pb(px(4.))
                    .child(frame(104., self.picture(id, size(width, 104.))))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .h(px(24.))
                            .child(self.caption(detail).flex_1())
                            .child(pin),
                    )
            } else {
                let plain = path == glyph!("document_text");
                row.when(plain, |d| d.items_start())
                    .when(is_file, |d| {
                        d.child(
                            div()
                                .size(px(36.))
                                .flex_shrink_0()
                                .flex()
                                .items_center()
                                .justify_center()
                                .child(native_ui::gpui_kit::file_mark(
                                    native_ui::FileKind::of(&title, r["folder"] == true),
                                    28.,
                                )),
                        )
                    })
                    .when(!is_file && !plain, |d| {
                        d.child(
                            div()
                                .size(px(36.))
                                .flex_shrink_0()
                                .flex()
                                .items_center()
                                .justify_center()
                                .rounded(px(6.))
                                .bg(gpui_rgb(c.canvas))
                                .child(icon(path, 18., c.muted)),
                        )
                    })
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .flex_1()
                            .min_w_0()
                            .gap(px(2.))
                            .child(
                                div()
                                    .line_height(px(18.))
                                    .line_clamp(if plain { 2 } else { 1 })
                                    .text_ellipsis()
                                    .child(title),
                            )
                            .child(self.caption(detail).line_height(px(16.))),
                    )
                    .child(pin)
            };
            pane = pane.child(row);
        }
        pane
    }

    fn footer(&self, narrow: bool) -> Div {
        let c = self.theme.tokens.colors;
        let p = &self.data["paint"];
        let status = p["status"].as_str().unwrap_or("");
        let key = |s: &'static str| {
            div()
                .flex()
                .flex_shrink_0()
                .items_center()
                .justify_center()
                .rounded(px(4.))
                .border_1()
                .border_color(gpui_rgb(c.edge))
                .bg(gpui_rgb(c.paper))
                .px(px(5.))
                .h(px(21.))
                .text_color(gpui_rgb(c.ink))
                .child(s)
        };
        let foot = div()
            .flex()
            .h(px(38.))
            .items_center()
            .gap(px(8.))
            .px(px(14.))
            .flex_shrink_0()
            .bg(gpui_rgb(c.canvas))
            .when(!cfg!(windows), |d| {
                d.rounded_b(px(f32::from(self.theme.tokens.metrics.window_radius)))
            })
            .border_t_1()
            .border_color(gpui_rgb(c.rule))
            .text_size(px(12.))
            .text_color(gpui_rgb(c.muted));
        if !status.is_empty() {
            return foot.child(div().min_w_0().truncate().child(status.to_owned()));
        }
        let more = match p["view"].as_str() {
            Some("text") => Some("Только текст".to_owned()),
            Some("queue") => Some(format!(
                "Очередь · {}",
                p["queue"].as_u64().unwrap_or_default()
            )),
            _ => None,
        };
        let left = if let Some(label) = more {
            div().flex_1().min_w_0().truncate().child(label)
        } else {
            div()
                .flex()
                .flex_1()
                .min_w_0()
                .items_center()
                .gap(px(8.))
                .child(icon(glyph!("arrow_up"), 13., c.muted))
                .child(icon(glyph!("arrow_down"), 13., c.muted))
                .when(!narrow, |d| d.child("Выбрать"))
        };
        foot.child(left)
            .child(key("Enter"))
            .child(
                if Self::entry_action(&p["rows"][self.selected]) == "paste" {
                    "Вставить"
                } else {
                    "Копировать"
                },
            )
            .child(div().w(px(1.)).h(px(18.)).mx(px(5.)).bg(gpui_rgb(c.edge)))
            .child(key("Del"))
            .child("Удалить")
    }

    pub(crate) fn draw(
        &mut self,
        shell: Div,
        w: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let c = self.theme.tokens.colors;
        let shell = shell
            .relative()
            .when(cfg!(not(windows)), |d| d.font_family("Inter"))
            .when(cfg!(windows), |d| d.bg(gpui_rgb(c.paper)))
            .when(!cfg!(windows), |d| d.bg(transparent_black()))
            .overflow_hidden();
        // On Windows a single client-sized HWND region rounds the opaque
        // themed surface (including the footer). On offscreen/non-Windows
        // targets retain the separate rounded paints on a transparent root.
        // Settings keep the footer only for a message about a failed change.
        let footer = self.page != "settings"
            || self.data["paint"]["status"]
                .as_str()
                .is_some_and(|status| !status.is_empty());
        let mut body = div()
            .when(!cfg!(windows) && !footer, |d| {
                d.rounded_b(px(f32::from(self.theme.tokens.metrics.window_radius)))
            })
            .flex()
            .flex_col()
            .min_h_0()
            .flex_1()
            .bg(gpui_rgb(c.paper))
            .when(!cfg!(windows), |d| {
                d.rounded_t(px(f32::from(self.theme.tokens.metrics.window_radius)))
            })
            .child(self.header(w, cx));
        if self.page == "settings" {
            body = body.child(self.settings_page(cx));
        } else {
            if self.data["settings"]["paused"] == true {
                body = body.child(
                    div()
                        .h(px(42.))
                        .flex_shrink_0()
                        .flex()
                        .items_center()
                        .px(px(14.))
                        .mb(px(12.))
                        .bg(gpui_rgb(c.warning_fill))
                        .text_color(gpui_rgb(c.warning))
                        .text_size(px(12.))
                        .child(
                            div()
                                .min_w_0()
                                .truncate()
                                .flex_1()
                                .child("История приостановлена"),
                        )
                        .child(
                            div()
                                .id("resume")
                                .h(px(30.))
                                .flex()
                                .items_center()
                                .gap(px(6.))
                                .px(px(6.))
                                .rounded(px(6.))
                                .cursor_pointer()
                                .hover(move |d| d.bg(gpui_rgb(c.hover)))
                                .child(icon(glyph!("play"), 16., c.warning))
                                .child("Возобновить")
                                .on_click(cx.listener(|this, _, w, cx| {
                                    this.act(
                                        json!({"action":"change_setting","setting":"pause"}),
                                        w,
                                        cx,
                                    );
                                    cx.notify();
                                })),
                        ),
                );
            }
            body = body
                .child(self.search_field(w, cx))
                .child(self.tabs(cx))
                .child(self.entries(cx));
        }
        shell
            .child(body)
            .when(footer, |d| {
                d.child(self.footer(f32::from(w.viewport_size().width) < 380.))
            })
            .when(self.local["more"] == true && self.page == "main", |d| {
                d.child(self.more_menu(w, cx))
            })
    }
}
