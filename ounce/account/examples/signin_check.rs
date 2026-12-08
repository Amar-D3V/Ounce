//! Checks the way to Apple's sign-in (anisette, then the sign-in itself) with an address that has no account: it must
//! fail with Apple's answer, not earlier. Usage: cargo run --example signin_check -- <storage folder>
use std::ffi::{CString, c_char, c_void};

extern "C" fn no_two_factor(_: *mut c_void, _: *const c_char) -> *mut c_char { std::ptr::null_mut() }
extern "C" fn no_revoke(_: *mut c_void, _: *const c_char) -> *mut c_char { std::ptr::null_mut() }

fn main() {
    let dir = std::env::args().nth(1).expect("storage folder");
    let req = serde_json::json!({
        "email": "nobody@ounce-nx.invalid", "password": "x", "storage": dir, "p12_password": "p", "profiles": ["dev.ounce-nx.app"],
    });
    let req = CString::new(req.to_string()).unwrap();
    let mut out: *mut c_char = std::ptr::null_mut();
    let mut err: *mut c_char = std::ptr::null_mut();
    let code = ounce_account::ounce_account_run(req.as_ptr(), no_two_factor, no_revoke, std::ptr::null_mut(), &mut out, &mut err);
    let msg = if err.is_null() { String::new() } else { unsafe { std::ffi::CStr::from_ptr(err) }.to_string_lossy().into_owned() };
    println!("code {code}: {msg}");
}
