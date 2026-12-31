//! The window view: a controller shows one window of this PC instead of a whole display.
//!
//! The service lists the open windows, brings the one a controller picks to the front, gives it a
//! size that suits the controller's screen, and tells the controller where the window is until it
//! is released. One window is followed at a time, for the connection that asked last.

use super::*;
use crate::platform::windows::{desktop_changed, get_process_executable_path, wide_string};
use base::message_proto::window_request::Union as Request;
use enigo::{Enigo, MouseControllable};
use std::{
    io, mem,
    path::{Path, PathBuf},
    ptr,
};
use winapi::{
    shared::{
        minwindef::{BOOL, FALSE, LPARAM, TRUE},
        windef::{HWND, RECT},
        winerror::S_OK,
    },
    um::{
        dwmapi::{DwmGetWindowAttribute, DWMWA_CLOAKED, DWMWA_EXTENDED_FRAME_BOUNDS},
        processthreadsapi::GetCurrentThreadId,
        shellscalingapi::{GetDpiForMonitor, MDT_EFFECTIVE_DPI},
        winnt::MAXIMUM_ALLOWED,
        winuser::*,
    },
};

const NAME: &'static str = "window-view";

/// Milliseconds between two looks at the followed window, and the longest time a request waits.
/// Sensible: 33 to 250. Shorter follows a dragged window more smoothly and costs more processor
/// time; one look over some dozens of windows takes well under a millisecond.
const FOLLOW_INTERVAL_MS: u64 = 100;

/// Titles are cut to this many UTF-16 units, the final zero included.
const MAX_TITLE: usize = 512;

/// What the connections asked for since the last pass of the service, in the order of arrival.
static REQUESTS: Mutex<Vec<(i32, Request)>> = Mutex::new(Vec::new());

/// Starts the service of the window view.
///
/// Returns the running service. It looks at nothing before a connection asks for it.
pub fn new() -> GenericService {
    let svc = EmptyExtraFieldService::new(NAME.to_owned(), false);
    GenericService::repeat::<WindowView, _, _>(&svc.clone(), FOLLOW_INTERVAL_MS, run);
    svc.sp
}

/// Hands a request of a controller to the service. Some calls to Windows wait for the program that
/// owns the window, so they are made on the thread of the service and not on the caller's.
///
/// - `conn_id`: the connection that asks; it gets the answer.
/// - `request`: the list of windows, a window to follow, or the end of the view.
/// - `input_enabled`: whether the connection may use the mouse and the keyboard. Without it only
///   the end of the view is carried out; the other requests are dropped without an answer.
pub fn request(conn_id: i32, request: WindowRequest, input_enabled: bool) {
    let Some(request) = request.union else {
        return;
    };
    if needs_input(&request) && !input_enabled {
        return;
    }
    let asked = (conn_id, request);
    let mut requests = REQUESTS.lock().unwrap();
    // One entry is enough for what is asked again before the answer, however often that is.
    if requests.last() != Some(&asked) {
        requests.push(asked);
    }
}

/// Whether a request needs the permission to use the mouse and the keyboard. A focus acts on the
/// desktop as a click does, and the list tells the titles of all that is open. The end of the view
/// only undoes what the same connection did to its window.
fn needs_input(request: &Request) -> bool {
    !matches!(request, Request::Release(_))
}

fn run(sp: EmptyExtraFieldService, view: &mut WindowView) -> ResultType<()> {
    let requests = mem::take(&mut *REQUESTS.lock().unwrap());
    if view.followed.is_some() || !requests.is_empty() {
        view.pass(&sp, requests, &Win32, &display_service::get_sync_displays());
    }
    Ok(())
}

/// What the service keeps between two passes.
#[derive(Default)]
struct WindowView {
    /// The path of this program, whose own windows are not listed.
    own_program: PathBuf,
    followed: Option<Followed>,
}

struct Followed {
    /// The connection that asked for the window and is told where it is.
    owner: i32,
    id: u64,
    /// Where the window was before it was fitted.
    kept: Option<Kept>,
    /// What the owner was told last.
    told: Option<WindowRect>,
}

impl Followed {
    /// Brings the window to the front and gives it the size that `focus` asks for, or its own
    /// size back when that asks for none.
    fn show(&mut self, focus: &WindowFocus, desktop: &impl Desktop) {
        desktop.restore(self.id);
        // Under a cover nothing comes to the front, and what the owner was told last still says
        // which display it is shown. Else the owner is told again, as an answer to the focus.
        if !desktop.covered() {
            desktop.bring_to_front(self.id);
            self.told = None;
        }
        if focus.fit_width > 0 && focus.fit_height > 0 {
            self.kept = self.kept.take().or_else(|| desktop.placement(self.id));
            desktop.fit(self.id, (focus.fit_width, focus.fit_height));
        } else if let Some(kept) = self.kept.take() {
            desktop.put_back(self.id, kept);
        }
    }
}

impl super::service::Reset for WindowView {
    fn init(&mut self) {
        use_desktop_of_user();
        self.own_program = get_process_executable_path(std::process::id()).unwrap_or_default();
    }

    fn reset(&mut self) {
        self.release(&Win32);
    }
}

impl WindowView {
    /// Answers the requests, then tells the owner of the followed window where it is now.
    ///
    /// - `sp`: the service; its subscribers are the connections that are still open.
    /// - `requests`: what the connections asked for since the last pass.
    /// - `desktop`: the windows.
    /// - `displays`: the displays in the order the controllers know them.
    fn pass(
        &mut self,
        sp: &GenericService,
        requests: Vec<(i32, Request)>,
        desktop: &impl Desktop,
        displays: &[DisplayInfo],
    ) {
        for (conn, request) in requests {
            // The connection has ended in the meantime.
            if !sp.is_subed(conn) {
                continue;
            }
            match request {
                Request::List(_) => {
                    let windows = desktop
                        .windows()
                        .iter()
                        .filter(|w| w.is_listed(&self.own_program))
                        .map(Window::info)
                        .collect();
                    let list = WindowList {
                        windows,
                        ..Default::default()
                    };
                    send(sp, conn, misc::Union::WindowList(list));
                }
                Request::Focus(focus) => self.focus(sp, conn, focus, desktop),
                Request::Release(_) => {
                    if self.is_owned_by(conn) {
                        self.release(desktop);
                    }
                }
                _ => {}
            }
        }
        self.follow(sp, desktop, displays);
    }

    /// Follows a window from now on for the connection `conn`; `follow` tells it where that is.
    /// What was followed before is given up, and another owner hears `closed`.
    ///
    /// A window that the list does not show is refused. Then `conn` hears `closed`, which also
    /// ends its own view of another window; the view of another connection goes on.
    ///
    /// The list has no say about the window that `conn` follows already: it is empty under a cover
    /// and leaves out a program that does not answer. That window is refused only when it is gone.
    /// While its program does not answer nothing is done, as the calls that move a window would
    /// wait for the program, and `conn` hears nothing.
    fn focus(
        &mut self,
        sp: &GenericService,
        conn: i32,
        focus: WindowFocus,
        desktop: &impl Desktop,
    ) {
        let id = focus.id;
        if let Some(followed) = self
            .followed
            .as_mut()
            .filter(|f| f.owner == conn && f.id == id)
        {
            let family = desktop.family(id);
            if place_of(&family) != Place::Gone {
                if !family.iter().any(|w| w.hung) {
                    followed.show(&focus, desktop);
                }
                return;
            }
        }
        if !desktop
            .windows()
            .iter()
            .any(|w| w.id == id && w.is_listed(&self.own_program))
        {
            if self.is_owned_by(conn) {
                self.release(desktop);
            }
            send_closed(sp, conn, id);
            return;
        }
        let mut kept = None;
        if let Some(former) = self.followed.take() {
            if former.owner != conn {
                send_closed(sp, former.owner, former.id);
            }
            if former.id == id {
                kept = former.kept;
            } else if let Some(kept) = former.kept {
                desktop.put_back(former.id, kept);
            }
        }
        let mut followed = Followed {
            owner: conn,
            id,
            kept,
            told: None,
        };
        followed.show(&focus, desktop);
        self.followed = Some(followed);
    }

    /// Tells the owner where the followed window is, unless it knows already.
    ///
    /// While the lock screen or a consent prompt covers the desktop, that is the whole display
    /// the owner was told last, because a prompt can lie beside the window. An owner that was told
    /// nothing before hears nothing then.
    ///
    /// Without a cover the owner is told nothing, and keeps what it has, while the window is
    /// minimized, while Windows hides it because its program does not answer, and while its
    /// center lies on no display.
    fn follow(&mut self, sp: &GenericService, desktop: &impl Desktop, displays: &[DisplayInfo]) {
        let Some(followed) = self.followed.as_mut() else {
            return;
        };
        let (owner, id) = (followed.owner, followed.id);
        if !sp.is_subed(owner) {
            self.release(desktop);
            return;
        }
        let (display, rect) = match place_of(&desktop.family(id)) {
            Place::Gone => {
                self.release(desktop);
                send_closed(sp, owner, id);
                return;
            }
            _ if desktop.covered() => {
                let Some(told) = &followed.told else {
                    return;
                };
                let Some(display) = displays.get(told.display as usize) else {
                    return;
                };
                let whole = Rect {
                    left: display.x,
                    top: display.y,
                    right: display.x + display.width,
                    bottom: display.y + display.height,
                };
                (told.display, whole)
            }
            Place::At(rect) => {
                let Some(display) = display_of(rect, displays) else {
                    return;
                };
                (display as i32, rect)
            }
            Place::Unknown => return,
        };
        let (width, height) = rect.size();
        let rect = WindowRect {
            id,
            display,
            x: rect.left,
            y: rect.top,
            width,
            height,
            ..Default::default()
        };
        if followed.told.as_ref() != Some(&rect) {
            send(sp, owner, misc::Union::WindowRect(rect.clone()));
            followed.told = Some(rect);
        }
    }

    fn is_owned_by(&self, conn: i32) -> bool {
        self.followed.as_ref().map_or(false, |f| f.owner == conn)
    }

    /// Ends the view and puts a fitted window back in its old place.
    fn release(&mut self, desktop: &impl Desktop) {
        if let Some(followed) = self.followed.take() {
            if let Some(kept) = followed.kept {
                desktop.put_back(followed.id, kept);
            }
        }
    }
}

fn send(sp: &GenericService, conn: i32, union: misc::Union) {
    let mut msg_out = Message::new();
    msg_out.set_misc(Misc {
        union: Some(union),
        ..Default::default()
    });
    sp.send_to(msg_out, conn);
}

fn send_closed(sp: &GenericService, conn: i32, id: u64) {
    let rect = WindowRect {
        id,
        closed: true,
        ..Default::default()
    };
    send(sp, conn, misc::Union::WindowRect(rect));
}

/// A rectangle in physical pixels; `right` and `bottom` lie just outside of it.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Rect {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

impl Rect {
    fn size(self) -> (i32, i32) {
        (self.right - self.left, self.bottom - self.top)
    }

    fn is_empty(self) -> bool {
        self.right <= self.left || self.bottom <= self.top
    }

    fn union(self, other: Rect) -> Rect {
        Rect {
            left: self.left.min(other.left),
            top: self.top.min(other.top),
            right: self.right.max(other.right),
            bottom: self.bottom.max(other.bottom),
        }
    }
}

impl From<RECT> for Rect {
    fn from(rect: RECT) -> Self {
        Rect {
            left: rect.left,
            top: rect.top,
            right: rect.right,
            bottom: rect.bottom,
        }
    }
}

/// How a top-level window is shown.
#[derive(Clone, Default)]
struct Shown {
    visible: bool,
    /// Hidden by the window manager: a store app in the background, or a window of another
    /// virtual desktop.
    cloaked: bool,
    minimized: bool,
    /// The program has not answered Windows for some seconds. Windows may show a stand-in for the
    /// window and hide the window itself until the program answers again.
    hung: bool,
    /// A tooltip of the common controls. It comes and goes by itself while the pointer rests.
    tooltip: bool,
    /// The part one sees, without the invisible borders at which the mouse grabs the edges.
    frame: Rect,
}

/// A top-level window with all that decides whether it is listed.
#[derive(Clone, Default)]
struct Window {
    id: u64,
    title: String,
    /// The path of the program it belongs to.
    program: PathBuf,
    owned: bool,
    tool: bool,
    shown: Shown,
}

impl Window {
    /// Whether a person would pick this window out of all that are open.
    fn is_listed(&self, own_program: &Path) -> bool {
        self.shown.visible
            && !self.shown.cloaked
            && !self.shown.hung
            && (self.shown.minimized || !self.shown.frame.is_empty())
            && !self.title.is_empty()
            && !self.owned
            && !self.tool
            && !self.program.as_os_str().eq_ignore_ascii_case(own_program)
    }

    fn info(&self) -> WindowInfo {
        let app = self.program.file_stem().unwrap_or_default();
        WindowInfo {
            id: self.id,
            title: self.title.clone(),
            app: app.to_string_lossy().into_owned(),
            minimized: self.shown.minimized,
            ..Default::default()
        }
    }
}

/// Where the followed window is.
#[derive(Debug, PartialEq)]
enum Place {
    At(Rect),
    /// It is minimized, or its program does not answer: there is no news of it.
    Unknown,
    /// It is closed or hidden.
    Gone,
}

/// The rectangle around a window and all that belongs to it.
///
/// - `family`: the window with its dialogs, dropdowns, menus and tooltips.
///
/// Returns the union of the frames one can see. The tooltips are left out: each would change the
/// controller's zoom for the few seconds it is there.
fn place_of(family: &[Shown]) -> Place {
    let frames = family
        .iter()
        .filter(|w| w.visible && !w.cloaked && !w.minimized && !w.tooltip && !w.frame.is_empty())
        .map(|w| w.frame);
    match frames.reduce(Rect::union) {
        Some(rect) => Place::At(rect),
        None if family.iter().any(|w| w.minimized || w.hung) => Place::Unknown,
        None => Place::Gone,
    }
}

/// The index of the display that holds the center of `rect`, by the rule of
/// `platform::get_focused_display`; `None` if the center lies on no display.
fn display_of(rect: Rect, displays: &[DisplayInfo]) -> Option<usize> {
    let (width, height) = rect.size();
    let (x, y) = (rect.left + width / 2, rect.top + height / 2);
    displays
        .iter()
        .position(|d| x >= d.x && x < d.x + d.width && y >= d.y && y < d.y + d.height)
}

/// The size a fitted window's visible frame gets.
///
/// - `fit`: the wanted width and height in pixels at 96 DPI. A program lays out its content in
///   these units, so they decide how much of it fits side by side; a phone wants some 350 to 1000.
/// - `dpi`: the density of the window's monitor, 96 at a scale of 100 %, 144 at 150 %. The same
///   content takes more pixels on a denser monitor.
/// - `work`: the monitor without its taskbar; the frame gets no larger than that.
/// - `frame`: the frame as it is.
/// - `sizable`: whether the window can be sized. One that cannot keeps its size, because its
///   content would be cut off and not laid out again.
fn fit_size(fit: (i32, i32), dpi: u32, work: Rect, frame: Rect, sizable: bool) -> (i32, i32) {
    if !sizable {
        return frame.size();
    }
    // The wanted size comes from the controller unchecked: scale in i64, i32 can overflow.
    let scale = |length: i32, limit: i32| {
        (length as i64 * dpi as i64 / USER_DEFAULT_SCREEN_DPI as i64).min(limit as i64) as i32
    };
    let (width, height) = work.size();
    (scale(fit.0, width), scale(fit.1, height))
}

/// The outer rectangle that gives a window's visible frame a size and keeps it in the work area.
///
/// - `outer`: the outer rectangle as it is. It is wider than the visible frame by the invisible
///   borders, and those go with the frame.
/// - `frame`: the visible frame as it is; its top left corner stays where that is possible.
/// - `size`: the width and height the frame gets.
/// - `work`: the monitor without its taskbar. A frame larger than that starts at its top left
///   corner, so that the title bar can be reached.
fn placed(outer: Rect, frame: Rect, size: (i32, i32), work: Rect) -> Rect {
    let left = frame.left.min(work.right - size.0).max(work.left);
    let top = frame.top.min(work.bottom - size.1).max(work.top);
    Rect {
        left: left - (frame.left - outer.left),
        top: top - (frame.top - outer.top),
        right: left + size.0 + (outer.right - frame.right),
        bottom: top + size.1 + (outer.bottom - frame.bottom),
    }
}

/// The placement that puts a window back. Hidden or minimized since the view began, it stays so
/// and has its old place when it is shown again. Otherwise it goes back without being activated;
/// only maximizing it does that, as Windows has no other way.
///
/// - `placement`: the placement it had before it was fitted, normal or maximized.
/// - `visible`, `minimized`: how it is shown now.
fn placement_back(placement: WINDOWPLACEMENT, visible: bool, minimized: bool) -> WINDOWPLACEMENT {
    let mut back = placement;
    let maximized = placement.showCmd == SW_SHOWMAXIMIZED as u32;
    if !visible {
        back.showCmd = SW_HIDE as _;
    } else if minimized {
        back.showCmd = SW_SHOWMINIMIZED as _;
        if maximized {
            back.flags |= WPF_RESTORETOMAXIMIZED;
        }
    } else if !maximized {
        back.showCmd = SW_SHOWNOACTIVATE as _;
    }
    back
}

/// Where a window was before it was fitted.
struct Kept {
    placement: WINDOWPLACEMENT,
    /// The outer rectangle: a window snapped to a side of the screen is not where its placement
    /// says.
    outer: RECT,
}

/// What the service asks of the desktop. The tests put made-up windows in its place.
trait Desktop {
    /// Whether the lock screen or a consent prompt covers the user's windows. Each has a desktop
    /// of its own, which gets the input in place of the user's.
    fn covered(&self) -> bool;

    /// All top-level windows, front to back; none while the desktop is covered.
    fn windows(&self) -> Vec<Window>;

    /// The window `id` and every visible top-level window that belongs to it; empty once the
    /// window is destroyed. A cover changes nothing about it.
    fn family(&self, id: u64) -> Vec<Shown>;

    /// Restores the window if it is minimized.
    fn restore(&self, id: u64);

    /// Puts the window in front of all others.
    fn bring_to_front(&self, id: u64);

    /// Where the window is now, for `put_back`. `None` when Windows does not tell it, as for a
    /// window that was destroyed a moment ago; a window that is fitted all the same stays as it
    /// is at the end of the view.
    fn placement(&self, id: u64) -> Option<Kept>;

    /// Gives the visible frame of a window that is not minimized the size `fit`, in pixels at
    /// 96 DPI.
    fn fit(&self, id: u64, fit: (i32, i32));

    /// Puts the window back where it was when `kept` was taken.
    fn put_back(&self, id: u64, kept: Kept);
}

/// The desktop of the signed-in user.
struct Win32;

impl Desktop for Win32 {
    fn covered(&self) -> bool {
        desktop_changed()
    }

    fn windows(&self) -> Vec<Window> {
        // A locked PC shows no titles, so it tells none.
        if self.covered() {
            return Vec::new();
        }
        top_level_windows().into_iter().map(window).collect()
    }

    fn family(&self, id: u64) -> Vec<Shown> {
        let followed = id as usize as HWND;
        top_level_windows()
            .into_iter()
            .filter(|&hwnd| {
                hwnd == followed
                    || unsafe { IsWindowVisible(hwnd) } != FALSE && root_owner(hwnd) == followed
            })
            .map(shown)
            .collect()
    }

    fn restore(&self, id: u64) {
        let hwnd = id as usize as HWND;
        unsafe {
            if IsIconic(hwnd) != FALSE {
                ShowWindow(hwnd, SW_RESTORE);
            }
        }
    }

    fn bring_to_front(&self, id: u64) {
        let hwnd = id as usize as HWND;
        unsafe {
            if SetForegroundWindow(hwnd) != FALSE {
                return;
            }
            // Windows refuses while another program has the user's last input. The program that
            // sent the last input itself is let through, so send a mouse move of no distance.
            Enigo::new().mouse_move_relative(0, 0);
            if SetForegroundWindow(hwnd) == FALSE {
                hbb_common::throttled_log!(
                    Duration::from_secs(10),
                    warn,
                    "Windows does not let a window come to the front"
                );
            }
        }
    }

    fn placement(&self, id: u64) -> Option<Kept> {
        let hwnd = id as usize as HWND;
        unsafe {
            let mut kept: Kept = mem::zeroed();
            kept.placement.length = mem::size_of::<WINDOWPLACEMENT>() as _;
            (GetWindowPlacement(hwnd, &mut kept.placement) != FALSE
                && GetWindowRect(hwnd, &mut kept.outer) != FALSE)
                .then_some(kept)
        }
    }

    fn fit(&self, id: u64, fit: (i32, i32)) {
        let hwnd = id as usize as HWND;
        unsafe {
            if IsZoomed(hwnd) != FALSE {
                ShowWindow(hwnd, SW_RESTORE);
            }
            let monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
            let mut info: MONITORINFO = mem::zeroed();
            info.cbSize = mem::size_of::<MONITORINFO>() as _;
            let (mut dpi, mut dpi_y) = (0, 0);
            if GetMonitorInfoW(monitor, &mut info) == FALSE
                || GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &mut dpi, &mut dpi_y) != S_OK
            {
                return;
            }
            let work = info.rcWork.into();
            let sizable = GetWindowLongW(hwnd, GWL_STYLE) as u32 & WS_THICKFRAME != 0;
            let frame = visible_frame(hwnd);
            let size = fit_size(fit, dpi, work, frame, sizable);
            set_outer_rect(hwnd, placed(outer_rect(hwnd), frame, size, work));
            // A program may not let its window get that small: keep in the work area what it took.
            let frame = visible_frame(hwnd);
            set_outer_rect(hwnd, placed(outer_rect(hwnd), frame, frame.size(), work));
        }
    }

    fn put_back(&self, id: u64, kept: Kept) {
        let hwnd = id as usize as HWND;
        unsafe {
            // The calls below would wait for a program that does not answer.
            if IsWindow(hwnd) == FALSE || IsHungAppWindow(hwnd) != FALSE {
                return;
            }
            let back = placement_back(
                kept.placement,
                IsWindowVisible(hwnd) != FALSE,
                IsIconic(hwnd) != FALSE,
            );
            SetWindowPlacement(hwnd, &back);
            // Not onto a display that is gone.
            if back.showCmd == SW_SHOWNOACTIVATE as u32
                && !MonitorFromRect(&kept.outer, MONITOR_DEFAULTTONULL).is_null()
            {
                set_outer_rect(hwnd, kept.outer.into());
            }
        }
    }
}

/// Puts this thread on the desktop that holds the user's windows. The service that starts the
/// installed program names no desktop, so Windows decides on which one a new thread looks.
fn use_desktop_of_user() {
    let name = wide_string("Default");
    unsafe {
        let former = GetThreadDesktop(GetCurrentThreadId());
        let desktop = OpenDesktopW(name.as_ptr(), 0, FALSE, MAXIMUM_ALLOWED);
        if desktop.is_null() || SetThreadDesktop(desktop) == FALSE {
            log::error!(
                "The window view has no access to the user's desktop: {}",
                io::Error::last_os_error()
            );
            return;
        }
        CloseDesktop(former);
    }
}

fn top_level_windows() -> Vec<HWND> {
    unsafe extern "system" fn add(hwnd: HWND, windows: LPARAM) -> BOOL {
        (*(windows as *mut Vec<HWND>)).push(hwnd);
        TRUE
    }
    let mut windows = Vec::new();
    unsafe { EnumWindows(Some(add), &mut windows as *mut Vec<HWND> as _) };
    windows
}

fn window(hwnd: HWND) -> Window {
    let mut title = [0; MAX_TITLE];
    let mut pid = 0;
    unsafe {
        // Unlike GetWindowTextW this never waits for the program.
        let length = InternalGetWindowText(hwnd, title.as_mut_ptr(), MAX_TITLE as _);
        GetWindowThreadProcessId(hwnd, &mut pid);
        Window {
            id: hwnd as usize as _,
            title: String::from_utf16_lossy(&title[..length as usize]),
            program: get_process_executable_path(pid).unwrap_or_default(),
            owned: !GetWindow(hwnd, GW_OWNER).is_null(),
            tool: GetWindowLongW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_TOOLWINDOW != 0,
            shown: shown(hwnd),
        }
    }
}

fn shown(hwnd: HWND) -> Shown {
    let mut cloaked = 0u32;
    unsafe {
        DwmGetWindowAttribute(
            hwnd,
            DWMWA_CLOAKED,
            &mut cloaked as *mut u32 as _,
            mem::size_of::<u32>() as _,
        );
        Shown {
            visible: IsWindowVisible(hwnd) != FALSE,
            cloaked: cloaked != 0,
            minimized: IsIconic(hwnd) != FALSE,
            hung: IsHungAppWindow(hwnd) != FALSE,
            tooltip: class_name(hwnd) == "tooltips_class32",
            frame: visible_frame(hwnd),
        }
    }
}

/// The name of a window's class, which says what kind of window it is.
fn class_name(hwnd: HWND) -> String {
    // Longer than the names it is compared with, as Windows cuts a name that does not fit.
    let mut class = [0; 32];
    let length = unsafe { GetClassNameW(hwnd, class.as_mut_ptr(), class.len() as _) };
    String::from_utf16_lossy(&class[..length as usize])
}

/// The window at the root of the owners of `hwnd`. A context menu and the list of a combo box have
/// no owner: they belong to the window that is active in their thread.
fn root_owner(hwnd: HWND) -> HWND {
    unsafe {
        let class = class_name(hwnd);
        if class != "#32768" && class != "ComboLBox" {
            return GetAncestor(hwnd, GA_ROOTOWNER);
        }
        let mut info: GUITHREADINFO = mem::zeroed();
        info.cbSize = mem::size_of::<GUITHREADINFO>() as _;
        let thread = GetWindowThreadProcessId(hwnd, ptr::null_mut());
        GetGUIThreadInfo(thread, &mut info);
        GetAncestor(info.hwndActive, GA_ROOTOWNER)
    }
}

fn outer_rect(hwnd: HWND) -> Rect {
    unsafe {
        let mut rect: RECT = mem::zeroed();
        GetWindowRect(hwnd, &mut rect);
        rect.into()
    }
}

fn visible_frame(hwnd: HWND) -> Rect {
    unsafe {
        let mut rect: RECT = mem::zeroed();
        let result = DwmGetWindowAttribute(
            hwnd,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            &mut rect as *mut RECT as _,
            mem::size_of::<RECT>() as _,
        );
        if result == S_OK {
            rect.into()
        } else {
            outer_rect(hwnd)
        }
    }
}

/// Moves and sizes a window and leaves the order of the windows as it is.
fn set_outer_rect(hwnd: HWND, rect: Rect) {
    let (width, height) = rect.size();
    unsafe {
        SetWindowPos(
            hwnd,
            ptr::null_mut(),
            rect.left,
            rect.top,
            width,
            height,
            SWP_NOZORDER | SWP_NOACTIVATE,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::tokio::{
        sync::mpsc::{unbounded_channel, UnboundedReceiver},
        time::Instant,
    };
    use std::{
        cell::{Cell, RefCell},
        sync::mpsc,
        thread,
    };
    use winapi::{
        shared::windef::DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
        um::{libloaderapi::LoadLibraryA, winnt::GENERIC_ALL},
    };

    type Received = UnboundedReceiver<(Instant, Arc<Message>)>;

    const OWN_PROGRAM: &str = r"C:\Program Files\RustDesk\rustdesk.exe";
    const FRAME_7: Rect = rect(100, 100, 900, 700);
    const FRAME_8: Rect = rect(-900, 200, -300, 800);
    /// The two of `displays`.
    const MAIN_DISPLAY: Rect = rect(0, 0, 1920, 1080);
    const LEFT_DISPLAY: Rect = rect(-1280, 40, 0, 1064);

    const fn rect(left: i32, top: i32, right: i32, bottom: i32) -> Rect {
        Rect {
            left,
            top,
            right,
            bottom,
        }
    }

    fn visible(frame: Rect) -> Shown {
        Shown {
            visible: true,
            frame,
            ..Default::default()
        }
    }

    fn notepad(id: u64, frame: Rect) -> Window {
        Window {
            id,
            title: "notes.txt - Notepad".to_owned(),
            program: r"C:\Windows\notepad.exe".into(),
            shown: visible(frame),
            ..Default::default()
        }
    }

    /// The main display and a smaller one on its left.
    fn displays() -> Vec<DisplayInfo> {
        [(0, 0, 1920, 1080), (-1280, 40, 1280, 1024)]
            .map(|(x, y, width, height)| DisplayInfo {
                x,
                y,
                width,
                height,
                ..Default::default()
            })
            .to_vec()
    }

    #[test]
    fn the_list_shows_the_windows_a_person_would_pick() {
        let cases: [(&str, fn(&mut Window), bool); 11] = [
            ("a program's window", |_| {}, true),
            ("not visible", |w| w.shown.visible = false, false),
            ("no title", |w| w.title.clear(), false),
            ("a dialog, which has an owner", |w| w.owned = true, false),
            ("a tool window", |w| w.tool = true, false),
            ("cloaked", |w| w.shown.cloaked = true, false),
            ("does not answer", |w| w.shown.hung = true, false),
            ("no width", |w| w.shown.frame.right = 100, false),
            (
                "minimized, whatever its frame",
                |w| {
                    w.shown.minimized = true;
                    w.shown.frame = Rect::default();
                },
                true,
            ),
            ("our own", |w| w.program = OWN_PROGRAM.into(), false),
            (
                "our own, in other letters",
                |w| w.program = OWN_PROGRAM.to_uppercase().into(),
                false,
            ),
        ];
        for (name, change, listed) in cases {
            let mut window = notepad(7, FRAME_7);
            change(&mut window);
            assert_eq!(window.is_listed(Path::new(OWN_PROGRAM)), listed, "{name}");
        }
    }

    #[test]
    fn a_fitted_frame_has_the_wanted_size_at_the_density_of_the_monitor() {
        let work = rect(0, 0, 1920, 1040);
        let cases = [
            ("100 %", (400, 800), 96, true, (400, 800)),
            ("150 %", (400, 600), 144, true, (600, 900)),
            ("too wide", (3000, 800), 96, true, (1920, 800)),
            ("too high at 150 %", (400, 800), 144, true, (600, 1040)),
            ("huge", (i32::MAX, i32::MAX), 192, true, (1920, 1040)),
            ("a fixed size", (400, 800), 96, false, (800, 600)),
        ];
        for (name, fit, dpi, sizable, size) in cases {
            assert_eq!(fit_size(fit, dpi, work, FRAME_7, sizable), size, "{name}");
        }
    }

    #[test]
    fn a_fitted_window_allows_for_its_borders_and_stays_in_the_work_area() {
        // What Windows adds around a frame at 96 DPI.
        let outer = |f: Rect| rect(f.left - 7, f.top, f.right + 7, f.bottom + 7);
        let main = rect(0, 0, 1920, 1040);
        let left = rect(-1280, 40, 0, 1024);
        let cases = [
            (
                "its corner stays",
                FRAME_7,
                (400, 800),
                main,
                rect(100, 100, 500, 900),
            ),
            (
                "over the right and the lower edge",
                rect(1700, 600, 1900, 1000),
                (400, 800),
                main,
                rect(1520, 240, 1920, 1040),
            ),
            (
                "over the left and the upper edge",
                rect(-300, -50, 500, 550),
                (400, 800),
                main,
                rect(0, 0, 400, 800),
            ),
            (
                "larger than the work area",
                FRAME_7,
                (2000, 1200),
                main,
                rect(0, 0, 2000, 1200),
            ),
            (
                "on a monitor left of the main one",
                rect(-200, 900, -50, 1000),
                (400, 600),
                left,
                rect(-400, 424, 0, 1024),
            ),
        ];
        for (name, frame, size, work, expected) in cases {
            assert_eq!(
                placed(outer(frame), frame, size, work),
                outer(expected),
                "{name}"
            );
        }
    }

    #[test]
    fn the_followed_rectangle_covers_the_window_and_what_belongs_to_it() {
        fn changed(shown: &Shown, change: fn(&mut Shown)) -> Shown {
            let mut shown = shown.clone();
            change(&mut shown);
            shown
        }
        let window = visible(FRAME_7);
        let menu = visible(rect(850, 680, 1100, 1000));
        let hidden = changed(&window, |w| w.visible = false);
        let hidden_menu = changed(&menu, |w| w.visible = false);
        let cloaked_menu = changed(&menu, |w| w.cloaked = true);
        let tooltip = changed(&menu, |w| w.tooltip = true);
        let both = rect(100, 100, 1100, 1000);
        let cases = [
            ("alone", vec![window.clone()], Place::At(FRAME_7)),
            (
                "with a menu over its edge",
                vec![menu.clone(), window.clone()],
                Place::At(both),
            ),
            (
                "with a hidden dialog",
                vec![hidden_menu, window.clone()],
                Place::At(FRAME_7),
            ),
            (
                "with a cloaked dialog",
                vec![cloaked_menu, window.clone()],
                Place::At(FRAME_7),
            ),
            (
                "with a tooltip over its edge",
                vec![tooltip, window.clone()],
                Place::At(FRAME_7),
            ),
            (
                "with an empty helper window",
                vec![visible(Rect::default()), window.clone()],
                Place::At(FRAME_7),
            ),
            (
                "hidden, its dialog open",
                vec![menu.clone(), hidden.clone()],
                Place::At(menu.frame),
            ),
            (
                "minimized",
                vec![changed(&window, |w| w.minimized = true)],
                Place::Unknown,
            ),
            (
                "hidden while its program does not answer",
                vec![changed(&hidden, |w| w.hung = true)],
                Place::Unknown,
            ),
            ("hidden", vec![hidden], Place::Gone),
            (
                "on another virtual desktop",
                vec![changed(&window, |w| w.cloaked = true)],
                Place::Gone,
            ),
            ("destroyed", vec![], Place::Gone),
        ];
        for (name, family, place) in cases {
            assert_eq!(place_of(&family), place, "{name}");
        }
    }

    #[test]
    fn the_display_of_a_rectangle_is_the_one_under_its_center() {
        let cases = [
            ("on the main display", FRAME_7, Some(0)),
            ("mostly on the left one", rect(-700, 100, 500, 700), Some(1)),
            (
                "centered on the border of both",
                rect(-400, 100, 400, 700),
                Some(0),
            ),
            ("above the left one", rect(-900, -100, -700, 100), None),
            ("below the main one", rect(100, 1000, 200, 1160), None),
        ];
        for (name, rect, display) in cases {
            assert_eq!(display_of(rect, &displays()), display, "{name}");
        }
    }

    #[test]
    fn a_window_that_was_hidden_or_minimized_since_goes_back_unseen() {
        let (normal, maximized) = (SW_SHOWNORMAL, SW_SHOWMAXIMIZED);
        let to_maximized = WPF_RESTORETOMAXIMIZED;
        let cases = [
            ("normal", normal, (true, false), SW_SHOWNOACTIVATE, 0),
            ("maximized", maximized, (true, false), SW_SHOWMAXIMIZED, 0),
            ("hidden since", normal, (false, false), SW_HIDE, 0),
            (
                "maximized, hidden since",
                maximized,
                (false, false),
                SW_HIDE,
                0,
            ),
            ("minimized since", normal, (true, true), SW_SHOWMINIMIZED, 0),
            (
                "maximized, minimized since",
                maximized,
                (true, true),
                SW_SHOWMINIMIZED,
                to_maximized,
            ),
        ];
        for (name, before, (visible, minimized), show, flags) in cases {
            let mut placement: WINDOWPLACEMENT = unsafe { mem::zeroed() };
            placement.showCmd = before as _;
            placement.rcNormalPosition.left = 77;
            let back = placement_back(placement, visible, minimized);
            assert_eq!(
                (back.showCmd, back.flags, back.rcNormalPosition.left),
                (show as u32, flags, 77),
                "{name}"
            );
        }
    }

    #[test]
    fn a_tooltip_is_known_by_its_window_class() {
        unsafe {
            // Windows knows the class of the tooltips once this library is loaded.
            LoadLibraryA(b"comctl32.dll\0".as_ptr() as _);
            for (class, is_tooltip) in [("tooltips_class32", true), ("STATIC", false)] {
                // A window for messages only: it is never on the desktop.
                let hwnd = CreateWindowExW(
                    0,
                    wide_string(class).as_ptr(),
                    ptr::null(),
                    0,
                    0,
                    0,
                    0,
                    0,
                    HWND_MESSAGE,
                    ptr::null_mut(),
                    ptr::null_mut(),
                    ptr::null_mut(),
                );
                assert!(!hwnd.is_null(), "{class}");
                assert_eq!(shown(hwnd).tooltip, is_tooltip, "{class}");
                DestroyWindow(hwnd);
            }
        }
    }

    #[test]
    fn what_acts_on_a_window_needs_the_input_permission() {
        assert!(needs_input(&Request::List(true)), "it tells the titles");
        assert!(needs_input(&focus(7, 0, 0)));
        assert!(!needs_input(&Request::Release(true)));
    }

    #[test]
    fn the_service_looks_at_the_desktop_of_the_user() {
        let name = wide_string("RustDesk window view test");
        let mut now = [0u16; 32];
        unsafe {
            // Start on another desktop. It is never shown and ends with its last handle.
            let other = CreateDesktopW(
                name.as_ptr(),
                ptr::null(),
                ptr::null_mut(),
                0,
                GENERIC_ALL,
                ptr::null_mut(),
            );
            assert_ne!(SetThreadDesktop(other), FALSE);
            service::Reset::init(&mut WindowView::default());
            GetUserObjectInformationW(
                GetThreadDesktop(GetCurrentThreadId()) as _,
                UOI_NAME as _,
                now.as_mut_ptr() as _,
                mem::size_of_val(&now) as _,
                ptr::null_mut(),
            );
        }
        let now = String::from_utf16_lossy(&now);
        assert_eq!(now.trim_end_matches('\0'), "Default");
    }

    /// The only test of the queue, which all services of the process share. It reads the desktop
    /// as it is, and the windows 0 and 1 do not exist, so nothing on the desktop changes.
    #[test]
    fn the_running_service_answers_what_a_connection_may_ask() {
        let ask = |wanted: Request, input_enabled: bool| {
            let message = WindowRequest {
                union: Some(wanted),
                ..Default::default()
            };
            request(1, message, input_enabled);
        };
        ask(Request::List(true), false);
        ask(focus(1, 0, 0), false);
        ask(focus(0, 0, 0), true);
        ask(Request::List(true), true);
        ask(Request::List(true), true);
        let sp = new();
        let mut rx = connect(&sp, 1);
        let mut answers = Vec::new();
        for _ in 0..100 {
            answers.extend(sent(&mut rx));
            if answers.len() > 1 {
                break;
            }
            thread::sleep(Duration::from_millis(50));
        }
        sp.join();
        answers.extend(sent(&mut rx));
        // The titles of the windows stay out of the output.
        let is_list = |m: &misc::Union| matches!(m, misc::Union::WindowList(_));
        let lists: Vec<bool> = answers.iter().map(is_list).collect();
        assert_eq!(lists, [false, true], "which answers are lists");
        assert_eq!(answers[0], closed(0));
    }

    /// Made-up windows without dialogs or menus, and what was done to them.
    #[derive(Default)]
    struct MadeUp {
        windows: RefCell<Vec<Window>>,
        covered: Cell<bool>,
        done: RefCell<Vec<String>>,
    }

    impl MadeUp {
        /// Changes how a window is shown; returns its frame after that.
        fn change(&self, id: u64, change: impl FnOnce(&mut Shown)) -> Rect {
            let mut windows = self.windows.borrow_mut();
            let window = windows.iter_mut().find(|w| w.id == id).unwrap();
            change(&mut window.shown);
            window.shown.frame
        }

        fn frame(&self, id: u64) -> Rect {
            self.change(id, |_| {})
        }

        fn note(&self, done: String) {
            self.done.borrow_mut().push(done);
        }

        /// What was done since the last call.
        fn done(&self) -> Vec<String> {
            mem::take(&mut *self.done.borrow_mut())
        }
    }

    impl Desktop for MadeUp {
        fn covered(&self) -> bool {
            self.covered.get()
        }

        fn windows(&self) -> Vec<Window> {
            if self.covered() {
                return Vec::new();
            }
            self.windows.borrow().clone()
        }

        fn family(&self, id: u64) -> Vec<Shown> {
            let mut windows = self.windows.borrow().clone();
            windows.retain(|w| w.id == id);
            windows.into_iter().map(|w| w.shown).collect()
        }

        fn restore(&self, id: u64) {
            if self.family(id)[0].minimized {
                self.note(format!("restore {id}"));
                self.change(id, |w| w.minimized = false);
            }
        }

        fn bring_to_front(&self, id: u64) {
            self.note(format!("front {id}"));
        }

        fn placement(&self, id: u64) -> Option<Kept> {
            let frame = self.frame(id);
            let mut kept: Kept = unsafe { mem::zeroed() };
            kept.outer.left = frame.left;
            kept.outer.top = frame.top;
            kept.outer.right = frame.right;
            kept.outer.bottom = frame.bottom;
            Some(kept)
        }

        fn fit(&self, id: u64, (width, height): (i32, i32)) {
            self.note(format!("fit {id} {width}x{height}"));
            self.change(id, |w| {
                w.frame.right = w.frame.left + width;
                w.frame.bottom = w.frame.top + height;
            });
        }

        fn put_back(&self, id: u64, kept: Kept) {
            self.note(format!("back {id}"));
            self.change(id, |w| w.frame = kept.outer.into());
        }
    }

    /// The service without its thread, and two connections.
    struct Scene<D> {
        first: Received,
        second: Received,
        sp: GenericService,
        view: WindowView,
        desktop: D,
        displays: Vec<DisplayInfo>,
    }

    impl<D: Desktop> Scene<D> {
        fn over(desktop: D, displays: Vec<DisplayInfo>) -> Self {
            let sp = EmptyExtraFieldService::new(NAME.to_owned(), false).sp;
            Self {
                first: connect(&sp, 1),
                second: connect(&sp, 2),
                sp,
                view: Default::default(),
                desktop,
                displays,
            }
        }

        fn pass(&mut self, requests: &[(i32, Request)]) {
            self.view
                .pass(&self.sp, requests.to_vec(), &self.desktop, &self.displays);
        }

        /// Makes a request for the first connection and waits until a message shows its effect.
        fn expect(
            &mut self,
            step: &str,
            wanted: Option<Request>,
            shows: impl Fn(&misc::Union) -> bool,
        ) {
            let mut requests: Vec<_> = wanted.into_iter().map(|r| (1, r)).collect();
            let mut got = Vec::new();
            for _ in 0..60 {
                self.pass(&mem::take(&mut requests));
                got.extend(sent(&mut self.first));
                if got.iter().any(&shows) {
                    return;
                }
                thread::sleep(Duration::from_millis(50));
            }
            // The titles of other windows stay out of the output.
            got.retain(|m| matches!(m, misc::Union::WindowRect(_)));
            panic!("{step}: {got:?}");
        }
    }

    impl Scene<MadeUp> {
        /// The windows 7 and 8, of two different displays.
        fn new() -> Self {
            let desktop = MadeUp::default();
            *desktop.windows.borrow_mut() = vec![notepad(7, FRAME_7), notepad(8, FRAME_8)];
            Self::over(desktop, displays())
        }

        /// The same, once a request of the first connection was carried out and answered.
        fn after(wanted: Request) -> Self {
            let mut scene = Self::new();
            scene.pass(&[(1, wanted)]);
            sent(&mut scene.first);
            scene.desktop.done();
            scene
        }
    }

    /// Subscribes a connection; returns the channel to its controller.
    fn connect(sp: &GenericService, conn: i32) -> Received {
        let (tx, rx) = unbounded_channel();
        sp.on_subscribe(ConnInner::new(conn, Some(tx), None));
        rx
    }

    /// What a connection was sent since the last call.
    fn sent(rx: &mut Received) -> Vec<misc::Union> {
        std::iter::from_fn(|| rx.try_recv().ok())
            .map(|(_, msg)| msg.misc().union.clone().unwrap())
            .collect()
    }

    fn focus(id: u64, fit_width: i32, fit_height: i32) -> Request {
        Request::Focus(WindowFocus {
            id,
            fit_width,
            fit_height,
            ..Default::default()
        })
    }

    fn at(id: u64, display: i32, frame: Rect) -> misc::Union {
        let (width, height) = frame.size();
        misc::Union::WindowRect(WindowRect {
            id,
            display,
            x: frame.left,
            y: frame.top,
            width,
            height,
            ..Default::default()
        })
    }

    fn closed(id: u64) -> misc::Union {
        misc::Union::WindowRect(WindowRect {
            id,
            closed: true,
            ..Default::default()
        })
    }

    #[test]
    fn the_list_goes_to_the_connection_that_asked() {
        let mut scene = Scene::new();
        scene.desktop.change(7, |w| w.visible = false);
        scene.desktop.change(8, |w| w.minimized = true);
        scene.pass(&[(2, Request::List(true))]);
        let list = WindowList {
            windows: vec![WindowInfo {
                id: 8,
                title: "notes.txt - Notepad".to_owned(),
                app: "notepad".to_owned(),
                minimized: true,
                ..Default::default()
            }],
            ..Default::default()
        };
        assert_eq!(sent(&mut scene.second), [misc::Union::WindowList(list)]);
        assert_eq!(sent(&mut scene.first), []);
        assert_eq!(scene.desktop.done(), [""; 0]);
    }

    #[test]
    fn a_followed_window_is_told_after_the_focus_and_at_every_change() {
        let mut scene = Scene::new();
        scene.pass(&[(1, focus(7, 0, 0))]);
        assert_eq!(sent(&mut scene.first), [at(7, 0, FRAME_7)]);
        assert_eq!(scene.desktop.done(), ["front 7"]);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [], "nothing has changed");

        let moved = scene.desktop.change(7, |w| w.frame.left = -1200);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [at(7, 1, moved)]);
        scene.pass(&[(1, focus(7, 0, 0))]);
        assert_eq!(sent(&mut scene.first), [at(7, 1, moved)], "asked again");

        scene.desktop.change(7, |w| w.minimized = true);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [], "minimized");
        assert_eq!(sent(&mut scene.second), []);
    }

    #[test]
    fn a_released_window_is_back_where_it_was_before_the_first_fit() {
        let mut scene = Scene::new();
        scene.pass(&[(1, focus(7, 400, 800))]);
        scene.pass(&[(1, focus(7, 800, 400))]);
        let fits = [rect(100, 100, 500, 900), rect(100, 100, 900, 500)];
        assert_eq!(sent(&mut scene.first), fits.map(|f| at(7, 0, f)));
        assert_eq!(
            scene.desktop.done(),
            ["front 7", "fit 7 400x800", "front 7", "fit 7 800x400"]
        );

        scene.pass(&[(1, Request::Release(true))]);
        assert_eq!(scene.desktop.done(), ["back 7"]);
        assert_eq!(scene.desktop.frame(7), FRAME_7);
        scene.pass(&[(1, Request::Release(true))]);
        assert_eq!(scene.desktop.done(), [""; 0], "released once");
        assert_eq!(sent(&mut scene.first), [], "no longer followed");
    }

    #[test]
    fn a_window_that_was_not_fitted_is_released_as_it_is() {
        let mut scene = Scene::new();
        scene.pass(&[(1, focus(7, 0, 0)), (1, Request::Release(true))]);
        assert_eq!(scene.desktop.done(), ["front 7"]);
    }

    #[test]
    fn a_focus_without_a_size_gives_a_fitted_window_its_own_size_back() {
        let mut scene = Scene::new();
        scene.pass(&[(1, focus(7, 400, 800)), (1, focus(7, 0, 0))]);
        assert_eq!(
            scene.desktop.done(),
            ["front 7", "fit 7 400x800", "front 7", "back 7"]
        );
        assert_eq!(sent(&mut scene.first), [at(7, 0, FRAME_7)]);
    }

    #[test]
    fn a_second_connection_takes_the_view_over() {
        let mut scene = Scene::new();
        scene.pass(&[(1, focus(7, 400, 800))]);
        sent(&mut scene.first);
        scene.desktop.done();

        // The same window: the first owner has no say any more.
        scene.pass(&[(2, focus(7, 500, 500))]);
        assert_eq!(sent(&mut scene.first), [closed(7)]);
        let fitted = rect(100, 100, 600, 600);
        assert_eq!(sent(&mut scene.second), [at(7, 0, fitted)]);
        scene.pass(&[(1, Request::Release(true))]);
        assert_eq!(scene.desktop.done(), ["front 7", "fit 7 500x500"]);

        // Another window: the one before goes back to where it was before the very first fit.
        scene.pass(&[(1, focus(8, 0, 0))]);
        assert_eq!(sent(&mut scene.second), [closed(7)]);
        assert_eq!(sent(&mut scene.first), [at(8, 1, FRAME_8)]);
        assert_eq!(scene.desktop.done(), ["back 7", "front 8"]);
        assert_eq!(scene.desktop.frame(7), FRAME_7);
    }

    #[test]
    fn a_window_that_is_not_listed_cannot_be_followed() {
        let mut scene = Scene::new();
        scene.pass(&[(1, focus(7, 400, 800))]);
        sent(&mut scene.first);
        scene.desktop.done();
        scene.desktop.change(8, |w| w.visible = false);

        // Asked by another connection: the view of the first goes on.
        scene.pass(&[(2, focus(8, 0, 0)), (2, focus(99, 0, 0))]);
        assert_eq!(sent(&mut scene.second), [closed(8), closed(99)]);
        assert_eq!(sent(&mut scene.first), []);
        assert_eq!(scene.desktop.done(), [""; 0]);

        scene.pass(&[(1, focus(99, 0, 0))]);
        assert_eq!(sent(&mut scene.first), [closed(99)]);
        assert_eq!(scene.desktop.done(), ["back 7"]);
    }

    #[test]
    fn a_window_that_is_gone_is_told_once() {
        let mut scene = Scene::new();
        scene.pass(&[(1, focus(7, 0, 0))]);
        sent(&mut scene.first);
        scene.desktop.windows.borrow_mut().retain(|w| w.id != 7);
        scene.pass(&[]);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [closed(7)]);
    }

    #[test]
    fn a_covered_desktop_shows_its_whole_display_until_it_is_back() {
        let mut scene = Scene::after(focus(8, 500, 500));
        scene.desktop.covered.set(true);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [at(8, 1, LEFT_DISPLAY)]);
        scene.desktop.change(8, |w| w.frame = FRAME_7);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [], "told once");

        scene.desktop.covered.set(false);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [at(8, 0, FRAME_7)]);
        assert_eq!(scene.desktop.done(), [""; 0], "the window is left alone");
    }

    #[test]
    fn a_covered_desktop_shows_its_display_instead_of_a_minimized_window_too() {
        let mut scene = Scene::after(focus(7, 0, 0));
        scene.desktop.change(7, |w| w.minimized = true);
        scene.desktop.covered.set(true);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [at(7, 0, MAIN_DISPLAY)]);
    }

    #[test]
    fn a_cover_tells_nothing_to_an_owner_that_was_told_no_rectangle() {
        let mut scene = Scene::new();
        // Its center lies below the main display.
        scene
            .desktop
            .change(7, |w| w.frame = rect(100, 1000, 200, 1160));
        scene.pass(&[(1, focus(7, 0, 0))]);
        scene.desktop.covered.set(true);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), []);
        assert!(scene.view.is_owned_by(1));
    }

    #[test]
    fn a_cover_tells_nothing_while_the_display_is_gone() {
        let mut scene = Scene::after(focus(8, 0, 0));
        // The monitors of a locked PC go to sleep, and some leave the list of displays then.
        let left_display = scene.displays.pop().unwrap();
        scene.desktop.covered.set(true);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), []);
        scene.displays.push(left_display);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [at(8, 1, LEFT_DISPLAY)]);
    }

    #[test]
    fn a_window_that_closes_under_a_cover_is_told_once() {
        let mut scene = Scene::after(focus(7, 0, 0));
        scene.desktop.covered.set(true);
        scene.desktop.windows.borrow_mut().retain(|w| w.id != 7);
        scene.pass(&[]);
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [closed(7)]);
    }

    #[test]
    fn a_followed_window_is_fitted_again_under_a_cover() {
        let mut scene = Scene::after(focus(7, 400, 800));
        // The cover comes and the controller is turned between two passes.
        scene.desktop.covered.set(true);
        scene.pass(&[(1, focus(7, 800, 400))]);
        assert_eq!(scene.desktop.done(), ["fit 7 800x400"]);
        assert_eq!(sent(&mut scene.first), [at(7, 0, MAIN_DISPLAY)]);
        scene.pass(&[(1, focus(7, 500, 500))]);
        assert_eq!(scene.desktop.done(), ["fit 7 500x500"]);
        assert_eq!(sent(&mut scene.first), [], "it shows the display already");

        scene.desktop.covered.set(false);
        scene.pass(&[]);
        let fitted = rect(100, 100, 600, 600);
        assert_eq!(sent(&mut scene.first), [at(7, 0, fitted)]);
        scene.pass(&[(1, Request::Release(true))]);
        assert_eq!(scene.desktop.done(), ["back 7"]);
        assert_eq!(scene.desktop.frame(7), FRAME_7);
    }

    #[test]
    fn a_minimized_window_is_restored_before_it_is_fitted_again_under_a_cover() {
        let mut scene = Scene::after(focus(7, 0, 0));
        scene.desktop.change(7, |w| w.minimized = true);
        scene.desktop.covered.set(true);
        scene.pass(&[(1, focus(7, 400, 800))]);
        assert_eq!(scene.desktop.done(), ["restore 7", "fit 7 400x800"]);
    }

    #[test]
    fn a_cover_leaves_no_other_window_to_choose() {
        let mut scene = Scene::after(focus(7, 400, 800));
        scene.desktop.covered.set(true);
        scene.pass(&[(2, focus(7, 500, 500))]);
        assert_eq!(sent(&mut scene.second), [closed(7)]);
        assert_eq!(sent(&mut scene.first), [at(7, 0, MAIN_DISPLAY)]);
        assert_eq!(scene.desktop.done(), [""; 0]);

        scene.pass(&[(1, focus(8, 0, 0))]);
        assert_eq!(sent(&mut scene.first), [closed(8)]);
        assert_eq!(scene.desktop.done(), ["back 7"]);
    }

    #[test]
    fn a_followed_window_is_left_alone_while_its_program_does_not_answer() {
        let mut scene = Scene::after(focus(7, 400, 800));
        scene.desktop.change(7, |w| w.hung = true);
        scene.pass(&[(1, focus(7, 800, 400))]);
        assert_eq!(scene.desktop.done(), [""; 0]);
        assert_eq!(sent(&mut scene.first), []);

        // The view goes on.
        let moved = scene.desktop.change(7, |w| {
            w.hung = false;
            w.frame.left = 200;
        });
        scene.pass(&[]);
        assert_eq!(sent(&mut scene.first), [at(7, 0, moved)]);
    }

    #[test]
    fn a_followed_window_that_is_gone_ends_the_view_when_it_is_asked_for_again() {
        let mut scene = Scene::after(focus(7, 400, 800));
        scene.desktop.change(7, |w| w.visible = false);
        scene.pass(&[(1, focus(7, 800, 400))]);
        assert_eq!(sent(&mut scene.first), [closed(7)]);
        assert_eq!(scene.desktop.done(), ["back 7"]);
        assert!(!scene.view.is_owned_by(1));
    }

    #[test]
    fn the_end_of_a_connection_releases_its_window() {
        let mut scene = Scene::new();
        scene.pass(&[(1, focus(7, 400, 800))]);
        scene.desktop.done();
        scene.sp.on_unsubscribe(1);
        // A request that the ended connection left behind is not carried out.
        scene.pass(&[(1, focus(8, 0, 0))]);
        assert_eq!(scene.desktop.done(), ["back 7"]);
        assert_eq!(scene.desktop.frame(7), FRAME_7);
        assert!(scene.view.followed.is_none());
        assert_eq!(sent(&mut scene.second), []);
    }

    const LIVE_TITLE: &str = "RustDesk window view test";
    /// Asks the live window for a context menu at the point (`wParam`, `lParam`).
    const LIVE_MENU: u32 = WM_APP;

    /// Opens a window on a thread of its own, which ends when the window is destroyed.
    fn open_live_window() -> (HWND, thread::JoinHandle<()>) {
        let (tx, rx) = mpsc::channel();
        let thread = thread::spawn(move || unsafe {
            SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
            let class = wide_string("STATIC");
            let title = wide_string(LIVE_TITLE);
            let hwnd = CreateWindowExW(
                0,
                class.as_ptr(),
                title.as_ptr(),
                WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                100,
                100,
                900,
                700,
                ptr::null_mut(),
                ptr::null_mut(),
                ptr::null_mut(),
                ptr::null_mut(),
            );
            // At the lower edge, so that its list drops out of the window.
            let combo = CreateWindowExW(
                0,
                wide_string("COMBOBOX").as_ptr(),
                ptr::null(),
                WS_CHILD | WS_VISIBLE | CBS_DROPDOWNLIST,
                10,
                600,
                200,
                300,
                hwnd,
                ptr::null_mut(),
                ptr::null_mut(),
                ptr::null_mut(),
            );
            for _ in 0..10 {
                SendMessageW(combo, CB_ADDSTRING, 0, title.as_ptr() as _);
            }
            tx.send(hwnd as usize).unwrap();
            let mut msg: MSG = mem::zeroed();
            while IsWindow(hwnd) != FALSE && GetMessageW(&mut msg, ptr::null_mut(), 0, 0) > 0 {
                if msg.message == LIVE_MENU {
                    let menu = CreatePopupMenu();
                    AppendMenuW(menu, MF_STRING, 1, title.as_ptr());
                    let (x, y) = (msg.wParam as i32, msg.lParam as i32);
                    TrackPopupMenu(menu, TPM_LEFTALIGN, x, y, 0, hwnd, ptr::null());
                    DestroyMenu(menu);
                } else {
                    TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }
            }
        });
        (rx.recv().unwrap() as HWND, thread)
    }

    fn wait(step: &str, done: impl Fn() -> bool) {
        for _ in 0..60 {
            if done() {
                return;
            }
            thread::sleep(Duration::from_millis(50));
        }
        panic!("{step}");
    }

    /// The rectangle that a message tells, if it tells one.
    fn told(message: &misc::Union) -> Option<Rect> {
        match message {
            misc::Union::WindowRect(r) if !r.closed => {
                Some(rect(r.x, r.y, r.x + r.width, r.y + r.height))
            }
            _ => None,
        }
    }

    /// Whether a message lists the live window `id`, and shows it as minimized or not.
    fn lists(message: &misc::Union, id: u64, minimized: bool) -> bool {
        let misc::Union::WindowList(list) = message else {
            return false;
        };
        list.windows
            .iter()
            .any(|w| w.id == id && w.title == LIVE_TITLE && w.minimized == minimized)
    }

    #[test]
    #[ignore = "opens a window on the desktop and moves it"]
    fn window_view_live() {
        unsafe {
            SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
            let (hwnd, thread) = open_live_window();
            let id = hwnd as usize as u64;
            let main_display = DisplayInfo {
                width: GetSystemMetrics(SM_CXSCREEN),
                height: GetSystemMetrics(SM_CYSCREEN),
                ..Default::default()
            };
            let mut scene = Scene::over(Win32, vec![main_display]);
            let list = || Some(Request::List(true));
            let release = [(1, Request::Release(true))];

            scene.expect("listed", list(), |m| lists(m, id, false));
            let outer = outer_rect(hwnd);
            let frame = visible_frame(hwnd);
            scene.expect("followed", Some(focus(id, 0, 0)), |m| {
                *m == at(id, 0, frame)
            });
            wait("in front", || GetForegroundWindow() == hwnd);

            // A context menu at the lower right corner lies outside of the window.
            PostMessageW(hwnd, LIVE_MENU, frame.right as _, frame.bottom as _);
            scene.expect("followed with its menu", None, |m| {
                told(m).map_or(false, |r| {
                    (r.left, r.top) == (frame.left, frame.top)
                        && r.right > frame.right
                        && r.bottom > frame.bottom
                })
            });
            PostMessageW(hwnd, WM_CANCELMODE, 0, 0);
            scene.expect("without the menu", None, |m| *m == at(id, 0, frame));

            let combo = GetWindow(hwnd, GW_CHILD);
            SendMessageW(combo, CB_SHOWDROPDOWN, TRUE as _, 0);
            scene.expect("followed with the list of its combo box", None, |m| {
                told(m).map_or(false, |r| {
                    r.bottom > frame.bottom
                        && r == rect(frame.left, frame.top, frame.right, r.bottom)
                })
            });
            SendMessageW(combo, CB_SHOWDROPDOWN, FALSE as _, 0);
            scene.expect("without the list", None, |m| *m == at(id, 0, frame));

            let monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
            let (mut dpi, mut dpi_y) = (0, 0);
            GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &mut dpi, &mut dpi_y);
            let fitted = (400 * dpi as i32 / 96, 300 * dpi as i32 / 96);
            let is_fitted = |m: &misc::Union| told(m).map(Rect::size) == Some(fitted);
            scene.expect("fitted", Some(focus(id, 400, 300)), is_fitted);
            assert_eq!(visible_frame(hwnd).size(), fitted);
            scene.pass(&release);
            wait("back in its place", || outer_rect(hwnd) == outer);

            ShowWindow(hwnd, SW_MAXIMIZE);
            scene.expect(
                "fitted from maximized",
                Some(focus(id, 400, 300)),
                is_fitted,
            );
            assert_eq!(IsZoomed(hwnd), FALSE);
            scene.pass(&release);
            wait("maximized again", || IsZoomed(hwnd) != FALSE);

            ShowWindow(hwnd, SW_MINIMIZE);
            scene.expect("listed as minimized", list(), |m| lists(m, id, true));
            scene.expect("restored", Some(focus(id, 0, 0)), |m| told(m).is_some());
            assert_eq!(IsIconic(hwnd), FALSE);

            PostMessageW(hwnd, WM_CLOSE, 0, 0);
            scene.expect("closed", None, |m| *m == closed(id));
            thread.join().unwrap();
        }
    }
}
