use crate::desktop::Desktop;
use base64::{Engine, engine::general_purpose::STANDARD};
use gpui::{prelude::*, *};
use native_ui::Icon;
use serde_json::{Value, json};
use std::sync::Arc;

impl Desktop {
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
        let mut head = self
            .theme
            .toolbar()
            .child(self.heading("Clip").cursor_move().on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, _, _, _| (this.send)(json!({"action":"drag"}))),
            ))
            .child(div().flex_1());
        if settings["capture"] == true {
            head =
                head.child(self.button("capture", "Снимок", false, json!({"action":"capture"}), cx))
        }
        head = head
            .child(self.button(
                "prefs",
                if prefs {
                    "Назад"
                } else {
                    "Настройки"
                },
                false,
                json!({"ui":"prefs"}),
                cx,
            ))
            .child(self.button("close", "Закрыть", false, json!({"action":"close"}), cx));
        let mut pane = self.panel();
        let mut shell = shell.child(head);
        if prefs {
            for (id, key, label) in [
                ("win_v", "win_v", "Открывать по Win + V"),
                ("startup", "startup", "Запуск при входе"),
                ("pause", "paused", "Пауза записи истории"),
            ] {
                let on = settings[key] == true;
                pane = pane.child(self.item().child(div().flex_1().child(label)).child(
                    self.button(
                        id,
                        if on { "Вкл." } else { "Выкл." },
                        on,
                        json!({"action":"change_setting","setting":id}),
                        cx,
                    ),
                ));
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
            shell = shell.child(self.theme.toolbar().child(self.filter()));
            let mut tabs = div().flex().flex_wrap().gap(px(2.)).px(px(8.)).py(px(4.));
            for (id, label) in [
                ("all", "Все"),
                ("pinned", "Важное"),
                ("text", "Текст"),
                ("image", "Фото"),
                ("file", "Файлы"),
                ("queue", "Очередь"),
            ] {
                tabs = tabs.child(self.button(
                    id,
                    label,
                    p["view"] == id,
                    json!({"action":"filter","view":id}),
                    cx,
                ))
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
                let (icon, kind) = match r["kind"].as_str() {
                    Some("file") => (Icon::Folder, "Файлы"),
                    Some("image") => (Icon::View, "Изображение"),
                    _ => (Icon::Paste, "Текст"),
                };
                if let Some(pic) = self.previews.get(&id) {
                    row = row.child(
                        img(pic.clone())
                            .size(px(34.))
                            .rounded(px(4.))
                            .object_fit(ObjectFit::Contain),
                    );
                } else {
                    row = row.child(self.theme.icon(icon));
                }
                pane = pane.child(
                    row.child(self.labels(r["title"].as_str().unwrap_or("").to_string(), kind))
                        .child(self.button(
                            format!("pin-{id}"),
                            if pinned {
                                "Снять"
                            } else {
                                "Закрепить"
                            },
                            pinned,
                            json!({"action":"toggle_pin","id":id}),
                            cx,
                        ))
                        .child(self.button(
                            format!("menu-{id}"),
                            "…",
                            false,
                            json!({"ui":"menu","id":id}),
                            cx,
                        )),
                );
            }
        }
        shell.child(pane).child(self.theme.status_bar(
            p["status"].as_str().unwrap_or("").to_owned(),
            format!("Очередь · {}", p["queue"].as_u64().unwrap_or(0)),
        ))
    }
}
