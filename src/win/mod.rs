mod clip;
mod consent;
mod integration;
mod panel;
mod paste;
mod store;
mod thumbs;
mod update;
use native_bridge::work_area;

use rust_clipboard::{Entry, Format, History, Kind, Payload};
use serde::Serialize;
use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::mem::{size_of, zeroed};
use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use std::ptr::{null, null_mut};
use std::sync::Arc;
use std::time::Instant;
use windows_sys::{
    Win32::{
        Foundation::*,
        Graphics::{
            Dwm::{DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_ROUND, DwmSetWindowAttribute},
            Gdi::*,
        },
        System::{DataExchange::*, LibraryLoader::*, Registry::*, Threading::*},
        UI::{HiDpi::*, Input::KeyboardAndMouse::*, Shell::*, WindowsAndMessaging::*},
    },
    w,
};

const CLASS: *const u16 = w!("Buffer.Clipboard.Panel");
const DEMO: *const u16 = w!("Buffer.Clipboard.Preview");
const SREZ_REVISION: u32 = WM_APP + 51;
const SET_PAUSE: u32 = WM_APP + 52;
const WINDOWS_BINDING_UI: u32 = WM_APP + 53;
// Explicit, versioned installer handshake. Ordinary panel WM_CLOSE is still
// a dismiss gesture; it must not be used as evidence of a durable exit.
const PREPARE_EXIT: u32 = WM_APP + 54;
const EXIT_READY: usize = 1;
const EXIT_BLOCKED: usize = 2;
const EXIT_BUSY: usize = 3;
const OPEN: u32 = WM_APP + 1;
const SAVED: u32 = WM_APP + 3;
const EXIT: u32 = WM_APP + 4;
const READY: u32 = WM_APP + 5;
const DISMISS: u32 = WM_APP + 6;
const INITIAL_READ: u32 = WM_APP + 7;
const UI_COMMAND: u32 = WM_APP + 8;
const UPDATE_CHECK: u32 = WM_APP + 9;
const UPDATE_EVENT: u32 = WM_APP + 10;
const CLIP_RETRY: usize = 2;
const COPY_RETRY: usize = 3;
const UPDATE_TIMER: usize = 4;
const OPEN_KEY: i32 = 1;
const NEXT_KEY: i32 = 2;
const WIDTH: i32 = native_ui::desktop::CLIP_WIDTH as i32;
// Header, search, tabs and margins, five 54 DIP rows plus insets, shortcuts.
const HEIGHT: i32 = 44 + 32 + 44 + 282 + 38;
const CORNER_RADIUS: i32 = native_ui::Theme::LIGHT.metrics.window_radius as i32;

thread_local! {
    static APP:RefCell<Option<App>>=const{RefCell::new(None)};
    static HOOK_WINDOW:Cell<HWND>=const{Cell::new(null_mut())};
    static OPEN_ON_START: Cell<bool> = const { Cell::new(false) };
    // Cache the actual window geometry: SetWindowRgn can dispatch window messages.
    static SHAPED: Cell<Option<(HWND, [i32; 5])>> = const { Cell::new(None) };
    static SWALLOW_V:Cell<bool>=const{Cell::new(false)};
    static WIN_V_EPOCH:Cell<isize>=const{Cell::new(0)};
}
fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}
pub fn wide_path(path: &Path) -> Vec<u16> {
    path.as_os_str().encode_wide().chain([0]).collect()
}
fn with_app<R>(f: impl FnOnce(&mut App) -> R) -> Option<R> {
    APP.with(|app| {
        app.try_borrow_mut()
            .ok()
            .and_then(|mut slot| slot.as_mut().map(f))
    })
}

pub fn run() {
    unsafe {
        let demo = std::env::args_os().any(|a| a == "--preview");
        let exit = std::env::args_os().any(|a| a == "--exit");
        if std::env::args_os().any(|a| a == "--native-prepare-exit") {
            // Return a typed result to the invoking installer; it must ALSO
            // wait for its exact original resident PID and refuse replacement
            // if that process remains alive. Do not force any other process.
            std::process::exit(prepare_exit_request());
        }
        let pause = match std::env::args().nth(1).as_deref() {
            Some("--native-pause") => Some(true),
            Some("--native-resume") => Some(false),
            _ => None,
        };
        let background = pause.is_some() || std::env::args_os().any(|a| a == "--background");
        if exit {
            let hwnd = FindWindowW(CLASS, null());
            if !hwnd.is_null() {
                PostMessageW(hwnd, EXIT, 0, 0);
            }
            return;
        }
        let mutex = if demo {
            null_mut()
        } else {
            CreateMutexW(null(), 0, w!("Local\\Buffer.Clipboard"))
        };
        if !demo && (mutex.is_null() || GetLastError() == ERROR_ALREADY_EXISTS) {
            let hwnd = FindWindowW(CLASS, null());
            if !hwnd.is_null() && pause.is_some() {
                PostMessageW(hwnd, SET_PAUSE, usize::from(pause.unwrap_or_default()), 0);
            } else if !hwnd.is_null() && !background {
                handoff_foreground_if_same_exe(hwnd);
                PostMessageW(hwnd, OPEN, 0, 0);
            }
            if !mutex.is_null() {
                CloseHandle(mutex);
            }
            return;
        }
        SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        let module = GetModuleHandleW(null());
        let mark = include_bytes!("../../assets/buffer-32.png");
        let icon =
            CreateIconFromResourceEx(mark.as_ptr(), mark.len() as u32, 1, 0x30000, 32, 32, 0);
        let class = if demo { DEMO } else { CLASS };
        let spec = WNDCLASSW {
            lpfnWndProc: Some(wnd_proc),
            hInstance: module,
            hIcon: icon,
            hbrBackground: GetStockObject(BLACK_BRUSH) as HBRUSH,
            hCursor: LoadCursorW(null_mut(), IDC_ARROW),
            lpszClassName: class,
            ..zeroed()
        };
        RegisterClassW(&spec);
        let hwnd = CreateWindowExW(
            WS_EX_TOOLWINDOW,
            class,
            w!("Clip · История буфера"),
            WS_POPUP | WS_BORDER | WS_CLIPCHILDREN,
            0,
            0,
            WIDTH,
            HEIGHT,
            null_mut(),
            null_mut(),
            module,
            null(),
        );
        if hwnd.is_null() {
            MessageBoxW(
                null_mut(),
                w!("Не удалось открыть приложение."),
                w!("Clip"),
                MB_ICONERROR,
            );
            if !mutex.is_null() {
                CloseHandle(mutex);
            }
            return;
        }

        let proxy = hwnd;
        crate::desktop::open(
            "Clip",
            (WIDTH as f32, HEIGHT as f32),
            (310., 330.),
            true,
            "Поиск по истории",
            Box::new(move |target| {
                let hwnd = target as HWND;
                let (panel, send, updates) = panel::Panel::new(target);
                SetWindowSubclass(hwnd, Some(subclass), 1, 0);
                // DWM may decline to round a frameless popup or a VM window.
                // Keep its native preference as a best-effort fallback.
                let _ = DwmSetWindowAttribute(
                    hwnd,
                    DWMWA_WINDOW_CORNER_PREFERENCE as u32,
                    (&DWMWCP_ROUND as *const i32).cast(),
                    size_of::<i32>() as u32,
                );
                // GPUI 0.3 PopUp requests an overlapped top-level window. Windows
                // gives it WS_CAPTION, reserving strips around the actual drawing
                // surface. Request a real popup instead of only masking the strips.
                let old = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
                let style = (old & !(WS_CAPTION | WS_THICKFRAME)) | WS_POPUP;
                if style != old {
                    SetWindowLongPtrW(hwnd, GWL_STYLE, style as isize);
                    SetWindowPos(hwnd, null_mut(), 0, 0, 0, 0,
                        SWP_FRAMECHANGED | SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER);
                }
                let mut app = App::new(hwnd, demo, panel);
                if !demo {
                    integration::register();
                    app.paused = pause.unwrap_or(false);
                    app.listen = AddClipboardFormatListener(hwnd) != 0;
                    app.fallback = RegisterHotKey(
                        hwnd,
                        OPEN_KEY,
                        MOD_CONTROL | MOD_ALT | MOD_NOREPEAT,
                        b'V' as u32,
                    ) != 0;
                    app.queue_key = RegisterHotKey(
                        hwnd,
                        NEXT_KEY,
                        MOD_CONTROL | MOD_ALT | MOD_NOREPEAT,
                        b'B' as u32,
                    ) != 0;
                    let _ = app.reconcile_windows_binding(integration::requested());
                }
                APP.with(|state| *state.borrow_mut() = Some(app));
                if !demo {
                    PostMessageW(hwnd, INITIAL_READ, 0, 0);
                    PostMessageW(hwnd, UPDATE_CHECK, 0, 0);
                    SetTimer(hwnd, UPDATE_TIMER, update::INTERVAL_MS, None);
                }
                if !background || OPEN_ON_START.with(|open| open.take()) {
                    PostMessageW(hwnd, OPEN, 0, 0);
                }
                (send, updates)
            }),
        );
        DestroyWindow(proxy);
        APP.with(|state| {
            state.borrow_mut().take();
        });
        if !icon.is_null() {
            DestroyIcon(icon);
        }
        if !mutex.is_null() {
            CloseHandle(mutex);
        }
    }
}

// A Start-menu launch is granted foreground rights, but its short-lived
// secondary process is not the resident that actually owns the panel.
// Transfer only whatever rights Windows has already granted to this launch,
// and only to a controller running precisely this executable.
fn resident_pid_if_same_exe(controller: HWND) -> Option<u32> {
    unsafe {
        let mut pid = 0;
        if GetWindowThreadProcessId(controller, &mut pid) == 0 || pid == 0 { return None; }
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if process.is_null() { return None; }
        let mut a = vec![0u16; 32_768];
        let mut b = vec![0u16; 32_768];
        let alen = GetModuleFileNameW(null_mut(), a.as_mut_ptr(), a.len() as u32) as usize;
        let mut blen = b.len() as u32;
        let same = alen != 0 && alen < a.len()
            && QueryFullProcessImageNameW(process, PROCESS_NAME_WIN32, b.as_mut_ptr(), &mut blen) != 0
            && a[..alen] == b[..blen as usize];
        CloseHandle(process);
        same.then_some(pid)
    }
}

fn handoff_foreground_if_same_exe(controller: HWND) {
    if let Some(pid)=resident_pid_if_same_exe(controller){unsafe { AllowSetForegroundWindow(pid); }}
}

fn prepare_exit_request()->i32 {
    unsafe {
        let controller=FindWindowW(CLASS,null());
        if controller.is_null(){
            // A mutex with no controller is a starting/stopping resident,
            // not proof that no process owns the history.
            let mutex=OpenMutexW(0x0010_0000,0,w!("Local\\Buffer.Clipboard"));
            if !mutex.is_null(){CloseHandle(mutex);return 4;}
            return if GetLastError()==ERROR_FILE_NOT_FOUND {0}else{4};
        }
        if resident_pid_if_same_exe(controller).is_none(){return 4;}
        let mut result=0usize;
        let sent=SendMessageTimeoutW(controller,PREPARE_EXIT,0,0,SMTO_BLOCK|SMTO_ABORTIFHUNG,60_000,&mut result);
        if sent==0{return 4;}
        match result {EXIT_READY=>0,EXIT_BLOCKED=>3,_=>4}
    }
}

unsafe extern "system" fn wnd_proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if msg==PREPARE_EXIT {
        return with_app(|app| {
            // Preserve a corrupt or conflicting store as well. Unlike the
            // user's ordinary Exit, this is permission for binary replacement.
            if app.disk_error && app.writer.is_none() && !app.shutting_down {
                if !app.visible(){app.show(false);}
                app.status="История нуждается в восстановлении. Обновление остановлено.";
                app.redraw();
                return EXIT_BLOCKED as LRESULT;
            }
            if !app.shutdown(){return EXIT_BLOCKED as LRESULT;}
            unsafe { if PostMessageW(app.hwnd,EXIT,0,0)==0 {PostQuitMessage(0);} }
            EXIT_READY as LRESULT
        }).unwrap_or(EXIT_BUSY as LRESULT);
    }
    // The proxy and App share the GUI thread. Reconcile here and return the actual
    // result; merely posting a command to the GPUI window is not an acknowledgement.
    if let Some(result) = integration::handle(msg, wp, lp, |enabled| {
        with_app(|app| if app.shutting_down { None } else { app.reconcile_windows_binding(Some(enabled)) }).flatten()
    }) {
        return result;
    }
    if matches!(msg, OPEN | EXIT | SET_PAUSE | SREZ_REVISION) {
        if let Some(target) = with_app(|app| app.hwnd) {
            unsafe {
                PostMessageW(target, msg, wp, lp);
            }
        } else if msg == OPEN {
            OPEN_ON_START.with(|pending| pending.set(true));
        }
        return 0;
    }
    unsafe { DefWindowProcW(hwnd, msg, wp, lp) }
}
unsafe extern "system" fn subclass(
    hwnd: HWND,
    msg: u32,
    wp: WPARAM,
    lp: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    unsafe {
        if msg == WM_NCHITTEST {
            // GPUI's cached drag target may lag a rapid move/click. Ask the
            // actual rendered title rectangle about this signed *screen* point.
            let mut point = POINT { x: lp as i16 as i32, y: (lp >> 16) as i16 as i32 };
            let mut client: RECT = zeroed();
            if ScreenToClient(hwnd, &mut point) != 0 && GetClientRect(hwnd, &mut client) != 0
                && point.x >= 0 && point.x < client.right && point.y >= 0 && point.y < client.bottom
            {
                if let Some(drag) = crate::desktop::caption_at(hwnd as usize, GetDpiForWindow(hwnd), point.x, point.y) {
                    return if drag { HTCAPTION as LRESULT } else { HTCLIENT as LRESULT };
                }
            }
        }
        if msg == EXIT {
            if with_app(|app| app.shutdown()) == Some(false) { return 0; }
            RemoveWindowSubclass(hwnd, Some(subclass), id);
            PostQuitMessage(0);
            return 0;
        }
        if let Some(value) = with_app(|app| app.message(msg, wp, lp)).flatten() {
            if !matches!(
                msg,
                WM_DPICHANGED | WM_ACTIVATE | WM_ENTERSIZEMOVE | WM_EXITSIZEMOVE
            ) {
                return value;
            }
        }
        let result = DefSubclassProc(hwnd, msg, wp, lp);
        if matches!(msg, WM_SIZE | WM_DPICHANGED) {
            sync_corner_region(hwnd);
        }
        result
    }
}

fn sync_corner_region(hwnd: HWND) {
    unsafe {
        let mut outer: RECT = zeroed();
        let mut client: RECT = zeroed();
        let mut origin = POINT { x: 0, y: 0 };
        if IsIconic(hwnd) != 0
            || GetWindowRect(hwnd, &mut outer) == 0
            || GetClientRect(hwnd, &mut client) == 0
            || ClientToScreen(hwnd, &mut origin) == 0
        {
            return;
        }
        // GPUI paints the client area. Applying our rounded region to the
        // larger WindowRect instead leaves an uncovered frame and allows
        // that invisible edge to intercept clicks. Win32 region coordinates
        // are relative to the *outer* HWND, so explicitly translate the client.
        let left = origin.x - outer.left;
        let top = origin.y - outer.top;
        let right = left + (client.right - client.left);
        let bottom = top + (client.bottom - client.top);
        if left >= right || top >= bottom {
            return;
        }
        let dpi = match GetDpiForWindow(hwnd) {
            0 => 96,
            dpi => dpi as i32,
        };
        let diameter = (2 * CORNER_RADIUS * dpi + 48) / 96;
        let key = Some((hwnd, [left, top, right, bottom, diameter]));
        SHAPED.with(|applied| {
            let previous = applied.replace(key);
            if previous == key {
                return;
            }
            // Right and bottom of the physical-pixel region are exclusive.
            let region = CreateRoundRectRgn(left, top, right, bottom, diameter, diameter);
            if region.is_null() || SetWindowRgn(hwnd, region, IsWindowVisible(hwnd)) == 0 {
                applied.set(previous);
                if !region.is_null() {
                    DeleteObject(region);
                }
            }
        });
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
enum View {
    All,
    Text,
    Image,
    File,
    Pinned,
    Queue,
}

impl View {
    fn parse(name: &str) -> Option<Self> {
        Some(match name {
            "all" => Self::All,
            "text" => Self::Text,
            "image" => Self::Image,
            "file" => Self::File,
            "pinned" => Self::Pinned,
            "queue" => Self::Queue,
            _ => return None,
        })
    }
}

#[derive(Serialize)]
struct Row {
    id: u64,
    title: String,
    time: u64,
    bytes: usize,
    pinned: bool,
    kind: View,
    many: bool,
    folder: bool,
    paste: bool,
}

#[derive(Serialize)]
struct PanelState {
    rows: Vec<Row>,
    view: View,
    queue: usize,
    reset: bool,
    open: bool,
    status: &'static str,
    #[serde(rename = "queueKey")]
    queue_key: bool,
}

#[derive(Serialize)]
struct Settings {
    capture: bool,
    win_v: bool,
    win_v_state: &'static str,
    startup: bool,
    paused: bool,
}

struct Restore {
    id: u64,
    plain: bool,
    queue: bool,
    paste: Option<paste::Target>,
    attempts: u8,
}
struct App {
    hwnd: HWND,
    old_focus: HWND,
    paste_target: Option<paste::Target>,
    ui: Option<panel::Panel>,
    history: History,
    removed: Option<(usize, Entry, Option<usize>)>,
    writer: Option<store::Writer>,
    formats: clip::Formats,
    images: thumbs::Thumbnails,
    requested_previews: Vec<u64>,
    view: View,
    query: String,
    queue: VecDeque<u64>,
    position: Option<(i32, i32)>,
    dpi: u32,
    moving: bool,
    open_since: Option<Instant>,
    hook: HHOOK,
    fallback: bool,
    queue_key: bool,
    win_v: bool,
    win_v_state: &'static str,
    listen: bool,
    paused: bool,
    sequence: u32,
    clip_retries: u8,
    pending: Option<Restore>,
    disk_error: bool,
    shutting_down: bool,
    demo: bool,
    status: &'static str,
    updater: update::Updater,
}

impl App {
    fn new(hwnd: HWND, demo: bool, ui: panel::Panel) -> Self {
        let path = store::directory().join("history.dat");
        let receiver = hwnd as usize;
        let (history, writer, disk_error) = if demo {
            (example_history(), None, false)
        } else {
            match store::open(&path) {
                Ok((history, journal)) => (history, Some(store::Writer::start(journal, move |ok| unsafe {
                    PostMessageW(receiver as HWND, SAVED, usize::from(ok), 0);
                })), false),
                // Preserve both existing files on a corrupt/foreign history.
                Err(_) => (History::default(), None, true),
            }
        };
        Self {
            hwnd,
            old_focus: null_mut(),
            paste_target: None,
            ui: Some(ui),
            history,
            removed: None,
            writer,
            formats: clip::Formats::register(),
            images: thumbs::Thumbnails::new(move || unsafe {
                PostMessageW(receiver as HWND, READY, 0, 0);
            }),
            requested_previews: Vec::new(),
            view: View::All,
            query: String::new(),
            queue: VecDeque::new(),
            position: store::load_position(),
            dpi: unsafe { GetDpiForWindow(hwnd) }.max(96),
            moving: false,
            open_since: None,
            hook: null_mut(),
            fallback: false,
            queue_key: false,
            win_v: false,
            win_v_state: "windows",
            listen: false,
            paused: false,
            sequence: 0,
            clip_retries: 0,
            pending: None,
            disk_error,
            shutting_down: false,
            demo,
            status: "",
            updater: update::Updater::new(hwnd, &store::directory()),
        }
    }

    fn message(&mut self, msg: u32, wp: WPARAM, lp: LPARAM) -> Option<LRESULT> {
        if self.shutting_down { return Some(0); }
        unsafe {
            match msg {
                OPEN if wp != 0 && (self.hook.is_null() || lparam_expired(lp)) => (),
                OPEN if wp != 0 && self.foreground_panel() => self.hide(true),
                OPEN => self.show(wp == 0),
                DISMISS
                    if !self.demo
                        && !self.moving
                        && self
                            .open_since
                            .is_some_and(|t| t.elapsed().as_millis() > 200)
                        && GetForegroundWindow() != self.hwnd
                        && IsChild(self.hwnd, GetForegroundWindow()) == 0 =>
                {
                    self.hide(false)
                }
                WINDOWS_BINDING_UI => {
                    self.redraw();
                    self.send_settings();
                }
                UI_COMMAND => {
                    while let Some(cmd) = self.ui.as_ref().and_then(|ui| ui.command()) {
                        self.command(cmd);
                    }
                }
                READY => self.image_ready(),
                SAVED => {
                    self.disk_error = wp == 0;
                    self.redraw();
                }
                UPDATE_CHECK | WM_TIMER if msg == UPDATE_CHECK || wp == UPDATE_TIMER => {
                    if !self.demo {
                        self.updater.check();
                        self.send_update();
                    }
                }
                UPDATE_EVENT => {
                    while let Some(outcome) = self.updater.next(autostarts()) {
                        match outcome {
                            update::Outcome::Installing => {
                                PostMessageW(self.hwnd, EXIT, 0, 0);
                            }
                            update::Outcome::Changed => {}
                        }
                    }
                    self.send_update();
                }
                SET_PAUSE if !self.demo => {
                    self.paused = wp != 0;
                    self.sequence = GetClipboardSequenceNumber();
                    self.redraw();
                    self.send_settings();
                }
                SREZ_REVISION
                    if !self.demo
                        && !self.paused
                        && wp as u32 == GetClipboardSequenceNumber()
                        && self.sequence != wp as u32 =>
                {
                    self.clip_retries = 0;
                    self.capture();
                }
                INITIAL_READ => self.capture(),
                WM_CLIPBOARDUPDATE
                    if !self.paused && self.sequence != GetClipboardSequenceNumber() =>
                {
                    self.clip_retries = 0;
                    self.capture();
                }
                WM_HOTKEY if wp as i32 == OPEN_KEY => {
                    if self.foreground_panel() {
                        self.hide(true);
                    } else {
                        self.show(true);
                    }
                }
                WM_HOTKEY if wp as i32 == NEXT_KEY => self.next(),
                WM_TIMER if wp == CLIP_RETRY => self.capture(),
                WM_TIMER if wp == COPY_RETRY => self.restore(),
                WM_ENTERSIZEMOVE => self.moving = true,
                WM_EXITSIZEMOVE => {
                    self.moving = false;
                    let mut rect: RECT = zeroed();
                    if GetWindowRect(self.hwnd, &mut rect) != 0 {
                        self.position = Some((rect.left, rect.top));
                        if !self.demo || std::env::var_os("BUFFER_TEST_DIR").is_some() {
                            let _ = store::save_position(rect.left, rect.top);
                        }
                    }
                }
                WM_DPICHANGED => {
                    let dpi = (wp & 0xffff) as u32;
                    if dpi != 0 && self.dpi != dpi {
                        self.dpi = dpi;
                        let rect = &*(lp as *const RECT);
                        self.place(rect.left, rect.top);
                    }
                }
                WM_ACTIVATE if (wp & 0xffff) as u32 == WA_INACTIVE => {
                    PostMessageW(self.hwnd, DISMISS, 0, 0);
                }
                WM_CLOSE => self.hide(true),
                _ => return None,
            }
        }
        Some(0)
    }

    fn p(&self, value: i32) -> i32 {
        (value * self.dpi as i32 + 48) / 96
    }

    fn command(&mut self, cmd: panel::Command) {
        use panel::Command::*;
        match cmd {
            Copy { id } if self.visible() && self.entry(id).is_some() => {
                self.start_copy(id, false, false, false)
            }
            Paste { id } if self.visible() && self.entry(id).is_some() => {
                self.start_copy(id, false, false, true)
            }
            EntryMenu { id, x, y } if self.visible() && self.entry(id).is_some() => {
                let mut point = POINT {
                    x: self.p(x.clamp(0, WIDTH)),
                    y: self.p(y.clamp(0, HEIGHT)),
                };
                unsafe {
                    ClientToScreen(self.hwnd, &mut point);
                }
                self.menu(Some(id), Some(point));
            }
            Remove { id } if self.visible() => self.remove_entry(id),
            UndoRemove if self.visible() => self.undo_remove(),
            TogglePin { id } if self.visible() && self.entry(id).is_some() => self.toggle_pin(id),
            Capture if self.visible() && !self.demo => {
                if self.can_capture() {
                    self.hide(true);
                    Self::launch_peer(true);
                } else {
                    self.send_settings();
                }
            }
            Settings if self.visible() => self.send_settings(),
            Update if self.visible() && !self.demo => {
                self.updater.activate();
                self.send_update();
            }
            ChangeSetting { setting } if self.visible() => self.change_setting(setting),
            Close => self.hide(true),
            Search { query } if self.visible() => {
                self.query = query.chars().take(512).collect();
                self.refresh(true);
            }
            Filter { view } if self.visible() => {
                if let Some(view) = View::parse(&view) {
                    self.view = view;
                    self.refresh(true);
                }
            }
            Previews { ids } if self.visible() => self.request_previews(ids),
            _ => {}
        }
    }

    fn visible(&self) -> bool {
        unsafe { IsWindowVisible(self.hwnd) != 0 && IsIconic(self.hwnd) == 0 }
    }

    fn foreground_panel(&self) -> bool {
        unsafe {
            let other = GetForegroundWindow();
            self.visible() && (other == self.hwnd || IsChild(self.hwnd, other) != 0)
        }
    }

    fn show(&mut self, independent_open: bool) {
        if let Some(ui) = &self.ui {
            ui.send(
                "appearance",
                &native_contracts::core::preferences("native.clip").theme,
            );
        }
        unsafe {
            let foreground = GetForegroundWindow();
            if foreground != self.hwnd && IsChild(self.hwnd, foreground) == 0 {
                self.old_focus = foreground;
                self.paste_target = if !self.demo {
                    paste::Target::capture(foreground)
                } else {
                    None
                };
            }
            self.status = "";
            if !self.demo {
                // Windows can silently remove a timed-out low-level keyboard
                // hook without clearing our HHOOK. An independent open (the
                // shortcut, Start menu or second instance) re-arms only with
                // persisted consent AND an enabled, readable component.
                // Never re-arm in a loop or inside the Win+V chord itself.
                let enabled = integration::requested();
                if independent_open && enabled == Some(true) && !self.hook.is_null()
                    && consent::allows_win_v(&store::directory())
                {
                    disable_hook(&mut self.hook);
                }
                let _ = self.reconcile_windows_binding(enabled);
            }
            if !self.demo && !self.paused && self.sequence != GetClipboardSequenceNumber() {
                self.clip_retries = 0;
                self.capture();
            }
            self.view = View::All;
            self.query.clear();
            let mut monitor = self.position.map_or(null_mut(), |(x, y)| {
                MonitorFromPoint(POINT { x, y }, MONITOR_DEFAULTTONULL)
            });
            let saved = !monitor.is_null();
            if !saved {
                monitor = MonitorFromWindow(self.old_focus, MONITOR_DEFAULTTONEAREST);
            }
            let mut info = MONITORINFO {
                cbSize: size_of::<MONITORINFO>() as u32,
                ..zeroed()
            };
            if GetMonitorInfoW(monitor, &mut info) != 0 {
                let (mut dpi, mut y_dpi) = (0, 0);
                if GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &mut dpi, &mut y_dpi) >= 0
                    && dpi != 0
                {
                    self.dpi = dpi;
                }
                let origin = if saved { self.position } else { None };
                self.place_in(info.rcWork, origin);
            }
            self.open_since = Some(Instant::now());
            if self.demo && std::env::var_os("BUFFER_TEST_REPORT").is_some() {
                ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
            } else {
                ShowWindow(self.hwnd, if IsIconic(self.hwnd) != 0 { SW_RESTORE } else { SW_SHOW });
                // STARTF_USESHOWWINDOW can swallow the first explicit show of
                // a resident app that was launched hidden. Do not change the
                // background launch; recover only in response to an open request.
                if IsWindowVisible(self.hwnd) == 0 {
                    SetWindowPos(self.hwnd, null_mut(), 0, 0, 0, 0,
                        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_SHOWWINDOW);
                }
                activate(self.hwnd);
            }
            // A cached rectangle is not proof the current HWND still has the
            // region. DWM/frame changes can replace or drop it while hidden.
            let mut bounds: RECT = zeroed();
            if GetWindowRgnBox(self.hwnd, &mut bounds) != COMPLEXREGION {
                SHAPED.with(|last| last.set(None));
                sync_corner_region(self.hwnd);
            }
            self.push(true, true);
            self.send_settings();
        }
    }

    fn place(&self, x: i32, y: i32) {
        unsafe {
            let monitor = MonitorFromPoint(POINT { x, y }, MONITOR_DEFAULTTONEAREST);
            let mut info = MONITORINFO { cbSize: size_of::<MONITORINFO>() as u32, ..zeroed() };
            if GetMonitorInfoW(monitor, &mut info) != 0 {
                self.place_in(info.rcWork, Some((x, y)));
            }
        }
    }

    fn place_in(&self, area: RECT, origin: Option<(i32, i32)>) {
        let work = work_area::WorkArea {
            left: area.left,
            top: area.top,
            right: area.right,
            bottom: area.bottom,
        };
        let size = (self.p(WIDTH), self.p(HEIGHT));
        let Some(p) = work.popup(origin, size, self.p(16)) else {
            return;
        };
        let (width, height) = (p.width, p.height);
        unsafe {
            SetWindowPos(self.hwnd, HWND_TOPMOST, p.x, p.y, width, height, SWP_NOACTIVATE);
        }
        sync_corner_region(self.hwnd);
    }

    fn hide(&mut self, focus: bool) {
        self.removed = None;
        self.paste_target = None;
        self.pending = None;
        self.open_since = None;
        self.requested_previews.clear();
        self.images.request(VecDeque::new());
        unsafe {
            KillTimer(self.hwnd, COPY_RETRY);
            let foreground = GetForegroundWindow();
            let active = foreground == self.hwnd || IsChild(self.hwnd, foreground) != 0;
            ShowWindow(self.hwnd, SW_HIDE);
            if let Some(ui) = &self.ui {
                ui.send("hidden", &true);
            }
            if focus && active && !self.old_focus.is_null() && IsWindow(self.old_focus) != 0 {
                activate(self.old_focus);
            }
        }
    }

    fn status(&self) -> &'static str {
        if !self.status.is_empty() {
            self.status
        } else if self.disk_error {
            "Ошибка хранилища"
        } else if !self.listen && !self.demo {
            "Буфер Windows недоступен"
        } else if self.removed.is_some() {
            "Запись удалена · Ctrl+Z — вернуть"
        } else if self.hook.is_null() && self.fallback {
            "Ctrl+Alt+V  ·  открыть историю"
        } else {
            ""
        }
    }

    fn entry(&self, id: u64) -> Option<&Entry> {
        self.history.entries.iter().find(|e| e.id == id)
    }

    fn push(&self, reset: bool, open: bool) {
        if !self.visible() {
            return;
        }
        let mut rows: Vec<_> = self
            .history
            .matches(&self.query)
            .filter_map(|record| {
                let kind = match record.payload.category() {
                    Kind::Files => View::File,
                    Kind::Png | Kind::Dib | Kind::DibV5 => View::Image,
                    _ => View::Text,
                };
                let allowed = self.view == View::All
                    || self.view == kind
                    || (self.view == View::Pinned && record.pinned)
                    || (self.view == View::Queue && self.queue.contains(&record.id));
                if !allowed {
                    return None;
                }
                let (many, folder) = record.payload.file_flags();
                Some(Row {
                    id: record.id,
                    title: record.label.trim().chars().take(240).collect(),
                    time: record.timestamp,
                    bytes: record.payload.size(),
                    pinned: record.pinned,
                    many,
                    folder,
                    paste: self.can_paste(&record.payload),
                    kind,
                })
            })
            .collect();
        if self.view == View::Queue {
            rows.sort_by_key(|row| self.queue.iter().position(|id| *id == row.id));
        }
        if let Some(ui) = &self.ui {
            ui.send(
                "paint",
                &PanelState {
                    rows,
                    view: self.view,
                    queue: self.queue.len(),
                    reset,
                    open,
                    status: self.status(),
                    queue_key: self.queue_key,
                },
            );
        }
    }

    fn refresh(&self, reset: bool) {
        self.push(reset, false);
    }
    fn redraw(&self) {
        self.push(false, false);
    }

    // A single, in-memory undo slot. Never retain deleted clipboard data after
    // dismissal, clearing history, or another mutation of the history.
    fn remove_entry(&mut self, id: u64) {
        let Some(index) = self.history.entries.iter().position(|entry| entry.id == id) else {
            return;
        };
        let queue_index = self.queue.iter().position(|&key| key == id);
        let entry = self.history.entries.remove(index);
        self.removed = Some((index, entry, queue_index));
        self.prune_queue();
        self.persist();
        self.refresh(false);
    }

    fn undo_remove(&mut self) {
        let Some((index, entry, queued)) = self.removed.take() else {
            return;
        };
        if let Some(position) = queued {
            self.queue.insert(position.min(self.queue.len()), entry.id);
        }
        self.history.entries.insert(index.min(self.history.entries.len()), entry);
        self.persist();
        self.refresh(false);
    }

    fn toggle_pin(&mut self, id: u64) {
        if self.history.toggle_pin(id) {
            self.removed = None;
            self.persist();
            self.redraw();
        }
    }

    fn can_capture(&self) -> bool {
        !self.demo
            && native_contracts::runtime::Catalog::current()
                .is_ok_and(|c| c.can_signal("native.clip", "native.srez", "srez.capture.open"))
    }

    fn launch_peer(capture: bool) {
        std::thread::spawn(move || {
            use native_contracts::{
                Action, CaptureMode,
                runtime::{Catalog, request},
            };
            let op = if capture {
                Action::CaptureOpen {
                    mode: CaptureMode::Region,
                }
            } else {
                Action::HubOpen {}
            };
            if let (Ok(c), Ok(req)) = (Catalog::current(), request("native.clip", op)) {
                let _ = c.dispatch(&req);
            }
        });
    }

    fn send_settings(&self) {
        if let Some(ui) = &self.ui {
            ui.send(
                "settings",
                &Settings {
                    capture: self.can_capture(),
                    win_v: self.win_v,
                    win_v_state: self.win_v_state,
                    startup: autostarts(),
                    paused: self.paused,
                },
            );
        }
        self.send_update();
    }

    fn send_update(&self) {
        if self.visible() {
            if let Some(ui) = &self.ui {
                ui.send("update", &self.updater.interface());
            }
        }
    }

    fn reconcile_windows_binding(
        &mut self,
        enabled: Option<bool>,
    ) -> Option<native_bridge::integration_binding::Binding> {
        use native_bridge::integration_binding::Binding;
        if self.demo {
            return None;
        }
        // Settings show the saved consent, not the temporarily suppressed binding.
        self.win_v = consent::allows_win_v(&store::directory());
        let outcome = if enabled != Some(true) || !self.win_v {
            disable_hook(&mut self.hook);
            self.status = if self.win_v && enabled.is_none() {
                "Не удалось прочитать состояние связи. Win + V не назначено."
            } else if self.win_v {
                "Связь выключена: Win + V остаётся Windows."
            } else {
                ""
            };
            Some(Binding::NotOwned)
        } else {
            if self.hook.is_null() {
                self.hook = enable_hook(self.hwnd);
            }
            if self.hook.is_null() {
                self.status = "Win + V недоступно. Открой Clip через Ctrl + Alt + V.";
                None
            } else {
                self.status = "";
                Some(Binding::Owned)
            }
        };
        self.win_v_state = match outcome {
            Some(Binding::Owned) => "clip",
            _ if !self.win_v => "windows",
            _ if enabled.is_none() => "unknown",
            Some(Binding::NotOwned) => "disabled",
            _ => "unavailable",
        };
        // A visible history can be expensive to render. Do not put that work
        // inside the Bridge caller's bounded acknowledgement.
        unsafe { PostMessageW(self.hwnd, WINDOWS_BINDING_UI, 0, 0) };
        outcome
    }

    fn change_setting(&mut self, setting: panel::Setting) {
        use panel::Setting::*;
        match setting {
            WinV if !self.demo => {
                if consent::set_win_v(&store::directory(), !self.win_v).is_ok() {
                    let _ = self.reconcile_windows_binding(integration::requested());
                } else {
                    self.status = "Не удалось изменить горячую клавишу";
                    self.redraw();
                }
            }
            Startup if !self.demo => {
                if !set_autostart(!autostarts()) {
                    self.status = "Не удалось изменить автозапуск";
                    self.redraw();
                }
            }
            Pause => {
                self.paused = !self.paused;
                self.sequence = unsafe { GetClipboardSequenceNumber() };
                self.redraw();
            }
            Clear => {
                self.removed = None;
                self.history.clear_unpinned();
                self.prune_queue();
                self.persist();
                self.refresh(true);
            }
            Exit => unsafe {
                PostMessageW(self.hwnd, EXIT, 0, 0);
            },
            _ => {}
        }
        self.send_settings();
    }

    fn request_previews(&mut self, ids: Vec<u64>) {
        self.requested_previews = ids.into_iter().take(12).collect();
        let jobs = self
            .requested_previews
            .iter()
            .copied()
            .filter(|id| !self.images.contains(*id))
            .filter_map(|id| {
                let entry = self.entry(id)?;
                matches!(
                    entry.payload.category(),
                    Kind::Png | Kind::Dib | Kind::DibV5
                )
                .then(|| (id, Arc::clone(&entry.payload)))
            })
            .collect();
        self.images.request(jobs);
        self.send_images(self.requested_previews.iter().copied());
    }

    fn image_ready(&mut self) {
        let changed = self.images.collect(&self.requested_previews);
        if self.visible() {
            self.send_images(
                changed
                    .into_iter()
                    .filter(|id| self.requested_previews.contains(id)),
            );
        }
    }

    fn send_images(&self, ids: impl Iterator<Item = u64>) {
        let results: Vec<_> = ids
            .filter_map(|id| {
                self.images
                    .get(id)
                    .map(|preview| (id, preview.data.as_str(), preview.width, preview.height))
            })
            .collect();
        if !results.is_empty() {
            if let Some(ui) = &self.ui {
                ui.send("previews", &results);
            }
        }
    }

    fn capture(&mut self) {
        unsafe {
            if self.paused || self.demo {
                KillTimer(self.hwnd, CLIP_RETRY);
                return;
            }
            let sequence = GetClipboardSequenceNumber();
            match self.formats.read(self.hwnd) {
                Ok(data) => {
                    self.sequence = sequence;
                    KillTimer(self.hwnd, CLIP_RETRY);
                    if let Some(payload) = data {
                        self.removed = None;
                        self.history.record(payload);
                        self.prune_queue();
                        self.persist();
                        if IsWindowVisible(self.hwnd) != 0 {
                            self.refresh(false);
                        }
                    }
                }
                Err(()) if self.clip_retries < 22 => {
                    self.clip_retries += 1;
                    SetTimer(self.hwnd, CLIP_RETRY, 75, None);
                }
                Err(()) => {
                    KillTimer(self.hwnd, CLIP_RETRY);
                }
            }
        }
    }

    fn persist(&self) {
        if let Some(writer) = &self.writer {
            writer.submit(&self.history);
        }
    }
    fn prune_queue(&mut self) {
        self.queue
            .retain(|id| self.history.entries.iter().any(|e| e.id == *id));
    }

    fn next(&mut self) {
        self.prune_queue();
        if let Some(&id) = self.queue.front() {
            self.start_copy(id, false, true, false);
        } else {
            self.show(false);
            self.view = View::Queue;
            self.refresh(true);
        }
    }

    fn can_paste(&self, payload: &Payload) -> bool {
        self.paste_target.is_some_and(|target| match payload.category() {
            Kind::Text => payload.format(Kind::Text).is_some(),
            Kind::Dib | Kind::DibV5 | Kind::Png if target.rich => {
                payload.format(Kind::Dib).is_some() || payload.format(Kind::DibV5).is_some()
            }
            _ => false,
        })
    }

    fn start_copy(&mut self, id: u64, plain: bool, queue: bool, paste: bool) {
        let paste = self.paste_target.filter(|_| {
            paste && self.entry(id).is_some_and(|entry| self.can_paste(&entry.payload))
        });
        self.pending = Some(Restore {
            id,
            plain,
            queue,
            paste,
            attempts: 0,
        });
        self.restore();
    }

    fn restore(&mut self) {
        let Some(mut pending) = self.pending.take() else {
            return;
        };
        let restored = self.entry(pending.id).and_then(|entry| {
            if !self.demo {
                return self.formats.write(self.hwnd, &entry.payload, pending.plain).ok();
            }
            std::env::var_os("BUFFER_TEST_COPY")
                .is_none_or(|path| std::fs::write(path, &entry.label).is_ok())
                .then_some(0)
        });
        if let Some(sequence) = restored {
            if pending.queue && self.queue.front() == Some(&pending.id) {
                self.queue.pop_front();
            }
            self.status = "";
            let may_paste = unsafe { GetForegroundWindow() == self.hwnd };
            self.hide(true);
            if let Some(target) = pending.paste.filter(|_| may_paste && sequence != 0) {
                target.paste(self.hwnd, sequence);
            }
        } else if pending.attempts < 16 && self.entry(pending.id).is_some() {
            pending.attempts += 1;
            self.pending = Some(pending);
            self.status = "Буфер занят. Повторяем…";
            unsafe {
                SetTimer(self.hwnd, COPY_RETRY, 65, None);
            }
            self.redraw();
        } else {
            unsafe {
                KillTimer(self.hwnd, COPY_RETRY);
            }
            self.status = "Не удалось скопировать. Попробуй ещё раз.";
            self.redraw();
        }
    }

    fn menu(&mut self, entry: Option<u64>, at: Option<POINT>) {
        unsafe {
            let menu = CreatePopupMenu();
            let item = |id: u16, label: &str, checked: bool| {
                AppendMenuW(
                    menu,
                    if checked { MF_CHECKED } else { MF_STRING },
                    id as usize,
                    wide(label).as_ptr(),
                );
            };
            let mut here = at.unwrap_or(POINT {
                x: self.p(WIDTH - 18),
                y: self.p(45),
            });
            if at.is_none() {
                ClientToScreen(self.hwnd, &mut here);
            }
            if let Some(record) = entry.and_then(|id| self.entry(id)) {
                if record.payload.format(Kind::Text).is_some() {
                    item(20, "Скопировать без форматирования", false);
                }
                item(
                    21,
                    if record.pinned {
                        "Открепить"
                    } else {
                        "Закрепить"
                    },
                    false,
                );
                item(
                    22,
                    if self.queue.contains(&record.id) {
                        "Убрать из очереди"
                    } else {
                        "Добавить в очередь"
                    },
                    false,
                );
                item(23, "Удалить запись", false);
            } else {
                item(2, "Открывать по Win+V", self.win_v);
                item(3, "Запускать вместе с Windows", autostarts());
                item(4, "Приостановить запись", self.paused);
                AppendMenuW(menu, MF_SEPARATOR, 0, null());
                item(5, "Очистить историю…", false);
                item(6, "Выход", false);
            }
            let action = TrackPopupMenu(
                menu,
                TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTALIGN,
                here.x,
                here.y,
                0,
                self.hwnd,
                null(),
            );
            DestroyMenu(menu);
            match action {
                2 => self.change_setting(panel::Setting::WinV),
                3 => self.change_setting(panel::Setting::Startup),
                4 => self.change_setting(panel::Setting::Pause),
                5 if MessageBoxW(
                    self.hwnd,
                    w!("Закреплённые записи останутся."),
                    w!("Очистить историю?"),
                    MB_ICONQUESTION | MB_YESNO,
                ) == IDYES =>
                {
                    self.change_setting(panel::Setting::Clear);
                }
                6 => self.change_setting(panel::Setting::Exit),
                20 => {
                    if let Some(id) = entry {
                        self.start_copy(id, true, false, false);
                    }
                }
                21 => {
                    if let Some(id) = entry {
                        self.toggle_pin(id);
                    }
                }
                22 => {
                    if let Some(id) = entry {
                        if self.queue.contains(&id) {
                            self.queue.retain(|key| *key != id);
                        } else {
                            self.queue.push_back(id);
                        }
                        self.refresh(false);
                    }
                }
                23 => {
                    if let Some(id) = entry {
                        self.remove_entry(id);
                    }
                }
                _ => {}
            }
            PostMessageW(self.hwnd, WM_NULL, 0, 0);
        }
    }

    fn shutdown(&mut self) -> bool {
        if self.shutting_down { return true; }
        if let Some(writer) = &mut self.writer {
            if !writer.finish(&self.history) {
                self.disk_error = true;
                if !self.visible() { self.show(false); }
                self.status = "Не удалось сохранить историю для выхода. Проверь диск и повтори.";
                self.redraw();
                return false;
            }
        }
        self.writer.take();
        self.shutting_down = true;
        self.paused = true;
        disable_hook(&mut self.hook);
        unsafe {
            UnregisterHotKey(self.hwnd, OPEN_KEY);
            UnregisterHotKey(self.hwnd, NEXT_KEY);
            RemoveClipboardFormatListener(self.hwnd);
        }
        true
    }
}

fn enable_hook(hwnd: HWND) -> HHOOK {
    let hook = unsafe {
        SetWindowsHookExW(
            WH_KEYBOARD_LL,
            Some(win_v_hook),
            GetModuleHandleW(null()),
            0,
        )
    };
    if !hook.is_null() {
        WIN_V_EPOCH.with(|clock| clock.set(clock.get().wrapping_add(1)));
        HOOK_WINDOW.with(|v| v.set(hwnd));
    }
    hook
}

fn lparam_expired(epoch: LPARAM) -> bool {
    WIN_V_EPOCH.with(|clock| clock.get() != epoch)
}

fn disable_hook(hook: &mut HHOOK) {
    // Stop taking new chords even if Windows reports an error removing the handler.
    HOOK_WINDOW.with(|target| target.set(null_mut()));
    SWALLOW_V.with(|v| v.set(false));
    if !hook.is_null() {
        WIN_V_EPOCH.with(|clock| clock.set(clock.get().wrapping_add(1)));
        unsafe { UnhookWindowsHookEx(*hook) };
        *hook = null_mut();
    }
}

fn demo_text(text: &str) -> Format {
    Format {
        kind: Kind::Text,
        bytes: text
            .encode_utf16()
            .chain([0])
            .flat_map(u16::to_le_bytes)
            .collect(),
    }
}

fn example_history() -> History {
    let mut list = History::default();
    if let Some(large) = std::env::var_os("BUFFER_STRESS_IMAGE").and_then(|p| std::fs::read(p).ok())
    {
        for i in 0..48 {
            list.record(Payload(if i % 2 == 0 {
                vec![demo_text(&format!("Тестовая запись {i}"))]
            } else {
                vec![
                    demo_text(&format!("Изображение {i}")),
                    Format {
                        kind: Kind::Png,
                        bytes: large.clone(),
                    },
                ]
            }));
        }
        return list;
    }
    let file = "C:\\Downloads\\Мои фотографии.zip";
    let mut drop = vec![20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0];
    drop.extend(file.encode_utf16().chain([0, 0]).flat_map(u16::to_le_bytes));
    list.record(Payload(vec![Format {
        kind: Kind::Files,
        bytes: drop,
    }]));
    list.record(Payload(vec![Format {
        kind: Kind::Png,
        bytes: include_bytes!("../../assets/buffer-64.png").to_vec(),
    }]));
    for label in [
        "Посмотреть вечером",
        "https://example.com/playlist",
        "Проверить настройки звука",
        "Забрать заказ после шести",
    ] {
        list.record(Payload(vec![demo_text(label)]));
    }
    list
}

unsafe extern "system" fn win_v_hook(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    unsafe {
        let target = HOOK_WINDOW.with(Cell::get);
        if code == HC_ACTION as i32 && !target.is_null() {
            let event = &*(lp as *const KBDLLHOOKSTRUCT);
            if event.vkCode == b'V' as u32 {
                let up = matches!(wp as u32, WM_KEYUP | WM_SYSKEYUP);
                let swallowed = SWALLOW_V.with(|state| state.get());
                if up && swallowed {
                    SWALLOW_V.with(|state| state.set(false));
                    return 1;
                }
                if !up
                    && (swallowed
                        || ((down(VK_LWIN) || down(VK_RWIN))
                            && !down(VK_CONTROL)
                            && !down(VK_SHIFT)
                            && !down(VK_MENU)))
                {
                    if !swallowed {
                        if PostMessageW(target, OPEN, 1, WIN_V_EPOCH.with(Cell::get)) == 0 {
                            return CallNextHookEx(null_mut(), code, wp, lp);
                        }
                        SWALLOW_V.with(|state| state.set(true));
                        // Keep Explorer from reading the released Win key as "open Start".
                        send_keys(&[input(0xe8, 0), input(0xe8, KEYEVENTF_KEYUP)]);
                    }
                    return 1;
                }
            }
        }
        CallNextHookEx(null_mut(), code, wp, lp)
    }
}

fn activate(window: HWND) -> bool {
    unsafe {
        if SetForegroundWindow(window) != 0 {
            return true;
        }
        let foreground = GetForegroundWindow();
        let other_thread = GetWindowThreadProcessId(foreground, null_mut());
        let this_thread = GetCurrentThreadId();
        if other_thread != 0
            && other_thread != this_thread
            && AttachThreadInput(this_thread, other_thread, 1) != 0
        {
            BringWindowToTop(window);
            SetForegroundWindow(window);
            AttachThreadInput(this_thread, other_thread, 0);
        }
        GetForegroundWindow() == window
    }
}

fn down(key: u16) -> bool {
    unsafe { GetAsyncKeyState(key.into()) < 0 }
}
fn input(key: u16, flags: u32) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: key,
                wScan: 0,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: 0,
            },
        },
    }
}
fn send_keys(input: &[INPUT]) -> bool {
    unsafe {
        SendInput(
            input.len() as u32,
            input.as_ptr(),
            size_of::<INPUT>() as i32,
        ) == input.len() as u32
    }
}

const RUN_KEY: *const u16 = w!("Software\\Microsoft\\Windows\\CurrentVersion\\Run");
fn autostarts() -> bool {
    unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            RUN_KEY,
            w!("Buffer"),
            RRF_RT_REG_SZ,
            null_mut(),
            null_mut(),
            &mut 0,
        ) == 0
    }
}
fn set_autostart(enable: bool) -> bool {
    unsafe {
        if !enable {
            return RegDeleteKeyValueW(HKEY_CURRENT_USER, RUN_KEY, w!("Buffer")) == 0;
        }
        let Ok(path) = std::env::current_exe() else {
            return false;
        };
        let command = wide(&format!("\"{}\" --background", path.display()));
        RegSetKeyValueW(
            HKEY_CURRENT_USER,
            RUN_KEY,
            w!("Buffer"),
            REG_SZ,
            command.as_ptr().cast(),
            (command.len() * 2) as u32,
        ) == 0
    }
}
