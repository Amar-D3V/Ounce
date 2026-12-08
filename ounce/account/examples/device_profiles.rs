//! Tries Ounce's profile installation from a Mac, against an iPhone on the same network.
//!   cargo run --example device_profiles -- pair <pairing file out>      the pairing record of the connected iPhone,
//!                                                                     and its network addresses
//!   cargo run --example device_profiles -- rppair <pairing file out>    a RemotePairing file (iOS 17+), over USB
//!   cargo run --example device_profiles -- install <pairing file> <address> [profile …]
//!                                                                     installs (none: only connects)
use base64::{Engine, engine::general_purpose::STANDARD as B64};
use std::ffi::{CStr, CString, c_char};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("pair") => {
            let rt = tokio::runtime::Runtime::new().unwrap();
            rt.block_on(async {
                let mut mux = idevice::usbmuxd::UsbmuxdConnection::default().await.expect("usbmuxd");
                let devices = mux.get_devices().await.expect("devices");
                for d in &devices {
                    println!("{} {:?}", d.udid, d.connection_type);
                }
                let d = devices.first().expect("no device");
                let record = mux.get_pair_record(&d.udid).await.expect("pair record");
                std::fs::write(&args[1], record.serialize().unwrap()).unwrap();
                println!("pairing file written");
            });
        }
        Some("rppair") => {
            use idevice::{IdeviceService, RemoteXpcClient, core_device_proxy::CoreDeviceProxy, remote_pairing::*, rsd::RsdHandshake};
            let rt = tokio::runtime::Runtime::new().unwrap();
            rt.block_on(async {
                let mut mux = idevice::usbmuxd::UsbmuxdConnection::default().await.expect("usbmuxd");
                let d = mux.get_devices().await.expect("devices").into_iter().next().expect("no device");
                let provider = d.to_provider(idevice::usbmuxd::UsbmuxdAddr::default(), "ounce");
                let proxy = CoreDeviceProxy::connect(&provider).await.expect("CoreDeviceProxy");
                let rsd_port = proxy.tunnel_info().server_rsd_port;
                let mut adapter = proxy.create_software_tunnel().expect("tunnel").to_async_handle();
                let hs = RsdHandshake::new(adapter.connect(rsd_port).await.expect("rsd")).await.expect("rsd");
                let ts = hs.services.get("com.apple.internal.dt.coredevice.untrusted.tunnelservice").expect("tunnel service");
                let mut conn = RemoteXpcClient::new(adapter.connect(ts.port).await.expect("ts")).await.expect("xpc");
                conn.do_handshake().await.expect("xpc handshake");
                let _ = conn.recv_root().await;
                let mut file = RpPairingFile::generate("Ounce on Mac");
                let mut rpc = RemotePairingClient::new(conn, "Ounce on Mac");
                rpc.connect(&mut file, async || "000000".to_string()).await.expect("pairing");
                std::fs::write(&args[1], file.to_bytes()).unwrap();
                println!("RemotePairing file written");
            });
        }
        Some("install") => {
            let pairing = B64.encode(std::fs::read(&args[1]).unwrap());
            let profiles: Vec<String> = args[3..].iter().map(|p| B64.encode(std::fs::read(p).unwrap())).collect();
            let req = serde_json::json!({ "pairing": pairing, "host": args[2], "profiles": profiles });
            let req = CString::new(req.to_string()).unwrap();
            let (mut out, mut err): (*mut c_char, *mut c_char) = (std::ptr::null_mut(), std::ptr::null_mut());
            let code = ounce_account::ounce_device_install_profiles(req.as_ptr(), &mut out, &mut err);
            let s = |p: *mut c_char| if p.is_null() { String::new() } else { unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned() };
            println!("code {code}: {}{}", s(out), s(err));
        }
        _ => eprintln!("pair <out> | rppair <out> | install <pairing> <address> [profile …]"),
    }
}
