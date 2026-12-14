//! Clip UI built on `native-ui` 1.0 (`native-ui-v1.0.0`) Design controls.
//! No network, disk IO, or Win32 blocking runs inside `render()`.

use base64::{Engine, engine::general_purpose::STANDARD};
use gpui::{prelude::*, *};
use native_ui::{
    Icon, Profile, ThemeMode,
    gpui_kit::{
        Button, IconButton, InputEvent, InputState, List, ListRow, MenuItem, NativeTheme, Scroll,
        SettingsGroup, SettingsRow, Switch, Tab, Tabs, TextField, dip, gpui_rgb, icon_in, init,
    },
};
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use serde_json::{Value, json};
use std::{collections::BTreeMap, sync::Arc};

pub type SendAction = Box<dyn Fn(Value)>;
pub type Updates = async_channel::Receiver<Value>;
pub type Start = Box<dyn FnOnce(usize) -> (SendAction, Updates)>;

const VIEWS: [(&str, &str); 6] = [
    ("all", "Все"),
    ("pinned", "Важное"),
    ("text", "Текст"),
    ("image", "Фото"),
    ("file", "Файлы"),
    ("queue", "Очередь"),
];

fn metadata(kind: &str, time: u64, bytes: u64) -> String {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let age = match now.saturating_sub(time) {
        0..=59 => "только что".to_owned(),
        secs @ 60..=3599 => format!("{} мин назад", secs / 60),
        secs @ 3600..=86399 => format!("{} ч назад", secs / 3600),
        secs => format!("{} дн. назад", secs / 86400),
    };
    if kind == "image" {
        let size = if bytes >= 1_048_576 {
            format!("{:.1} МБ", bytes as f32 / 1_048_576.)
        } else {
            format!("{} КБ", bytes.div_ceil(1024))
        };
        format!("{size}  ·  {age}")
    } else {
        format!(
            "{}  ·  {age}",
            if kind == "file" { "Файлы" } else { "Текст" }
        )
    }
}

struct ClipView {
    data: Value,
    previews: BTreeMap<u64, Arc<Image>>,
    requested: Value,
    query: Entity<InputState>,
    focus: FocusHandle,
    selected: usize,
    settings_open: bool,
    confirm_clear: bool,
    search: String,
    send: SendAction,
    _subscriptions: Vec<Subscription>,
}

impl ClipView {
    fn new(start: Start, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let hwnd = match HasWindowHandle::window_handle(window)
            .expect("native window handle")
            .as_raw()
        {
            RawWindowHandle::Win32(win) => win.hwnd.get() as usize,
            _ => unreachable!(),
        };
        let query = cx.new(|cx| InputState::new("Поиск по истории", cx));
        let focus = cx.focus_handle();
        query.update(cx, |v, cx| v.focus(window, cx));
        let subscriptions = vec![
            cx.subscribe_in(&query, window, |this, q, e: &InputEvent, _, cx| {
                match e {
                    InputEvent::Change => {
                        this.search = q.read(cx).value().to_string();
                        this.selected = 0;
                        (this.send)(json!({"action":"search","query":this.search}));
                    }
                    InputEvent::Submit => {
                        if !this.settings_open {
                            this.copy_selected();
                        }
                    }
                }
                cx.notify();
            }),
            cx.observe_window_appearance(window, |_, window, cx| {
                NativeTheme::system_changed(window.appearance(), cx);
            }),
        ];
        let (send, events) = start(hwnd);
        cx.spawn_in(window, async move |view, cx| {
            while let Ok(update) = events.recv().await {
                if view
                    .update_in(cx, |this, window, cx| {
                        this.receive(update, window, cx);
                        cx.notify();
                    })
                    .is_err()
                {
                    break;
                }
            }
        })
        .detach();
        Self {
            data: json!({}),
            previews: BTreeMap::new(),
            requested: Value::Null,
            query,
            focus,
            selected: 0,
            settings_open: false,
            confirm_clear: false,
            search: String::new(),
            send,
            _subscriptions: subscriptions,
        }
    }

    fn copy_selected(&self) {
        if let Some(id) = self.data["paint"]["rows"][self.selected]["id"].as_u64() {
            (self.send)(json!({"action":"copy","id":id}));
        }
    }

    fn request_thumbnails(&mut self) {
        let Some(rows) = self.data["paint"]["rows"].as_array() else {
            return;
        };
        let all_images: Vec<u64> = rows
            .iter()
            .filter(|r| r["kind"] == "image")
            .filter_map(|r| r["id"].as_u64())
            .collect();
        self.previews.retain(|id, _| all_images.contains(id));
        let start = self.selected.saturating_sub(4).min(rows.len());
        let mut ids = Vec::new();
        for row in rows.iter().skip(start).chain(rows.iter().take(start)) {
            if row["kind"] == "image" {
                if let Some(id) = row["id"].as_u64() {
                    if !self.previews.contains_key(&id) {
                        ids.push(id);
                        if ids.len() >= 12 {
                            break;
                        }
                    }
                }
            }
        }
        let request = json!(ids);
        if ids.is_empty() {
            self.requested = Value::Null;
        } else if self.requested != request {
            self.requested = request;
            (self.send)(json!({"action":"previews","ids":ids}));
        }
    }

    fn reset(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.search.clear();
        self.selected = 0;
        self.confirm_clear = false;
        self.query.update(cx, |v, cx| {
            v.set_value("", window, cx);
            v.focus(window, cx);
        });
    }

    fn toggle_settings(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.confirm_clear = false;
        self.settings_open = !self.settings_open;
        if self.settings_open {
            window.focus(&self.focus, cx);
            (self.send)(json!({"action":"settings"}));
        } else {
            self.query.update(cx, |v, cx| v.focus(window, cx));
        }
        cx.notify();
    }

    fn receive(&mut self, mut v: Value, window: &mut Window, cx: &mut Context<Self>) {
        let data = v["data"].take();
        match v["method"].as_str() {
            Some("hidden") => {
                self.data = json!({});
                self.requested = Value::Null;
                self.previews.clear();
                self.settings_open = false;
                self.reset(window, cx);
            }
            Some("appearance") => {
                let mode = match data.as_str() {
                    Some("dark") => ThemeMode::Dark,
                    Some("light") => ThemeMode::Light,
                    _ => ThemeMode::System,
                };
                let mut profile = NativeTheme::get(cx).profile;
                if profile.mode != mode {
                    profile.mode = mode;
                    NativeTheme::set_profile(profile, cx);
                }
            }
            Some("paint") => {
                if data["open"] == true {
                    self.reset(window, cx);
                    self.settings_open = false;
                }
                if data["reset"] == true {
                    self.selected = 0;
                }
                self.data["paint"] = data;
                self.request_thumbnails();
            }
            Some("previews") => {
                for pair in data.as_array().into_iter().flatten() {
                    if !self
                        .requested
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
                    ) && let Ok(bytes) = STANDARD.decode(s)
                    {
                        self.previews
                            .insert(id, Arc::new(Image::from_bytes(ImageFormat::Png, bytes)));
                    }
                }
            }
            Some(k @ ("settings" | "update")) => self.data[k] = data,
            _ => {}
        }
    }

    fn select_step(&mut self, len: usize, delta: isize) {
        if len == 0 {
            self.selected = 0;
            return;
        }
        self.selected = (self.selected as isize + delta).clamp(0, len as isize - 1) as usize;
        self.request_thumbnails();
    }

    fn render_settings(&self, cx: &mut Context<Self>) -> AnyElement {
        let settings = &self.data["settings"];
        let u = &self.data["update"];
        let mut general = SettingsGroup::new("Основные");
        for (id, key, title) in [
            ("win_v", "win_v", "Открывать по Win + V"),
            ("startup", "startup", "Запуск при входе"),
            ("pause", "paused", "Пауза записи истории"),
        ] {
            let on = settings[key] == true;
            general = general.row(
                SettingsRow::new(title).control(Switch::new(id, on).on_toggle(cx.listener(
                    move |this, _, _, cx| {
                        this.confirm_clear = false;
                        (this.send)(json!({"action":"change_setting","setting":id}));
                        cx.notify();
                    },
                ))),
            );
        }

        let mut manage = SettingsGroup::new("История и приложение");
        if let Some(label) = u["label"].as_str() {
            let ready = u["ready"] == true;
            let mut btn = Button::new("clip-update", label.to_owned()).on_click(cx.listener(
                |this, _, _, cx| {
                    this.confirm_clear = false;
                    (this.send)(json!({"action":"update"}));
                    cx.notify();
                },
            ));
            if ready {
                btn = btn.primary();
            }
            manage = manage.row(
                SettingsRow::new(format!("Clip {}", u["version"].as_str().unwrap_or("")))
                    .control(btn),
            );
        }
        let clear = self.confirm_clear;
        let mut clear_btn = Button::new(
            "clip-clear",
            if clear {
                "Удалить все незакреплённые?"
            } else {
                "Очистить историю"
            },
        )
        .on_click(cx.listener(move |this, _, _, cx| {
            if this.confirm_clear {
                this.confirm_clear = false;
                (this.send)(json!({"action":"change_setting","setting":"clear"}));
            } else {
                this.confirm_clear = true;
            }
            cx.notify();
        }));
        if clear {
            clear_btn = clear_btn.destructive();
        }
        manage = manage
            .row(SettingsRow::new("Незакреплённые записи").control(clear_btn))
            .row(
                SettingsRow::new("Завершить работу").control(
                    Button::new("clip-exit", "Выйти из Clip").on_click(cx.listener(
                        |this, _, _, _| {
                            (this.send)(json!({"action":"change_setting","setting":"exit"}));
                        },
                    )),
                ),
            );

        let m = NativeTheme::get(cx).tokens.metrics;
        Scroll::new("clip-settings-scroll")
            .child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(dip(m.gap_lg))
                    .px(dip(m.gap_lg))
                    .py(dip(m.gap_md))
                    .child(general)
                    .child(manage),
            )
            .into_any_element()
    }

    fn render_history(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let theme = NativeTheme::get(cx);
        let (c, m) = (theme.tokens.colors, theme.tokens.metrics);
        let p = &self.data["paint"];
        let active_view = p["view"].as_str().unwrap_or("all");
        let active_tab = VIEWS
            .iter()
            .position(|(id, _)| *id == active_view)
            .unwrap_or(0);
        let tabs = Tabs::new(
            "clip-tabs",
            VIEWS.iter().map(|(_, label)| Tab::new(*label)).collect(),
            active_tab,
        )
        .on_select(cx.listener(|this, idx, _, cx| {
            if let Some((id, _)) = VIEWS.get(*idx) {
                (this.send)(json!({"action":"filter","view":id}));
                cx.notify();
            }
        }));

        let raw_rows = p["rows"].as_array().map(Vec::as_slice).unwrap_or_default();
        self.selected = self.selected.min(raw_rows.len().saturating_sub(1));
        let row_ids: Arc<Vec<u64>> = Arc::new(
            raw_rows
                .iter()
                .map(|r| r["id"].as_u64().unwrap_or_default())
                .collect(),
        );
        let rows: Vec<ListRow> = raw_rows
            .iter()
            .map(|r| {
                let id = r["id"].as_u64().unwrap_or_default();
                let pinned = r["pinned"] == true;
                let kind = r["kind"].as_str().unwrap_or("text");
                let icon = match kind {
                    "file" => Icon::Folder,
                    "image" => Icon::View,
                    _ => Icon::Paste,
                };
                let title = r["title"]
                    .as_str()
                    .unwrap_or("")
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");
                let detail = metadata(
                    kind,
                    r["time"].as_u64().unwrap_or_default(),
                    r["bytes"].as_u64().unwrap_or_default(),
                );
                let preview = self.previews.get(&id).cloned();
                let mut row = ListRow::new(if title.is_empty() {
                    "Без названия".to_owned()
                } else {
                    title
                })
                .subtitle(detail)
                .leading(move |_, cx| {
                    let c = NativeTheme::get(cx).tokens.colors;
                    let mut box_el = div()
                        .size(px(36.))
                        .flex_shrink_0()
                        .flex()
                        .items_center()
                        .justify_center()
                        .rounded(px(6.))
                        .overflow_hidden()
                        .bg(gpui_rgb(c.canvas));
                    if let Some(pic) = &preview {
                        box_el = box_el.child(
                            img(pic.clone())
                                .size_full()
                                .object_fit(ObjectFit::Cover),
                        );
                    } else {
                        box_el = box_el.child(icon_in(icon, c.muted, cx));
                    }
                    box_el.into_any_element()
                })
                .action(Icon::Pin, if pinned { "Открепить" } else { "Закрепить" })
                .action(Icon::More, "Действия");
                if pinned {
                    row = row.badge("Важное");
                }
                row
            })
            .collect();

        let ids_open = row_ids.clone();
        let ids_action = row_ids.clone();
        let empty_text = if self.search.is_empty() {
            "Здесь появятся скопированные элементы"
        } else {
            "Ничего не найдено"
        };
        let ids_menu = ids_open.clone();
        let pinned_flags: Arc<Vec<bool>> = Arc::new(
            self.data["paint"]["rows"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|r| r["pinned"] == true)
                .collect(),
        );
        let entity = cx.entity().downgrade();
        let list = List::new("clip-list", rows)
            .selected([self.selected])
            .empty(empty_text)
            .on_select(cx.listener(|this, rows: &Vec<usize>, _, cx| {
                if let Some(&idx) = rows.first() {
                    this.selected = idx;
                    this.request_thumbnails();
                } else {
                    (this.send)(json!({"action":"close"}));
                }
                cx.notify();
            }))
            .on_open(cx.listener(move |this, idx: &usize, _, _| {
                if let Some(&id) = ids_open.get(*idx) {
                    (this.send)(json!({"action":"copy","id":id}));
                }
            }))
            .on_action(cx.listener(move |this, (row_idx, action_idx): &(usize, usize), w, _| {
                if let Some(&id) = ids_action.get(*row_idx) {
                    if *action_idx == 0 {
                        (this.send)(json!({"action":"toggle_pin","id":id}));
                    } else {
                        let pos = w.mouse_position();
                        (this.send)(json!({
                            "action": "entry_menu",
                            "id": id,
                            "x": f32::from(pos.x) as i32,
                            "y": f32::from(pos.y) as i32,
                        }));
                    }
                }
            }))
            .menu(move |row_idx| {
                let Some(&id) = ids_menu.get(row_idx) else {
                    return Vec::new();
                };
                let pinned = pinned_flags.get(row_idx).copied().unwrap_or(false);
                let e1 = entity.clone();
                let e2 = entity.clone();
                let e3 = entity.clone();
                vec![
                    MenuItem::new("Копировать")
                        .icon(Icon::Copy)
                        .on_click(move |_, _, cx| {
                            let _ = e1.update(cx, |this, _| {
                                (this.send)(json!({"action":"copy","id":id}));
                            });
                        }),
                    MenuItem::new(if pinned { "Открепить" } else { "Закрепить" })
                        .icon(Icon::Pin)
                        .on_click(move |_, _, cx| {
                            let _ = e2.update(cx, |this, _| {
                                (this.send)(json!({"action":"toggle_pin","id":id}));
                            });
                        }),
                    MenuItem::separator(),
                    MenuItem::new("Все действия…")
                        .icon(Icon::More)
                        .on_click(move |_, w, cx| {
                            let pos = w.mouse_position();
                            let _ = e3.update(cx, |this, _| {
                                (this.send)(json!({
                                    "action": "entry_menu",
                                    "id": id,
                                    "x": f32::from(pos.x) as i32,
                                    "y": f32::from(pos.y) as i32,
                                }));
                            });
                        }),
                ]
            });

        div()
            .flex_1()
            .min_h_0()
            .flex()
            .flex_col()
            .child(
                div()
                    .px(dip(m.gap_md))
                    .pb(dip(m.gap_sm))
                    .flex_shrink_0()
                    .child(
                        TextField::new(&self.query)
                            .icon(Icon::Search)
                            .clearable("Очистить поиск"),
                    ),
            )
            .child(
                div()
                    .px(dip(m.gap_sm))
                    .border_b_1()
                    .border_color(gpui_rgb(c.rule))
                    .flex_shrink_0()
                    .child(tabs),
            )
            .child(
                div()
                    .flex_1()
                    .min_h_0()
                    .flex()
                    .flex_col()
                    .p(dip(m.gap_xs))
                    .child(list),
            )
            .into_any_element()
    }
}

impl Render for ClipView {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = NativeTheme::get(cx);
        let (c, m, ty) = (
            theme.tokens.colors,
            theme.tokens.metrics,
            theme.tokens.typography,
        );
        let capture = self.data["settings"]["capture"] == true;
        let prefs = self.settings_open;

        let mut header = div()
            .flex()
            .items_center()
            .h(dip(m.toolbar_height))
            .pl(dip(m.gap_md))
            .pr(dip(m.gap_sm))
            .gap(dip(m.gap_xs))
            .flex_shrink_0()
            .child(
                div()
                    .flex()
                    .items_center()
                    .flex_1()
                    .min_w_0()
                    .h_full()
                    .gap(dip(m.gap_sm))
                    .cursor_move()
                    .child(icon_in(Icon::Paste, c.ink, cx))
                    .child(
                        div()
                            .truncate()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(if prefs { "Настройки Clip" } else { "Clip" }),
                    )
                    .on_mouse_down(
                        MouseButton::Left,
                        cx.listener(|this, _, _, _| (this.send)(json!({"action":"drag"}))),
                    ),
            );
        if capture && !prefs {
            header = header.child(
                IconButton::new("clip-capture", Icon::Cut, "Снимок экрана").on_click(cx.listener(
                    |this, _, _, _| (this.send)(json!({"action":"capture"})),
                )),
            );
        }
        header = header
            .child(
                IconButton::new(
                    "clip-prefs",
                    if prefs { Icon::Back } else { Icon::Settings },
                    if prefs { "К истории" } else { "Настройки" },
                )
                .on_click(cx.listener(|this, _, w, cx| this.toggle_settings(w, cx))),
            )
            .child(
                IconButton::new("clip-close", Icon::Cancel, "Закрыть · Esc")
                    .on_click(cx.listener(|this, _, _, _| (this.send)(json!({"action":"close"})))),
            );

        let body = if prefs {
            self.render_settings(cx)
        } else {
            self.render_history(cx)
        };

        let p = &self.data["paint"];
        let status = p["status"].as_str().unwrap_or("");
        let queue = p["queue"].as_u64().unwrap_or_default();
        let left = if !status.is_empty() {
            status.to_owned()
        } else if prefs {
            format!("Clip {}", env!("CARGO_PKG_VERSION"))
        } else {
            format!(
                "Записей · {}",
                p["rows"].as_array().map_or(0, Vec::len)
            )
        };
        let right = if queue > 0 {
            format!("Очередь · {queue}")
        } else if prefs {
            "Esc · Назад".to_owned()
        } else {
            "Enter · Копировать".to_owned()
        };
        let footer = div()
            .flex()
            .items_center()
            .justify_between()
            .h(dip(m.compact_height))
            .px(dip(m.gap_md))
            .border_t_1()
            .border_color(gpui_rgb(c.rule))
            .text_size(dip(ty.secondary_size))
            .text_color(gpui_rgb(c.muted))
            .flex_shrink_0()
            .child(left)
            .child(right);

        div()
            .id("clip-root")
            .track_focus(&self.focus)
            .size_full()
            .flex()
            .flex_col()
            .bg(theme.frame_fill())
            .text_color(gpui_rgb(c.ink))
            .text_size(dip(ty.body_size))
            .font_family(ty.family)
            .on_key_down(cx.listener(|this, e: &KeyDownEvent, w, cx| {
                let key = &e.keystroke;
                if key.key == "tab" && !key.modifiers.control && !key.modifiers.alt {
                    if key.modifiers.shift {
                        w.focus_prev(cx);
                    } else {
                        w.focus_next(cx);
                    }
                    cx.stop_propagation();
                    return;
                }
                if key.key == "f"
                    && key.modifiers.control
                    && !key.modifiers.alt
                    && !this.settings_open
                {
                    this.query.update(cx, |v, cx| {
                        v.focus(w, cx);
                        v.select_all(w, cx);
                    });
                    cx.stop_propagation();
                    return;
                }
                let n = this.data["paint"]["rows"].as_array().map_or(0, Vec::len);
                match key.key.as_str() {
                    "escape" if this.settings_open => this.toggle_settings(w, cx),
                    "escape" => (this.send)(json!({"action":"close"})),
                    "up" if !this.settings_open => {
                        this.select_step(n, -1);
                        cx.notify();
                    }
                    "down" if !this.settings_open => {
                        this.select_step(n, 1);
                        cx.notify();
                    }
                    "enter" if !this.settings_open => this.copy_selected(),
                    _ => {}
                }
            }))
            .child(header)
            .child(body)
            .child(footer)
    }
}

pub fn open(name: &'static str, dimensions: (f32, f32), minimum: (f32, f32), start: Start) {
    gpui_platform::application().run(move |cx| {
        init(Profile::default(), cx);
        let theme = NativeTheme::get(cx);
        cx.on_window_closed(|cx, _| {
            if cx.windows().is_empty() {
                cx.quit();
            }
        })
        .detach();
        let options = WindowOptions {
            titlebar: None,
            kind: WindowKind::PopUp,
            show: false,
            focus: false,
            is_resizable: false,
            is_minimizable: false,
            window_background: theme.window_background(),
            window_bounds: Some(WindowBounds::Windowed(Bounds::centered(
                None,
                size(px(dimensions.0), px(dimensions.1)),
                cx,
            ))),
            window_min_size: Some(size(px(minimum.0), px(minimum.1))),
            ..Default::default()
        };
        let opened = cx.open_window(options, move |w, cx| {
            cx.new(|cx| ClipView::new(start, w, cx))
        });
        cx.spawn(async move |cx| {
            if let Err(err) = opened.await {
                eprintln!("Failed to create {name}: {err:#}");
                cx.update(|app| app.quit());
            }
        })
        .detach();
    });
}
