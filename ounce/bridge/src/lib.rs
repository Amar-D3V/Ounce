//! Ounce's tool bridge: runs the command-line tools nxnative's pipeline calls (Xcode's `plutil`, `codesign`,
//! `xcrun` and, later, the compilers) in-process, with open-source replacements.
//!
//! iOS apps cannot start processes, so on the iPhone every tool the pipeline would spawn is served here instead:
//! the embedded Python's `subprocess` and the embedded shell hand each command line to [`run`] (or to the C entry
//! point [`ounce_bridge_run`]), which dispatches on the command's name. On the Mac the same code runs as the
//! `ounce-tool` multi-call binary, so each tool can be checked against Apple's original.

use std::collections::BTreeMap;
use std::ffi::{c_char, CStr};
use std::path::{Path, PathBuf};

mod applets;

/// One command to run: its argument vector (argv[0] names the tool; a path is reduced to its file name), the
/// working directory relative paths are resolved against, its environment and what it reads on standard input.
#[derive(Debug, Clone, Default)]
pub struct Invocation {
    pub argv: Vec<String>,
    pub cwd: PathBuf,
    pub env: BTreeMap<String, String>,
    pub stdin: Vec<u8>,
}

/// What a command produced: its exit code and its standard output and error.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Output {
    pub code: i32,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}

/// Exit code for a command the bridge does not provide, as a shell gives for a command it cannot find.
pub const NOT_PROVIDED: i32 = 127;

/// The running command's context, handed to each applet.
pub struct Ctx<'a> {
    pub inv: &'a Invocation,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}

impl Ctx<'_> {
    /// A path argument resolved against the command's working directory.
    /// `-` (standard input or output) stays as it is.
    pub fn path(&self, p: &str) -> PathBuf {
        if p == "-" { return PathBuf::from("-"); }
        let p = Path::new(p);
        if p.is_absolute() || self.inv.cwd.as_os_str().is_empty() { p.to_path_buf() } else { self.inv.cwd.join(p) }
    }

    pub fn out(&mut self, data: impl AsRef<[u8]>) {
        self.stdout.extend_from_slice(data.as_ref());
    }

    pub fn err(&mut self, data: impl AsRef<[u8]>) {
        self.stderr.extend_from_slice(data.as_ref());
    }
}

/// An applet's failure: the message goes to standard error prefixed with the tool's name, and the exit code is `code`.
#[derive(Debug)]
pub struct Failure {
    pub code: i32,
    pub message: String,
}

impl Failure {
    pub fn new(message: impl Into<String>) -> Self {
        Failure { code: 1, message: message.into() }
    }

    pub fn usage(message: impl Into<String>) -> Self {
        Failure { code: 64, message: message.into() }
    }
}

impl<E: std::fmt::Display> From<E> for Failure {
    fn from(e: E) -> Self {
        Failure::new(e.to_string())
    }
}

pub type AppletResult = Result<i32, Failure>;
type Applet = fn(&mut Ctx, &[String]) -> AppletResult;

/// The tools the bridge provides, by command name.
fn applet(name: &str) -> Option<Applet> {
    Some(match name {
        "plutil" => applets::plutil::main,
        "codesign" => applets::codesign::main,
        "xcrun" => applets::xcrun::main,
        "metal" => applets::metal::metal,
        "metallib" => applets::metal::metallib,
        "ounce-embed" => applets::embed::main,
        "sips" => applets::sips::main,
        "cp" => applets::cp::main,
        "nx_extract" | "dmsh_xlate" | "spirv-cross" => applets::libtool::main,
        _ => return None,
    })
}

/// The command name of an argv[0]: its file name.
pub fn tool_name(arg0: &str) -> &str {
    arg0.rsplit('/').next().unwrap_or(arg0)
}

/// Whether the bridge provides the tool `name` (a command name or a path to one).
pub fn provides(name: &str) -> bool {
    applet(tool_name(name)).is_some()
}

/// The names of every tool the bridge provides.
pub fn tools() -> &'static [&'static str] {
    &["codesign", "cp", "dmsh_xlate", "metal", "metallib", "nx_extract", "ounce-embed", "plutil", "sips", "spirv-cross", "xcrun"]
}

/// Run one command in-process. Never panics: a panic inside an applet becomes exit code 70 with its message.
pub fn run(inv: &Invocation) -> Output {
    let Some(arg0) = inv.argv.first() else {
        return Output { code: NOT_PROVIDED, stdout: vec![], stderr: b"ounce-bridge: empty command\n".to_vec() };
    };
    let name = tool_name(arg0).to_string();
    let Some(f) = applet(&name) else {
        return Output {
            code: NOT_PROVIDED,
            stdout: vec![],
            stderr: format!("ounce-bridge: {name}: command not provided by the bridge\n").into_bytes(),
        };
    };
    let mut ctx = Ctx { inv, stdout: vec![], stderr: vec![] };
    let args = &inv.argv[1..];
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| f(&mut ctx, args)));
    let code = match result {
        Ok(Ok(code)) => code,
        Ok(Err(e)) => {
            ctx.err(format!("{name}: {}\n", e.message));
            e.code
        }
        Err(p) => {
            let msg = p.downcast_ref::<&str>().map(|s| s.to_string())
                .or_else(|| p.downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "unknown panic".into());
            ctx.err(format!("{name}: internal error: {msg}\n"));
            70
        }
    };
    Output { code, stdout: ctx.stdout, stderr: ctx.stderr }
}

// ---- C interface (the iOS app, the embedded Python through ctypes, the embedded shell) ----

/// A command's result for C callers; free it with [`ounce_bridge_output_free`].
#[repr(C)]
pub struct OunceOutput {
    pub code: i32,
    pub stdout_ptr: *mut u8,
    pub stdout_len: usize,
    pub stderr_ptr: *mut u8,
    pub stderr_len: usize,
}

fn into_raw(v: Vec<u8>) -> (*mut u8, usize) {
    let b = v.into_boxed_slice();
    let len = b.len();
    (Box::into_raw(b) as *mut u8, len)
}

unsafe fn cstr(p: *const c_char) -> Option<String> {
    if p.is_null() { None } else { Some(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()) }
}

/// Run one command. `argv` has `argc` entries; `cwd` may be NULL (the process's); `envp` is NULL (empty
/// environment) or a NULL-terminated list of `KEY=VALUE`; `stdin` may be NULL when `stdin_len` is 0.
/// Returns the exit code, also stored in `out`.
///
/// # Safety
/// The pointers must be valid as described; `out` must point to writable memory.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ounce_bridge_run(
    argv: *const *const c_char,
    argc: usize,
    cwd: *const c_char,
    envp: *const *const c_char,
    stdin: *const u8,
    stdin_len: usize,
    out: *mut OunceOutput,
) -> i32 {
    let mut inv = Invocation::default();
    for i in 0..argc {
        inv.argv.push(unsafe { cstr(*argv.add(i)) }.unwrap_or_default());
    }
    inv.cwd = unsafe { cstr(cwd) }.map(PathBuf::from)
        .unwrap_or_else(|| std::env::current_dir().unwrap_or_default());
    if !envp.is_null() {
        let mut i = 0;
        loop {
            let e = unsafe { *envp.add(i) };
            if e.is_null() { break; }
            if let Some(kv) = unsafe { cstr(e) }
                && let Some((k, v)) = kv.split_once('=') { inv.env.insert(k.into(), v.into()); }
            i += 1;
        }
    }
    if !stdin.is_null() && stdin_len > 0 {
        inv.stdin = unsafe { std::slice::from_raw_parts(stdin, stdin_len) }.to_vec();
    }
    let o = run(&inv);
    let (sp, sl) = into_raw(o.stdout);
    let (ep, el) = into_raw(o.stderr);
    if !out.is_null() {
        unsafe { *out = OunceOutput { code: o.code, stdout_ptr: sp, stdout_len: sl, stderr_ptr: ep, stderr_len: el } };
    }
    o.code
}

/// Free the buffers of an [`OunceOutput`] filled by [`ounce_bridge_run`].
///
/// # Safety
/// `out` must come from `ounce_bridge_run` and not have been freed already.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ounce_bridge_output_free(out: *mut OunceOutput) {
    if out.is_null() { return; }
    let o = unsafe { &mut *out };
    for (p, l) in [(o.stdout_ptr, o.stdout_len), (o.stderr_ptr, o.stderr_len)] {
        if !p.is_null() {
            drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(p, l)) });
        }
    }
    o.stdout_ptr = std::ptr::null_mut();
    o.stderr_ptr = std::ptr::null_mut();
    o.stdout_len = 0;
    o.stderr_len = 0;
}

/// 1 when the bridge provides the tool `name` (a command name or a path to one), else 0.
///
/// # Safety
/// `name` must be a valid NUL-terminated string or NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ounce_bridge_provides(name: *const c_char) -> i32 {
    unsafe { cstr(name) }.map(|n| provides(&n) as i32).unwrap_or(0)
}
