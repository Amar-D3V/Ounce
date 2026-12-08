//! Ounce's account: signs in with the person's Apple ID (the one Ounce was installed with) and gets the development
//! certificate of its team, as a PKCS#12 archive, for LiveContainer to sign games with, and fresh provisioning
//! profiles for Ounce: iOS only runs code signed with a certificate that an installed profile lists, and a profile
//! expires after a week with a free account. Apple's sign-in, the anisette data it requires and the developer
//! services are isideload's (MIT); the profiles are installed on the iPhone itself through its lockdown services
//! (idevice, MIT), reached over a VPN to the device's own address with a pairing file, as SideStore does.
//!
//! `ounce_account_run` is called on a thread of its own (it blocks); the person's answers come from callbacks:
//! - two-factor: gets the state as JSON (TwoFactorCallbackParams), returns the answer as JSON
//!   (TwoFactorCallbackResponse, e.g. {"SubmitCode":"123456"}), or NULL to stop;
//! - too many certificates: gets the team's certificates as JSON, returns the serial numbers to revoke as JSON, or
//!   NULL to stop. The certificates Ounce itself is signed with are never offered (`keep`).
//! Strings returned by the callbacks are malloc'ed; this library frees them.

use base64::{Engine, engine::general_purpose::STANDARD as B64};
use isideload::{
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::{app_ids::AppIdsApi, certificates::DevelopmentCertificate, developer_session::DeveloperSession, teams::TeamsApi},
    sideload::{builder::MaxCertsBehavior, cert_identity::CertificateIdentity},
    util::{callbacks::MaxCertsCallbackBox, fs_storage::FsStorage},
};
use serde::Deserialize;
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

fn set_out(out: *mut *mut c_char, json: serde_json::Value) {
    if !out.is_null() {
        unsafe { *out = CString::new(json.to_string()).unwrap_or_default().into_raw() };
    }
}

fn runtime() -> Result<tokio::runtime::Runtime, String> {
    #[allow(deprecated)] // (the provider isideload's rustls is built with)
    let _ = rustls::crypto::ring::default_provider().install_default();
    tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().map_err(|e| format!("{e}"))
}

#[derive(Deserialize)]
struct Request {
    email: String,
    password: String,
    /// The team ID Ounce is signed by
    #[serde(default)]
    team: String,
    #[serde(default)]
    machine: String,
    /// A folder for the private key and the anisette state (kept between calls: the same certificate is found again)
    storage: String,
    /// Serial numbers never to revoke (the certificates Ounce itself is signed with)
    #[serde(default)]
    keep: Vec<String>,
    #[serde(default)]
    anisette_url: String,
    /// Set: get the certificate, as PKCS#12 protected by this password
    p12_password: Option<String>,
    /// Bundle IDs to get a fresh provisioning profile for
    #[serde(default)]
    profiles: Vec<String>,
}

/// Signs in, then gets what `request_json` asks for. Returns 0 and JSON in `out`
/// ({"p12": base64, "profiles": [{"bundle_id", "profile": base64}]}), or not 0 and a message in `err`; free both
/// with `ounce_account_free_string`.
#[unsafe(no_mangle)]
pub extern "C" fn ounce_account_run(
    request_json: *const c_char,
    two_factor: TwoFactorFn,
    revoke: RevokeFn,
    ctx: *mut c_void,
    out: *mut *mut c_char,
    err: *mut *mut c_char,
) -> i32 {
    let req: Request = match serde_json::from_str(&arg(request_json)) {
        Ok(r) => r,
        Err(e) => {
            set_error(err, format!("{e}"));
            return 1;
        }
    };
    let keep: Vec<String> = req.keep.iter().map(|s| normal_serial(s)).collect();
    let ctx = Ctx(ctx);
    let _ = isideload::init();
    let rt = match runtime() {
        Ok(rt) => rt,
        Err(e) => {
            set_error(err, e);
            return 1;
        }
    };
    let result = rt.block_on(async move {
        let dir = PathBuf::from(&req.storage);
        let provider = isideload::anisette::remote_v3::RemoteV3AnisetteProvider::new(
            if req.anisette_url.is_empty() { isideload::anisette::remote_v3::DEFAULT_ANISETTE_V3_URL } else { &req.anisette_url },
            Box::new(FsStorage::new(dir.join("anisette"))),
            "0".to_string(),
        )
        .map_err(|e| format!("{e}"))?;
        let two_factor_ctx = ctx;
        let mut account: AppleAccount = AppleAccount::builder(&req.email)
            .anisette_provider(provider)
            .login(&req.password, move |params: TwoFactorCallbackParams| {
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
            .find(|t| req.team.is_empty() || t.team_id == req.team)
            .ok_or_else(|| format!("no team {} for this Apple ID", req.team))?;
        let mut result = serde_json::Map::new();

        if let Some(p12_password) = &req.p12_password {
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
            let machine = if req.machine.is_empty() { "Ounce".to_string() } else { req.machine.clone() };
            let identity =
                CertificateIdentity::retrieve(&machine, &req.email, &mut session, &team, &store, &MaxCertsBehavior::Prompt(prompt))
                    .await
                    .map_err(|e| format!("{e}"))?;
            let p12 = identity.as_p12(p12_password).await.map_err(|e| format!("{e}"))?;
            result.insert("p12".into(), B64.encode(p12).into());
        }

        // After the certificate: a profile lists the team's certificates as they are when it is made
        if !req.profiles.is_empty() {
            let ids = session.list_app_ids(&team, None).await.map_err(|e| format!("{e}"))?;
            let mut profiles = Vec::new();
            for bundle_id in &req.profiles {
                let app_id = ids
                    .app_ids
                    .iter()
                    .find(|a| &a.identifier == bundle_id)
                    .ok_or_else(|| format!("no App ID {bundle_id} in team {}", team.team_id))?;
                let profile = session.download_team_provisioning_profile(&team, app_id, None).await.map_err(|e| format!("{e}"))?;
                profiles.push(serde_json::json!({
                    "bundle_id": bundle_id, "profile": B64.encode(profile.encoded_profile.as_ref() as &[u8]),
                }));
            }
            result.insert("profiles".into(), profiles.into());
        }
        Ok::<_, String>(serde_json::Value::Object(result))
    });
    match result {
        Ok(json) => {
            set_out(out, json);
            0
        }
        Err(e) => {
            set_error(err, e);
            1
        }
    }
}

#[derive(Deserialize)]
struct DeviceRequest {
    /// The pairing file (a plist, base64)
    pairing: String,
    /// The device's own address through the VPN
    host: String,
    /// Profiles to install (base64); empty: only checks the connection
    #[serde(default)]
    profiles: Vec<String>,
}

/// The application identifier, UUID and expiry inside a profile (a signed plist).
fn profile_info(data: &[u8]) -> Option<(String, String, std::time::SystemTime)> {
    let start = data.windows(5).position(|w| w == b"<?xml")?;
    let end = data.windows(8).rposition(|w| w == b"</plist>")? + 8;
    let v: plist::Dictionary = plist::from_bytes(&data[start..end]).ok()?;
    let app = v.get("Entitlements")?.as_dictionary()?.get("application-identifier")?.as_string()?.to_string();
    let uuid = v.get("UUID")?.as_string()?.to_string();
    let expires = v.get("ExpirationDate")?.as_date()?.into();
    Some((app, uuid, expires))
}

/// Installs provisioning profiles on this iPhone (its misagent service), then removes the older profiles of the
/// same apps. Returns 0 and JSON in `out` ({"installed": n, "removed": n}), or not 0 and a message in `err`.
#[unsafe(no_mangle)]
pub extern "C" fn ounce_device_install_profiles(request_json: *const c_char, out: *mut *mut c_char, err: *mut *mut c_char) -> i32 {
    use idevice::{IdeviceService, pairing_file::PairingFile, provider::TcpProvider, services::misagent::MisagentClient};
    let result = (|| -> Result<serde_json::Value, String> {
        let req: DeviceRequest = serde_json::from_str(&arg(request_json)).map_err(|e| format!("{e}"))?;
        let pairing = B64.decode(req.pairing.trim()).map_err(|e| format!("{e}"))?;
        let pairing_file = PairingFile::from_bytes(&pairing).map_err(|e| format!("pairing file: {e}"))?;
        let addr: std::net::IpAddr = req.host.parse().map_err(|e| format!("{}: {e}", req.host))?;
        let profiles: Vec<Vec<u8>> = req.profiles.iter().map(|p| B64.decode(p)).collect::<Result<_, _>>().map_err(|e| format!("{e}"))?;
        runtime()?.block_on(async move {
            let provider = TcpProvider { addr, scope_id: None, pairing_file, label: "ounce".into() };
            let connect = MisagentClient::connect(&provider);
            let mut client = tokio::time::timeout(std::time::Duration::from_secs(8), connect)
                .await
                .map_err(|_| "no connection to the device".to_string())?
                .map_err(|e| format!("{e}"))?;
            let new: Vec<_> = profiles.iter().filter_map(|p| profile_info(p)).collect();
            for p in &profiles {
                client.install(p.clone()).await.map_err(|e| format!("{e}"))?;
            }
            let mut removed = 0;
            if !new.is_empty() {
                for p in client.copy_all().await.map_err(|e| format!("{e}"))? {
                    let Some((app, uuid, expires)) = profile_info(&p) else { continue };
                    let older = new.iter().any(|(a, u, e)| *a == app && *u != uuid && expires < *e);
                    if older && client.remove(&uuid).await.is_ok() {
                        removed += 1;
                    }
                }
            }
            Ok(serde_json::json!({ "installed": profiles.len(), "removed": removed }))
        })
    })();
    match result {
        Ok(json) => {
            set_out(out, json);
            0
        }
        Err(e) => {
            set_error(err, e);
            1
        }
    }
}
