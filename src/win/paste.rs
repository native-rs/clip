//! Paste into the previously focused standard edit control, never broadcast keys.
use std::mem::{size_of, zeroed};
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::ptr::null_mut;
use windows_sys::Win32::{
    Foundation::{FILETIME, HWND},
    Security::{
        GetSidSubAuthority, GetSidSubAuthorityCount, GetTokenInformation, TOKEN_MANDATORY_LABEL,
        TOKEN_QUERY, TokenIntegrityLevel,
    },
    System::{
        DataExchange::{GetClipboardOwner, GetClipboardSequenceNumber},
        Threading::{
            GetCurrentProcessId, GetProcessTimes, OpenProcess, OpenProcessToken,
            PROCESS_QUERY_LIMITED_INFORMATION,
        },
    },
    UI::{Input::KeyboardAndMouse::IsWindowEnabled, WindowsAndMessaging::*},
};

#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Target {
    top: HWND,
    control: HWND,
    thread: u32,
    pid: u32,
    created: u64,
    pub rich: bool,
}

impl Target {
    /// This is a conservative allowlist. Custom controls may react to Ctrl+V
    /// but ignore WM_PASTE. Leave those histories in the clipboard.
    pub fn capture(top: HWND) -> Option<Self> {
        unsafe {
            if top.is_null() || GetForegroundWindow() != top {
                return None;
            }
            let mut pid = 0;
            let thread = GetWindowThreadProcessId(top, &mut pid);
            if thread == 0 || pid == GetCurrentProcessId() {
                return None;
            }
            let control = focused_edit(top, thread, pid)?;
            let rich = edit_kind(control)?;
            Some(Self {
                top,
                control,
                thread,
                pid,
                created: normal_process(pid)?,
                rich,
            })
        }
    }

    pub fn paste(self, clipboard_owner: HWND, sequence: u32) {
        unsafe {
            if Self::capture(self.top) != Some(self)
                || GetClipboardOwner() != clipboard_owner
                || sequence != GetClipboardSequenceNumber()
            {
                return;
            }
            // No SendInput: a focus race cannot send keys to a different
            // application, and there is no privileged IPC/UIPI override.
            let mut result = 0;
            SendMessageTimeoutW(
                self.control,
                WM_PASTE,
                0,
                0,
                SMTO_ABORTIFHUNG | SMTO_BLOCK | SMTO_ERRORONEXIT,
                150,
                &mut result,
            );
        }
    }
}

fn focused_edit(top: HWND, thread: u32, pid: u32) -> Option<HWND> {
    unsafe {
        let mut info = GUITHREADINFO {
            cbSize: size_of::<GUITHREADINFO>() as u32,
            ..zeroed()
        };
        if GetGUIThreadInfo(thread, &mut info) == 0
            || info.hwndActive != top
            || info.flags
                & (GUI_INMENUMODE | GUI_INMOVESIZE | GUI_POPUPMENUMODE | GUI_SYSTEMMENUMODE)
                != 0
        {
            return None;
        }
        let edit = info.hwndFocus;
        let mut edit_pid = 0;
        if edit.is_null()
            || GetAncestor(edit, GA_ROOT) != top
            || GetWindowThreadProcessId(edit, &mut edit_pid) != thread
            || pid != edit_pid
            || IsWindowVisible(edit) == 0
            || IsWindowEnabled(edit) == 0
        {
            return None;
        }
        Some(edit)
    }
}

fn edit_kind(control: HWND) -> Option<bool> {
    unsafe {
        let style = GetWindowLongPtrW(control, GWL_STYLE);
        if style == 0 || style & (ES_PASSWORD | ES_READONLY) as isize != 0 {
            return None;
        }
        let mut name = [0u16; 64];
        let count = GetClassNameW(control, name.as_mut_ptr(), name.len() as i32);
        if count <= 0 {
            return None;
        }
        match String::from_utf16_lossy(&name[..count as usize])
            .to_ascii_lowercase()
            .as_str()
        {
            "edit" => Some(false),
            "richedit20w" | "richedit50w" | "richeditd2dpt" => Some(true),
            _ => None,
        }
    }
}

/// Reject elevated processes and fail closed when token inspection isn't
/// possible. Record creation time as well as PID to catch process reuse.
fn normal_process(pid: u32) -> Option<u64> {
    const MEDIUM: u32 = 0x2000;
    unsafe {
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if process.is_null() {
            return None;
        }
        let process = OwnedHandle::from_raw_handle(process);
        let mut token = null_mut();
        if OpenProcessToken(process.as_raw_handle(), TOKEN_QUERY, &mut token) == 0 {
            return None;
        }
        let token = OwnedHandle::from_raw_handle(token);
        let mut buffer = [0usize; 16]; // pointer-aligned label and SID
        let mut length = 0;
        if GetTokenInformation(
            token.as_raw_handle(),
            TokenIntegrityLevel,
            buffer.as_mut_ptr().cast(),
            size_of::<[usize; 16]>() as u32,
            &mut length,
        ) == 0
            || length < size_of::<TOKEN_MANDATORY_LABEL>() as u32
        {
            return None;
        }
        let sid = (*buffer.as_ptr().cast::<TOKEN_MANDATORY_LABEL>()).Label.Sid;
        if sid.is_null() {
            return None;
        }
        let count = *GetSidSubAuthorityCount(sid);
        if count == 0 || *GetSidSubAuthority(sid, u32::from(count - 1)) > MEDIUM {
            return None;
        }
        let (mut created, mut exit, mut kernel, mut user) = (
            FILETIME::default(),
            FILETIME::default(),
            FILETIME::default(),
            FILETIME::default(),
        );
        if GetProcessTimes(
            process.as_raw_handle(),
            &mut created,
            &mut exit,
            &mut kernel,
            &mut user,
        ) == 0
        {
            return None;
        }
        Some(u64::from(created.dwHighDateTime) << 32 | u64::from(created.dwLowDateTime))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ptr::null;
    use windows_sys::w;

    #[test]
    fn only_standard_editable_non_password_controls_are_eligible() {
        for (class, flags, expected) in [
            (w!("Edit"), 0u32, Some(false)),
            (w!("Edit"), ES_PASSWORD as u32, None),
            (w!("Edit"), ES_READONLY as u32, None),
            (w!("Button"), 0u32, None),
        ] {
            // Hidden temporary controls: no clipboard use or foreground activation.
            unsafe {
                let hwnd = CreateWindowExW(
                    0,
                    class,
                    null(),
                    WS_POPUP | flags,
                    0,
                    0,
                    100,
                    25,
                    null_mut(),
                    null_mut(),
                    null_mut(),
                    null_mut(),
                );
                assert!(!hwnd.is_null());
                let kind = edit_kind(hwnd);
                DestroyWindow(hwnd);
                assert_eq!(kind, expected);
            }
        }
    }
}
