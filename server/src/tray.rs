//! Windows: the server's icon in the notification area, by the clock.
//!
//! The server has no window of its own, so nothing sits on the taskbar. The
//! icon says it's running, and its menu shows the address to connect to and
//! restarts or stops it. Written straight against the Windows API: the
//! server has no third-party code.
//!
//! Without a desktop (run as a service) there is nowhere to put an icon, and
//! the server simply runs without one.

use std::ffi::c_void;
use std::net::{IpAddr, SocketAddr};
use std::path::PathBuf;
use std::sync::atomic::{AtomicIsize, AtomicU32, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use crate::api::Api;

type Handle = *mut c_void;
type WndProc = unsafe extern "system" fn(Handle, u32, usize, isize) -> isize;

#[repr(C)]
struct WndClassW {
    style: u32,
    proc: WndProc,
    cls_extra: i32,
    wnd_extra: i32,
    instance: Handle,
    icon: Handle,
    cursor: Handle,
    background: Handle,
    menu_name: *const u16,
    class_name: *const u16,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Point {
    x: i32,
    y: i32,
}

#[repr(C)]
struct Msg {
    hwnd: Handle,
    message: u32,
    wparam: usize,
    lparam: isize,
    time: u32,
    pt: Point,
    private: u32,
}

#[repr(C)]
struct NotifyIconData {
    size: u32,
    hwnd: Handle,
    id: u32,
    flags: u32,
    callback: u32,
    icon: Handle,
    tip: [u16; 128],
    state: u32,
    state_mask: u32,
    info: [u16; 256],
    version: u32,
    info_title: [u16; 64],
    info_flags: u32,
    guid: [u32; 4],
    balloon_icon: Handle,
}

#[link(name = "user32")]
extern "system" {
    fn RegisterClassW(c: *const WndClassW) -> u16;
    #[allow(clippy::too_many_arguments)]
    fn CreateWindowExW(ex: u32, class: *const u16, name: *const u16, style: u32, x: i32, y: i32, w: i32, h: i32,
                       parent: Handle, menu: Handle, instance: Handle, param: Handle) -> Handle;
    fn DefWindowProcW(h: Handle, m: u32, w: usize, l: isize) -> isize;
    fn GetMessageW(m: *mut Msg, h: Handle, min: u32, max: u32) -> i32;
    fn DispatchMessageW(m: *const Msg) -> isize;
    fn PostMessageW(h: Handle, m: u32, w: usize, l: isize) -> i32;
    fn RegisterWindowMessageW(name: *const u16) -> u32;
    fn SetProcessDPIAware() -> i32;
    fn GetSystemMetrics(i: i32) -> i32;
    fn CreateIconFromResourceEx(bits: *const u8, size: u32, icon: i32, ver: u32, w: i32, h: i32, flags: u32) -> Handle;
    fn CreatePopupMenu() -> Handle;
    fn AppendMenuW(m: Handle, flags: u32, id: usize, text: *const u16) -> i32;
    fn TrackPopupMenu(m: Handle, flags: u32, x: i32, y: i32, reserved: i32, h: Handle, rect: *const c_void) -> i32;
    fn DestroyMenu(m: Handle) -> i32;
    fn GetCursorPos(p: *mut Point) -> i32;
    fn SetForegroundWindow(h: Handle) -> i32;
    fn MessageBoxW(h: Handle, text: *const u16, title: *const u16, flags: u32) -> i32;
}

#[link(name = "shell32")]
extern "system" {
    fn Shell_NotifyIconW(message: u32, data: *const NotifyIconData) -> i32;
}

#[link(name = "kernel32")]
extern "system" {
    fn AttachConsole(pid: u32) -> i32;
    fn GetStdHandle(which: u32) -> Handle;
    fn SetStdHandle(which: u32, h: Handle) -> i32;
    fn GetFileType(h: Handle) -> u32;
    fn GetModuleHandleW(name: *const u16) -> Handle;
}

#[link(name = "advapi32")]
extern "system" {
    fn RegGetValueW(root: isize, key: *const u16, name: *const u16, flags: u32, kind: *mut u32, data: *mut c_void, size: *mut u32) -> i32;
    fn RegSetKeyValueW(root: isize, key: *const u16, name: *const u16, kind: u32, data: *const c_void, size: u32) -> i32;
    fn RegDeleteKeyValueW(root: isize, key: *const u16, name: *const u16) -> i32;
}

const WM_NULL: u32 = 0;
const WM_MOUSEMOVE: isize = 0x200;
const WM_LBUTTONUP: isize = 0x202;
const WM_RBUTTONUP: isize = 0x205;
const WM_ICON: u32 = 0x8001; // WM_APP + 1: the mouse is on our icon

const NIM_ADD: u32 = 0;
const NIM_MODIFY: u32 = 1;
const NIM_DELETE: u32 = 2;
const NIF_MESSAGE: u32 = 1;
const NIF_ICON: u32 = 2;
const NIF_TIP: u32 = 4;
const NIF_INFO: u32 = 16;
const NIIF_INFO_QUIET: u32 = 0x1 | 0x10;

const MF_GRAYED: u32 = 1;
const MF_CHECKED: u32 = 8;
const MF_SEPARATOR: u32 = 0x800;

const MB_ERROR: u32 = 0x10;
const MB_INFO: u32 = 0x40;
const MB_YES_NO_WARNING: u32 = 0x4 | 0x30 | 0x100; // "No" is the default
const MB_SETFOREGROUND: u32 = 0x10000;
const IDYES: i32 = 6;

const CMD_CODE: usize = 1;
const CMD_DATA: usize = 2;
const CMD_RESTART: usize = 3;
const CMD_EXIT: usize = 4;
const CMD_STARTUP: usize = 5;

struct Tray {
    api: Arc<Api>,
    data: PathBuf,
    bind: IpAddr,
    port: u16,
    /// The address the icon's tip shows now.
    tip: Mutex<String>,
}

impl Tray {
    /// Where other devices reach this server: the address of the network
    /// card that leads out (nothing is sent to find it). Looked up each time:
    /// started with Windows, the server can be up before the network is.
    fn address(&self) -> String {
        let out = || {
            let s = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
            s.connect("192.0.2.1:9").ok()?;
            Some(s.local_addr().ok()?.ip())
        };
        let ip = if self.bind.is_unspecified() { out().unwrap_or(IpAddr::from([127, 0, 0, 1])) } else { self.bind };
        SocketAddr::new(ip, self.port).to_string()
    }
}

static TRAY: OnceLock<Tray> = OnceLock::new();
static WINDOW: AtomicIsize = AtomicIsize::new(0);
static ICON: AtomicIsize = AtomicIsize::new(0);
/// Sent to every window when the taskbar starts again (Explorer restarted,
/// or the desktop came up after the server): the icon must be put back.
static TASKBAR_CREATED: AtomicU32 = AtomicU32::new(0);

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}

/// `s` in a fixed field, cut to fit, always ending in a zero.
fn field<const N: usize>(s: &str) -> [u16; N] {
    let mut out = [0u16; N];
    for (o, c) in out[..N - 1].iter_mut().zip(s.encode_utf16()) {
        *o = c;
    }
    out
}

/// Text in a menu: "&" would underline the next letter.
fn menu_text(s: &str) -> Vec<u16> {
    wide(&s.replace('&', "&&"))
}

/// Started from a terminal, print there. (A program without a window isn't
/// given its terminal by itself.) Output sent to a file or pipe stays there.
pub fn use_terminal() {
    const PARENT: u32 = u32::MAX;
    const OUTPUT_AND_ERROR: [u32; 2] = [-11i32 as u32, -12i32 as u32];
    unsafe {
        // Attaching points both at the terminal, even one sent elsewhere.
        let before = OUTPUT_AND_ERROR.map(|w| GetStdHandle(w));
        AttachConsole(PARENT);
        for (w, h) in OUTPUT_AND_ERROR.into_iter().zip(before) {
            if GetFileType(h) != 0 {
                SetStdHandle(w, h);
            }
        }
    }
}

/// Say why the server couldn't start: without a window, printing it isn't
/// enough.
pub fn error_box(text: &str) {
    message(text, MB_ERROR);
}

fn message(text: &str, kind: u32) -> i32 {
    let (text, title) = (wide(text), wide("BeamDisc Server"));
    unsafe { MessageBoxW(std::ptr::null_mut(), text.as_ptr(), title.as_ptr(), kind | MB_SETFOREGROUND) }
}

/// Put the icon up, on a thread of its own. `welcome`: say where it is.
pub fn start(api: Arc<Api>, data: PathBuf, bind: IpAddr, port: u16, welcome: bool) {
    let data = std::fs::canonicalize(&data).unwrap_or(data);
    if TRAY.set(Tray { api, data, bind, port, tip: Mutex::new(String::new()) }).is_err() {
        return;
    }
    std::thread::spawn(move || unsafe { run(welcome) });
    if TRAY.get().is_some_and(|t| t.api.accounts.needs_setup()) {
        std::thread::spawn(show_code);
    }
}

/// Take the icon away (Windows would leave it until the mouse passes over).
pub fn remove() {
    let h = WINDOW.swap(0, Ordering::SeqCst);
    if h != 0 {
        unsafe { Shell_NotifyIconW(NIM_DELETE, &icon_data(h as Handle)) };
    }
}

fn icon_data(hwnd: Handle) -> NotifyIconData {
    let address = TRAY.get().map(|t| t.address()).unwrap_or_default();
    if let Some(t) = TRAY.get() {
        *t.tip.lock().unwrap() = address.clone();
    }
    NotifyIconData {
        size: std::mem::size_of::<NotifyIconData>() as u32,
        hwnd,
        id: 1,
        flags: NIF_MESSAGE | NIF_ICON | NIF_TIP,
        callback: WM_ICON,
        icon: ICON.load(Ordering::SeqCst) as Handle,
        tip: field(&format!("BeamDisc Server\n{}", address)),
        state: 0,
        state_mask: 0,
        info: [0; 256],
        version: 0,
        info_title: [0; 64],
        info_flags: 0,
        guid: [0; 4],
        balloon_icon: std::ptr::null_mut(),
    }
}

unsafe fn run(welcome: bool) {
    SetProcessDPIAware(); // or the icon is drawn small and scaled up
    ICON.store(load_icon(GetSystemMetrics(49)) as isize, Ordering::SeqCst); // SM_CXSMICON
    TASKBAR_CREATED.store(RegisterWindowMessageW(wide("TaskbarCreated").as_ptr()), Ordering::SeqCst);
    let class = wide("BeamDiscServerTray");
    let instance = GetModuleHandleW(std::ptr::null());
    let none = std::ptr::null_mut();
    let wc = WndClassW {
        style: 0, proc: window_proc, cls_extra: 0, wnd_extra: 0, instance, icon: none, cursor: none,
        background: none, menu_name: std::ptr::null(), class_name: class.as_ptr(),
    };
    if RegisterClassW(&wc) == 0 {
        return;
    }
    // Never shown. An ordinary window rather than a message-only one: those
    // aren't told when the taskbar starts again.
    let h = CreateWindowExW(0, class.as_ptr(), wide("BeamDisc Server").as_ptr(), 0, 0, 0, 0, 0, none, none, instance, none);
    if h.is_null() {
        return;
    }
    WINDOW.store(h as isize, Ordering::SeqCst);
    let mut d = icon_data(h);
    if welcome {
        d.flags |= NIF_INFO;
        d.info_title = field("BeamDisc Server is running");
        d.info = field("Its icon is here, by the clock. Click it to restart or stop the server.");
        d.info_flags = NIIF_INFO_QUIET;
    }
    Shell_NotifyIconW(NIM_ADD, &d);
    let mut m: Msg = std::mem::zeroed();
    while GetMessageW(&mut m, none, 0, 0) > 0 {
        DispatchMessageW(&m);
    }
}

unsafe extern "system" fn window_proc(h: Handle, m: u32, w: usize, l: isize) -> isize {
    if m == WM_ICON {
        if l == WM_LBUTTONUP || l == WM_RBUTTONUP {
            menu(h);
        } else if l == WM_MOUSEMOVE && TRAY.get().is_some_and(|t| *t.tip.lock().unwrap() != t.address()) {
            Shell_NotifyIconW(NIM_MODIFY, &icon_data(h));
        }
        return 0;
    }
    if m != 0 && m == TASKBAR_CREATED.load(Ordering::SeqCst) {
        Shell_NotifyIconW(NIM_ADD, &icon_data(h));
        return 0;
    }
    DefWindowProcW(h, m, w, l)
}

unsafe fn menu(h: Handle) {
    let Some(t) = TRAY.get() else { return };
    let m = CreatePopupMenu();
    if m.is_null() {
        return;
    }
    let line = |s: &str| AppendMenuW(m, MF_GRAYED, 0, menu_text(s).as_ptr());
    let item = |id: usize, s: &str| AppendMenuW(m, 0, id, menu_text(s).as_ptr());
    let gap = || AppendMenuW(m, MF_SEPARATOR, 0, std::ptr::null());
    line(&format!("BeamDisc Server {}", env!("CARGO_PKG_VERSION")));
    line(&format!("Address: {}", t.address()));
    line(&format!("{} discs, {} playing now", t.api.lib.catalog().discs.len(), t.api.now_playing()));
    gap();
    if t.api.accounts.needs_setup() {
        item(CMD_CODE, "Show the setup code");
    }
    item(CMD_DATA, "Open the data folder");
    AppendMenuW(m, if starts_with_windows(t) { MF_CHECKED } else { 0 }, CMD_STARTUP, menu_text("Start with Windows").as_ptr());
    item(CMD_RESTART, "Restart");
    item(CMD_EXIT, "Exit");
    let mut p = Point { x: 0, y: 0 };
    GetCursorPos(&mut p);
    // Both needed for the menu to close when the user clicks elsewhere.
    SetForegroundWindow(h);
    const RETURN_THE_CHOICE: u32 = 0x100 | 0x80;
    let pick = TrackPopupMenu(m, RETURN_THE_CHOICE, p.x, p.y, 0, h, std::ptr::null());
    PostMessageW(h, WM_NULL, 0, 0);
    DestroyMenu(m);
    // Off this thread: a question box mustn't hold up the icon.
    std::thread::spawn(move || act(t, pick as usize));
}

fn act(t: &'static Tray, pick: usize) {
    match pick {
        CMD_CODE => show_code(),
        CMD_DATA => {
            let _ = std::process::Command::new("explorer.exe").arg(plain(&t.data)).spawn();
        }
        CMD_STARTUP => {
            if let Err(e) = set_starts_with_windows(t, !starts_with_windows(t)) {
                message(&format!("Start with Windows couldn't be changed.\n\n{e}"), MB_ERROR);
            }
        }
        CMD_RESTART | CMD_EXIT => {
            let restart = pick == CMD_RESTART;
            let n = t.api.now_playing();
            if n > 0 {
                let who = if n == 1 { "A disc is".to_string() } else { format!("{n} discs are") };
                let what = if restart { "Restart" } else { "Stop" };
                if message(&format!("{who} playing now and will be interrupted.\n\n{what} the server anyway?"),
                           MB_YES_NO_WARNING) != IDYES {
                    return;
                }
            }
            t.api.stop(None, restart);
        }
        _ => {}
    }
}

/// A folder as Explorer takes it: canonicalize() writes \\?\C:\...
fn plain(p: &std::path::Path) -> PathBuf {
    let s = p.to_string_lossy();
    match s.strip_prefix(r"\\?\UNC\") {
        Some(rest) => PathBuf::from(format!(r"\\{rest}")),
        None => PathBuf::from(s.strip_prefix(r"\\?\").unwrap_or(&s)),
    }
}

fn show_code() {
    let Some(t) = TRAY.get() else { return };
    let Some(code) = t.api.accounts.setup_code() else { return };
    message(&format!("To set this server up, open BeamDisc on any device, connect to\n\n      {}\n\n\
                      and enter this setup code:\n\n      {code}\n\n\
                      You can see it again from the BeamDisc icon by the clock.", t.address()), MB_INFO);
}

// Starting with Windows: an entry in this user's Run list, which Windows goes
// through when they sign in.
const HKCU: isize = 0x8000_0001u32 as i32 as isize;
const RUN: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
/// Where Task Manager and Settings keep the entries switched off there.
const APPROVED: &str = r"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
const RUN_NAME: &str = "BeamDisc Server";
/// Windows ignores a longer command in the Run list.
const RUN_LONGEST: usize = 260;

/// One argument of a command line, in quotes when it needs them. Backslashes
/// count double before a quote.
fn quoted(a: &str) -> String {
    if !a.is_empty() && !a.contains([' ', '\t', '"']) {
        return a.to_string();
    }
    let mut out = String::from("\"");
    let mut slashes = 0;
    for c in a.chars() {
        if c == '"' {
            out.push_str(&"\\".repeat(slashes + 1));
        }
        slashes = if c == '\\' { slashes + 1 } else { 0 };
        out.push(c);
    }
    out + &"\\".repeat(slashes) + "\""
}

/// This server's command with the options it has now, but the data folder in
/// full: Windows doesn't start it in the folder it's in now.
fn startup_command(exe: &str, args: impl Iterator<Item = String>, data: &str) -> String {
    let mut out = format!("\"{exe}\"");
    let mut args = args;
    while let Some(a) = args.next() {
        match a.as_str() {
            "--data" => { args.next(); }
            "--at-startup" => {}
            _ => { out.push(' '); out.push_str(&quoted(&a)); }
        }
    }
    format!("{out} --data {} --at-startup", quoted(data))
}

fn own_command(t: &Tray) -> Option<String> {
    let exe = std::env::current_exe().ok()?;
    let args = std::env::args_os().skip(1).map(|a| a.to_string_lossy().into_owned());
    Some(startup_command(&plain(&exe).to_string_lossy(), args, &plain(&t.data).to_string_lossy()))
}

fn starts_with_windows(t: &Tray) -> bool {
    const TEXT: u32 = 2;
    const BYTES: u32 = 8;
    let (run, approved, name) = (wide(RUN), wide(APPROVED), wide(RUN_NAME));
    let mut text = [0u16; 1024];
    let mut size = std::mem::size_of_val(&text) as u32;
    if unsafe { RegGetValueW(HKCU, run.as_ptr(), name.as_ptr(), TEXT, std::ptr::null_mut(), text.as_mut_ptr().cast(), &mut size) } != 0 {
        return false;
    }
    let len = text.iter().position(|&c| c == 0).unwrap_or(text.len());
    if own_command(t).as_deref() != Some(&String::from_utf16_lossy(&text[..len])) {
        return false; // another copy's, or from before the folder was moved
    }
    // An odd first byte: switched off in Task Manager.
    let mut state = [0u8; 64];
    let mut size = state.len() as u32;
    let found = unsafe { RegGetValueW(HKCU, approved.as_ptr(), name.as_ptr(), BYTES, std::ptr::null_mut(), state.as_mut_ptr().cast(), &mut size) } == 0;
    !(found && state[0] & 1 == 1)
}

fn set_starts_with_windows(t: &Tray, on: bool) -> Result<(), String> {
    const REG_SZ: u32 = 1;
    let (run, approved, name) = (wide(RUN), wide(APPROVED), wide(RUN_NAME));
    let done = |e: i32| if e == 0 { Ok(()) } else { Err(std::io::Error::from_raw_os_error(e).to_string()) };
    if !on {
        return done(unsafe { RegDeleteKeyValueW(HKCU, run.as_ptr(), name.as_ptr()) });
    }
    let command = wide(&own_command(t).ok_or("The server's own file wasn't found.")?);
    if command.len() > RUN_LONGEST {
        return Err("The path to the server and its options are too long for Windows. Move BeamDisc Server to a folder with a shorter path.".into());
    }
    // Asked for here, so it no longer counts as switched off in Task Manager.
    unsafe { RegDeleteKeyValueW(HKCU, approved.as_ptr(), name.as_ptr()) };
    done(unsafe { RegSetKeyValueW(HKCU, run.as_ptr(), name.as_ptr(), REG_SZ, command.as_ptr().cast(), (command.len() * 2) as u32) })
}

/// The picture nearest to `want` pixels (the smallest at least that big) in
/// an .ico file: its bytes.
fn pick_image(ico: &[u8], want: i32) -> Option<&[u8]> {
    let u16at = |o: usize| Some(u16::from_le_bytes(ico.get(o..o + 2)?.try_into().ok()?) as usize);
    let u32at = |o: usize| Some(u32::from_le_bytes(ico.get(o..o + 4)?.try_into().ok()?) as usize);
    let mut best: Option<(bool, i32, &[u8])> = None;
    for i in 0..u16at(4)? {
        let e = 6 + i * 16;
        let w = match *ico.get(e)? { 0 => 256, w => w as i32 };
        let (len, at) = (u32at(e + 8)?, u32at(e + 12)?);
        let Some(bits) = ico.get(at..at.checked_add(len)?) else { continue };
        // Big enough first, then the closest.
        let k = (w < want, (w - want).abs());
        if best.is_none_or(|(small, off, _)| k < (small, off)) {
            best = Some((k.0, k.1, bits));
        }
    }
    best.map(|b| b.2)
}

unsafe fn load_icon(size: i32) -> Handle {
    let size = size.clamp(16, 256);
    match pick_image(include_bytes!("../assets/beamdisc.ico"), size) {
        Some(b) => CreateIconFromResourceEx(b.as_ptr(), b.len() as u32, 1, 0x0003_0000, size, size, 0),
        None => std::ptr::null_mut(),
    }
}

// Checked when compiling: Windows ignores the icon if its size is off.
#[cfg(target_pointer_width = "64")]
const _: () = assert!(std::mem::size_of::<NotifyIconData>() == 976);

#[cfg(test)]
mod tests {
    use super::*;

    fn command(args: &[&str], data: &str) -> String {
        startup_command(r"C:\My Apps\beamdisc.exe", args.iter().map(|a| a.to_string()), data)
    }

    #[test]
    fn startup_command_names_the_data_folder_in_full() {
        assert_eq!(command(&[], r"C:\Data"), r#""C:\My Apps\beamdisc.exe" --data C:\Data --at-startup"#);
        // Its own old --data and --at-startup aren't repeated.
        assert_eq!(command(&["--data", "x", "--port", "1", "--at-startup"], r"C:\My Data"),
                   r#""C:\My Apps\beamdisc.exe" --port 1 --data "C:\My Data" --at-startup"#);
    }

    #[test]
    fn quotes_and_backslashes_survive() {
        assert_eq!(quoted("plain"), "plain");
        assert_eq!(quoted(""), r#""""#);
        assert_eq!(quoted(r"D:\My Discs\"), r#""D:\My Discs\\""#);
        assert_eq!(quoted(r#"a "b""#), r#""a \"b\"""#);
    }
}
