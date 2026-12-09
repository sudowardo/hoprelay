#![cfg(windows)]

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use windows_sys::Win32::Foundation::{
    CloseHandle, GetLastError, ERROR_ALREADY_EXISTS, HANDLE, WAIT_OBJECT_0,
};
use windows_sys::Win32::System::Threading::{
    CreateEventW, CreateMutexW, OpenEventW, SetEvent, WaitForSingleObject, EVENT_MODIFY_STATE,
    INFINITE,
};

struct SendHandle(HANDLE);
unsafe impl Send for SendHandle {}

pub struct SingleInstance {
    mutex: HANDLE,
    wake_event: HANDLE,
    closing: Arc<AtomicBool>,
}

impl SingleInstance {
    pub fn acquire_default<F>(on_wake: F) -> Option<Self>
    where
        F: Fn() + Send + 'static,
    {
        let scope = std::env::var("HOPRELAY_HOME")
            .ok()
            .filter(|s| !s.is_empty());
        let suffix = match scope {
            Some(path) => format!("{:016x}", fnv1a_64(path.as_bytes())),
            None => "default".to_string(),
        };
        Self::acquire(&suffix, on_wake)
    }

    pub fn acquire<F>(scope: &str, on_wake: F) -> Option<Self>
    where
        F: Fn() + Send + 'static,
    {
        let mutex_name = to_wide(&format!("Local\\HopRelay-Instance-Mutex-{scope}"));
        let event_name = to_wide(&format!("Local\\HopRelay-Instance-Wake-{scope}"));

        unsafe {
            let mutex = CreateMutexW(std::ptr::null(), 0, mutex_name.as_ptr());
            if mutex.is_null() {
                return None;
            }
            if GetLastError() == ERROR_ALREADY_EXISTS {
                CloseHandle(mutex);
                let existing = OpenEventW(EVENT_MODIFY_STATE, 0, event_name.as_ptr());
                if !existing.is_null() {
                    SetEvent(existing);
                    CloseHandle(existing);
                }
                return None;
            }

            let wake_event = CreateEventW(std::ptr::null(), 0, 0, event_name.as_ptr());
            if wake_event.is_null() {
                CloseHandle(mutex);
                return None;
            }

            let closing = Arc::new(AtomicBool::new(false));
            let thread_closing = Arc::clone(&closing);
            let wait_handle = SendHandle(wake_event);
            std::thread::spawn(move || {
                let handle = wait_handle;
                loop {
                    let result = WaitForSingleObject(handle.0, INFINITE);
                    if thread_closing.load(Ordering::SeqCst) || result != WAIT_OBJECT_0 {
                        break;
                    }
                    on_wake();
                }
            });

            Some(Self {
                mutex,
                wake_event,
                closing,
            })
        }
    }
}

impl Drop for SingleInstance {
    fn drop(&mut self) {
        self.closing.store(true, Ordering::SeqCst);
        unsafe {
            SetEvent(self.wake_event);
            CloseHandle(self.wake_event);
            CloseHandle(self.mutex);
        }
    }
}

fn to_wide(value: &str) -> Vec<u16> {
    value.encode_utf16().chain(std::iter::once(0)).collect()
}

fn fnv1a_64(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in bytes {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    hash
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;
    use std::time::Duration;

    #[test]
    fn second_instance_returns_none_and_wakes_the_first() {
        let scope = format!(
            "test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        );
        let wakes = Arc::new(AtomicUsize::new(0));
        let wakes_clone = Arc::clone(&wakes);
        let first = SingleInstance::acquire(&scope, move || {
            wakes_clone.fetch_add(1, Ordering::SeqCst);
        })
        .expect("first instance must acquire lock");

        let second = SingleInstance::acquire(&scope, || {});
        assert!(second.is_none(), "second instance must not start");

        for _ in 0..40 {
            if wakes.load(Ordering::SeqCst) > 0 {
                break;
            }
            std::thread::sleep(Duration::from_millis(25));
        }
        assert_eq!(wakes.load(Ordering::SeqCst), 1);

        drop(first);
        let third = SingleInstance::acquire(&scope, || {});
        assert!(third.is_some(), "lock must be released after drop");
    }
}
