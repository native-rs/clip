//! GPUI host shared by native. desktop clients. Workers publish state over Rust channels.
//! No network, disk IO, process launching or timers in render().
#![allow(dead_code)]
use gpui::{prelude::*, *};
use native_ui::{
    ButtonKind, Interaction, Material, Profile,
    gpui_kit::{InputEvent, InputState, NativeTheme, dip, gpui_rgb, init},
};
#[cfg(windows)]
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use serde_json::{Value, json};

// Win32 asks WM_NCHITTEST about the point supplied *in the message*; GPUI's
// window-control hover cache can still describe the previous mouse position.
// Record the painted title child, not estimated positions of toolbar actions.
#[cfg(windows)]
thread_local! {
    static DRAG_RECT: std::cell::Cell<Option<(usize, u32, [i32; 4])>> =
        const { std::cell::Cell::new(None) };
}
#[cfg(windows)]
pub(crate) fn set_caption_rect(hwnd: usize, bounds: Option<Bounds<Pixels>>, scale: f32) {
    let coordinate = |n: Pixels| (f32::from(n) * scale).round() as i32;
    let rect = bounds.map_or([0; 4], |b| [
        coordinate(b.origin.x), coordinate(b.origin.y),
        coordinate(b.origin.x + b.size.width), coordinate(b.origin.y + b.size.height),
    ]);
    DRAG_RECT.with(|cache| cache.set(Some((hwnd, (scale * 96.).round() as u32, rect))));
}
#[cfg(windows)]
pub(crate) fn caption_at(hwnd: usize, dpi: u32, x: i32, y: i32) -> Option<bool> {
    let (owner, measured_dpi, [l,t,r,b]) = DRAG_RECT.with(|cache| cache.get())?;
    (owner == hwnd && dpi == measured_dpi).then_some(x >= l && x < r && y >= t && y < b)
}

pub type SendAction = Box<dyn Fn(Value)>;
pub type Updates = async_channel::Receiver<Value>;
pub type Start = Box<dyn FnOnce(usize) -> (SendAction, Updates)>;
pub struct Desktop {
    pub theme: NativeTheme,
    pub data: Value,
    pub previews: std::collections::BTreeMap<u64, std::sync::Arc<Image>>,
    pub local: Value,
    pub query: Entity<InputState>,
    pub scroll: ScrollHandle,
    pub focus: FocusHandle,
    pub more_focus: FocusHandle,
    pub menu_focus: FocusHandle,
    pub more_selected: Option<crate::surface::more_keys::MoreItem>,
    pub selected: usize,
    pub page: String,
    pub search: String,
    pub theme_name: String,
    pub send: SendAction,
    pub hwnd: usize,
    _subscriptions: Vec<Subscription>,
}
// The panel shipped as an opaque surface; Mica behind a popup is a separate decision.
fn app_accent(text: &str) -> native_ui::Accent {
    Profile::from_stored_for(text, "clip").accent
}

fn profile(theme: &str, accent: native_ui::Accent) -> Profile {
    // The local mode and opaque panel stay in charge. The shared appearance only owns the accent.
    Profile {
        mode: theme.parse().unwrap_or_default(),
        accent,
        material: Material::Solid,
        ..Profile::DEFAULT
    }
}

fn palette(theme: &str, accent: native_ui::Accent, w: &Window) -> NativeTheme {
    let system_dark = matches!(
        w.appearance(),
        WindowAppearance::Dark | WindowAppearance::VibrantDark
    );
    NativeTheme::resolve(profile(theme, accent), system_dark)
}

impl Desktop {
    pub(crate) fn new(
        placeholder: &'static str,
        start: Start,
        w: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        #[cfg(not(windows))]
        let hwnd = 0; // Off-screen GPUI visual tests use a channel, never a Win32 host.
        #[cfg(windows)]
        let hwnd = match HasWindowHandle::window_handle(w)
            .expect("native window handle")
            .as_raw()
        {
            RawWindowHandle::Win32(win) => win.hwnd.get() as usize,
            _ => unreachable!(),
        };
        let theme = palette("system", app_accent(&native_ui::look()), w);
        cx.set_global(theme);
        let query = cx.new(|cx| InputState::new(placeholder, cx));
        let focus = cx.focus_handle();
        let more_focus = cx.focus_handle();
        let menu_focus = cx.focus_handle();
        let search_focus = query.read(cx).focus_handle(cx);
        if placeholder.is_empty() {
            w.focus(&focus, cx);
        } else {
            query.update(cx, |v, cx| v.focus(w, cx));
        }
        let subscriptions = vec![
            cx.subscribe_in(&query, w, |this, q, e: &InputEvent, w, cx| {
                if matches!(e, InputEvent::Change) {
                    this.search = q.read(cx).value().to_string();
                    this.selected = 0;
                    this.scroll.set_offset(point(px(0.), px(0.)));
                    this.act(json!({"ui":"search"}), w, cx);
                } else {
                    this.act(json!({"ui":"enter"}), w, cx);
                }
                cx.notify()
            }),
            cx.observe_window_appearance(w, |this, w, cx| {
                this.sync_theme(w, cx);
            }),
            cx.on_focus_in(&search_focus, w, |_, _, cx| cx.notify()),
            cx.on_focus_out(&search_focus, w, |_, _, _, cx| cx.notify()),
            cx.on_focus_out(&menu_focus, w, |this, _, _, cx| {
                this.dismiss_more();
                cx.notify();
            }),
            cx.observe_window_activation(w, |this, w, cx| {
                if w.is_window_active() {
                    this.apply_accent(app_accent(&native_ui::look()), w, cx);
                } else if this.local["more"] == true {
                    this.dismiss_more();
                }
                cx.notify();
            }),
        ];
        let (send, events) = start(hwnd);
        cx.spawn_in(w, async move |view, cx| {
            while let Ok(update) = events.recv().await {
                if view
                    .update_in(cx, |this, w, cx| {
                        this.receive(update, w, cx);
                        this.sync_theme(w, cx);
                    })
                    .is_err()
                {
                    break;
                }
            }
        })
        .detach();
        Self {
            previews: Default::default(),
            theme,
            hwnd,
            query,
            focus,
            more_focus,
            menu_focus,
            more_selected: None,
            send,
            selected: 0,
            page: "main".into(),
            search: String::new(),
            scroll: ScrollHandle::new(),
            theme_name: "system".into(),
            data: json!({}),
            local: json!({}),
            _subscriptions: subscriptions,
        }
    }
    pub fn sync_theme(&mut self, w: &mut Window, cx: &mut Context<Self>) {
        self.apply_accent(self.theme.profile.accent, w, cx);
    }

    fn apply_accent(&mut self, accent: native_ui::Accent, w: &mut Window, cx: &mut Context<Self>) {
        let t = palette(&self.theme_name, accent, w);
        if t.scheme != self.theme.scheme || t.profile != self.theme.profile {
            self.theme = t;
            cx.set_global(t);
        }
        cx.notify()
    }
    pub fn reset(&mut self, w: &mut Window, cx: &mut Context<Self>) {
        self.search.clear();
        self.selected = 0;
        self.scroll.set_offset(point(px(0.), px(0.)));
        self.query.update(cx, |v, cx| {
            v.set_value("", w, cx);
            v.focus(w, cx);
        });
    }
    pub fn select(&mut self, len: usize, step: isize) {
        if len == 0 {
            self.selected = 0;
            return;
        }
        self.selected = (self.selected as isize + step).rem_euclid(len as isize) as usize;
        self.scroll.scroll_to_item(self.selected);
    }
    pub fn button(
        &self,
        id: impl Into<SharedString>,
        label: impl Into<SharedString>,
        primary: bool,
        action: Value,
        cx: &mut Context<Self>,
    ) -> Stateful<Div> {
        let role = if primary {
            ButtonKind::Primary
        } else {
            ButtonKind::Quiet
        };
        let hovered = self.theme.tokens.button(
            role,
            Interaction {
                hovered: true,
                ..Default::default()
            },
        );
        let t = self.theme.tokens;
        let style = t.button(role, Interaction::default());
        div()
            .h(dip(t.metrics.button_height))
            .px(dip(t.metrics.gap_lg))
            .rounded(dip(t.metrics.control_radius))
            .bg(gpui_rgb(style.fill))
            .text_color(gpui_rgb(style.text))
            .when_some(style.border, |el, border| {
                el.border_1().border_color(gpui_rgb(border))
            })
            .flex()
            .items_center()
            .justify_center()
            .child(label.into())
            .id(id.into())
            .flex_shrink_0()
            .whitespace_nowrap()
            .cursor_pointer()
            .hover(move |s| s.bg(gpui_rgb(hovered.fill)))
            .on_click(cx.listener(move |this, _, w, cx| {
                cx.stop_propagation();
                this.act(action.clone(), w, cx);
                cx.notify();
            }))
    }
    pub fn caption(&self, text: impl Into<SharedString>) -> Div {
        div()
            .text_size(px(12.))
            .text_color(gpui_rgb(self.theme.tokens.colors.muted))
            .truncate()
            .child(text.into())
    }
    pub fn heading(&self, text: impl Into<SharedString>) -> Div {
        div()
            .font_weight(FontWeight::SEMIBOLD)
            .text_size(px(16.))
            .child(text.into())
    }
    pub fn panel(&self) -> Stateful<Div> {
        div()
            .id("scroll")
            .track_scroll(&self.scroll)
            .flex_1()
            .min_h_0()
            .min_w_0()
            .bg(gpui_rgb(self.theme.tokens.colors.paper))
            .overflow_y_scroll()
            .p(px(8.))
    }
    pub fn item(&self) -> Div {
        div()
            .flex()
            .w_full()
            .items_center()
            .gap(px(8.))
            .py(px(8.))
            .px(px(10.))
            .border_b_1()
            .border_color(gpui_rgb(self.theme.tokens.colors.rule))
    }
    pub fn labels(&self, title: impl Into<SharedString>, text: impl Into<SharedString>) -> Div {
        div()
            .flex()
            .flex_col()
            .flex_1()
            .min_w_0()
            .gap(px(3.))
            .child(div().truncate().child(title.into()))
            .child(self.caption(text))
    }
    pub fn row(
        &self,
        id: impl Into<SharedString>,
        chosen: bool,
        action: Value,
        cx: &mut Context<Self>,
    ) -> Stateful<Div> {
        let c = self.theme.tokens.colors;
        let hover = if chosen { c.selected } else { c.hover };
        div()
            .id(id.into())
            .flex()
            .items_center()
            .gap(px(10.))
            .px(px(10.))
            .py(px(8.))
            .rounded(px(6.))
            .when(chosen, |s| s.bg(gpui_rgb(c.selected)))
            .cursor_pointer()
            .hover(move |s| s.bg(gpui_rgb(hover)))
            .on_click(cx.listener(move |this, _, w, cx| {
                this.act(action.clone(), w, cx);
                cx.notify();
            }))
    }
}
impl Render for Desktop {
    fn render(&mut self, w: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let t = self.theme.tokens;
        let shell = div()
            .size_full()
            .flex()
            .flex_col()
            .bg(gpui_rgb(t.colors.canvas))
            .text_color(gpui_rgb(t.colors.ink))
            .font_family(t.typography.family)
            .text_size(dip(t.typography.body_size))
            .track_focus(&self.focus)
            .on_mouse_down(MouseButton::Left, cx.listener(|_, _, _, cx| cx.notify()))
            .on_key_down(cx.listener(|this, e: &KeyDownEvent, w, cx| {
                if e.keystroke.modifiers.control
                    && e.keystroke.key == "f"
                    && this.page != "no-search"
                    && this.page != "settings"
                    && this.page != "core"
                {
                    this.dismiss_more();
                    this.query.update(cx, |q, cx| {
                        q.focus(w, cx);
                        q.select_all(w, cx);
                    });
                } else {
                    this.key(e, w, cx);
                }
                cx.notify();
            }));
        self.draw(shell, w, cx)
    }
}
pub fn open(
    name: &'static str,
    dimensions: (f32, f32),
    minimum: (f32, f32),
    popup: bool,
    placeholder: &'static str,
    start: Start,
) {
    gpui_platform::application().run(move |cx| {
        init(profile("system", app_accent(&native_ui::look())), cx);
        cx.on_window_closed(|cx, _| {
            if cx.windows().is_empty() {
                cx.quit();
            }
        })
        .detach();
        let options = WindowOptions {
            titlebar: (!popup).then(|| TitlebarOptions {
                title: Some(name.into()),
                ..Default::default()
            }),
            kind: if popup {
                WindowKind::PopUp
            } else {
                WindowKind::Normal
            },
            show: !popup,
            focus: !popup,
            is_resizable: !popup,
            is_minimizable: !popup,
            window_bounds: Some(WindowBounds::Windowed(Bounds::centered(
                None,
                size(px(dimensions.0), px(dimensions.1)),
                cx,
            ))),
            window_min_size: Some(size(px(minimum.0), px(minimum.1))),
            ..Default::default()
        };
        let opened = cx.open_window(options, move |w, cx| {
            cx.new(|cx| Desktop::new(placeholder, start, w, cx))
        });
        cx.spawn(async move |cx| match opened.await {
            Ok(handle) => {
                if !popup {
                    cx.update(|app| {
                        let _ = handle.update(app, |_, w, _| w.activate_window());
                    });
                }
            }
            Err(err) => {
                eprintln!("Failed to create {name}: {err:#}");
                cx.update(|app| app.quit());
            }
        })
        .detach();
    });
}

#[cfg(test)]
mod shared_accent_tests {
    use super::{Material, app_accent, profile};
    use native_ui::{Accent, ThemeMode};

    #[test]
    fn only_our_application_accent_changes_light_and_dark_render_tokens() {
        let own = app_accent("accent.other=orange\n");
        assert_eq!(own, Accent::Berry);
        let custom = app_accent("accent.clip=teal\naccent.other=berry\n");
        assert_eq!(custom, Accent::Teal);
        let before = profile("dark", own);
        let after = profile("dark", custom);
        assert_eq!(after.mode, ThemeMode::Dark);
        assert_eq!(after.material, Material::Solid);
        for dark in [true, false] {
            let mode = if dark { "dark" } else { "light" };
            let a = profile(mode, own).theme(dark).colors;
            let b = profile(mode, custom).theme(dark).colors;
            assert_ne!(a.action, b.action);
            assert_ne!(a.selected, b.selected);
            assert_eq!(a.paper, b.paper);
        }
        assert_eq!(before.density, after.density);
    }
}
