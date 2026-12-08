//! `cp`: the file copies nxnative asks for (`cp -c src dst`, an APFS clone), as a clone where the volume allows it,
//! else a plain copy. `cp [-c] [-p] [-f] <source> <destination>`; a destination folder takes the source's name.

use crate::{AppletResult, Ctx, Failure};
use std::{ffi::CString, os::raw::{c_char, c_int}, os::unix::ffi::OsStrExt, path::Path};

unsafe extern "C" {
    fn clonefile(src: *const c_char, dst: *const c_char, flags: u32) -> c_int;
}

fn clone(src: &Path, dst: &Path) -> bool {
    let (Ok(s), Ok(d)) = (CString::new(src.as_os_str().as_bytes()), CString::new(dst.as_os_str().as_bytes())) else { return false };
    unsafe { clonefile(s.as_ptr(), d.as_ptr(), 0) == 0 }
}

pub fn main(ctx: &mut Ctx, args: &[String]) -> AppletResult {
    let mut paths = Vec::new();
    for a in args {
        match a.as_str() {
            "-c" | "-p" | "-f" | "-cp" | "-pc" => {}
            s if s.starts_with('-') && s.len() > 1 => return Err(Failure::usage(format!("unsupported option {s}"))),
            s => paths.push(s.to_string()),
        }
    }
    let [src, dst] = paths.as_slice() else { return Err(Failure::usage("cp <source> <destination>")) };
    let src = ctx.path(src);
    let mut dst = ctx.path(dst);
    if !src.is_file() { return Err(Failure::new(format!("{}: no such file", src.display()))); }
    if dst.is_dir() { if let Some(n) = src.file_name() { dst = dst.join(n); } }
    let _ = std::fs::remove_file(&dst);
    if clone(&src, &dst) { return Ok(0); }
    std::fs::copy(&src, &dst).map_err(|e| Failure::new(format!("{} -> {}: {e}", src.display(), dst.display())))?;
    Ok(0)
}
