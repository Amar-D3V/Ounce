//! `metal` and `metallib`: Ounce's stand-ins for Apple's offline Metal compiler and linker.
//!
//! No open-source compiler emits Apple's AIR, and the iPhone cannot write an executable .metallib (a library it
//! serializes loads only as a dynamic library, whose functions Metal refuses). So these tools keep the shader as
//! MSL source in an Ounce source container, which the Ounce runtime (`ounce/runtime/OunceMetalSource.m`, linked into
//! the game's executable) compiles with the device's own compiler when the host loads it with
//! `newLibraryWithData:` / `newLibraryWithURL:`. To nxnative's build scripts the files are ordinary .air / .metallib.
//!
//! Container (little endian): magic `OUNCEMSL`, u32 version (1), u32 flags, u32 source length, the source (UTF-8).
//! Flags: see the FLAG_* constants; they carry the offline compile options the runtime compiler has an equivalent of.
//!
//! `metal`: `-c`, `-o <out>`, a source file or `-` (standard input), `-x metal|metal-header`, `-std=metal<v>`,
//! `-fmetal-math-mode=<mode>`, `-ffast-math`, `-fno-fast-math`, `-fpreserve-invariance`, `-fwrapv`, `-include-pch <file>`
//! (an Ounce container made with `-x metal-header`: its source is put in front), `-D<name>[=<value>]`; `-O<n>`,
//! `-m*-version-min=`, `-isysroot`, `-fbracket-depth=`, `-g*`, `-W*` and `-I` are accepted (the runtime compiler
//! chooses its own optimization; includes other than the system's are not resolved). `--version`.
//! `metallib`: `<one .air> -o <out>` (the container is the library); `--version`.

use crate::{AppletResult, Ctx, Failure};

pub const MAGIC: &[u8; 8] = b"OUNCEMSL";
pub const VERSION: u32 = 1;
/// The source uses MSL 4.0 (`-std=metal4.0`).
pub const FLAG_METAL4: u32 = 1 << 0;
/// `-fmetal-math-mode=relaxed`.
pub const FLAG_MATH_RELAXED: u32 = 1 << 1;
/// `-fmetal-math-mode=safe` or `-fno-fast-math`.
pub const FLAG_MATH_SAFE: u32 = 1 << 2;
/// `-fpreserve-invariance`.
pub const FLAG_PRESERVE_INVARIANCE: u32 = 1 << 3;
/// `-fwrapv` was asked for. The runtime compiler has no such option: recorded so the runtime can report it.
pub const FLAG_WRAPV: u32 = 1 << 4;
/// Made with `-x metal-header` (for `-include-pch`).
pub const FLAG_HEADER: u32 = 1 << 5;

pub const VERSION_TEXT: &str = "Ounce Metal source container 1 (ounce-bridge)\n";

pub fn encode(flags: u32, source: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(20 + source.len());
    out.extend_from_slice(MAGIC);
    out.extend_from_slice(&VERSION.to_le_bytes());
    out.extend_from_slice(&flags.to_le_bytes());
    out.extend_from_slice(&(source.len() as u32).to_le_bytes());
    out.extend_from_slice(source);
    out
}

pub fn decode(data: &[u8]) -> Option<(u32, &[u8])> {
    if data.len() < 20 || &data[..8] != MAGIC { return None; }
    let u = |o: usize| u32::from_le_bytes(data[o..o + 4].try_into().unwrap());
    if u(8) != VERSION { return None; }
    let len = u(16) as usize;
    data.get(20..20 + len).map(|s| (u(12), s))
}

pub fn metal(ctx: &mut Ctx, args: &[String]) -> AppletResult {
    if args.iter().any(|a| a == "--version" || a == "-v") {
        ctx.out(VERSION_TEXT);
        return Ok(0);
    }
    let mut flags = 0u32;
    let mut out: Option<String> = None;
    let mut input: Option<String> = None;
    let mut header = false;
    let mut pch: Option<String> = None;
    let mut defines: Vec<String> = vec![];
    let mut compile_only = false;
    let mut it = args.iter();
    while let Some(a) = it.next() {
        let mut val = |name: &str| it.next().cloned().ok_or_else(|| Failure::usage(format!("{name} needs a value")));
        match a.as_str() {
            "-c" => compile_only = true,
            "-o" => out = Some(val("-o")?),
            "-x" => header = val("-x")? == "metal-header",
            "-include-pch" => pch = Some(val("-include-pch")?),
            "-isysroot" | "-I" | "-target" | "-arch" | "-MF" | "-MT" => { val(a)?; }
            "-fpreserve-invariance" => flags |= FLAG_PRESERVE_INVARIANCE,
            "-fwrapv" => flags |= FLAG_WRAPV,
            "-ffast-math" => flags &= !(FLAG_MATH_SAFE | FLAG_MATH_RELAXED),
            "-fno-fast-math" => flags = (flags & !FLAG_MATH_RELAXED) | FLAG_MATH_SAFE,
            "-" => input = Some("-".into()),
            s if s.starts_with("-std=") => {
                if s.starts_with("-std=metal4") { flags |= FLAG_METAL4 } else { flags &= !FLAG_METAL4 }
            }
            s if s.starts_with("-fmetal-math-mode=") => {
                flags &= !(FLAG_MATH_SAFE | FLAG_MATH_RELAXED);
                match &s["-fmetal-math-mode=".len()..] {
                    "relaxed" => flags |= FLAG_MATH_RELAXED,
                    "safe" => flags |= FLAG_MATH_SAFE,
                    "fast" => {}
                    m => return Err(Failure::usage(format!("unknown math mode {m}"))),
                }
            }
            s if s.starts_with("-D") && s.len() > 2 => defines.push(s[2..].to_string()),
            s if s.starts_with("-I") || s.starts_with("-O") || s.starts_with("-m") || s.starts_with("-g")
                || s.starts_with("-W") || s.starts_with("-fbracket-depth=") || s.starts_with("-ffp-") => {}
            s if s.starts_with('-') => return Err(Failure::usage(format!("unsupported option {s}"))),
            s => {
                if input.is_some() { return Err(Failure::usage("one source per compile")); }
                input = Some(s.to_string());
            }
        }
    }
    if !compile_only && !header {
        return Err(Failure::usage("only compiling (-c) is supported; link with metallib"));
    }
    let input = input.ok_or_else(|| Failure::usage("no source given"))?;
    let out = out.ok_or_else(|| Failure::usage("no output given (-o)"))?;
    let mut source = if input == "-" { ctx.inv.stdin.clone() } else {
        let p = ctx.path(&input);
        std::fs::read(&p).map_err(|e| Failure::new(format!("{}: {e}", p.display())))?
    };
    if let Some(p) = pch {
        let p = ctx.path(&p);
        let data = std::fs::read(&p).map_err(|e| Failure::new(format!("{}: {e}", p.display())))?;
        let (hflags, hsrc) = decode(&data).ok_or_else(|| Failure::new(format!("{}: not an Ounce header container", p.display())))?;
        if hflags & FLAG_HEADER == 0 { return Err(Failure::new(format!("{}: not a header", p.display()))); }
        let mut joined = hsrc.to_vec();
        joined.extend_from_slice(b"\n");
        joined.extend_from_slice(&source);
        source = joined;
    }
    if !defines.is_empty() {
        let mut pre = Vec::new();
        for d in &defines {
            let (n, v) = d.split_once('=').unwrap_or((d, "1"));
            pre.extend_from_slice(format!("#define {n} {v}\n").as_bytes());
        }
        pre.extend_from_slice(&source);
        source = pre;
    }
    if std::str::from_utf8(&source).is_err() {
        return Err(Failure::new(format!("{input}: the source is not UTF-8")));
    }
    if header { flags |= FLAG_HEADER; }
    let data = encode(flags, &source);
    let p = ctx.path(&out);
    if out == "-" { ctx.out(data); } else {
        std::fs::write(&p, data).map_err(|e| Failure::new(format!("{}: {e}", p.display())))?;
    }
    Ok(0)
}

pub fn metallib(ctx: &mut Ctx, args: &[String]) -> AppletResult {
    if args.iter().any(|a| a == "--version" || a == "-v") {
        ctx.out(VERSION_TEXT);
        return Ok(0);
    }
    let mut out: Option<String> = None;
    let mut inputs: Vec<String> = vec![];
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "-o" => out = Some(it.next().cloned().ok_or_else(|| Failure::usage("-o needs a value"))?),
            s if s.starts_with('-') => return Err(Failure::usage(format!("unsupported option {s}"))),
            s => inputs.push(s.to_string()),
        }
    }
    let out = out.ok_or_else(|| Failure::usage("no output given (-o)"))?;
    let [input] = inputs.as_slice() else {
        return Err(Failure::new(format!("Ounce links exactly one .air per library ({} given)", inputs.len())));
    };
    let p = ctx.path(input);
    let data = std::fs::read(&p).map_err(|e| Failure::new(format!("{}: {e}", p.display())))?;
    let (flags, _) = decode(&data).ok_or_else(|| Failure::new(format!("{}: not an Ounce source container (made by Apple's metal?)", p.display())))?;
    if flags & FLAG_HEADER != 0 { return Err(Failure::new(format!("{}: a header cannot be linked", p.display()))); }
    let o = ctx.path(&out);
    std::fs::write(&o, &data).map_err(|e| Failure::new(format!("{}: {e}", o.display())))?;
    Ok(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn round_trip() {
        let d = encode(FLAG_METAL4 | FLAG_WRAPV, b"kernel void k() {}");
        assert_eq!(decode(&d), Some((FLAG_METAL4 | FLAG_WRAPV, &b"kernel void k() {}"[..])));
        assert_eq!(decode(b"MTLB...."), None);
    }
}
