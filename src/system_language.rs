pub fn interface_language() -> usize {
    match preferred_language()
        .as_deref()
        .unwrap_or_default()
        .trim()
        .split(['-', '_', '.', '@'])
        .next()
        .unwrap_or_default()
        .to_ascii_lowercase()
        .as_str()
    {
        "ru" => 1,
        "uk" => 2,
        _ => 0,
    }
}

#[cfg(target_os = "macos")]
fn preferred_language() -> Option<String> {
    use std::ffi::{CStr, c_char, c_void};

    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFLocaleCopyPreferredLanguages() -> *const c_void;
        fn CFArrayGetCount(array: *const c_void) -> isize;
        fn CFArrayGetValueAtIndex(array: *const c_void, index: isize) -> *const c_void;
        fn CFStringGetCString(
            string: *const c_void,
            buffer: *mut c_char,
            capacity: isize,
            encoding: u32,
        ) -> bool;
        fn CFRelease(value: *const c_void);
    }

    // Core Foundation owns the string until the copied array is released.
    unsafe {
        let languages = CFLocaleCopyPreferredLanguages();
        if languages.is_null() {
            return None;
        }
        let mut buffer = [0 as c_char; 128];
        let copied = CFArrayGetCount(languages) > 0
            && CFStringGetCString(
                CFArrayGetValueAtIndex(languages, 0),
                buffer.as_mut_ptr(),
                buffer.len() as isize,
                0x0800_0100, // kCFStringEncodingUTF8
            );
        CFRelease(languages);
        copied.then(|| {
            CStr::from_ptr(buffer.as_ptr())
                .to_string_lossy()
                .into_owned()
        })
    }
}

#[cfg(target_os = "windows")]
fn preferred_language() -> Option<String> {
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetUserDefaultUILanguage() -> u16;
    }

    // The low ten bits identify the primary language, independent of region.
    match unsafe { GetUserDefaultUILanguage() } & 0x03ff {
        0x19 => Some("ru".into()),
        0x22 => Some("uk".into()),
        _ => None,
    }
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
fn preferred_language() -> Option<String> {
    let locale = ["LC_ALL", "LC_MESSAGES", "LANG"]
        .into_iter()
        .find_map(|name| std::env::var(name).ok().filter(|value| !value.is_empty()));
    if locale
        .as_deref()
        .is_some_and(|value| value == "C" || value == "POSIX")
    {
        return locale;
    }
    std::env::var("LANGUAGE")
        .ok()
        .and_then(|list| {
            list.split(':')
                .find(|item| !item.trim().is_empty())
                .map(str::to_owned)
        })
        .or(locale)
}
