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
//! - too many certificates: gets the team's certificates as JSON ("own": one Ounce is signed with, never revoked), returns the serial numbers to revoke as JSON, or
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

/// Where `note` writes besides stderr: the app's account log, so a sign-in or a refresh that goes wrong on the iPhone
/// can be read afterwards.
static LOG: std::sync::Mutex<Option<PathBuf>> = std::sync::Mutex::new(None);

fn set_log(path: &str) {
    if !path.is_empty() {
        *LOG.lock().unwrap_or_else(|p| p.into_inner()) = Some(PathBuf::from(path));
    }
}

/// A step of a sign-in or an install, with the time, for the log.
fn note(msg: &str) {
    eprintln!("[ounce-account] {msg}");
    let path = LOG.lock().unwrap_or_else(|p| p.into_inner()).clone();
    if let Some(path) = path {
        use std::io::Write;
        let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
            let _ = writeln!(f, "{t} {msg}");
        }
    }
}

fn normal_serial(s: &str) -> String {
    s.trim_start_matches('0').to_ascii_uppercase()
}

/// The innermost cause of a report ("● Auth error -20970: Your account information was entered incorrectly."), the
/// line the person can act on; the whole report goes to the log.
fn reason(report: String) -> String {
    note(&format!("failed: {report}"));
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
    // Big stacks for the workers: a profile install's futures (a TCP stack, TLS, the tunnel) are large
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_stack_size(8 << 20)
        .enable_all()
        .build()
        .map_err(|e| format!("{e}"))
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
    /// The log file (see `note`)
    #[serde(default)]
    log: String,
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
    set_log(&req.log);
    note(&format!("sign-in: certificate {}, profiles {:?}", req.p12_password.is_some(), req.profiles));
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
        note("signed in");
        let mut session = DeveloperSession::from_account(&mut account).await.map_err(|e| format!("{e}"))?;
        let teams = session.list_teams().await.map_err(|e| format!("{e}"))?;
        let team = teams
            .into_iter()
            .find(|t| req.team.is_empty() || t.team_id == req.team)
            .ok_or_else(|| format!("no team {} for this Apple ID", req.team))?;
        note(&format!("team {}", team.team_id));
        let mut result = serde_json::Map::new();

        if let Some(p12_password) = &req.p12_password {
            let keep = Arc::new(keep);
            let revoke_ctx = ctx;
            let prompt: MaxCertsCallbackBox = Box::new(move |certs: Vec<DevelopmentCertificate>| {
                let keep = keep.clone();
                let c = revoke_ctx;
                Box::pin(async move {
                    // Every certificate, the ones never to revoke marked "own" (shown, so the person sees why they
                    // cannot be picked)
                    let offered: Vec<serde_json::Value> = certs
                        .iter()
                        .filter(|x| x.serial_number.is_some())
                        .map(|x| {
                            let own = x.serial_number.as_deref().map(|s| keep.contains(&normal_serial(s))).unwrap_or(true);
                            serde_json::json!({
                                "serial": x.serial_number, "name": x.name, "machine": x.machine_name,
                                "expires": x.expiration_date.map(|d| format!("{d:?}")), "own": own,
                            })
                        })
                        .collect();
                    let own = offered.iter().filter(|v| v["own"] == true).count();
                    note(&format!("too many certificates: {} offered to revoke, {own} kept (Ounce is signed with them)", offered.len() - own));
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
            note(&format!("certificate {}", identity.machine_name));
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
                note(&format!("profile for {bundle_id}"));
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
    /// The pairing file (base64): a RemotePairing one (Ounce's own, or StikDebug's and SideStore's on iOS 27) or a
    /// lockdown pairing record (made on a computer, for iOS before 26.4)
    pairing: String,
    /// The device's own address through the VPN
    host: String,
    /// Where remotepairingd may listen: the port the iPhone advertises (`_remotepairing._tcp`) and the one found
    /// last time. It takes the first free port at boot, often 49152, not always: when none of these answers, the
    /// dynamic ports are knocked on.
    #[serde(default)]
    ports: Vec<u16>,
    /// Profiles to install (base64); empty: only checks the connection
    #[serde(default)]
    profiles: Vec<String>,
    /// The log file (see `note`)
    #[serde(default)]
    log: String,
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

const TIMEOUT: std::time::Duration = std::time::Duration::from_secs(10);
const CONNECT_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(3);
/// The most an install may take in all, its search for the port included: past it, it gives up with a message
/// rather than leave the person waiting.
const INSTALL_DEADLINE: std::time::Duration = std::time::Duration::from_secs(75);

async fn timed<T, E: std::fmt::Display>(what: &str, f: impl std::future::Future<Output = Result<T, E>>) -> Result<T, String> {
    match tokio::time::timeout(TIMEOUT, f).await {
        Ok(Ok(v)) => Ok(v),
        Ok(Err(e)) => Err(format!("{what}: {e}")),
        Err(_) => Err(format!("{what}: no connection (timed out)")),
    }
}

/// misagent through a RemotePairing tunnel: pair-verify with the pairing file, a tunnel listener, TLS-PSK, a
/// TCP stack in the process, the device's service directory (RSD).
async fn misagent_remote_pairing(
    addr: std::net::IpAddr,
    port: u16,
    mut file: idevice::remote_pairing::RpPairingFile,
) -> Result<(idevice::services::misagent::MisagentClient, idevice::tcp::handle::AdapterHandle), String> {
    use idevice::{
        RsdService,
        remote_pairing::{RemotePairingClient, RpPairingSocket, connect_tls_psk_tunnel_native},
        rsd::RsdHandshake,
        services::misagent::MisagentClient,
    };
    // A short wait: through the VPN a port answers at once, or refuses; no answer at all means no VPN
    let stream = match tokio::time::timeout(CONNECT_TIMEOUT, tokio::net::TcpStream::connect((addr, port))).await {
        Ok(Ok(s)) => s,
        Ok(Err(e)) if e.kind() == std::io::ErrorKind::ConnectionRefused => return Err(format!("connect: refused ({e})")),
        Ok(Err(e)) => return Err(format!("connect: {e}")),
        Err(_) => return Err("connect: no connection (timed out)".to_string()),
    };
    let mut rpc = RemotePairingClient::new(RpPairingSocket::new(stream), "Ounce");
    // A pairing that no longer verifies cannot be made again here: that is the person's PIN, on the pairing page
    timed("pair-verify", rpc.connect(&mut file, async || String::new())).await?;
    let tunnel_port = timed("tunnel listener", rpc.create_tcp_listener()).await?;
    let tunnel_stream = timed("tunnel", tokio::net::TcpStream::connect((addr, tunnel_port))).await?;
    let tunnel = timed("TLS", connect_tls_psk_tunnel_native(tunnel_stream, rpc.encryption_key())).await?;
    let client_ip: std::net::IpAddr = tunnel.info.client_address.parse().map_err(|e| format!("{e}"))?;
    let server_ip: std::net::IpAddr = tunnel.info.server_address.parse().map_err(|e| format!("{e}"))?;
    let mtu = tunnel.info.mtu as usize;
    let rsd_port = tunnel.info.server_rsd_port;
    let mut adapter = idevice::tcp::adapter::Adapter::new(Box::new(tunnel.into_inner()), client_ip, server_ip);
    adapter.set_mss(mtu.min(8192) - 60);
    let mut adapter = adapter.to_async_handle();
    let rsd = timed("RSD", adapter.connect(rsd_port)).await?;
    let mut handshake = timed("RSD", RsdHandshake::new(rsd)).await?;
    let client = timed("misagent", MisagentClient::connect_rsd(&mut adapter, &mut handshake)).await?;
    Ok((client, adapter))
}

/// Tries the given ports, then 49152, then knocks on the dynamic ports for the one that answers.
async fn misagent_any_port(
    addr: std::net::IpAddr,
    ports: &[u16],
    file: idevice::remote_pairing::RpPairingFile,
) -> Result<(idevice::services::misagent::MisagentClient, idevice::tcp::handle::AdapterHandle, u16), String> {
    let mut tried = Vec::new();
    let mut last = String::from("connect: no connection");
    // Whether the iPhone answered at all (a port refused or got further than the connection)
    let mut reachable = false;
    // remotepairingd answered but closed on the pairing: the iPhone no longer knows it (paired again elsewhere,
    // or removed in Settings). No other port will do better, and the person has to pair again.
    let rejected = |e: &str| e.starts_with("pair-verify") && !e.contains("timed out");
    for &p in ports.iter().chain(std::iter::once(&49152)) {
        if p == 0 || tried.contains(&p) {
            continue;
        }
        tried.push(p);
        match misagent_remote_pairing(addr, p, file.clone()).await {
            Ok((c, t)) => return Ok((c, t, p)),
            Err(e) => {
                note(&format!("port {p}: {e}"));
                if rejected(&e) {
                    return Err(e);
                }
                if e.starts_with("connect: refused") || !e.starts_with("connect") {
                    reachable = true;
                }
                last = e;
            }
        }
    }
    // Nothing answers: the VPN is off (or the address wrong), and knocking on every port would only take long
    if !reachable {
        return Err(last);
    }
    note("searching the port");
    // The open ports among the dynamic ones (lockdownd's 62078 aside), 512 at a time
    let candidates: Vec<u16> = (49152..=65535u16).filter(|p| *p != 62078 && !tried.contains(p)).collect();
    let mut open = Vec::new();
    for chunk in candidates.chunks(512) {
        let mut set = tokio::task::JoinSet::new();
        for &p in chunk {
            set.spawn(async move {
                let ok = matches!(
                    tokio::time::timeout(std::time::Duration::from_millis(600), tokio::net::TcpStream::connect((addr, p))).await,
                    Ok(Ok(_))
                );
                (p, ok)
            });
        }
        while let Some(Ok((p, ok))) = set.join_next().await {
            if ok {
                open.push(p);
            }
        }
        open.sort();
        for &p in &open {
            match misagent_remote_pairing(addr, p, file.clone()).await {
                Ok((c, t)) => return Ok((c, t, p)),
                Err(e) => {
                    note(&format!("port {p}: {e}"));
                    if rejected(&e) {
                        return Err(e);
                    }
                    if !e.starts_with("connect") {
                        last = e;
                    }
                }
            }
        }
        open.clear();
    }
    Err(last)
}

/// Installs provisioning profiles on this iPhone (its misagent service), then removes the older profiles of the
/// same apps. Returns 0 and JSON in `out` ({"installed": n, "removed": n}), or not 0 and a message in `err`.
#[unsafe(no_mangle)]
pub extern "C" fn ounce_device_install_profiles(request_json: *const c_char, out: *mut *mut c_char, err: *mut *mut c_char) -> i32 {
    use idevice::{IdeviceService, pairing_file::PairingFile, provider::TcpProvider, remote_pairing::RpPairingFile, services::misagent::MisagentClient};
    let result = (|| -> Result<serde_json::Value, String> {
        let req: DeviceRequest = serde_json::from_str(&arg(request_json)).map_err(|e| format!("{e}"))?;
        let pairing = B64.decode(req.pairing.trim()).map_err(|e| format!("{e}"))?;
        let addr: std::net::IpAddr = req.host.parse().map_err(|e| format!("{}: {e}", req.host))?;
        let profiles: Vec<Vec<u8>> = req.profiles.iter().map(|p| B64.decode(p)).collect::<Result<_, _>>().map_err(|e| format!("{e}"))?;
        set_log(&req.log);
        note(&format!("install: {} profiles, {} ports known", profiles.len(), req.ports.len()));
        let work = async move {
            let mut found_port: Option<u16> = None;
            // (the tunnel's TCP stack lives as long as `_tunnel`)
            let (mut client, _tunnel) = if let Ok(file) = RpPairingFile::from_bytes(&pairing) {
                let (c, t, port) = misagent_any_port(addr, &req.ports, file).await?;
                found_port = Some(port);
                (c, Some(t))
            } else {
                let pairing_file = PairingFile::from_bytes(&pairing).map_err(|e| format!("pairing file: {e}"))?;
                let provider = TcpProvider { addr, scope_id: None, pairing_file, label: "ounce".into() };
                (timed("lockdown", MisagentClient::connect(&provider)).await?, None)
            };
            note(&format!("connected (port {found_port:?})"));
            let new: Vec<_> = profiles.iter().filter_map(|p| profile_info(p)).collect();
            for p in &profiles {
                timed("install", client.install(p.clone())).await?;
            }
            note("installed");
            let mut removed = 0;
            if !new.is_empty() {
                for p in timed("list", client.copy_all()).await? {
                    let Some((app, uuid, expires)) = profile_info(&p) else { continue };
                    let older = new.iter().any(|(a, u, e)| *a == app && *u != uuid && expires < *e);
                    if older && timed("remove", client.remove(&uuid)).await.is_ok() {
                        removed += 1;
                    }
                }
            }
            note(&format!("removed {removed} older"));
            Ok(serde_json::json!({ "installed": profiles.len(), "removed": removed, "port": found_port }))
        };
        // On the runtime's workers, on the heap: the caller's thread (an app's secondary thread) has a small stack
        let rt = runtime()?;
        let task = rt.spawn(async move {
            match tokio::time::timeout(INSTALL_DEADLINE, Box::pin(work)).await {
                Ok(r) => r,
                Err(_) => Err("connect: no connection (timed out)".to_string()),
            }
        });
        rt.block_on(task).map_err(|e| format!("{e}"))?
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

// MARK: Pairing on the iPhone itself

static PAIRING_CANCEL: std::sync::LazyLock<tokio::sync::Notify> = std::sync::LazyLock::new(tokio::sync::Notify::new);

pub type ReadyFn = extern "C" fn(ctx: *mut c_void, json: *const c_char);
pub type PinFn = extern "C" fn(ctx: *mut c_void, pin: *const c_char);

/// Pairs this iPhone with Ounce, as iOS 27 pairs with a computer: Ounce listens as a "pairable host", the person
/// picks it under Settings › Privacy & Security › Developer Mode and types the PIN Ounce shows. `ready` gets
/// {"port", "name", "identifier", "txt": {…}} to advertise as `_remotepairing-pairable-host._tcp` (Bonjour, on the
/// app's side); `pin` gets the PIN. `pinless`: offer pairing without a PIN (Apple's all-zero code), so the person
/// only confirms. Blocks until paired or `ounce_pair_cancel`. Returns 0 and {"pairing": base64}
/// in `out`, or not 0 and a message in `err`.
#[unsafe(no_mangle)]
pub extern "C" fn ounce_pair_host(
    name: *const c_char,
    pinless: bool,
    ready: ReadyFn,
    pin: PinFn,
    ctx: *mut c_void,
    out: *mut *mut c_char,
    err: *mut *mut c_char,
) -> i32 {
    use idevice::remote_pairing::{PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket};
    let name = arg(name);
    let ctx = Ctx(ctx);
    let result = runtime().and_then(|rt| {
        rt.block_on(async move {
            // IPv6 and IPv4 alike (Darwin's IPv6 sockets take both): iOS may come over either
            let listener = tokio::net::TcpListener::bind((std::net::Ipv6Addr::UNSPECIFIED, 0)).await.map_err(|e| format!("bind: {e}"))?;
            let port = listener.local_addr().map_err(|e| format!("{e}"))?.port();
            let mut file = RpPairingFile::generate(&name);
            let mut info = PairableHostInfo::generate(&name, "Mac17,7");
            info.allows_pinless_pairing = pinless;
            let identifier = file.identifier.clone();
            let txt: serde_json::Map<String, serde_json::Value> =
                info.mdns_txt_records(&identifier).into_iter().map(|(k, v)| (k, v.into())).collect();
            let json = serde_json::json!({ "port": port, "name": name, "identifier": identifier, "txt": txt }).to_string();
            let c = ctx;
            let j = CString::new(json).unwrap_or_default();
            ready(c.0, j.as_ptr());
            let pin_shown = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let pair = async {
                // iOS can connect more than once before the conversation that pairs (looking at the host first):
                // a connection that ends before the PIN was asked for is waited past
                let mut last = String::from("no device connected");
                for _ in 0..8 {
                    let (stream, _) = listener.accept().await.map_err(|e| format!("accept: {e}"))?;
                    let mut host = PairableHost::new(RpPairingSocket::new_device(stream), info.clone());
                    let shown = pin_shown.clone();
                    let r = host
                        .accept(&mut file, |p| async move {
                            shown.store(true, std::sync::atomic::Ordering::SeqCst);
                            let c = ctx;
                            let p = CString::new(p).unwrap_or_default();
                            pin(c.0, p.as_ptr());
                        })
                        .await;
                    match r {
                        Ok(_) => return Ok(()),
                        Err(e) => {
                            eprintln!("[ounce-account] pairing connection: {e}");
                            last = format!("{e}");
                            if pin_shown.load(std::sync::atomic::Ordering::SeqCst) {
                                break;
                            }
                        }
                    }
                }
                Err::<(), String>(last)
            };
            tokio::select! {
                biased;
                _ = PAIRING_CANCEL.notified() => Err("canceled".to_string()),
                r = pair => r,
            }?;
            Ok(serde_json::json!({ "pairing": B64.encode(file.to_bytes()) }))
        })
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

/// Stops a running `ounce_pair_host`.
#[unsafe(no_mangle)]
pub extern "C" fn ounce_pair_cancel() {
    PAIRING_CANCEL.notify_waiters();
}
