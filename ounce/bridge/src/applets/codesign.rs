//! `codesign`: ad-hoc signing of Mach-O files with entitlements, and showing a signature's entitlements, on the
//! `apple-codesign` crate (rcodesign). iOS has no keychain to sign with, and nxnative only signs ad hoc (an unsigned
//! IPA whose executable carries its entitlements; the install tool signs it for real), so only identity `-` is
//! accepted.
//!
//! Supported: `-s/--sign -`, `-f/--force`, `--entitlements <file>`, `-i/--identifier <id>`, `--timestamp[=none]`,
//! `--generate-entitlement-der`, `-o/--options <flags>` (accepted; ad-hoc signatures carry none),
//! `--preserve-metadata=...` (accepted), `-d/--display` with `--entitlements -|:-|<file>` and `--xml`,
//! `-v/--verify` (checks that a signature with a code directory is present).

use crate::{AppletResult, Ctx, Failure};
use apple_codesign::{MachFile, MachOSigner, SettingsScope, SigningSettings};
use std::path::{Path, PathBuf};

#[derive(Default)]
struct Opts {
    sign: Option<String>,
    force: bool,
    display: bool,
    verify: bool,
    entitlements: Option<String>,
    identifier: Option<String>,
    files: Vec<String>,
}

fn parse(args: &[String]) -> Result<Opts, Failure> {
    let mut o = Opts::default();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        let mut val = |name: &str| it.next().cloned().ok_or_else(|| Failure::usage(format!("{name} needs a value")));
        match a.as_str() {
            "-s" | "--sign" => o.sign = Some(val("--sign")?),
            "-f" | "--force" => o.force = true,
            "-d" | "--display" => o.display = true,
            "-v" | "--verify" | "-vv" | "-vvv" => o.verify = true,
            "--entitlements" => o.entitlements = Some(val("--entitlements")?),
            "-i" | "--identifier" => o.identifier = Some(val("--identifier")?),
            "-o" | "--options" | "--prefix" | "-r" | "--requirements" => { val(a)?; }
            "--deep" | "--timestamp" | "--xml" | "--generate-entitlement-der" | "--strict" | "--no-strict" => {}
            s if s.starts_with("--timestamp=") || s.starts_with("--preserve-metadata") || s.starts_with("--options=") => {}
            s if s.starts_with("--entitlements=") => o.entitlements = Some(s["--entitlements=".len()..].into()),
            s if s.starts_with('-') && s.len() > 1 => return Err(Failure::usage(format!("unsupported option {s}"))),
            s => o.files.push(s.into()),
        }
    }
    if o.files.is_empty() { return Err(Failure::usage("no files given")); }
    Ok(o)
}

/// Entitlements as an XML plist string: the file may be XML or binary.
fn entitlements_xml(path: &Path) -> Result<String, Failure> {
    let v = plist::Value::from_file(path).map_err(|e| Failure::new(format!("{}: {e}", path.display())))?;
    let mut out = Vec::new();
    v.to_writer_xml(&mut out)?;
    Ok(String::from_utf8(out)?)
}

fn is_signed(data: &[u8]) -> Result<bool, Failure> {
    for m in MachFile::parse(data)?.into_iter() {
        if m.code_signature()?.is_some() { return Ok(true); }
    }
    Ok(false)
}

fn sign(ctx: &mut Ctx, o: &Opts, file: &PathBuf) -> Result<(), Failure> {
    if o.sign.as_deref() != Some("-") {
        return Err(Failure::new(format!(
            "{}: only ad-hoc signing (--sign -) is available; the install tool signs the app for real",
            o.sign.as_deref().unwrap_or("")
        )));
    }
    if file.is_dir() {
        return Err(Failure::new(format!("{}: signing a bundle is not supported yet; sign its executable", file.display())));
    }
    let data = std::fs::read(file).map_err(|e| Failure::new(format!("{}: {e}", file.display())))?;
    let was_signed = is_signed(&data)?;
    if !o.force && was_signed {
        return Err(Failure::new(format!("{}: is already signed", file.display())));
    }
    let mut settings = SigningSettings::default();
    let id = o.identifier.clone().unwrap_or_else(|| {
        file.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
    });
    settings.set_binary_identifier(SettingsScope::Main, id);
    if let Some(e) = &o.entitlements {
        let xml = entitlements_xml(&ctx.path(e))?;
        settings.set_entitlements_xml(SettingsScope::Main, xml)?;
    }
    let signer = MachOSigner::new(&data)?;
    let mut out = Vec::with_capacity(data.len() + 64 * 1024);
    signer.write_signed_binary(&settings, &mut out)?;
    let perms = std::fs::metadata(file)?.permissions();
    let tmp = file.with_extension("ounce-codesign.tmp");
    std::fs::write(&tmp, &out)?;
    std::fs::set_permissions(&tmp, perms)?;
    std::fs::rename(&tmp, file)?;
    if was_signed { ctx.err(format!("{}: replacing existing signature\n", file.display())); }
    Ok(())
}

fn display(ctx: &mut Ctx, o: &Opts, file: &PathBuf) -> Result<(), Failure> {
    let data = std::fs::read(file).map_err(|e| Failure::new(format!("{}: {e}", file.display())))?;
    let mut found_sig = false;
    let mut ents: Option<String> = None;
    for m in MachFile::parse(&data)?.into_iter() {
        if let Some(sig) = m.code_signature()? {
            found_sig = true;
            if ents.is_none()
                && let Some(e) = sig.entitlements()? { ents = Some(e.as_str().to_string()); }
        }
    }
    if !found_sig {
        return Err(Failure::new(format!("{}: code object is not signed at all", file.display())));
    }
    ctx.err(format!("Executable={}\n", file.display()));
    if let Some(dest) = &o.entitlements {
        let Some(xml) = ents else {
            return Err(Failure::new(format!("{}: the signature has no entitlements", file.display())));
        };
        match dest.as_str() {
            "-" | ":-" => ctx.out(xml),
            path => std::fs::write(ctx.path(path.trim_start_matches(':')), xml)?,
        }
    }
    Ok(())
}

fn verify(file: &PathBuf) -> Result<(), Failure> {
    let data = std::fs::read(file).map_err(|e| Failure::new(format!("{}: {e}", file.display())))?;
    for m in MachFile::parse(&data)?.into_iter() {
        let sig = m.code_signature()?.ok_or_else(|| Failure::new(format!("{}: code object is not signed at all", file.display())))?;
        if sig.code_directory()?.is_none() {
            return Err(Failure::new(format!("{}: the signature has no code directory", file.display())));
        }
    }
    Ok(())
}

pub fn main(ctx: &mut Ctx, args: &[String]) -> AppletResult {
    let o = parse(args)?;
    for f in &o.files {
        let p = ctx.path(f);
        if o.sign.is_some() { sign(ctx, &o, &p)?; }
        else if o.display { display(ctx, &o, &p)?; }
        else if o.verify { verify(&p)?; }
        else { return Err(Failure::usage("nothing to do: give --sign, --display or --verify")); }
    }
    Ok(0)
}
