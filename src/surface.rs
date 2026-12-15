use crate::desktop::Desktop;
use base64::{Engine, engine::general_purpose::STANDARD};
use gpui::{prelude::*, *};
use native_ui::{Icon, gpui_kit::gpui_rgb};
use serde_json::{Value, json};
use std::sync::Arc;

struct Hint(&'static str, native_ui::gpui_kit::NativeTheme);

impl Render for Hint {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        let c = self.1.tokens.colors;
        div().px(px(8.)).py(px(4.)).rounded(px(6.))
            .border_1().border_color(gpui_rgb(c.rule)).bg(gpui_rgb(c.raised))
            .text_size(px(12.)).text_color(gpui_rgb(c.ink)).child(self.0)
    }
}

fn metadata(kind: &str, time: u64, bytes: u64) -> (String, String) {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default().as_secs();
    let age = match now.saturating_sub(time) {
        0..=59 => "сейчас".to_owned(),
        secs @ 60..=3599 => format!("{} мин", secs / 60),
        secs @ 3600..=86399 => format!("{} ч", secs / 3600),
        secs => format!("{} дн.", secs / 86400),
    };
    let detail = if kind == "image" {
        let size = if bytes >= 1_048_576 {
            format!("{:.1} МБ", bytes as f32 / 1_048_576.)
        } else {
            format!("{} КБ", bytes.div_ceil(1024))
        };
        format!("Изображение  ·  {size}")
    } else {
        match kind {
            "file" => "Файлы",
            "link" => "Ссылка",
            _ => "Текст",
        }.to_owned()
    };
    (detail, age)
}

impl Desktop {
    fn tool(&self, id: impl Into<SharedString>, icon: Icon, hint: &'static str,
            selected: bool, action: Value, cx: &mut Context<Self>) -> Stateful<Div> {
        let theme = self.theme;
        let c = theme.tokens.colors;
        div().id(id.into()).size(px(28.)).flex_shrink_0().flex().items_center().justify_center()
            .rounded(px(6.)).cursor_pointer()
            .text_color(gpui_rgb(if selected { c.ink } else { c.muted }))
            .when(selected, |d| d.bg(gpui_rgb(c.selected)))
            .hover(move |d| d.bg(gpui_rgb(if selected { c.pressed } else { c.hover })))
            .tooltip(move |_, cx| cx.new(|_| Hint(hint, theme)).into())
            .child(theme.icon(icon))
            .on_click(cx.listener(move |this, _, w, cx| {
                cx.stop_propagation();
                this.act(action.clone(), w, cx);
                cx.notify();
            }))
    }
    fn load_thumbnails(&mut self, top: usize) {
        let ids: Vec<_> = self.data["paint"]["rows"]
            .as_array()
            .into_iter()
            .flatten()
            .skip(top)
            .take(12)
            .filter(|r| r["kind"] == "image")
            .filter_map(|r| r["id"].as_u64())
            .collect();
        self.previews.retain(|id, _| ids.contains(id));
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
                self.previews.clear();
                self.page = "main".into();
                self.reset(w, cx);
            }
            Some("appearance") => self.theme_name = data.as_str().unwrap_or("system").into(),
            Some("paint") => {
                if data["open"] == true {
                    self.reset(w, cx);
                    self.page = "main".into();
                }
                if data["reset"] == true {
                    self.selected = 0;
                    self.scroll.set_offset(point(px(0.), px(0.)));
                }
                self.data["paint"] = data;
                self.load_thumbnails(self.scroll.top_item());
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
                            self.previews
                                .insert(id, Arc::new(Image::from_bytes(ImageFormat::Png, bytes)));
                        }
                    }
                }
            }
            Some(k @ ("settings" | "update")) => self.data[k] = data,
            _ => {}
        }
    }
    pub(crate) fn act(&mut self, a: Value, w: &mut Window, cx: &mut Context<Self>) {
        match a["ui"].as_str() {
            Some("search") => (self.send)(json!({"action":"search","query":self.search})),
            Some("enter") if self.page == "main" => {
                if let Some(id) = self.data["paint"]["rows"][self.selected]["id"].as_u64() {
                    (self.send)(json!({"action":"copy","id":id}))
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
            Some("clear") => self.local["clear"] = json!(true),
            None => {
                self.local["clear"] = json!(false);
                (self.send)(a)
            }
            _ => {}
        }
    }
    pub(crate) fn key(&mut self, e: &KeyDownEvent, w: &mut Window, cx: &mut Context<Self>) {
        let n = self.data["paint"]["rows"].as_array().map_or(0, Vec::len);
        match e.keystroke.key.as_str() {
            "escape" if self.page != "main" => self.act(json!({"ui":"prefs"}), w, cx),
            "escape" => (self.send)(json!({"action":"close"})),
            "up" => self.select(n, -1),
            "down" => self.select(n, 1),
            _ => {}
        }
    }
    pub(crate) fn draw(
        &mut self,
        shell: Div,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let settings = &self.data["settings"];
        let p = &self.data["paint"];
        let prefs = self.page == "settings";
        let c = self.theme.tokens.colors;
        let mut head = div().flex().items_center().h(px(44.)).flex_shrink_0()
            .pl(px(16.)).pr(px(10.)).gap(px(4.))
            .child(div().flex().items_center().flex_1().gap(px(10.)).h_full().cursor_move()
                .child(self.heading(if prefs { "Настройки Clip" } else { "Буфер обмена" }))
                .on_mouse_down(MouseButton::Left,
                    cx.listener(|this, _, _, _| (this.send)(json!({"action":"drag"})))));
        if settings["capture"] == true && !prefs {
            head = head.child(self.tool("capture", Icon::Cut, "Снимок экрана", false, json!({"action":"capture"}), cx));
        }
        head = head
            .child(self.tool("prefs", if prefs { Icon::Back } else { Icon::Settings },
                if prefs { "К истории" } else { "Настройки" }, false, json!({"ui":"prefs"}), cx))
            .child(self.tool("close", Icon::Cancel, "Закрыть · Esc", false, json!({"action":"close"}), cx));
        let mut pane = self.panel().px(px(8.)).py(px(4.));
        let mut shell = shell.bg(gpui_rgb(c.paper)).rounded(px(8.)).overflow_hidden()
            .border_1().border_color(gpui_rgb(c.rule)).child(head);
        if prefs {
            for (id, key, label) in [
                ("win_v", "win_v", "Открывать по Win + V"),
                ("startup", "startup", "Запуск при входе"),
                ("pause", "paused", "Пауза записи истории"),
            ] {
                let on = settings[key] == true;
                pane = pane.child(self.item().py(px(13.)).child(div().flex_1().child(label))
                    .child(self.theme.toggle_switch(on, Default::default()).id(id).cursor_pointer()
                        .on_click(cx.listener(move |this, _, w, cx| {
                            this.act(json!({"action":"change_setting","setting":id}), w, cx);
                            cx.notify();
                        }))));

            }
            let u = &self.data["update"];
            if let Some(label) = u["label"].as_str() {
                pane = pane.child(
                    self.item()
                        .child(
                            self.caption(format!("Clip  {}", u["version"].as_str().unwrap_or(""))),
                        )
                        .child(self.button(
                            "update",
                            label.to_string(),
                            u["ready"] == true,
                            json!({"action":"update"}),
                            cx,
                        )),
                )
            }
            let clear = self.local["clear"] == true;
            pane = pane
                .child(self.item().child(self.button(
                    "clear",
                    if clear {
                        "Удалить все незакреплённые?"
                    } else {
                        "Очистить историю"
                    },
                    clear,
                    if clear {
                        json!({"action":"change_setting","setting":"clear"})
                    } else {
                        json!({"ui":"clear"})
                    },
                    cx,
                )))
                .child(self.item().child(self.button(
                    "exit",
                    "Выйти из Clip",
                    false,
                    json!({"action":"change_setting","setting":"exit"}),
                    cx,
                )));
        } else {
            shell = shell.child(div().flex().px(px(12.)).pb(px(8.)).flex_shrink_0()
                .child(self.filter().bg(gpui_rgb(c.canvas)).border_color(gpui_rgb(c.rule))));
            let mut tabs = div().flex().flex_wrap().gap(px(2.)).px(px(10.)).pb(px(8.))
                .flex_shrink_0().border_b_1().border_color(gpui_rgb(c.rule));
            for (id, label) in [
                ("all", "Все"),
                ("pinned", "Важное"),
                ("text", "Текст"),
                ("image", "Изображения"),
                ("file", "Файлы"),
                ("queue", "Очередь"),
            ] {
                let active = p["view"] == id;
                tabs = tabs.child(div().id(id).flex().h(px(28.)).px(px(6.)).items_center()
                    .text_size(px(12.)).rounded(px(6.)).cursor_pointer()
                    .text_color(gpui_rgb(if active { c.ink } else { c.muted }))
                    .when(active, |d| d.bg(gpui_rgb(c.selected)).font_weight(FontWeight::SEMIBOLD))
                    .when(!active, |d| d.hover(move |s| s.bg(gpui_rgb(c.hover))))
                    .child(label)
                    .on_click(cx.listener(move |this, _, w, cx| {
                        this.act(json!({"action":"filter","view":id}), w, cx);
                        cx.notify();
                    })))
            }
            shell = shell.child(tabs);
            pane = pane.on_scroll(
                cx.listener(|this, _, _, _| this.load_thumbnails(this.scroll.top_item())),
            );
            let rows = p["rows"].as_array().map(Vec::as_slice).unwrap_or_default();
            if rows.is_empty() {
                pane = pane.child(self.item().child(self.caption(if self.search.is_empty() {
                    "Здесь появятся скопированные элементы"
                } else {
                    "Ничего не найдено"
                })))
            }
            self.selected = self.selected.min(rows.len().saturating_sub(1));
            for (i, r) in rows.iter().enumerate() {
                let id = r["id"].as_u64().unwrap_or_default();
                let pinned = r["pinned"] == true;
                let mut row = self
                    .row(
                        format!("entry-{id}"),
                        self.selected == i,
                        json!({"action":"copy","id":id}),
                        cx,
                    )
                    .on_mouse_down(
                        MouseButton::Right,
                        cx.listener(move |this, _, w, cx| {
                            this.act(json!({"ui":"menu","id":id}), w, cx)
                        }),
                    );
                let kind = r["kind"].as_str().unwrap_or("text");
                let title = r["title"].as_str().unwrap_or("").split_whitespace().collect::<Vec<_>>().join(" ");
                let kind = if kind == "text" && (title.starts_with("https://") || title.starts_with("http://")) {
                    "link"
                } else {
                    kind
                };
                let icon = match kind {
                    "file" => Icon::Folder,
                    "image" => Icon::View,
                    "link" => Icon::Share,
                    _ => Icon::Paste,
                };
                let mut thumbnail = div().size(px(f32::from(native_ui::desktop::CLIP_THUMBNAIL))).flex_shrink_0().flex()
                    .items_center().justify_center().rounded(px(6.)).overflow_hidden()
                    .bg(gpui_rgb(c.canvas)).text_color(gpui_rgb(c.muted));
                if let Some(pic) = self.previews.get(&id) {
                    thumbnail = thumbnail.child(img(pic.clone()).size_full().object_fit(ObjectFit::Cover));
                } else {
                    thumbnail = thumbnail.child(self.theme.icon(icon));
                }
                let (detail, age) = metadata(kind, r["time"].as_u64().unwrap_or_default(), r["bytes"].as_u64().unwrap_or_default());
                row = row.h(px(f32::from(self.theme.tokens.metrics.two_line_row_height)))
                    .flex_shrink_0().px(px(6.)).py(px(6.)).gap(px(8.)).child(thumbnail)
                    .child(self.labels(title, detail))
                    .child(self.caption(age).flex_shrink_0())
                    .child(div().flex().gap(px(2.)).items_center()
                        .child(self.tool(format!("pin-{id}"), Icon::Pin, if pinned { "Открепить" } else { "Закрепить" },
                            pinned, json!({"action":"toggle_pin","id":id}), cx))
                        .child(self.tool(format!("menu-{id}"), Icon::More, "Действия", false, json!({"ui":"menu","id":id}), cx)));
                pane = pane.child(row);
            }
        }
        let status = p["status"].as_str().unwrap_or("");
        let queue = p["queue"].as_u64().unwrap_or_default();
        let left = if !status.is_empty() { status.to_owned() }
            else if prefs { format!("Clip {}", env!("CARGO_PKG_VERSION")) }
            else { "↑ ↓   Выбрать".to_owned() };
        let right = if queue > 0 { format!("Очередь · {queue}") }
            else if prefs { "Esc  Назад".to_owned() } else { "Enter  Копировать".to_owned() };
        shell.child(pane).child(self.theme.status_bar(left, right).flex_shrink_0().bg(gpui_rgb(c.canvas)))
    }
}
