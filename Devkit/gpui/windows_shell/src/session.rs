use std::{
    cell::RefCell,
    mem::offset_of,
    rc::Rc,
    sync::{OnceLock, mpsc},
    thread::{self, JoinHandle},
};
use windows::{
    Win32::{
        Foundation::{ERROR_CLASS_ALREADY_EXISTS, GetLastError, HANDLE, HWND, LPARAM, LRESULT, WPARAM},
        System::{
            Power::{
                HPOWERNOTIFY, POWERBROADCAST_SETTING, RegisterPowerSettingNotification,
                UnregisterPowerSettingNotification,
            },
            RemoteDesktop::{
                NOTIFY_FOR_THIS_SESSION, WTSRegisterSessionNotification,
                WTSUnRegisterSessionNotification,
            },
            SystemServices::{GUID_CONSOLE_DISPLAY_STATE, GUID_MONITOR_POWER_ON},
        },
        UI::WindowsAndMessaging::{
            CreateWindowExW, DEVICE_NOTIFY_WINDOW_HANDLE, DefWindowProcW, DestroyWindow,
            DispatchMessageW, GetMessageW, IsWindow, MSG, PBT_APMRESUMEAUTOMATIC,
            PBT_APMRESUMESUSPEND, PBT_APMSUSPEND, PBT_POWERSETTINGCHANGE, PM_REMOVE,
            PeekMessageW, PostMessageW, PostQuitMessage, RegisterClassW, WINDOW_STYLE, WM_CLOSE,
            WM_DESTROY, WM_POWERBROADCAST, WM_WTSSESSION_CHANGE, WNDCLASSW, WS_EX_NOACTIVATE,
            WS_EX_TOOLWINDOW, WTS_CONSOLE_CONNECT, WTS_CONSOLE_DISCONNECT, WTS_REMOTE_CONNECT,
            WTS_REMOTE_DISCONNECT, WTS_SESSION_LOCK, WTS_SESSION_UNLOCK,
        },
    },
    core::{GUID, PCWSTR, w},
};

const WATCH_CLASS: PCWSTR = w!("LoomSessionWatch");

static CLASS_REGISTERED: OnceLock<bool> = OnceLock::new();

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SessionEvent {
    PowerBroadcast(u32),
    DisplayPower(u32),
    SessionChange(u32),
}

thread_local! {
    static ON_EVENT: RefCell<Option<Rc<dyn Fn(SessionEvent)>>> = const { RefCell::new(None) };
}

struct ClearHandler;

impl Drop for ClearHandler {
    fn drop(&mut self) {
        ON_EVENT.with(|slot| *slot.borrow_mut() = None);
    }
}

struct Registration {
    hwnd: HWND,
    power: Option<HPOWERNOTIFY>,
    wts: bool,
}

impl Drop for Registration {
    fn drop(&mut self) {
        if self.wts {
            let _ = unsafe { WTSUnRegisterSessionNotification(self.hwnd) };
        }
        if let Some(power) = self.power {
            let _ = unsafe { UnregisterPowerSettingNotification(power) };
        }
    }
}

pub fn decode_power_setting(guid: GUID, data: &[u8]) -> Option<SessionEvent> {
    if guid != GUID_CONSOLE_DISPLAY_STATE && guid != GUID_MONITOR_POWER_ON {
        return None;
    }
    let bytes: [u8; 4] = data.get(..4)?.try_into().ok()?;
    let state = u32::from_le_bytes(bytes);
    (state <= 2).then_some(SessionEvent::DisplayPower(state))
}

pub fn decode_power_broadcast(
    wparam: usize,
    setting: Option<(GUID, &[u8])>,
) -> Option<SessionEvent> {
    let code = u32::try_from(wparam).ok()?;
    match code {
        PBT_APMSUSPEND | PBT_APMRESUMESUSPEND | PBT_APMRESUMEAUTOMATIC => {
            Some(SessionEvent::PowerBroadcast(code))
        }
        PBT_POWERSETTINGCHANGE => setting.and_then(|(guid, data)| decode_power_setting(guid, data)),
        _ => None,
    }
}

pub fn decode_session_change(wparam: usize) -> Option<SessionEvent> {
    let code = u32::try_from(wparam).ok()?;
    match code {
        WTS_CONSOLE_CONNECT
        | WTS_CONSOLE_DISCONNECT
        | WTS_REMOTE_CONNECT
        | WTS_REMOTE_DISCONNECT
        | WTS_SESSION_LOCK
        | WTS_SESSION_UNLOCK => Some(SessionEvent::SessionChange(code)),
        _ => None,
    }
}

unsafe fn power_setting_from_lparam(lparam: LPARAM) -> Option<(GUID, [u8; 4])> {
    if lparam.0 == 0 {
        return None;
    }
    let ptr = lparam.0 as *const u8;
    let header = unsafe { (ptr as *const POWERBROADCAST_SETTING).read_unaligned() };
    if (header.DataLength as usize) < size_of::<u32>() {
        return None;
    }
    let mut data = [0u8; 4];
    unsafe {
        std::ptr::copy_nonoverlapping(
            ptr.add(offset_of!(POWERBROADCAST_SETTING, Data)),
            data.as_mut_ptr(),
            data.len(),
        );
    }
    Some((header.PowerSetting, data))
}

fn dispatch_event(event: SessionEvent) {
    let handler = ON_EVENT.with(|slot| slot.borrow().clone());
    if let Some(handler) = handler {
        handler(event);
    }
}

fn ensure_watch_class() -> bool {
    *CLASS_REGISTERED.get_or_init(|| {
        let class = WNDCLASSW {
            lpfnWndProc: Some(watch_wndproc),
            lpszClassName: WATCH_CLASS,
            ..Default::default()
        };
        let atom = unsafe { RegisterClassW(&class) };
        atom != 0 || unsafe { GetLastError() } == ERROR_CLASS_ALREADY_EXISTS
    })
}

unsafe extern "system" fn watch_wndproc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match msg {
        WM_WTSSESSION_CHANGE => {
            if let Some(event) = decode_session_change(wparam.0) {
                dispatch_event(event);
            }
            LRESULT(0)
        }
        WM_POWERBROADCAST => {
            let setting = if wparam.0 == PBT_POWERSETTINGCHANGE as usize {
                unsafe { power_setting_from_lparam(lparam) }
            } else {
                None
            };
            let decoded = decode_power_broadcast(
                wparam.0,
                setting.as_ref().map(|(guid, data)| (*guid, data.as_slice())),
            );
            if let Some(event) = decoded {
                dispatch_event(event);
            }
            LRESULT(1)
        }
        WM_CLOSE => {
            let _ = unsafe { DestroyWindow(hwnd) };
            LRESULT(0)
        }
        WM_DESTROY => {
            unsafe { PostQuitMessage(0) };
            LRESULT(0)
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) },
    }
}

pub struct SessionWatch {
    hwnd: usize,
    thread: Option<JoinHandle<()>>,
}

impl SessionWatch {
    pub fn start(on_event: impl Fn(SessionEvent) + Send + 'static) -> Option<Self> {
        if !ensure_watch_class() {
            return None;
        }
        let (ready, started) = mpsc::channel();
        let thread = thread::Builder::new()
            .name("loom-session".into())
            .spawn(move || {
                let Ok(hwnd) = (unsafe {
                    CreateWindowExW(
                        WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                        WATCH_CLASS,
                        PCWSTR::null(),
                        WINDOW_STYLE::default(),
                        0,
                        0,
                        0,
                        0,
                        None,
                        None,
                        None,
                        None,
                    )
                }) else {
                    let _ = ready.send(0);
                    return;
                };
                ON_EVENT.with(|slot| *slot.borrow_mut() = Some(Rc::new(on_event)));
                let _clear = ClearHandler;
                let power = unsafe {
                    RegisterPowerSettingNotification(
                        HANDLE(hwnd.0),
                        &GUID_CONSOLE_DISPLAY_STATE,
                        DEVICE_NOTIFY_WINDOW_HANDLE,
                    )
                    .or_else(|_| {
                        RegisterPowerSettingNotification(
                            HANDLE(hwnd.0),
                            &GUID_MONITOR_POWER_ON,
                            DEVICE_NOTIFY_WINDOW_HANDLE,
                        )
                    })
                    .ok()
                };
                let wts =
                    unsafe { WTSRegisterSessionNotification(hwnd, NOTIFY_FOR_THIS_SESSION) }
                        .is_ok();
                let _registration = Registration { hwnd, power, wts };
                if _registration.power.is_none() && !_registration.wts {
                    let _ = unsafe { DestroyWindow(hwnd) };
                    let _ = ready.send(0);
                    return;
                }
                let mut message = MSG::default();
                while unsafe { PeekMessageW(&mut message, Some(hwnd), 0, 0, PM_REMOVE) }.as_bool() {
                    unsafe { DispatchMessageW(&message) };
                }
                if ready.send(hwnd.0 as usize).is_err() {
                    let _ = unsafe { DestroyWindow(hwnd) };
                    return;
                }
                while unsafe { GetMessageW(&mut message, None, 0, 0) }.0 > 0 {
                    unsafe { DispatchMessageW(&message) };
                }
                if unsafe { IsWindow(Some(hwnd)) }.as_bool() {
                    let _ = unsafe { DestroyWindow(hwnd) };
                }
            })
            .ok()?;
        match started.recv().ok() {
            Some(hwnd) if hwnd != 0 => Some(Self {
                hwnd,
                thread: Some(thread),
            }),
            _ => {
                let _ = thread.join();
                None
            }
        }
    }

    #[cfg(test)]
    pub fn hwnd(&self) -> HWND {
        HWND(self.hwnd as _)
    }
}

impl Drop for SessionWatch {
    fn drop(&mut self) {
        let hwnd = HWND(self.hwnd as _);
        let _ = unsafe { PostMessageW(Some(hwnd), WM_CLOSE, WPARAM(0), LPARAM(0)) };
        if let Some(thread) = self.thread.take()
            && thread.thread().id() != thread::current().id()
        {
            let _ = thread.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use windows::Win32::UI::WindowsAndMessaging::{
        PBT_APMPOWERSTATUSCHANGE, SendMessageW, WTS_SESSION_LOGOFF, WTS_SESSION_LOGON,
    };

    #[repr(C)]
    struct PowerSettingMessage {
        power_setting: GUID,
        data_length: u32,
        data: [u8; 4],
    }

    #[test]
    fn power_and_session_messages_decode_all_supported_events() {
        assert_eq!(
            decode_power_broadcast(PBT_APMSUSPEND as usize, None),
            Some(SessionEvent::PowerBroadcast(PBT_APMSUSPEND))
        );
        assert_eq!(
            decode_power_broadcast(PBT_APMRESUMESUSPEND as usize, None),
            Some(SessionEvent::PowerBroadcast(PBT_APMRESUMESUSPEND))
        );
        assert_eq!(
            decode_power_broadcast(PBT_APMRESUMEAUTOMATIC as usize, None),
            Some(SessionEvent::PowerBroadcast(PBT_APMRESUMEAUTOMATIC))
        );
        assert_eq!(
            decode_power_broadcast(PBT_APMPOWERSTATUSCHANGE as usize, None),
            None
        );

        for guid in [GUID_CONSOLE_DISPLAY_STATE, GUID_MONITOR_POWER_ON] {
            for state in 0u32..=2 {
                let bytes = state.to_le_bytes();
                assert_eq!(
                    decode_power_broadcast(
                        PBT_POWERSETTINGCHANGE as usize,
                        Some((guid, bytes.as_slice()))
                    ),
                    Some(SessionEvent::DisplayPower(state))
                );
            }
            assert_eq!(
                decode_power_setting(guid, &3u32.to_le_bytes()),
                None
            );
            assert_eq!(decode_power_setting(guid, &[0, 0, 0]), None);
        }
        assert_eq!(
            decode_power_setting(GUID::zeroed(), &1u32.to_le_bytes()),
            None
        );
        assert_eq!(decode_power_broadcast(PBT_POWERSETTINGCHANGE as usize, None), None);

        for code in [
            WTS_CONSOLE_CONNECT,
            WTS_CONSOLE_DISCONNECT,
            WTS_REMOTE_CONNECT,
            WTS_REMOTE_DISCONNECT,
            WTS_SESSION_LOCK,
            WTS_SESSION_UNLOCK,
        ] {
            assert_eq!(
                decode_session_change(code as usize),
                Some(SessionEvent::SessionChange(code))
            );
        }
        assert_eq!(decode_session_change(WTS_SESSION_LOGON as usize), None);
        assert_eq!(decode_session_change(WTS_SESSION_LOGOFF as usize), None);
    }

    #[test]
    fn live_watch_window_delivers_wts_and_power_setting_messages() {
        let received = Arc::new(Mutex::new(Vec::new()));
        let sink = received.clone();
        let watch = SessionWatch::start(move |event| {
            sink.lock().unwrap().push(event);
        })
        .expect("start session watch");

        received.lock().unwrap().clear();
        let hwnd = watch.hwnd();

        let send = |msg, w, l| unsafe {
            let _ = SendMessageW(hwnd, msg, Some(WPARAM(w)), Some(LPARAM(l)));
        };

        send(WM_WTSSESSION_CHANGE, WTS_SESSION_LOCK as usize, 1);
        send(WM_WTSSESSION_CHANGE, WTS_SESSION_UNLOCK as usize, 1);
        send(WM_WTSSESSION_CHANGE, WTS_REMOTE_DISCONNECT as usize, 1);
        send(WM_WTSSESSION_CHANGE, WTS_REMOTE_CONNECT as usize, 1);
        send(WM_WTSSESSION_CHANGE, WTS_CONSOLE_DISCONNECT as usize, 1);
        send(WM_WTSSESSION_CHANGE, WTS_CONSOLE_CONNECT as usize, 1);
        send(WM_WTSSESSION_CHANGE, WTS_SESSION_LOGON as usize, 1);

        send(WM_POWERBROADCAST, PBT_APMSUSPEND as usize, 0);
        send(WM_POWERBROADCAST, PBT_APMRESUMESUSPEND as usize, 0);

        let display_off = PowerSettingMessage {
            power_setting: GUID_CONSOLE_DISPLAY_STATE,
            data_length: 4,
            data: 0u32.to_le_bytes(),
        };
        let display_on = PowerSettingMessage {
            power_setting: GUID_CONSOLE_DISPLAY_STATE,
            data_length: 4,
            data: 1u32.to_le_bytes(),
        };
        let monitor_off = PowerSettingMessage {
            power_setting: GUID_MONITOR_POWER_ON,
            data_length: 4,
            data: 0u32.to_le_bytes(),
        };
        let ignored = PowerSettingMessage {
            power_setting: GUID::zeroed(),
            data_length: 4,
            data: 0u32.to_le_bytes(),
        };
        let short = PowerSettingMessage {
            power_setting: GUID_CONSOLE_DISPLAY_STATE,
            data_length: 2,
            data: 0u32.to_le_bytes(),
        };

        send(WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE as usize, (&display_off as *const PowerSettingMessage) as isize);
        send(WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE as usize, (&display_on as *const PowerSettingMessage) as isize);
        send(WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE as usize, (&monitor_off as *const PowerSettingMessage) as isize);
        send(WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE as usize, (&ignored as *const PowerSettingMessage) as isize);
        send(WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE as usize, (&short as *const PowerSettingMessage) as isize);
        send(WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE as usize, 0);

        let events = received.lock().unwrap().clone();
        drop(watch);
        assert!(!unsafe { IsWindow(Some(hwnd)) }.as_bool());
        let expected_non_display = [
            SessionEvent::SessionChange(WTS_SESSION_LOCK),
            SessionEvent::SessionChange(WTS_SESSION_UNLOCK),
            SessionEvent::SessionChange(WTS_REMOTE_DISCONNECT),
            SessionEvent::SessionChange(WTS_REMOTE_CONNECT),
            SessionEvent::SessionChange(WTS_CONSOLE_DISCONNECT),
            SessionEvent::SessionChange(WTS_CONSOLE_CONNECT),
            SessionEvent::PowerBroadcast(PBT_APMSUSPEND),
            SessionEvent::PowerBroadcast(PBT_APMRESUMESUSPEND),
        ];
        let non_display: Vec<_> = events
            .iter()
            .copied()
            .filter(|event| !matches!(event, SessionEvent::DisplayPower(_)))
            .collect();
        assert_eq!(non_display, expected_non_display);
        let display: Vec<_> = events
            .iter()
            .copied()
            .filter_map(|event| match event {
                SessionEvent::DisplayPower(state) => Some(state),
                _ => None,
            })
            .collect();
        let expected_display = [0u32, 1, 0];
        let matches_display = display == expected_display
            || (display.len() == expected_display.len() + 1
                && (0..display.len()).any(|skip| {
                    display[skip] <= 2
                        && display[..skip]
                            .iter()
                            .chain(&display[skip + 1..])
                            .copied()
                            .eq(expected_display)
                }));
        assert!(matches_display, "unexpected display events: {display:?}");
    }
}
