//! Ounce's account: signs in with the person's Apple ID (the one Ounce was installed with) and gets the development
//! certificate of its team, as a PKCS#12 archive, for LiveContainer to sign games with. Apple's sign-in, the anisette
//! data it requires and the developer services are isideload's (MIT).
//!
//! One C function, called on a thread of its own (it blocks); the person's answers come from callbacks:
//! - two-factor: gets the state as JSON (TwoFactorCallbackParams), returns the answer as JSON
//!   (TwoFactorCallbackResponse, e.g. {"SubmitCode":"123456"}), or NULL to stop;
//! - too many certificates: gets the team's certificates as JSON, returns the serial numbers to revoke as JSON, or
//!   NULL to stop. The certificates Ounce itself is signed with are never offered (`keep`).
//! Strings returned by the callbacks are malloc'ed; this library frees them.

use isideload::{
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::{certificates::DevelopmentCertificate, developer_session::DeveloperSession, teams::TeamsApi},
    sideload::{builder::MaxCertsBehavior, cert_identity::CertificateIdentity},
    util::{callbacks::MaxCertsCallbackBox, fs_storage::FsStorage},
};
use std::ffi::{CStr, CString, c_char, c_void};
use std::path::PathBuf;
use std::sync::Arc;

pub type TwoFactorFn = extern "C" fn(ctx: *mut c_void, params_json: *const c_char) -> *mut c_char;
pub type RevokeFn = extern "C" fn(ctx: *mut c_void, certs_json: *const c_char) -> *mut c_char;

#[derive(Clone, Copy)]
struct Ctx(*mut c_void);
unsafe impl Send for Ctx {}
unsafe impl Sync for Ctx {}

unsafe extern "C" {
    fn free(p: *mut c_void);
}

fn take_string(p: *mut c_char) -> Option<String> {
    if p.is_null() {
        return None;
    }
    let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
    unsafe { free(p as *mut c_void) };
    Some(s)
}

fn arg(p: *const c_char) -> String {
    if p.is_null() { String::new() } else { unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned() }
}

fn normal_serial(s: &str) -> String {
    s.trim_start_matches('0').to_ascii_uppercase()
}

/// The innermost cause of a report ("● Auth error -20970: Your account information was entered incorrectly."), the
/// line the person can act on; the whole report goes to the log.
fn reason(report: String) -> String {
    eprintln!("[ounce-account] {report}");
    report
        .lines()
        .filter_map(|l| l.trim_start().strip_prefix("● "))
        .last()
        .map(str::to_string)
        .unwrap_or(report)
}

fn set_error(out: *mut *mut c_char, msg: String) {
    let msg = reason(msg);
    if !out.is_null() {
        unsafe { *out = CString::new(msg.replace('\0', " ")).unwrap_or_default().into_raw() };
    }
}

/// Frees a string this library returned (an error).
#[unsafe(no_mangle)]
pub extern "C" fn ounce_account_free_string(p: *mut c_char) {
    if !p.is_null() {
        drop(unsafe { CString::from_raw(p) });
    }
}

/// Frees the archive `ounce_account_certificate` returned.
#[unsafe(no_mangle)]
pub extern "C" fn ounce_account_free_data(p: *mut u8, len: usize) {
    if !p.is_null() {
        drop(unsafe { Vec::from_raw_parts(p, len, len) });
    }
}

/// Signs in and returns the team's certificate with its private key as PKCS#12, protected by `p12_password`.
/// `storage`: a folder for the private key and the anisette state (kept between calls: the same certificate is
/// found again). `team`: the team ID Ounce is signed by. `keep`: JSON array of serial numbers never to revoke.
/// Returns 0 and the archive in `out`/`out_len`, or not 0 and a message in `err` (free it).
#[unsafe(no_mangle)]
pub extern "C" fn ounce_account_certificate(
    email: *const c_char,
    password: *const c_char,
    team: *const c_char,
    machine_name: *const c_char,
    p12_password: *const c_char,
    storage: *const c_char,
    keep: *const c_char,
    anisette_url: *const c_char,
    two_factor: TwoFactorFn,
    revoke: RevokeFn,
    ctx: *mut c_void,
    out: *mut *mut u8,
    out_len: *mut usize,
    err: *mut *mut c_char,
) -> i32 {
    let (email, password, team, machine, p12_password, storage, keep, anisette_url) = (
        arg(email), arg(password), arg(team), arg(machine_name), arg(p12_password), arg(storage), arg(keep), arg(anisette_url),
    );
    let keep: Vec<String> = serde_json::from_str::<Vec<String>>(&keep).unwrap_or_default().iter().map(|s| normal_serial(s)).collect();
    let ctx = Ctx(ctx);
    #[allow(deprecated)] // (the provider isideload's rustls is built with)
    let _ = rustls::crypto::ring::default_provider().install_default();
    let _ = isideload::init();
    let rt = match tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build() {
        Ok(rt) => rt,
        Err(e) => {
            set_error(err, format!("{e}"));
            return 1;
        }
    };
    let result = rt.block_on(async move {
        let dir = PathBuf::from(&storage);
        let provider = isideload::anisette::remote_v3::RemoteV3AnisetteProvider::new(
            if anisette_url.is_empty() { isideload::anisette::remote_v3::DEFAULT_ANISETTE_V3_URL } else { &anisette_url },
            Box::new(FsStorage::new(dir.join("anisette"))),
            "0".to_string(),
        )
        .map_err(|e| format!("{e}"))?;
        let two_factor_ctx = ctx;
        let mut account: AppleAccount = AppleAccount::builder(&email)
            .anisette_provider(provider)
            .login(&password, move |params: TwoFactorCallbackParams| {
                let c = two_factor_ctx;
                async move {
                    let json = serde_json::to_string(&params).unwrap_or_default();
                    let answer = tokio::task::spawn_blocking(move || {
                        let c = c;
                        let j = CString::new(json).unwrap_or_default();
                        take_string(two_factor(c.0, j.as_ptr()))
                    })
                    .await
                    .ok()
                    .flatten();
                    match answer.and_then(|a| serde_json::from_str::<TwoFactorCallbackResponse>(&a).ok()) {
                        Some(r) => Ok(r),
                        None => Ok(TwoFactorCallbackResponse::Abort),
                    }
                }
            })
            .await
            .map_err(|e| format!("{e}"))?;
        let mut session = DeveloperSession::from_account(&mut account).await.map_err(|e| format!("{e}"))?;
        let teams = session.list_teams().await.map_err(|e| format!("{e}"))?;
        let team = teams
            .into_iter()
            .find(|t| team.is_empty() || t.team_id == team)
            .ok_or_else(|| format!("no team {team} for this Apple ID"))?;
        let keep = Arc::new(keep);
        let revoke_ctx = ctx;
        let prompt: MaxCertsCallbackBox = Box::new(move |certs: Vec<DevelopmentCertificate>| {
            let keep = keep.clone();
            let c = revoke_ctx;
            Box::pin(async move {
                let offered: Vec<serde_json::Value> = certs
                    .iter()
                    .filter(|x| x.serial_number.as_deref().map(|s| !keep.contains(&normal_serial(s))).unwrap_or(false))
                    .map(|x| {
                        serde_json::json!({
                            "serial": x.serial_number, "name": x.name, "machine": x.machine_name,
                            "expires": x.expiration_date.map(|d| format!("{d:?}")),
                        })
                    })
                    .collect();
                let json = serde_json::to_string(&offered).unwrap_or_default();
                let answer = tokio::task::spawn_blocking(move || {
                    let c = c;
                    let j = CString::new(json).unwrap_or_default();
                    take_string(revoke(c.0, j.as_ptr()))
                })
                .await
                .ok()
                .flatten();
                let chosen: Option<Vec<String>> = answer.and_then(|a| serde_json::from_str(&a).ok());
                // Only what was offered: never one of Ounce's own
                Ok(chosen.map(|v| v.into_iter().filter(|s| !keep.contains(&normal_serial(s))).collect()))
            }) as _
        });
        let store = FsStorage::new(dir.join("identity"));
        let identity = CertificateIdentity::retrieve(&machine, &email, &mut session, &team, &store, &MaxCertsBehavior::Prompt(prompt))
            .await
            .map_err(|e| format!("{e}"))?;
        identity.as_p12(&p12_password).await.map_err(|e| format!("{e}"))
    });
    match result {
        Ok(p12) => {
            let mut b = p12.into_boxed_slice();
            unsafe {
                *out_len = b.len();
                *out = b.as_mut_ptr();
            }
            std::mem::forget(b);
            0
        }
        Err(e) => {
            set_error(err, e);
            1
        }
    }
}
