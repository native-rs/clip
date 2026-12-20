//! Offscreen GPUI smoke check of the actual Clip surface on Linux.
//! No Windows hooks, clipboard, disk-backed history, or OS capture. Use isolated demo data.
#[path = "../../src/desktop.rs"]
mod desktop;
#[path = "../../src/surface.rs"]
mod surface;
use base64::{Engine, engine::general_purpose::STANDARD};
use gpui::{prelude::*, *};
use gpui_renderer_wgpu::CosmicTextSystem;
use serde_json::json;
use std::{
    path::PathBuf,
    sync::Arc,
    time::{SystemTime, UNIX_EPOCH},
};

fn fixture() -> String {
    // A thumbnail fixture, not a screenshot of a window.
    let mut image = image::RgbImage::new(204, 132);
    // Downscaled version of the deterministic Altai landscape in the reference.
    let mut seed = 8736u64;
    let mut random = || {
        seed = seed * 16807 % 2147483647;
        seed as f32 / 2147483647.
    };
    let noise: [f32; 4096] = std::array::from_fn(|_| random() - 0.5);
    let fb = |mut x: f32| {
        let (mut value, mut amplitude) = (0., 0.5);
        for _ in 0..10 {
            let i = x.floor() as usize;
            let f = x.fract();
            let t = f * f * (3. - 2. * f);
            value += amplitude * (noise[i & 4095] * (1. - t) + noise[(i + 1) & 4095] * t);
            amplitude *= 0.56;
            x = x * 2.07 + 11.;
        }
        value
    };
    let mix = |a: [f32; 3], b: [f32; 3], t: f32| {
        std::array::from_fn(|i| a[i] + (b[i] - a[i]) * t.clamp(0., 1.))
    };
    let layers = [
        (
            0.425,
            -0.035,
            0.068,
            0.25,
            [215., 165., 128.],
            [255., 218., 171.],
        ),
        (
            0.47,
            0.07,
            0.045,
            0.18,
            [195., 143., 107.],
            [255., 221., 170.],
        ),
        (
            0.53,
            -0.115,
            0.09,
            0.13,
            [151., 129., 108.],
            [255., 218., 157.],
        ),
        (
            0.59,
            0.18,
            0.07,
            0.12,
            [120., 122., 105.],
            [233., 200., 151.],
        ),
        (
            0.665,
            -0.24,
            0.095,
            0.07,
            [78., 104., 97.],
            [215., 183., 138.],
        ),
        (
            0.725,
            0.21,
            0.08,
            0.085,
            [56., 87., 84.],
            [186., 170., 131.],
        ),
        (0.83, -0.31, 0.1, 0.04, [33., 68., 67.], [138., 153., 129.]),
        (0.928, 0.4, 0.075, 0.035, [20., 47., 48.], [87., 117., 106.]),
        (1.055, -0.45, 0.13, 0.06, [14., 35., 36.], [26., 57., 53.]),
    ];
    for (x, y, color) in image.enumerate_pixels_mut() {
        let u = x as f32 / 204. * 0.59;
        let v = y as f32 / 132.;
        let mut rgb = mix([194., 209., 207.], [255., 209., 152.], v / 0.55);
        let sun = ((u - 0.29) * 2.1).hypot(v - 0.295);
        rgb = mix(rgb, [255., 232., 165.], 1. - sun / 0.62);
        if sun < 0.043 {
            rgb = [255., 252., 228.]
        }
        for (i, (base, slope, amp, rough, top, bottom)) in layers.iter().copied().enumerate() {
            let j = i as f32;
            let ridge = base
                + slope * (u - 0.5)
                + amp * (u * (4.4 + j % 3.) + j * 2.15 + 0.6).sin()
                + rough * fb(u * 9. + j * 200.)
                + 0.004 * fb(u * 114. + j * 28.);
            if v > ridge {
                rgb = mix(top, bottom, (v - base + 0.08) / 0.22);
            }
            if i < 5 {
                rgb = mix(rgb, [255., 204., 128.], 0.26 * (1. - sun / 0.52));
            }
        }
        let noise = (random() - 0.5) * 7.;
        *color = image::Rgb(rgb.map(|c| (c + noise) as u8));
    }
    let mut buffer = std::io::Cursor::new(Vec::new());
    image
        .write_to(&mut buffer, image::ImageFormat::Png)
        .unwrap();
    format!(
        "data:image/png;base64,{}",
        STANDARD.encode(buffer.into_inner())
    )
}

const PAD: f32 = 20.;
const WIDTH: f32 = 420.;
const HEIGHT: f32 = 440.;
const DESKTOP: u32 = 0xa4a8a6;

// Render the production panel over a desktop in the same GPUI scene, so the
// screenshot shows the areas the panel genuinely does not paint.
struct Stage(Entity<desktop::Desktop>);

impl Render for Stage {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        div().size_full().relative().bg(rgb(DESKTOP)).child(
            div()
                .absolute()
                .top(px(PAD))
                .left(px(PAD))
                .w(px(WIDTH))
                .h(px(HEIGHT))
                .child(self.0.clone()),
        )
    }
}

fn click(cx: &mut HeadlessAppContext, handle: AnyWindowHandle, x: f32, y: f32) {
    let pos = point(px(PAD + x), px(PAD + y));
    let button = MouseButton::Left;
    let modifiers = Modifiers::default();
    cx.update_window(handle, |_, w, cx| {
        w.dispatch_event(
            MouseDownEvent {
                button,
                position: pos,
                modifiers,
                click_count: 1,
                first_mouse: false,
            }
            .to_platform_input(),
            cx,
        );
        w.dispatch_event(
            MouseUpEvent {
                button,
                position: pos,
                modifiers,
                click_count: 1,
            }
            .to_platform_input(),
            cx,
        );
        w.draw(cx).clear(cx);
    })
    .unwrap();
    cx.run_until_parked();
}

fn main() {
    let out = PathBuf::from(
        std::env::args_os()
            .nth(1)
            .expect("screenshot output folder"),
    );
    std::fs::create_dir_all(&out).unwrap();
    let mut cx = HeadlessAppContext::with_platform(
        Arc::new(CosmicTextSystem::new("Inter")),
        Arc::new(()),
        gpui_platform::current_headless_renderer,
    );
    let (_tx, rx) = async_channel::unbounded();
    let (sent, commands) = std::sync::mpsc::channel();
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let rows = json!([
        {"id":1,"kind":"image","title":"Алтай · рассвет","detail":"Срез · 1440 × 900","time":now,"paste":true},
        {"id":2,"kind":"text","title":"https://github.com/native-rs/design","time":now-120,"pinned":true},
        {"id":3,"kind":"text","title":"Встречаемся у входа в 10:30, пункт выдачи на Лесной, 14. Код получения 4471","time":now-480},
        {"id":4,"kind":"file","folder":true,"title":"Фотографии с Алтая","detail":"Папка · 128 файлов","time":now-900,"pinned":true},
        {"id":5,"kind":"file","title":"Маршрут.pdf","detail":"Файл · 2,4 МБ","time":now-1260},
        {"id":6,"kind":"text","title":"Координаты стоянки у озера","time":now-3600}
    ]);
    let important = json!([rows[1], rows[3]]);
    let images = json!([
        rows[0],
        {"id":7,"kind":"image","title":"","bytes":482_000,"time":now-3600},
        {"id":8,"kind":"image","title":"","bytes":96_000,"time":now-90000}
    ]);
    let results = json!([rows[0], rows[3]]);
    let thumb = fixture();
    let again = thumb.clone();
    let mut panel = None;
    let win = cx.open_window(size(px(WIDTH + PAD * 2.), px(HEIGHT + PAD * 2.)), |w, cx| {
        native_ui::gpui_kit::init(Default::default(), cx);
        let view = cx.new(|cx| {
            let mut view = desktop::Desktop::new(
                "Поиск по истории",
                Box::new(move |_| (Box::new(move |cmd| sent.send(cmd).unwrap()), rx)),
                w,
                cx,
            );
            view.receive(json!({"method":"settings","data":{"capture":true,"win_v":true}}), w, cx);
            view.receive(json!({"method":"update","data":{"version":"0.9.8","label":"Обновления Preview в Hub"}}), w, cx);
            view.receive(json!({"method":"paint","data":{"rows":rows,"open":true,"reset":true,"view":"all"}}), w, cx);
            view.receive(json!({"method":"previews","data":[[1,thumb]]}), w, cx);
            view
        });
        panel = Some(view.clone());
        cx.new(|_| Stage(view))
    }).unwrap();
    let panel = panel.unwrap();
    let handle = win.into();
    cx.simulate_window_scale_factor_change(handle, 2.);
    for state in [
        "light", "dark", "menu", "settings", "paused", "search", "pinned", "images", "empty",
    ] {
        cx.update_window(handle, |_, w, cx| panel.update(cx, |this, cx| {
            match state {
                "light" | "dark" => this.theme_name = state.to_owned(),
                "menu" => this.act(json!({"ui":"more"}), w, cx),
                "settings" => this.act(json!({"ui":"prefs"}), w, cx),
                "paused" => {
                    this.act(json!({"ui":"prefs"}), w, cx);
                    this.receive(json!({"method":"settings","data":{"capture":true,"paused":true}}),w,cx);
                }
                "search" => {
                    this.theme_name="light".to_owned();
                    this.receive(json!({"method":"settings","data":{"capture":true}}),w,cx);
                    this.search="Алтай".into();
                    this.query.update(cx,|v,cx|v.set_value("Алтай",w,cx));
                    this.receive(json!({"method":"paint","data":{"rows":results,"reset":true,"view":"all"}}),w,cx);
                }
                "pinned"=>{
                    this.act(json!({"ui":"reset"}),w,cx);
                    this.receive(json!({"method":"paint","data":{"rows":important,"reset":true,"view":"pinned"}}),w,cx);
                }
                "images" => {
                    this.receive(json!({"method":"paint","data":{"rows":images,"reset":true,"view":"image"}}),w,cx);
                    this.receive(json!({"method":"previews","data":[[1,&again],[7,&again,1920,1080]]}),w,cx);
                }
                _ => {
                    this.receive(
                        json!({"method":"paint","data":{"rows":[],"view":"pinned","reset":true}}),
                        w,
                        cx,
                    );
                }
            };
            this.sync_theme(w, cx);
        }))
        .unwrap();
        cx.run_until_parked();
        for _ in 0..3 {
            cx.update_window(handle, |_, w, cx| {
                w.draw(cx).clear(cx);
            })
            .unwrap();
            cx.run_until_parked();
        }
        let pixels = cx.capture_screenshot(handle).unwrap();
        println!("{}: {} x {}", state, pixels.width(), pixels.height());
        pixels
            .save(out.join(format!("Clip-{}.png", state)))
            .unwrap();
        assert_eq!(pixels.dimensions(), (920, 960));
        let desktop = pixels.get_pixel(10, 10);
        assert_eq!(desktop.0, [0xa4, 0xa8, 0xa6, 0xff]);
        for (x, y) in [(40, 40), (879, 40), (40, 919), (879, 919)] {
            assert_eq!(
                pixels.get_pixel(x, y),
                desktop,
                "Unmasked corner ({x}, {y}) in {state}"
            );
        }
        for (x, y) in [(460, 40), (460, 919), (40, 460), (879, 460)] {
            assert_ne!(
                pixels.get_pixel(x, y),
                desktop,
                "Inset at ({x}, {y}) in {state}"
            );
        }
        if state == "light" {
            let _ = commands.try_iter().count();
            for key in ["down", "enter", "delete", "ctrl-z", "up"] {
                cx.update_window(handle, |_, w, cx| {
                    w.dispatch_keystroke(Keystroke::parse(key).unwrap(), cx);
                    w.draw(cx).clear(cx);
                })
                .unwrap();
                cx.run_until_parked();
            }
            assert_eq!(
                commands.try_iter().collect::<Vec<_>>(),
                vec![
                    json!({"action":"copy","id":2}),
                    json!({"action":"remove","id":2}),
                    json!({"action":"undo_remove"})
                ]
            );
            click(&mut cx, handle, 212., 151.);
            click(&mut cx, handle, 391., 252.);
            click(&mut cx, handle, 89., 100.);
            click(&mut cx, handle, 322., 22.);
            click(&mut cx, handle, 394., 22.);
            assert_eq!(
                commands.try_iter().collect::<Vec<_>>(),
                vec![
                    json!({"action":"paste","id":1}),
                    json!({"action":"toggle_pin","id":1}),
                    json!({"action":"filter","view":"pinned"}),
                    json!({"action":"capture"}),
                    json!({"action":"close"}),
                ]
            );
            click(&mut cx, handle, 358., 22.);
            cx.update(|cx| assert_eq!(panel.read(cx).local["more"], true));
            click(&mut cx, handle, 240., 124.);
            assert_eq!(
                commands.try_iter().collect::<Vec<_>>(),
                vec![json!({"action":"change_setting","setting":"pause"})]
            );
            cx.update(|cx| assert_eq!(panel.read(cx).local["more"], false));
            cx.update_window(handle, |_, w, cx| {
                panel.update(cx, |this, cx| this.act(json!({"ui":"prefs"}), w, cx));
            })
            .unwrap();
            cx.run_until_parked();
            commands.try_iter().count();
            // The Windows consent checks click the Win + V switch at this point.
            click(&mut cx, handle, 384., 99.);
            assert_eq!(
                commands.try_iter().collect::<Vec<_>>(),
                vec![json!({"action":"change_setting","setting":"win_v"})]
            );
        }
    }
}
