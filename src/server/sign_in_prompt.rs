//! The sign-in prompt: tells the controllers when Windows asks for a sign-in on this PC. That is on
//! the lock screen, and in the box "Windows Security" that a program can open.
//!
//! On request of a controller the service brings that box to the front and to the entry of the PIN
//! of Windows Hello, and answers whether the keyboard focus is there. The same box can ask for the
//! password of an account: that is never told as an entry of the PIN. The PIN comes from the
//! controller as keystrokes, like all its input: this service gets none and types nothing.

use super::{
    window_service::{
        bring_window_to_front, class_name, shown, top_level_windows, use_desktop_of_user,
    },
    *,
};
use crate::platform::windows::{get_process_executable_path, is_locked};
use base::message_proto::sign_in_prompt::Kind;
use std::{
    ffi::OsString,
    iter, mem,
    os::windows::ffi::OsStringExt,
    path::{Path, PathBuf},
    thread,
};
use winapi::um::winuser::{GetForegroundWindow, GetWindowThreadProcessId};
use windows::{
    core::{Error, Result as WinResult},
    Win32::{
        Foundation::{HWND, MAX_PATH},
        System::{
            Com::{
                CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER,
                COINIT_MULTITHREADED,
            },
            SystemInformation::GetSystemDirectoryW,
        },
        UI::Accessibility::{
            CUIAutomation, IUIAutomation, IUIAutomationElement, IUIAutomationInvokePattern,
            IUIAutomationSelectionItemPattern, TreeScope_Descendants, UIA_InvokePatternId,
            UIA_SelectionItemPatternId,
        },
    },
};

const NAME: &'static str = "sign-in-prompt";

/// Milliseconds between two looks at what Windows asks for, and the longest time a request waits.
/// Sensible: 200 to 1000. Shorter follows a prompt sooner; every look costs a list of the open
/// windows, some tenths of a millisecond.
const LOOK_INTERVAL_MS: u64 = 300;

/// How often the box is looked at after a step, before the next step is taken: after it was brought
/// to the front until it is there, after its link to the sign-in options until it lists them, after
/// an option until the PIN can be typed. Sensible: 10 to 40, which is half a second to two seconds.
/// With fewer looks a busy PC may show the entry of the PIN too late, and it is passed over. With
/// more the answer to a controller comes later, for every option before the PIN.
const STEP_LOOKS: u32 = 20;

/// Milliseconds between two looks at the box after a step. Sensible: 20 to 200. Shorter notices the
/// effect of a step sooner and asks the box more often.
const STEP_PAUSE_MS: u64 = 50;

/// The window class and the program of the box "Windows Security", as Windows 11 has them. Nothing
/// documents them: a box of another class or program is not noticed.
const BOX_CLASS: &str = "Credential Dialog Xaml Host";
const BOX_PROGRAM: &str = "CredentialUIBroker.exe";

/// How UI Automation names two parts of that box: the link to the sign-in options and their list,
/// which has the second name where the password of an account is one of them. The options
/// themselves have only a text in the language of Windows.
const OPTIONS_LINK: &str = "ChooseAnotherOption";
const OPTIONS_LISTS: [&str; 2] = ["CredentialsListV2", "CredentialsList"];

/// How UI Automation names the text with which that box asks for a finger or for the PIN. The box
/// has it exactly while the chosen option is one of Windows Hello, which alone tells the field for
/// the PIN from the one for the password of an account. Nothing documents it: should Windows name
/// it otherwise, the PIN is never ready, and the user types it by hand.
const HELLO_TEXT: &str = "BioFeedbackText";

/// The connections that asked for the entry of the PIN since the last look, in the order of arrival.
static REQUESTS: Mutex<Vec<i32>> = Mutex::new(Vec::new());

/// Starts the service of the sign-in prompt.
///
/// Returns the running service. It looks at nothing while there is no connection.
pub fn new() -> GenericService {
    let svc = EmptyExtraFieldService::new(NAME.to_owned(), true);
    GenericService::repeat::<Watch, _, _>(&svc.clone(), LOOK_INTERVAL_MS, run);
    svc.sp
}

/// Asks the service to bring the box to the entry of the PIN. The service answers the connection
/// with how things are then, also when there was nothing to do.
///
/// - `conn_id`: the connection that asks. What it asks again before the next look is answered once.
/// - `input_enabled`: whether the connection may use the mouse and the keyboard. Without it the
///   request is dropped without an answer, because it acts on the desktop as a click does.
pub fn request(conn_id: i32, input_enabled: bool) {
    let mut requests = REQUESTS.lock().unwrap();
    if input_enabled && !requests.contains(&conn_id) {
        requests.push(conn_id);
    }
}

fn run(sp: EmptyExtraFieldService, watch: &mut Watch) -> ResultType<()> {
    let requests = mem::take(&mut *REQUESTS.lock().unwrap());
    watch.pass(&sp, requests, &Win32)
}

/// What the service keeps between two looks.
#[derive(Default)]
struct Watch {
    /// What the connections were told last.
    told: SignInPrompt,
    /// The id of the box that this is about; `None` for the lock screen and for no prompt.
    told_box: Option<usize>,
}

impl super::service::Reset for Watch {
    fn init(&mut self) {
        use_desktop_of_user();
        if let Err(err) = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) }.ok() {
            log::error!("No access to UI Automation: {err}");
        }
    }

    fn reset(&mut self) {
        unsafe { CoUninitialize() };
    }
}

impl Watch {
    /// Tells the connections what has changed and a new connection how things are, then carries
    /// out the requests. What a request has changed is told to all connections before the answer
    /// goes to the one that asked.
    ///
    /// - `sp`: the service; its subscribers are the connections that are still open.
    /// - `requests`: the connections that asked for the entry of the PIN since the last look.
    /// - `desktop`: what Windows shows.
    fn pass(
        &mut self,
        sp: &GenericService,
        requests: Vec<i32>,
        desktop: &impl Desktop,
    ) -> ResultType<()> {
        self.tell(sp, desktop);
        sp.snapshot(|new| {
            new.send(message(self.told.clone()));
            Ok(())
        })?;
        for conn in requests {
            // The connection has ended in the meantime.
            if !sp.is_subed(conn) {
                continue;
            }
            open_pin_entry(desktop);
            self.tell(sp, desktop);
            hbb_common::throttled_log!(
                Duration::from_secs(10),
                info,
                "Asked for the PIN entry of the sign-in prompt: {:?}, ready: {}",
                self.told.kind,
                self.told.pin_ready
            );
            let answer = SignInPrompt {
                answer: true,
                ..self.told.clone()
            };
            sp.send_to(message(answer), conn);
        }
        Ok(())
    }

    /// Looks at what Windows asks for and tells the connections when that differs from what they
    /// were told last.
    ///
    /// A report does not say which prompt it is about: a controller takes each one for the prompt
    /// it knows, until it is told that there is none. So that is told first when another prompt has
    /// come in the place of the one before: one of the other kind, or another box.
    ///
    /// - `sp`: the service; it sends to its subscribers.
    /// - `desktop`: what Windows shows.
    fn tell(&mut self, sp: &GenericService, desktop: &impl Desktop) {
        let (now, now_box) = look(desktop);
        let no_prompt = SignInPrompt::default();
        // The lock screen has no box, which tells it from every box.
        if now_box != self.told_box && self.told != no_prompt {
            sp.send(message(no_prompt.clone()));
            self.told = no_prompt;
        }
        if now != self.told {
            sp.send(message(now.clone()));
            self.told = now;
        }
        self.told_box = now_box;
    }
}

fn message(prompt: SignInPrompt) -> Message {
    let mut misc = Misc::new();
    misc.set_sign_in_prompt(prompt);
    let mut msg_out = Message::new();
    msg_out.set_misc(misc);
    msg_out
}

/// What Windows asks for now, and the id of the box when it is the box that asks.
fn look(desktop: &impl Desktop) -> (SignInPrompt, Option<usize>) {
    let (kind, pin_ready, id) = if desktop.locked() {
        (Kind::SignIn, false, None)
    } else if let Some(id) = desktop.sign_in_box() {
        (Kind::Security, desktop.pin_ready(id), Some(id))
    } else {
        (Kind::None, false, None)
    };
    let prompt = SignInPrompt {
        kind: kind.into(),
        pin_ready,
        ..Default::default()
    };
    (prompt, id)
}

/// Brings the box to the front and to the entry of the PIN: selects its sign-in options one after
/// the other until the PIN can be typed, or until the last one. Which option is the PIN can only be
/// told by what it leads to. Nothing is done while the session is locked.
fn open_pin_entry(desktop: &impl Desktop) {
    if desktop.locked() {
        return;
    }
    let Some(id) = desktop.sign_in_box() else {
        return;
    };
    // Following the link does that too, but a box that has only a PIN has no link.
    if !desktop.in_front(id) {
        desktop.bring_to_front(id);
        wait_until(desktop, || desktop.in_front(id));
    }
    let mut index = 0;
    while !desktop.pin_ready(id) {
        // The box may put its list away when an option is selected.
        if desktop.options(id) == 0 {
            desktop.show_options(id);
            wait_until(desktop, || desktop.options(id) > 0);
        }
        if !desktop.select_option(id, index) {
            return;
        }
        wait_until(desktop, || desktop.pin_ready(id));
        index += 1;
    }
}

/// Waits for the effect of a step, which the box shows some time after it was asked.
///
/// - `done`: whether the effect is there.
fn wait_until(desktop: &impl Desktop, done: impl Fn() -> bool) {
    for _ in 0..STEP_LOOKS {
        if done() {
            return;
        }
        desktop.pause();
    }
}

/// What the service asks of Windows. The tests put a made-up box in its place.
trait Desktop {
    /// Whether the session is locked.
    fn locked(&self) -> bool;

    /// The box "Windows Security", the front one if there are several; `None` when there is none.
    fn sign_in_box(&self) -> Option<usize>;

    /// Whether the box is the front window, which gets what is typed.
    fn in_front(&self, id: usize) -> bool;

    /// Puts the box in front of all other windows, unless Windows refuses that.
    fn bring_to_front(&self, id: usize);

    /// Whether a password field of the box has the keyboard focus.
    fn password_focused(&self, id: usize) -> bool;

    /// Whether the chosen sign-in option of the box is one of Windows Hello.
    fn hello_chosen(&self, id: usize) -> bool;

    /// Whether what is typed now goes into the field of the box for the PIN of Windows Hello.
    fn pin_ready(&self, id: usize) -> bool {
        // The front window comes first: any other program is not even asked for its focus, which
        // would make it build the tree of all it shows, at every look. The option comes last, so
        // that a change to the password of an account in between is seen.
        self.in_front(id) && self.password_focused(id) && self.hello_chosen(id)
    }

    /// The number of sign-in options that the box lists; 0 while it does not show the list.
    fn options(&self, id: usize) -> usize;

    /// Follows the link of the box to its list of sign-in options, if it has one.
    fn show_options(&self, id: usize);

    /// Selects a sign-in option.
    ///
    /// - `index`: its place in the list, from 0.
    ///
    /// Returns whether the list has such an option.
    fn select_option(&self, id: usize, index: usize) -> bool;

    /// Waits between two looks at the box.
    fn pause(&self);
}

/// The desktop of the signed-in user.
struct Win32;

impl Desktop for Win32 {
    fn locked(&self) -> bool {
        is_locked()
    }

    fn sign_in_box(&self) -> Option<usize> {
        box_of(&box_program()?)
    }

    fn in_front(&self, id: usize) -> bool {
        unsafe { GetForegroundWindow() as usize == id }
    }

    fn bring_to_front(&self, id: usize) {
        bring_window_to_front(id as _);
    }

    fn password_focused(&self, id: usize) -> bool {
        automation()
            .and_then(|a| is_password_field(&a, unsafe { a.GetFocusedElement() }?, id))
            .unwrap_or(false)
    }

    fn hello_chosen(&self, id: usize) -> bool {
        automation().and_then(|a| part(&a, id, HELLO_TEXT)).is_ok()
    }

    fn options(&self, id: usize) -> usize {
        listed_options(id).map_or(0, |options| options.len())
    }

    fn show_options(&self, id: usize) {
        follow_options_link(id).ok();
    }

    fn select_option(&self, id: usize, index: usize) -> bool {
        let options = listed_options(id).unwrap_or_default();
        let Some(option) = options.get(index) else {
            return false;
        };
        unsafe { option.Select() }.ok();
        true
    }

    fn pause(&self) {
        thread::sleep(Duration::from_millis(STEP_PAUSE_MS));
    }
}

/// The path of the program that shows the box.
fn box_program() -> Option<PathBuf> {
    let mut folder = [0; MAX_PATH as usize];
    let length = unsafe { GetSystemDirectoryW(Some(&mut folder)) };
    let folder = OsString::from_wide(folder.get(..length as usize)?);
    Some(Path::new(&folder).join(BOX_PROGRAM))
}

/// The front window that looks like the box and belongs to `program`. Any program can open a window
/// of that class, and would get the PIN.
fn box_of(program: &Path) -> Option<usize> {
    let is_box = |hwnd| {
        if class_name(hwnd) != BOX_CLASS {
            return false;
        }
        let mut pid = 0;
        unsafe { GetWindowThreadProcessId(hwnd, &mut pid) };
        let now = shown(hwnd);
        now.visible
            && !now.cloaked
            && get_process_executable_path(pid)
                .map_or(false, |p| p.as_os_str().eq_ignore_ascii_case(program))
    };
    let hwnd = top_level_windows().into_iter().find(|&hwnd| is_box(hwnd))?;
    Some(hwnd as usize)
}

/// The client of UI Automation, by which Windows tells and steers the parts of a window. An error
/// of any call to it means that the box, or the part of it, is not there.
fn automation() -> WinResult<IUIAutomation> {
    unsafe { CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER) }
}

/// All elements below `element`, in the order of the tree.
fn below(
    automation: &IUIAutomation,
    element: &IUIAutomationElement,
) -> WinResult<Vec<IUIAutomationElement>> {
    unsafe {
        let found = element.FindAll(TreeScope_Descendants, &automation.CreateTrueCondition()?)?;
        (0..found.Length()?).map(|i| found.GetElement(i)).collect()
    }
}

/// The part of the window `id` that UI Automation names `name`.
fn part(automation: &IUIAutomation, id: usize, name: &str) -> WinResult<IUIAutomationElement> {
    let window = unsafe { automation.ElementFromHandle(HWND(id as _)) }?;
    below(automation, &window)?
        .into_iter()
        .find(|p| unsafe { p.CurrentAutomationId() }.map_or(false, |n| n == *name))
        .ok_or_else(Error::empty)
}

/// Follows the link of the box `id` to its sign-in options. UI Automation gives the window the
/// keyboard focus first, which brings a box from behind other windows to the front.
fn follow_options_link(id: usize) -> WinResult<()> {
    let link = part(&automation()?, id, OPTIONS_LINK)?;
    unsafe {
        link.GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)?
            .Invoke()
    }
}

/// The sign-in options that the box `id` lists.
fn listed_options(id: usize) -> WinResult<Vec<IUIAutomationSelectionItemPattern>> {
    let automation = automation()?;
    let list = OPTIONS_LISTS
        .iter()
        .find_map(|name| part(&automation, id, name).ok())
        .ok_or_else(Error::empty)?;
    let items = below(&automation, &list)?;
    Ok(items
        .iter()
        .filter_map(|i| unsafe { i.GetCurrentPatternAs(UIA_SelectionItemPatternId) }.ok())
        .collect())
}

/// Whether `element` is a password field of the window `id`.
fn is_password_field(
    automation: &IUIAutomation,
    element: IUIAutomationElement,
    id: usize,
) -> WinResult<bool> {
    unsafe {
        if !element.CurrentIsPassword()?.as_bool() {
            return Ok(false);
        }
        let parents = automation.ControlViewWalker()?;
        let mut chain = iter::successors(Some(element), |e| parents.GetParentElement(e).ok());
        Ok(chain.any(|e| {
            e.CurrentNativeWindowHandle()
                .map_or(false, |hwnd| hwnd.0 as usize == id)
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::{
        super::window_service::tests::{connect, enter_hidden_desktop, sent, wait, Received},
        *,
    };
    use crate::platform::windows::wide_string;
    use std::{
        cell::{Cell, RefCell},
        io::Write,
        ptr,
        sync::mpsc,
        time::Instant,
    };
    use winapi::{
        shared::{
            minwindef::{LPARAM, LRESULT, UINT, WPARAM},
            windef::HWND as RawHwnd,
        },
        um::{
            dwmapi::{DwmSetWindowAttribute, DWMWA_CLOAK},
            processthreadsapi::GetCurrentThreadId,
            winuser::*,
        },
    };
    use windows::{
        core::HSTRING,
        Win32::UI::Accessibility::{
            AutomationId_Property_GUID, CAccPropServices, IAccPropServices,
        },
    };

    /// A pause of a made-up box that does not come.
    const NEVER: u32 = u32::MAX;

    /// A sign-in option of a made-up box: after how many pauses its password field has the
    /// keyboard focus, if it has one, and whether it is an option of Windows Hello.
    type Choice = (Option<u32>, bool);
    const FINGERPRINT: Choice = (None, true);
    const PIN: Choice = (Some(0), true);
    const PASSWORD: Choice = (Some(0), false);

    /// A made-up box "Windows Security", and the steps that were taken in it.
    #[derive(Default)]
    struct MadeUp {
        locked: Cell<bool>,
        open: Cell<bool>,
        /// Another id is another box in the place of this one.
        id: Cell<usize>,
        /// From which pause on the box is in front of all other windows, and after how many pauses
        /// it is there when it is brought to the front.
        front: Cell<u32>,
        front_after: u32,
        /// Whether the box has a link to its sign-in options, and after how many pauses they are
        /// listed then.
        link: Option<u32>,
        options: Vec<Choice>,
        /// Whether the box puts its list away when an option is selected.
        puts_away: bool,
        /// What happens by itself, and after how many steps.
        happens: Option<(usize, fn(&MadeUp))>,
        pauses: Cell<u32>,
        /// From which pause on the options are listed, and a password field has the focus.
        listed: Cell<Option<u32>>,
        focused: Cell<Option<u32>>,
        /// Whether the chosen option is the password of an account, none of Windows Hello.
        account: Cell<bool>,
        steps: RefCell<Vec<String>>,
    }

    impl MadeUp {
        /// An open box in front of all other windows, with a link to these options.
        fn with(options: &[Choice]) -> Self {
            Self {
                open: Cell::new(true),
                link: Some(0),
                options: options.to_vec(),
                ..Default::default()
            }
        }

        /// Whether the box `id` is there: it is open, and no other one has taken its place.
        fn is_there(&self, id: usize) -> bool {
            self.open.get() && self.id.get() == id
        }

        fn has_come(&self, from: &Cell<Option<u32>>) -> bool {
            from.get().map_or(false, |at| self.pauses.get() >= at)
        }

        fn step(&self, step: String) {
            self.steps.borrow_mut().push(step);
            match self.happens {
                Some((after, event)) if self.steps.borrow().len() == after => event(self),
                _ => {}
            }
        }
    }

    impl Desktop for MadeUp {
        fn locked(&self) -> bool {
            self.locked.get()
        }

        fn sign_in_box(&self) -> Option<usize> {
            self.open.get().then_some(self.id.get())
        }

        fn in_front(&self, id: usize) -> bool {
            self.is_there(id) && self.pauses.get() >= self.front.get()
        }

        fn bring_to_front(&self, id: usize) {
            assert!(self.is_there(id));
            let front = self.pauses.get().saturating_add(self.front_after);
            self.front.set(front);
            self.step("front".to_owned());
        }

        fn password_focused(&self, id: usize) -> bool {
            assert!(self.in_front(id), "another program is asked for its focus");
            self.has_come(&self.focused)
        }

        fn hello_chosen(&self, id: usize) -> bool {
            assert!(self.is_there(id));
            !self.account.get()
        }

        fn options(&self, id: usize) -> usize {
            if self.is_there(id) && self.has_come(&self.listed) {
                self.options.len()
            } else {
                0
            }
        }

        fn show_options(&self, id: usize) {
            let Some(pauses) = self.link.filter(|_| self.is_there(id)) else {
                return;
            };
            self.listed.set(Some(self.pauses.get() + pauses));
            self.step("link".to_owned());
        }

        fn select_option(&self, id: usize, index: usize) -> bool {
            if index >= self.options(id) {
                return false;
            }
            let (pauses, hello) = self.options[index];
            self.focused.set(pauses.map(|p| self.pauses.get() + p));
            self.account.set(!hello);
            if self.puts_away {
                self.listed.set(None);
            }
            self.step(format!("option {index}"));
            true
        }

        fn pause(&self) {
            self.pauses.set(self.pauses.get() + 1);
        }
    }

    fn prompt(kind: Kind, pin_ready: bool) -> SignInPrompt {
        SignInPrompt {
            kind: kind.into(),
            pin_ready,
            ..Default::default()
        }
    }

    /// What a look can find: the kind of the prompt, and whether the PIN is ready.
    type Found = (Kind, bool);
    const NO_PROMPT: Found = (Kind::None, false);
    const LOCK_SCREEN: Found = (Kind::SignIn, false);
    const BOX: Found = (Kind::Security, false);
    const BOX_READY: Found = (Kind::Security, true);

    /// The reports that every connection gets at a change, in this order.
    fn told(reports: &[Found]) -> Vec<misc::Union> {
        reports
            .iter()
            .map(|&(kind, pin_ready)| misc::Union::SignInPrompt(prompt(kind, pin_ready)))
            .collect()
    }

    /// The report that answers a request.
    fn answered(kind: Kind, pin_ready: bool) -> Vec<misc::Union> {
        vec![misc::Union::SignInPrompt(SignInPrompt {
            answer: true,
            ..prompt(kind, pin_ready)
        })]
    }

    /// The service without its thread, and two connections.
    struct Scene {
        first: Received,
        second: Received,
        sp: GenericService,
        watch: Watch,
        desktop: MadeUp,
    }

    impl Scene {
        /// The scene before the first look.
        fn new(desktop: MadeUp) -> Self {
            let sp = EmptyExtraFieldService::new(NAME.to_owned(), true).sp;
            Self {
                first: connect(&sp, 1),
                second: connect(&sp, 2),
                sp,
                watch: Default::default(),
                desktop,
            }
        }

        /// The scene after the first look, which has told both connections how things are.
        fn over(desktop: MadeUp) -> Self {
            let mut scene = Self::new(desktop);
            scene.pass(&[]);
            scene
        }

        /// One look of the service, with these requests. Returns what each connection is sent.
        fn pass(&mut self, requests: &[i32]) -> [Vec<misc::Union>; 2] {
            self.watch
                .pass(&self.sp, requests.to_vec(), &self.desktop)
                .unwrap();
            [sent(&mut self.first), sent(&mut self.second)]
        }

        fn steps(&self) -> Vec<String> {
            self.desktop.steps.borrow().clone()
        }
    }

    #[test]
    fn the_kind_follows_from_what_windows_shows() {
        let cases = [
            ("nothing", (false, false, false), (Kind::None, false)),
            ("the box", (false, true, false), (Kind::Security, false)),
            (
                "the box with the focus on its password field",
                (false, true, true),
                (Kind::Security, true),
            ),
            (
                "the lock screen",
                (true, false, false),
                (Kind::SignIn, false),
            ),
            (
                "the lock screen over the box",
                (true, true, true),
                (Kind::SignIn, false),
            ),
        ];
        for (name, (locked, open, focused), (kind, pin_ready)) in cases {
            let desktop = MadeUp {
                locked: Cell::new(locked),
                open: Cell::new(open),
                focused: Cell::new(focused.then_some(0)),
                ..Default::default()
            };
            assert_eq!(look(&desktop).0, prompt(kind, pin_ready), "{name}");
        }
    }

    #[test]
    fn the_pin_is_ready_only_with_the_focus_in_the_field_of_windows_hello() {
        let cases: [(&str, fn(&MadeUp), bool); 4] = [
            ("its field has the focus", |_| {}, true),
            (
                "no password field has the focus",
                |d| d.focused.set(None),
                false,
            ),
            (
                "the field is for the password of an account",
                |d| d.account.set(true),
                false,
            ),
            (
                "the box is behind another window",
                |d| d.front.set(NEVER),
                false,
            ),
        ];
        for (name, change, pin_ready) in cases {
            let desktop = MadeUp {
                open: Cell::new(true),
                focused: Cell::new(Some(0)),
                ..Default::default()
            };
            change(&desktop);
            let expected = prompt(Kind::Security, pin_ready);
            assert_eq!(look(&desktop).0, expected, "{name}");
        }
    }

    #[test]
    fn a_change_is_told_once_to_every_connection() {
        let mut scene = Scene::over(MadeUp::default());
        let nothing = [vec![], vec![]];
        assert_eq!(scene.pass(&[]), nothing, "nothing has changed");
        let steps: [(&str, fn(&MadeUp), &[Found]); 10] = [
            ("a box opens", |d| d.open.set(true), &[BOX]),
            (
                "its PIN can be typed",
                |d| d.focused.set(Some(0)),
                &[BOX_READY],
            ),
            (
                "another box takes its place, and its PIN can be typed too",
                |d| d.id.set(1),
                &[NO_PROMPT, BOX_READY],
            ),
            (
                "the PC is locked",
                |d| d.locked.set(true),
                &[NO_PROMPT, LOCK_SCREEN],
            ),
            (
                "the PC is unlocked",
                |d| d.locked.set(false),
                &[NO_PROMPT, BOX_READY],
            ),
            (
                "the field for the PIN loses the focus",
                |d| d.focused.set(None),
                &[BOX],
            ),
            (
                "another box takes its place",
                |d| d.id.set(2),
                &[NO_PROMPT, BOX],
            ),
            ("the box closes", |d| d.open.set(false), &[NO_PROMPT]),
            (
                "the PC is locked without a box",
                |d| d.locked.set(true),
                &[LOCK_SCREEN],
            ),
            (
                "it is unlocked again",
                |d| d.locked.set(false),
                &[NO_PROMPT],
            ),
        ];
        for (name, change, reports) in steps {
            change(&scene.desktop);
            let expected = [told(reports), told(reports)];
            assert_eq!(scene.pass(&[]), expected, "{name}");
            assert_eq!(scene.pass(&[]), nothing, "after: {name}");
        }
    }

    #[test]
    fn the_first_look_tells_only_the_prompt_that_is_there() {
        let box_is_open = MadeUp::with(&[PIN]);
        let locked = MadeUp {
            locked: Cell::new(true),
            ..Default::default()
        };
        for (desktop, report) in [(box_is_open, BOX), (locked, LOCK_SCREEN)] {
            let expected = [told(&[report]), told(&[report])];
            assert_eq!(Scene::new(desktop).pass(&[]), expected);
        }
    }

    #[test]
    fn a_later_connection_is_told_once_how_things_are() {
        let mut scene = Scene::over(MadeUp::default());
        let mut third = connect(&scene.sp, 3);
        assert_eq!(scene.pass(&[]), [vec![], vec![]]);
        assert_eq!(sent(&mut third), told(&[NO_PROMPT]), "no prompt");

        let mut fourth = connect(&scene.sp, 4);
        scene.desktop.open.set(true);
        scene.pass(&[]);
        for connection in [&mut third, &mut fourth] {
            assert_eq!(sent(connection), told(&[BOX]), "at a change");
        }

        // A box that the connection was never told does not end for it.
        let mut fifth = connect(&scene.sp, 5);
        scene.desktop.id.set(1);
        scene.pass(&[]);
        assert_eq!(sent(&mut fourth), told(&[NO_PROMPT, BOX]), "another box");
        assert_eq!(sent(&mut fifth), told(&[BOX]), "another box");
    }

    #[test]
    fn a_request_tries_the_options_until_the_pin_can_be_typed() {
        let last = MadeUp::with(&[FINGERPRINT, PIN]);
        let first = MadeUp::with(&[PIN, FINGERPRINT]);
        let none = MadeUp::with(&[FINGERPRINT, FINGERPRINT]);
        let listed = MadeUp {
            listed: Cell::new(Some(0)),
            ..MadeUp::with(&[FINGERPRINT, PIN])
        };
        let puts_away = MadeUp {
            puts_away: true,
            ..MadeUp::with(&[FINGERPRINT, PIN])
        };
        let slow = MadeUp {
            link: Some(STEP_LOOKS - 1),
            ..MadeUp::with(&[(Some(STEP_LOOKS - 1), true)])
        };
        let too_slow = MadeUp::with(&[(Some(STEP_LOOKS + 1), true), FINGERPRINT]);
        let with_account = MadeUp::with(&[PASSWORD, FINGERPRINT, PIN]);
        let only_account = MadeUp {
            link: None,
            focused: Cell::new(Some(0)),
            account: Cell::new(true),
            ..MadeUp::with(&[])
        };
        let without_link = MadeUp {
            link: None,
            ..MadeUp::with(&[PIN])
        };
        let closes_at_link = MadeUp {
            happens: Some((1, |d| d.open.set(false))),
            ..MadeUp::with(&[PIN])
        };
        let closes_at_option = MadeUp {
            happens: Some((2, |d| d.open.set(false))),
            ..MadeUp::with(&[FINGERPRINT, PIN])
        };
        let ready = prompt(Kind::Security, true);
        let not_ready = prompt(Kind::Security, false);
        let closed = prompt(Kind::None, false);
        let both_options = ["link", "option 0", "option 1"];
        let cases: [(&str, MadeUp, &[&str], &SignInPrompt); 12] = [
            ("the PIN is the last option", last, &both_options, &ready),
            (
                "the PIN is the first one",
                first,
                &["link", "option 0"],
                &ready,
            ),
            ("there is no PIN", none, &both_options, &not_ready),
            (
                "the options are listed already",
                listed,
                &["option 0", "option 1"],
                &ready,
            ),
            (
                "the list is put away after each option",
                puts_away,
                &["link", "option 0", "link", "option 1"],
                &ready,
            ),
            ("the box is slow", slow, &["link", "option 0"], &ready),
            (
                "the field comes after the longest wait",
                too_slow,
                &both_options,
                &not_ready,
            ),
            (
                "the password of an account is one of the options",
                with_account,
                &["link", "option 0", "option 1", "option 2"],
                &ready,
            ),
            (
                "the box is only for the password of an account",
                only_account,
                &[],
                &not_ready,
            ),
            ("the box has no link", without_link, &[], &not_ready),
            (
                "the box closes at the link",
                closes_at_link,
                &["link"],
                &closed,
            ),
            (
                "the box closes at an option",
                closes_at_option,
                &["link", "option 0"],
                &closed,
            ),
        ];
        for (name, desktop, steps, expected) in cases {
            open_pin_entry(&desktop);
            assert_eq!(*desktop.steps.borrow(), steps, "{name}");
            assert_eq!(look(&desktop).0, *expected, "{name}");
        }
    }

    #[test]
    fn a_request_first_brings_a_box_behind_other_windows_to_the_front() {
        let behind = |front_after, options: &[Choice]| MadeUp {
            front: Cell::new(NEVER),
            front_after,
            ..MadeUp::with(options)
        };
        let with_options = behind(0, &[FINGERPRINT, PIN]);
        let in_front = MadeUp::with(&[FINGERPRINT, PIN]);
        let slow_at_its_pin = MadeUp {
            listed: Cell::new(Some(0)),
            focused: Cell::new(Some(0)),
            ..behind(STEP_LOOKS - 1, &[FINGERPRINT, PIN])
        };
        let only_pin = MadeUp {
            link: None,
            focused: Cell::new(Some(0)),
            ..behind(0, &[])
        };
        let refused = behind(NEVER, &[FINGERPRINT, PIN]);
        let closes = MadeUp {
            happens: Some((1, |d| d.open.set(false))),
            ..behind(0, &[PIN])
        };
        let ready = prompt(Kind::Security, true);
        let not_ready = prompt(Kind::Security, false);
        let closed = prompt(Kind::None, false);
        let all_steps = ["front", "link", "option 0", "option 1"];
        let cases: [(&str, MadeUp, &[&str], &SignInPrompt); 6] = [
            ("the box has options", with_options, &all_steps, &ready),
            (
                "the box is in front already",
                in_front,
                &all_steps[1..],
                &ready,
            ),
            (
                "the box is slow, and its PIN is chosen already",
                slow_at_its_pin,
                &["front"],
                &ready,
            ),
            ("the box has only a PIN", only_pin, &["front"], &ready),
            ("Windows refuses", refused, &all_steps, &not_ready),
            ("the box closes", closes, &["front"], &closed),
        ];
        for (name, desktop, steps, expected) in cases {
            open_pin_entry(&desktop);
            assert_eq!(*desktop.steps.borrow(), steps, "{name}");
            assert_eq!(look(&desktop).0, *expected, "{name}");
        }
    }

    #[test]
    fn a_request_is_answered_to_the_connection_that_asked() {
        let mut scene = Scene::over(MadeUp::with(&[FINGERPRINT, PIN]));
        let change = told(&[BOX_READY]);
        let answer = answered(Kind::Security, true);
        let change_and_answer = [change.clone(), answer.clone()].concat();
        assert_eq!(scene.pass(&[2]), [change, change_and_answer]);
        assert_eq!(scene.pass(&[]), [vec![], vec![]], "the next look");

        let steps = scene.steps();
        assert_eq!(scene.pass(&[1]), [answer.clone(), vec![]], "nothing to do");
        assert_eq!(scene.pass(&[2, 1]), [answer.clone(), answer], "both ask");
        assert_eq!(scene.steps(), steps);
    }

    #[test]
    fn what_happens_during_a_request_is_told_before_its_answer() {
        let during = |event: fn(&MadeUp)| MadeUp {
            happens: Some((2, event)),
            ..MadeUp::with(&[FINGERPRINT, PIN])
        };
        let cases: [(&str, MadeUp, &[Found], Found); 6] = [
            (
                "the box comes to its field for the PIN",
                MadeUp::with(&[FINGERPRINT, PIN]),
                &[BOX_READY],
                BOX_READY,
            ),
            ("the box has no PIN", MadeUp::with(&[FINGERPRINT]), &[], BOX),
            (
                "the box closes",
                during(|d| d.open.set(false)),
                &[NO_PROMPT],
                NO_PROMPT,
            ),
            (
                "another box takes its place",
                during(|d| d.id.set(1)),
                &[NO_PROMPT, BOX],
                BOX,
            ),
            (
                "another box takes its place, and its PIN can be typed",
                during(|d| {
                    d.id.set(1);
                    d.focused.set(Some(0));
                }),
                &[NO_PROMPT, BOX_READY],
                BOX_READY,
            ),
            (
                "the PC is locked",
                during(|d| d.locked.set(true)),
                &[NO_PROMPT, LOCK_SCREEN],
                LOCK_SCREEN,
            ),
        ];
        for (name, desktop, changes, (kind, pin_ready)) in cases {
            let mut scene = Scene::over(desktop);
            let first = [told(changes), answered(kind, pin_ready)].concat();
            assert_eq!(scene.pass(&[1]), [first, told(changes)], "{name}");
            assert_eq!(scene.pass(&[]), [vec![], vec![]], "{name}: the next look");
        }
    }

    #[test]
    fn what_changes_after_a_request_is_told_at_the_next_look() {
        let comes_to_its_pin = MadeUp::with(&[FINGERPRINT, PIN]);
        let closes = MadeUp {
            happens: Some((1, |d| d.open.set(false))),
            ..MadeUp::with(&[PIN])
        };
        let cases: [(&str, MadeUp, fn(&MadeUp)); 2] = [
            (
                "the field for the PIN loses the focus again",
                comes_to_its_pin,
                |d| d.focused.set(None),
            ),
            (
                "another box opens after the first has closed",
                closes,
                |d| {
                    d.id.set(1);
                    d.open.set(true);
                },
            ),
        ];
        for (name, desktop, change) in cases {
            let mut scene = Scene::over(desktop);
            scene.pass(&[1]);
            change(&scene.desktop);
            let expected = [told(&[BOX]), told(&[BOX])];
            assert_eq!(scene.pass(&[]), expected, "{name}");
        }
    }

    #[test]
    fn a_request_changes_nothing_where_no_box_waits_for_a_pin() {
        let changes: [(&str, fn(&MadeUp), Kind, bool); 4] = [
            ("no prompt", |d| d.open.set(false), Kind::None, false),
            ("locked", |d| d.locked.set(true), Kind::SignIn, false),
            (
                "locked without a box",
                |d| {
                    d.locked.set(true);
                    d.open.set(false);
                },
                Kind::SignIn,
                false,
            ),
            (
                "the PIN can be typed already",
                |d| {
                    d.front.set(0);
                    d.focused.set(Some(0));
                },
                Kind::Security,
                true,
            ),
        ];
        for (name, change, kind, pin_ready) in changes {
            let desktop = MadeUp {
                front: Cell::new(NEVER),
                ..MadeUp::with(&[FINGERPRINT, PIN])
            };
            change(&desktop);
            let mut scene = Scene::over(desktop);
            let [first, second] = scene.pass(&[1]);
            assert_eq!(first, answered(kind, pin_ready), "{name}");
            assert_eq!(second, [], "{name}");
            assert_eq!(scene.steps(), [""; 0], "{name}");
        }
    }

    #[test]
    fn a_connection_that_has_ended_gets_nothing_done() {
        let mut scene = Scene::over(MadeUp::with(&[FINGERPRINT, PIN]));
        scene.sp.on_unsubscribe(1);
        assert_eq!(scene.pass(&[1]), [vec![], vec![]]);
        assert_eq!(scene.steps(), [""; 0]);
    }

    /// Does nothing when a real box is open just now: that one is its user's.
    #[test]
    fn the_running_service_answers_only_who_may_use_the_keyboard() {
        if Win32.sign_in_box().is_some() {
            return;
        }
        request(1, false);
        request(2, true);
        request(2, true);
        let sp = new();
        let (mut first, mut second) = (connect(&sp, 1), connect(&sp, 2));
        let answers = |received: &mut Received| {
            sent(received)
                .iter()
                .filter(|m| matches!(m, misc::Union::SignInPrompt(p) if p.answer))
                .count()
        };
        let mut to_second = 0;
        for _ in 0..100 {
            to_second += answers(&mut second);
            if to_second > 0 {
                break;
            }
            thread::sleep(Duration::from_millis(50));
        }
        sp.join();
        to_second += answers(&mut second);
        assert_eq!((answers(&mut first), to_second), (0, 1));
    }

    #[test]
    fn the_thread_of_the_service_has_the_desktop_of_the_user_and_ui_automation() {
        let mut watch = Watch::default();
        for round in ["the first connection", "another one after the last"] {
            enter_hidden_desktop("RustDesk sign-in desktop test");
            assert!(top_level_windows().is_empty(), "{round}");
            service::Reset::init(&mut watch);
            assert!(!top_level_windows().is_empty(), "{round}");
            let root = automation().and_then(|a| unsafe { a.GetRootElement() });
            assert!(root.is_ok(), "{round}");
            service::Reset::reset(&mut watch);
        }
    }

    /// The parts of the window that stands for the box.
    const LINK: i32 = 1;
    const LIST: i32 = 2;
    const FIELD: i32 = 3;
    const HELLO: i32 = 4;

    unsafe extern "system" fn act(
        hwnd: RawHwnd,
        msg: UINT,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        match msg {
            // The link was followed: the list takes its place.
            WM_COMMAND if wparam == LINK as WPARAM => {
                ShowWindow(GetDlgItem(hwnd, LINK), SW_HIDE);
                ShowWindow(GetDlgItem(hwnd, LIST), SW_SHOW);
            }
            WM_DESTROY => PostQuitMessage(0),
            _ => {}
        }
        DefWindowProcW(hwnd, msg, wparam, lparam)
    }

    /// Opens a window of the class of the box, in a thread of its own on the desktop of this one. It
    /// is built out of standard controls: the link, the list with two options, the password field,
    /// which has the focus of that thread, and the text of Windows Hello, which is not shown yet.
    fn open_box() -> (RawHwnd, thread::JoinHandle<()>) {
        let desktop = unsafe { GetThreadDesktop(GetCurrentThreadId()) } as usize;
        let (tx, rx) = mpsc::channel();
        let thread = thread::spawn(move || unsafe {
            SetThreadDesktop(desktop as _);
            let class = wide_string("Credential Dialog Xaml Host");
            let mut info: WNDCLASSW = mem::zeroed();
            info.lpfnWndProc = Some(act);
            info.lpszClassName = class.as_ptr();
            RegisterClassW(&info);
            let add = |class: &[u16], style, parent, id: i32, top| {
                CreateWindowExW(
                    0,
                    class.as_ptr(),
                    ptr::null(),
                    style,
                    0,
                    top,
                    300,
                    300,
                    parent,
                    id as usize as _,
                    ptr::null_mut(),
                    ptr::null_mut(),
                )
            };
            let hwnd = add(
                &class,
                WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                ptr::null_mut(),
                0,
                0,
            );
            let part =
                |class, style, id| add(&wide_string(class), WS_CHILD | style, hwnd, id, 50 * id);
            part("BUTTON", WS_VISIBLE, LINK);
            let list = part("LISTBOX", 0, LIST);
            for option in ["Fingerprint", "PIN"] {
                SendMessageW(list, LB_ADDSTRING, 0, wide_string(option).as_ptr() as _);
            }
            SetFocus(part("EDIT", WS_VISIBLE | ES_PASSWORD, FIELD));
            part("STATIC", 0, HELLO);
            tx.send(hwnd as usize).unwrap();
            let mut msg: MSG = mem::zeroed();
            while GetMessageW(&mut msg, ptr::null_mut(), 0, 0) > 0 {
                DispatchMessageW(&msg);
            }
        });
        (rx.recv().unwrap() as _, thread)
    }

    /// Takes some six seconds: before UI Automation acts on a part, it tries for a time to give the
    /// window the focus, which a desktop that is not shown does not have.
    #[test]
    fn a_window_built_like_the_box_is_found_and_steered() {
        enter_hidden_desktop("RustDesk sign-in prompt test");
        unsafe {
            CoInitializeEx(None, COINIT_MULTITHREADED).unwrap();
            let (hwnd, thread) = open_box();
            let id = hwnd as usize;

            let own_program = get_process_executable_path(std::process::id()).unwrap();
            let other = CreateWindowExW(
                0,
                wide_string("STATIC").as_ptr(),
                ptr::null(),
                WS_POPUP | WS_VISIBLE,
                0,
                0,
                100,
                100,
                ptr::null_mut(),
                ptr::null_mut(),
                ptr::null_mut(),
                ptr::null_mut(),
            );
            assert_eq!(top_level_windows()[0], other);
            assert_eq!(
                box_of(&own_program),
                Some(id),
                "behind a window of another class"
            );
            DestroyWindow(other);
            let program = box_program().unwrap();
            assert!(program.is_file(), "{program:?}");
            assert_eq!(box_of(&program), None, "the window of another program");
            let cloak = |cloaked: i32| {
                let size = mem::size_of::<i32>() as _;
                DwmSetWindowAttribute(hwnd, DWMWA_CLOAK, &cloaked as *const i32 as _, size);
            };
            cloak(1);
            assert_eq!(box_of(&own_program), None, "cloaked");
            cloak(0);
            ShowWindow(hwnd, SW_HIDE);
            assert_eq!(box_of(&own_program), None, "hidden");
            ShowWindow(hwnd, SW_SHOW);
            assert_eq!(box_of(&own_program), Some(id), "shown again");

            let names: IAccPropServices =
                CoCreateInstance(&CAccPropServices, None, CLSCTX_INPROC_SERVER).unwrap();
            let give_id = |part, name: &str| {
                names
                    .SetHwndPropStr(
                        HWND(GetDlgItem(hwnd, part) as _),
                        OBJID_CLIENT as _,
                        CHILDID_SELF as _,
                        AutomationId_Property_GUID,
                        &HSTRING::from(name),
                    )
                    .unwrap()
            };
            give_id(LINK, "ChooseAnotherOption");
            give_id(LIST, "CredentialsListV2");
            give_id(HELLO, "BioFeedbackText");
            let selected = || SendMessageW(GetDlgItem(hwnd, LIST), LB_GETCURSEL, 0, 0);
            assert_eq!(Win32.options(id), 0, "not listed yet");
            assert!(!Win32.select_option(id, 0), "not listed yet");
            Win32.show_options(id);
            wait("the options are listed", 5, || Win32.options(id) == 2);
            assert_eq!(selected(), LB_ERR as LRESULT);
            assert!(Win32.select_option(id, 1));
            wait("the second option is selected", 5, || selected() == 1);
            assert!(!Win32.select_option(id, 2), "no third option");
            for (name, options) in [("OtherList", 0), ("CredentialsList", 2)] {
                give_id(LIST, name);
                assert_eq!(Win32.options(id), options, "{name}");
            }

            let automation = automation().unwrap();
            let is_field = |part, window| {
                let part = automation.ElementFromHandle(HWND(GetDlgItem(hwnd, part) as _));
                is_password_field(&automation, part.unwrap(), window).unwrap()
            };
            assert!(is_field(FIELD, id));
            assert!(!is_field(FIELD, id + 1), "another window");
            assert!(!is_field(LIST, id), "not a password field");
            assert!(!Win32.hello_chosen(id), "the password of an account");
            ShowWindow(GetDlgItem(hwnd, HELLO), SW_SHOW);
            assert!(Win32.hello_chosen(id), "the PIN of Windows Hello");
            assert!(
                !Win32.pin_ready(id),
                "what is typed goes to another desktop"
            );

            PostMessageW(hwnd, WM_CLOSE, 0, 0);
            thread.join().unwrap();
            assert_eq!(box_of(&own_program), None, "closed");
            assert_eq!(Win32.options(id), 0, "closed");
            assert!(!Win32.select_option(id, 0), "closed");
            assert!(!Win32.hello_chosen(id), "closed");
        }
    }

    /// Needs a real box: a program that asks for Windows Hello opens one. Start the program within
    /// 20 seconds. Nothing is typed, and the box stays open.
    #[test]
    #[ignore = "steers the box \"Windows Security\" that another program opens"]
    fn sign_in_prompt_live() {
        let sp = new();
        let mut received = connect(&sp, 1);
        let mut wait_for = |step: &str, seconds, is_it: fn(&SignInPrompt) -> bool| {
            let start = Instant::now();
            while start.elapsed() < Duration::from_secs(seconds) {
                for message in sent(&mut received) {
                    match message {
                        misc::Union::SignInPrompt(prompt) if is_it(&prompt) => return prompt,
                        _ => {}
                    }
                }
                thread::sleep(Duration::from_millis(20));
            }
            panic!("{step}");
        };
        wait_for("no box", 20, |p| p.kind == Kind::Security.into());
        let start = Instant::now();
        request(1, true);
        let answer = wait_for("no answer", 30, |p| p.answer);
        let waited = start.elapsed();
        sp.join();
        unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) }.unwrap();
        let id = Win32.sign_in_box().unwrap_or_default();
        let link = automation().and_then(|a| part(&a, id, OPTIONS_LINK));
        let state = format!(
            "answered after {waited:?}, the box is open: {}, in front: {}, with its link: {}, \
             options listed: {}",
            id != 0,
            unsafe { GetForegroundWindow() } as usize == id,
            link.is_ok(),
            Win32.options(id),
        );
        // Not with a macro: the test harness shows what those print only when the test fails.
        writeln!(std::io::stderr(), "{state}").ok();
        assert_eq!(answer.kind, Kind::Security.into(), "{state}");
        assert!(answer.pin_ready, "{state}");
    }

    /// Needs a real box that asks for the password of an account and has the name filled in, so
    /// that the focus is on the password field. Show it within 20 seconds. Nothing is typed, and
    /// the box stays open.
    #[test]
    #[ignore = "asks for the PIN in the box \"Windows Security\" that another program opens"]
    fn sign_in_prompt_live_password_box() {
        let sp = new();
        let mut received = connect(&sp, 1);
        let mut wait_for = |step: &str, seconds, is_it: fn(&SignInPrompt) -> bool| {
            let start = Instant::now();
            while start.elapsed() < Duration::from_secs(seconds) {
                for message in sent(&mut received) {
                    match message {
                        misc::Union::SignInPrompt(prompt) if is_it(&prompt) => return prompt,
                        _ => {}
                    }
                }
                thread::sleep(Duration::from_millis(20));
            }
            panic!("{step}");
        };
        wait_for("no box", 20, |p| p.kind == Kind::Security.into());
        let id = Win32.sign_in_box().expect("the box has closed");
        let before = Win32.in_front(id);
        let start = Instant::now();
        request(1, true);
        let answer = wait_for("no answer", 30, |p| p.answer);
        let waited = start.elapsed();
        sp.join();
        unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) }.unwrap();
        let state = format!(
            "answered after {waited:?}, the box is in front: {}, before the request: {before}, \
             a password field of it has the focus: {}",
            Win32.in_front(id),
            Win32.password_focused(id),
        );
        // Not with a macro: the test harness shows what those print only when the test fails.
        writeln!(std::io::stderr(), "{state}").ok();
        assert_eq!(answer.kind, Kind::Security.into(), "{state}");
        assert!(!answer.pin_ready, "{state}");
    }
}
