//! Tools that run in-process from a library the Ounce app embeds, each opened once from the path in an environment
//! variable (the command's environment, else the process's):
//! - `nx_extract`, `dmsh_xlate`: nxnative's two C# tools, from OunceTools (ounce/dotnet: both compiled from their in-repo
//!   sources into one NativeAOT library), `OUNCE_DOTNET_LIB`, entry points `ounce_dotnet_run` / `ounce_dotnet_free`;
//! - `spirv-cross`: SPIRV-Cross's command-line tool at nxnative's pinned commit (ounce/spirv_cross), `OUNCE_SPIRV_CROSS_LIB`,
//!   entry points `ounce_spirv_cross_run` / `ounce_spirv_cross_free`.
//! The tool gets the command's arguments, working directory and environment, and its standard output and error come
//! back as the command's.

use crate::{AppletResult, Ctx, Failure};
use std::ffi::{c_char, c_int, c_void, CString};
use std::collections::HashMap;
use std::sync::Mutex;

type RunFn = unsafe extern "C" fn(
    tool: *const c_char, argv: *const *const c_char, argc: c_int, cwd: *const c_char, envp: *const *const c_char,
    out_ptr: *mut *mut u8, out_len: *mut isize, err_ptr: *mut *mut u8, err_len: *mut isize,
) -> c_int;
type FreeFn = unsafe extern "C" fn(p: *mut u8);

unsafe extern "C" {
    fn dlopen(path: *const c_char, mode: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
    fn dlerror() -> *const c_char;
}
const RTLD_NOW: c_int = 2;

struct Lib {
    run: RunFn,
    free: FreeFn,
}

static LIBS: Mutex<Option<HashMap<&'static str, Result<&'static Lib, String>>>> = Mutex::new(None);

/// The library of a tool: (its environment variable, its entry points' prefix).
fn library_of(tool: &str) -> Option<(&'static str, &'static str)> {
    match tool {
        "nx_extract" | "dmsh_xlate" => Some(("OUNCE_DOTNET_LIB", "ounce_dotnet")),
        "spirv-cross" => Some(("OUNCE_SPIRV_CROSS_LIB", "ounce_spirv_cross")),
        _ => None,
    }
}

fn load(path: &str, prefix: &str) -> Result<Lib, String> {
    let c = CString::new(path).map_err(|e| e.to_string())?;
    unsafe {
        let h = dlopen(c.as_ptr(), RTLD_NOW);
        if h.is_null() {
            let e = dlerror();
            let why = if e.is_null() { "unknown error".into() } else { std::ffi::CStr::from_ptr(e).to_string_lossy().into_owned() };
            return Err(format!("{path}: {why}"));
        }
        let (rn, fr) = (CString::new(format!("{prefix}_run")).unwrap(), CString::new(format!("{prefix}_free")).unwrap());
        let run = dlsym(h, rn.as_ptr());
        let free = dlsym(h, fr.as_ptr());
        if run.is_null() || free.is_null() { return Err(format!("{path}: no {prefix}_run / {prefix}_free")); }
        Ok(Lib { run: std::mem::transmute::<*mut c_void, RunFn>(run), free: std::mem::transmute::<*mut c_void, FreeFn>(free) })
    }
}

fn cstrings(v: impl IntoIterator<Item = String>) -> Result<Vec<CString>, Failure> {
    v.into_iter().map(|s| CString::new(s).map_err(|_| Failure::usage("an argument holds a NUL byte"))).collect()
}

pub fn main(ctx: &mut Ctx, args: &[String]) -> AppletResult {
    let tool = crate::tool_name(&ctx.inv.argv[0]).to_string();
    let (var, prefix) = library_of(&tool).ok_or_else(|| Failure::new(format!("{tool}: not a library tool")))?;
    let lib: &'static Lib = {
        let mut libs = LIBS.lock().unwrap_or_else(|p| p.into_inner());
        let libs = libs.get_or_insert_with(HashMap::new);
        let entry = libs.entry(var).or_insert_with(|| {
            let path = ctx.inv.env.get(var).cloned().or_else(|| std::env::var(var).ok())
                .ok_or_else(|| format!("{var} is not set (the path of the library that holds {tool})"))?;
            load(&path, prefix).map(|l| &*Box::leak(Box::new(l)))
        });
        entry.clone().map_err(|e| Failure::new(format!("the library of {tool} cannot be opened: {e}")))?
    };

    let ctool = CString::new(tool).unwrap();
    let cargs = cstrings(args.iter().cloned())?;
    let argv: Vec<*const c_char> = cargs.iter().map(|c| c.as_ptr()).collect();
    let cwd = cstrings([ctx.inv.cwd.to_string_lossy().into_owned()])?;
    let cenv = cstrings(ctx.inv.env.iter().map(|(k, v)| format!("{k}={v}")))?;
    let mut envp: Vec<*const c_char> = cenv.iter().map(|c| c.as_ptr()).collect();
    envp.push(std::ptr::null());
    let cwd_ptr = if ctx.inv.cwd.as_os_str().is_empty() { std::ptr::null() } else { cwd[0].as_ptr() };

    let (mut op, mut ol, mut ep, mut el) = (std::ptr::null_mut(), 0isize, std::ptr::null_mut(), 0isize);
    let code = unsafe { (lib.run)(ctool.as_ptr(), argv.as_ptr(), argv.len() as c_int, cwd_ptr, envp.as_ptr(), &mut op, &mut ol, &mut ep, &mut el) };
    unsafe {
        if !op.is_null() { ctx.out(std::slice::from_raw_parts(op, ol.max(0) as usize)); (lib.free)(op); }
        if !ep.is_null() { ctx.err(std::slice::from_raw_parts(ep, el.max(0) as usize)); (lib.free)(ep); }
    }
    Ok(code)
}
