//! Checks the way to Apple's sign-in (anisette, then the sign-in itself) with an address that has no account: it must
//! fail with Apple's answer, not earlier. Usage: cargo run --example signin_check -- <storage folder>
use std::ffi::{CString, c_char, c_void};

extern "C" fn no_two_factor(_: *mut c_void, _: *const c_char) -> *mut c_char { std::ptr::null_mut() }
extern "C" fn no_revoke(_: *mut c_void, _: *const c_char) -> *mut c_char { std::ptr::null_mut() }

fn main() {
    let dir = std::env::args().nth(1).expect("storage folder");
    let s = |v: &str| CString::new(v).unwrap();
    let (email, pw, team, m, p, st, keep, url) =
        (s("nobody@ounce-nx.invalid"), s("x"), s(""), s("Ounce"), s("p"), s(&dir), s("[]"), s(""));
    let mut out = std::ptr::null_mut();
    let mut len = 0usize;
    let mut err: *mut c_char = std::ptr::null_mut();
    let code = ounce_account::ounce_account_certificate(
        email.as_ptr(), pw.as_ptr(), team.as_ptr(), m.as_ptr(), p.as_ptr(), st.as_ptr(), keep.as_ptr(), url.as_ptr(),
        no_two_factor, no_revoke, std::ptr::null_mut(), &mut out, &mut len, &mut err,
    );
    let msg = if err.is_null() { String::new() } else { unsafe { std::ffi::CStr::from_ptr(err) }.to_string_lossy().into_owned() };
    println!("code {code}: {msg}");
}
