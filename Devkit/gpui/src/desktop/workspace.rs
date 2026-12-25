use super::dialogs::emit;
use gpui::App;
use loom_win32_shell::session::{SessionEvent, SessionWatch};
use safer_ffi::prelude::*;
use std::{
    collections::HashMap,
    sync::{
        Mutex, MutexGuard, PoisonError,
        mpsc::{self, RecvTimeoutError},
    },
    thread,
    time::Duration,
};
use winsafe::{CoInitializeEx, SHELLEXECUTEINFO, ShellExecuteEx, co};

pub(super) const PATIENCE: Duration = Duration::from_secs(1);

const EVENT_POWER: u32 = 0;
const EVENT_DISPLAY: u32 = 1;
const EVENT_SESSION: u32 = 2;
const PBT_APMSUSPEND: u32 = 0x0004;
const PBT_APMRESUMESUSPEND: u32 = 0x0007;

type SessionCallback = extern "C" fn(u32, u32);

static SESSION_CALLBACK: Mutex<Option<SessionCallback>> = Mutex::new(None);
static SESSION_WATCH: Mutex<Option<SessionWatch>> = Mutex::new(None);

fn lock<T>(mutex: &'static Mutex<T>) -> MutexGuard<'static, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn emit_session(kind: u32, value: u32) {
    let callback = *lock(&SESSION_CALLBACK);
    if let Some(callback) = callback {
        callback(kind, value);
    }
}

fn forward_session_event(event: SessionEvent) {
    match event {
        SessionEvent::PowerBroadcast(code) => emit_session(EVENT_POWER, code),
        SessionEvent::DisplayPower(state) => emit_session(EVENT_DISPLAY, state),
        SessionEvent::SessionChange(code) => emit_session(EVENT_SESSION, code),
    }
}

pub(super) fn lines(paths: &str) -> Vec<String> {
    paths.split('\n').filter(|path| !path.is_empty()).map(str::to_owned).collect()
}

pub(super) fn worker(work: impl FnOnce() + Send + 'static) -> bool {
    let run = || {
        let _apartment = CoInitializeEx(co::COINIT::APARTMENTTHREADED | co::COINIT::DISABLE_OLE1DDE);
        work();
    };
    thread::Builder::new().name("loom-shell".into()).spawn(run).is_ok()
}

fn opens(open: impl FnOnce() -> bool + Send + 'static) -> bool {
    let (send, opened) = mpsc::channel();
    worker(move || _ = send.send(open())) && opened.recv_timeout(PATIENCE).unwrap_or_else(|error| error == RecvTimeoutError::Timeout)
}

fn open_file(path: &str) -> bool {
    let path = path.to_owned();
    opens(move || loom_win32_shell::open(&path).is_ok())
}

fn recycle(paths: &[String]) -> (Vec<String>, bool) {
    let mut seen = HashMap::new();
    let moved: Vec<_> = paths.iter().filter_map(|path| seen.entry(path).or_insert_with(|| loom_win32_shell::recycle(path).ok()).clone()).collect();
    let all = moved.len() == paths.len();
    (moved, all)
}

pub fn watch(cx: &mut App) {
    let report = |code| move |_: &mut App| {
        emit_session(EVENT_POWER, code);
    };
    cx.on_system_sleep(report(PBT_APMSUSPEND)).detach();
    cx.on_system_wake(report(PBT_APMRESUMESUSPEND)).detach();
}

#[ffi_export]
pub fn loom_workspace_observe(event: extern "C" fn(u32, u32)) -> bool {
    let mut watch = lock(&SESSION_WATCH);
    *lock(&SESSION_CALLBACK) = Some(event);
    if watch.is_none() {
        *watch = SessionWatch::start(forward_session_event);
    }
    watch.is_some()
}

#[ffi_export]
pub fn loom_workspace_stop() {
    *lock(&SESSION_CALLBACK) = None;
    let previous = lock(&SESSION_WATCH).take();
    drop(previous);
}

#[ffi_export]
pub fn loom_workspace_reveal(folder: char_p::Ref<'_>, paths: char_p::Ref<'_>) -> bool {
    let (folder, paths) = (folder.to_str().to_owned(), lines(paths.to_str()));
    worker(move || _ = loom_win32_shell::reveal(&folder, &paths))
}

#[ffi_export]
pub fn loom_workspace_open(path: char_p::Ref<'_>) -> bool {
    open_file(path.to_str())
}

#[ffi_export]
pub fn loom_workspace_visit(link: char_p::Ref<'_>, program: char_p::Ref<'_>) -> bool {
    let (link, program) = (link.to_str().to_owned(), program.to_str().to_owned());
    let waits = program.is_empty();
    let open = move || {
        let mask = co::SEE_MASK::FLAG_NO_UI | co::SEE_MASK::NOASYNC;
        let class = Some(program.as_str()).filter(|program| !program.is_empty());
        ShellExecuteEx(&SHELLEXECUTEINFO { mask, file: &link, class, show: co::SW::SHOWNORMAL, ..Default::default() }).is_ok()
    };
    if waits { opens(open) } else { worker(move || _ = open()) }
}

#[ffi_export]
pub fn loom_workspace_program(scheme: char_p::Ref<'_>, found: extern "C" fn(char_p::Raw)) {
    if let Some(program) = loom_win32_shell::program(scheme.to_str()).and_then(|program| char_p::Box::try_from(program).ok()) {
        found(program.as_ref().into());
    }
}

#[ffi_export]
pub fn loom_workspace_recycle(id: u32, paths: char_p::Ref<'_>, event: extern "C" fn(u32, u32, char_p::Raw)) -> bool {
    let paths = lines(paths.to_str());
    worker(move || {
        let (moved, all) = recycle(&paths);
        for path in &moved {
            emit(event, id, 0, path);
        }
        emit(event, id, if all { 1 } else { 2 }, "");
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{env, fs, os::windows::fs::OpenOptionsExt, path::Path, process};

    fn file(name: &str) -> String {
        let path = env::temp_dir().join(format!("loom-{}-{name}", process::id()));
        fs::write(&path, name).unwrap();
        path.to_str().unwrap().to_owned()
    }

    fn moved(files: Vec<String>) -> (Vec<String>, bool) {
        let (send, moved) = mpsc::channel();
        assert!(worker(move || send.send(recycle(&files)).unwrap()));
        moved.recv().unwrap()
    }

    fn purge(path: &str) {
        fs::remove_file(path).unwrap();
        let (folder, name) = path.rsplit_once('\\').unwrap();
        fs::remove_file(format!(r"{folder}\{}", name.replacen("$R", "$I", 1))).unwrap();
    }

    #[test]
    fn recycled_files_leave_their_folder_and_keep_their_contents() {
        let files = [file("one #1.txt"), file("два.txt")];
        let (moved, all) = moved([files.clone(), files.clone()].concat());
        assert!(all);
        assert_eq!(moved[..2], moved[2..]);
        for (from, to) in files.iter().zip(&moved) {
            assert!(!Path::new(from).exists());
            assert!(to.to_uppercase().contains(r"\$RECYCLE.BIN\") && from.ends_with(&fs::read_to_string(to).unwrap()));
            purge(to);
        }
    }

    #[test]
    fn a_file_that_cannot_move_is_reported_and_the_others_still_move() {
        let (busy, free) = (file("busy.txt"), file("free.txt"));
        let open = fs::OpenOptions::new().read(true).share_mode(0).open(&busy).unwrap();
        let (moved, all) = moved(vec![format!("{busy}.missing"), busy.clone(), free.clone()]);
        drop(open);
        assert!(!all);
        assert_eq!(moved.len(), 1);
        assert!(Path::new(&busy).exists() && !Path::new(&free).exists());
        fs::remove_file(busy).unwrap();
        purge(&moved[0]);
    }

    #[test]
    fn a_name_with_a_trailing_dot_does_not_recycle_its_neighbour() {
        let plain = file("dotted");
        let dotted = format!("{plain}.");
        fs::write(format!(r"\\?\{dotted}"), "dot").unwrap();
        assert_eq!(moved(vec![dotted.clone()]), (vec![], false));
        assert!(Path::new(&plain).exists());
        fs::remove_file(format!(r"\\?\{dotted}")).unwrap();
        fs::remove_file(plain).unwrap();
    }

    #[test]
    fn a_file_on_a_network_share_stays() {
        let local = file("shared.txt");
        let shared = format!(r"\\localhost\{}", local.replacen(':', "$", 1));
        if Path::new(&shared).exists() {
            assert_eq!(moved(vec![shared]), (vec![], false));
        }
        fs::remove_file(local).unwrap();
    }

    #[test]
    fn a_file_is_not_opened_as_a_folder() {
        let plain = file("plain.txt");
        let (send, shown) = mpsc::channel();
        let folder = plain.clone();
        assert!(worker(move || send.send(loom_win32_shell::reveal(&folder, &[])).unwrap()));
        assert!(!shown.recv().unwrap());
        fs::remove_file(plain).unwrap();
    }

    #[test]
    fn missing_files_do_not_open() {
        assert!(!open_file(r"C:\loom-missing\file.txt"));
    }

    #[test]
    fn web_links_have_a_program_and_unknown_schemes_have_none() {
        assert!(loom_win32_shell::program("https").is_some_and(|program| !program.is_empty() && program != "https"));
        assert_eq!(loom_win32_shell::program("loom-unknown"), None);
    }

    #[test]
    fn workspace_observer_forwards_session_and_power_events_until_stopped() {
        static EVENTS: Mutex<Vec<(u32, u32)>> = Mutex::new(Vec::new());

        extern "C" fn record(kind: u32, value: u32) {
            EVENTS.lock().unwrap().push((kind, value));
        }

        let _guard = crate::desktop::media::tests::exclusive();
        loom_workspace_stop();
        EVENTS.lock().unwrap().clear();
        assert!(loom_workspace_observe(record));
        EVENTS.lock().unwrap().clear();

        for event in [
            SessionEvent::SessionChange(0x7),
            SessionEvent::SessionChange(0x8),
            SessionEvent::SessionChange(0x4),
            SessionEvent::SessionChange(0x3),
            SessionEvent::PowerBroadcast(PBT_APMSUSPEND),
            SessionEvent::PowerBroadcast(PBT_APMRESUMESUSPEND),
            SessionEvent::DisplayPower(0),
            SessionEvent::DisplayPower(1),
        ] {
            forward_session_event(event);
        }

        loom_workspace_stop();
        assert!(lock(&SESSION_WATCH).is_none());
        forward_session_event(SessionEvent::SessionChange(0x7));

        let expected = [
            (EVENT_SESSION, 0x7),
            (EVENT_SESSION, 0x8),
            (EVENT_SESSION, 0x4),
            (EVENT_SESSION, 0x3),
            (EVENT_POWER, PBT_APMSUSPEND),
            (EVENT_POWER, PBT_APMRESUMESUSPEND),
            (EVENT_DISPLAY, 0),
            (EVENT_DISPLAY, 1),
        ];
        let seen = EVENTS.lock().unwrap().clone();
        let trimmed = if seen.len() == expected.len() + 1 && seen[0].0 == EVENT_DISPLAY {
            &seen[1..]
        } else {
            &seen[..]
        };
        assert_eq!(trimmed, expected);
    }
}
