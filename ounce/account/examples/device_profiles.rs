//! Tries Ounce's profile installation from a Mac, against an iPhone on the same network.
//!   cargo run --example device_profiles -- pair <pairing file out>      the pairing record of the connected iPhone,
//!                                                                     and its network addresses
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
        _ => eprintln!("pair <out> | install <pairing> <address> [profile …]"),
    }
}
