//! `plutil`: property list conversion and editing (Apple's `plutil`), on the `plist` crate.
//!
//! Supported: `-lint`, `-convert xml1|binary1|json [-r] [-o path|-] [-e ext]`, `-insert` / `-replace` with
//! `-bool -integer -float -string -date -data -xml -json -array -dictionary`, `-remove`, `-extract <keypath>
//! raw|xml1|binary1|json [-o path|-] [-expect type]`, and `-p`. Edits keep the file's format (binary or XML).
//! Key paths separate keys with `.`; `\.` is a literal dot; an array element is its index.

use crate::{AppletResult, Ctx, Failure};
use plist::{Dictionary, Value};
use std::io::Cursor;
use std::path::PathBuf;

#[derive(Clone, Copy, PartialEq, Debug)]
enum Format { Xml, Binary, Json }

fn format_name(s: &str) -> Result<Format, Failure> {
    match s {
        "xml1" => Ok(Format::Xml),
        "binary1" => Ok(Format::Binary),
        "json" => Ok(Format::Json),
        _ => Err(Failure::usage(format!("unsupported format '{s}' (xml1, binary1 or json)"))),
    }
}

fn read(path: &PathBuf, stdin: &[u8]) -> Result<(Value, Format), Failure> {
    let data = if path.as_os_str() == "-" { stdin.to_vec() } else {
        std::fs::read(path).map_err(|e| Failure::new(format!("{}: {e}", path.display())))?
    };
    let fmt = if data.starts_with(b"bplist00") { Format::Binary } else { Format::Xml };
    if fmt == Format::Xml {
        let t = data.iter().find(|b| !b.is_ascii_whitespace());
        if matches!(t, Some(b'{') | Some(b'[')) {
            return Err(Failure::new(format!("{}: JSON input is not supported", path.display())));
        }
    }
    let v = Value::from_reader(Cursor::new(&data))
        .map_err(|e| Failure::new(format!("{}: invalid property list: {e}", path.display())))?;
    Ok((v, fmt))
}

/// Dictionaries with their keys sorted, as CoreFoundation writes them.
fn sorted(v: &Value) -> Value {
    match v {
        Value::Dictionary(d) => {
            let mut keys: Vec<&String> = d.keys().collect();
            keys.sort();
            let mut out = Dictionary::new();
            for k in keys { out.insert(k.clone(), sorted(&d[k.as_str()])); }
            Value::Dictionary(out)
        }
        Value::Array(a) => Value::Array(a.iter().map(sorted).collect()),
        v => v.clone(),
    }
}

fn encode(v: &Value, fmt: Format, readable: bool) -> Result<Vec<u8>, Failure> {
    let v = &sorted(v);
    let mut out = Vec::new();
    match fmt {
        Format::Xml => v.to_writer_xml(&mut out)?,
        Format::Binary => v.to_writer_binary(&mut out)?,
        Format::Json => {
            json(v, &mut out, readable, 0)?;
            if readable { out.push(b'\n'); }
        }
    }
    if fmt == Format::Xml && !out.ends_with(b"\n") { out.push(b'\n'); }
    Ok(out)
}

fn json_str(s: &str, out: &mut Vec<u8>) {
    out.push(b'"');
    for c in s.chars() {
        match c {
            '"' => out.extend_from_slice(b"\\\""),
            '\\' => out.extend_from_slice(b"\\\\"),
            '/' => out.extend_from_slice(b"\\/"),
            '\n' => out.extend_from_slice(b"\\n"),
            '\r' => out.extend_from_slice(b"\\r"),
            '\t' => out.extend_from_slice(b"\\t"),
            c if (c as u32) < 0x20 => out.extend_from_slice(format!("\\u{:04x}", c as u32).as_bytes()),
            c => out.extend_from_slice(c.to_string().as_bytes()),
        }
    }
    out.push(b'"');
}

/// JSON as Apple's plutil writes it: compact, or with `-r` indented by two spaces with " : " separators.
fn json(v: &Value, out: &mut Vec<u8>, readable: bool, depth: usize) -> Result<(), Failure> {
    let nl = |out: &mut Vec<u8>, d: usize| if readable {
        out.push(b'\n');
        out.extend(std::iter::repeat_n(b' ', d * 2));
    };
    match v {
        Value::Dictionary(d) => {
            out.push(b'{');
            let mut keys: Vec<&String> = d.keys().collect();
            if readable { keys.sort(); }
            for (i, k) in keys.iter().enumerate() {
                if i > 0 { out.push(b','); }
                nl(out, depth + 1);
                json_str(k, out);
                out.extend_from_slice(if readable { b" : " } else { b":" });
                json(&d[k.as_str()], out, readable, depth + 1)?;
            }
            if !d.is_empty() { nl(out, depth); }
            out.push(b'}');
        }
        Value::Array(a) => {
            out.push(b'[');
            for (i, e) in a.iter().enumerate() {
                if i > 0 { out.push(b','); }
                nl(out, depth + 1);
                json(e, out, readable, depth + 1)?;
            }
            if !a.is_empty() { nl(out, depth); }
            out.push(b']');
        }
        Value::Boolean(b) => out.extend_from_slice(if *b { b"true" } else { b"false" }),
        Value::Integer(i) => out.extend_from_slice(i.to_string().as_bytes()),
        Value::Real(r) => out.extend_from_slice(format!("{r}").as_bytes()),
        Value::String(s) => json_str(s, out),
        Value::Date(_) | Value::Data(_) | Value::Uid(_) => {
            return Err(Failure::new("invalid object in plist for destination format"));
        }
        _ => return Err(Failure::new("invalid object in plist for destination format")),
    }
    Ok(())
}

fn split_keypath(kp: &str) -> Vec<String> {
    let mut parts = vec![String::new()];
    let mut chars = kp.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\\' if chars.peek() == Some(&'.') => { parts.last_mut().unwrap().push('.'); chars.next(); }
            '.' => parts.push(String::new()),
            c => parts.last_mut().unwrap().push(c),
        }
    }
    parts
}

fn child<'v>(v: &'v mut Value, key: &str) -> Option<&'v mut Value> {
    match v {
        Value::Dictionary(d) => d.get_mut(key),
        Value::Array(a) => key.parse::<usize>().ok().and_then(move |i| a.get_mut(i)),
        _ => None,
    }
}

fn lookup<'v>(v: &'v mut Value, path: &[String]) -> Option<&'v mut Value> {
    path.iter().try_fold(v, |v, k| child(v, k))
}

enum Edit { Insert, Replace }

fn set(root: &mut Value, kp: &str, value: Value, edit: Edit, append: bool) -> Result<(), Failure> {
    let path = split_keypath(kp);
    let (last, parents) = path.split_last().unwrap();
    let parent = lookup(root, parents).ok_or_else(|| Failure::new(format!("Key path not found {kp}")))?;
    match parent {
        Value::Dictionary(d) => {
            if matches!(edit, Edit::Insert) && d.contains_key(last) {
                return Err(Failure::new(format!("Value already exists at key path {kp}")));
            }
            d.insert(last.clone(), value);
        }
        Value::Array(a) => {
            if append {
                a.push(value);
                return Ok(());
            }
            // Apple's plutil inserts at an array index for -replace too (the elements from there move up).
            let i: usize = last.parse().map_err(|_| Failure::new(format!("Key path not found {kp}")))?;
            let _ = edit;
            if i > a.len() {
                return Err(Failure::new(format!("Index {i} out of bounds in array at key path {kp}")));
            }
            a.insert(i, value);
        }
        _ => return Err(Failure::new(format!("Key path not found {kp}"))),
    }
    Ok(())
}

fn remove(root: &mut Value, kp: &str) -> Result<(), Failure> {
    let path = split_keypath(kp);
    let (last, parents) = path.split_last().unwrap();
    let parent = lookup(root, parents).ok_or_else(|| Failure::new(format!("No value to remove at key path {kp}")))?;
    let removed = match parent {
        Value::Dictionary(d) => d.remove(last).is_some(),
        Value::Array(a) => match last.parse::<usize>() {
            Ok(i) if i < a.len() => { a.remove(i); true }
            _ => false,
        },
        _ => false,
    };
    if removed { Ok(()) } else { Err(Failure::new(format!("No value to remove at key path {kp}"))) }
}

/// The value of `-<type> <value>` (the value is absent for -array and -dictionary).
fn typed_value(ty: &str, val: Option<&str>) -> Result<Value, Failure> {
    let need = || val.ok_or_else(|| Failure::usage(format!("{ty} needs a value")));
    Ok(match ty {
        "-bool" => match need()? {
            "YES" | "yes" | "true" | "1" => Value::Boolean(true),
            "NO" | "no" | "false" | "0" => Value::Boolean(false),
            v => return Err(Failure::usage(format!("invalid bool '{v}'"))),
        },
        "-integer" => Value::Integer(need()?.parse::<i64>().map_err(|_| Failure::usage("invalid integer"))?.into()),
        "-float" => Value::Real(need()?.parse::<f64>().map_err(|_| Failure::usage("invalid float"))?),
        "-string" => Value::String(need()?.to_string()),
        "-date" => Value::Date(plist::Date::from_xml_format(need()?).map_err(|_| Failure::usage("invalid date"))?),
        "-data" => Value::Data(base64_decode(need()?).ok_or_else(|| Failure::usage("invalid base64 data"))?),
        "-xml" => Value::from_reader_xml(Cursor::new(need()?.as_bytes()))?,
        "-json" => return Err(Failure::usage("-json values are not supported")),
        "-array" => Value::Array(vec![]),
        "-dictionary" => Value::Dictionary(Dictionary::new()),
        _ => return Err(Failure::usage(format!("unknown type {ty}"))),
    })
}

fn base64_decode(s: &str) -> Option<Vec<u8>> {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = Vec::new();
    let (mut acc, mut bits) = (0u32, 0u32);
    for c in s.bytes().filter(|c| !c.is_ascii_whitespace() && *c != b'=') {
        acc = (acc << 6) | T.iter().position(|&t| t == c)? as u32;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
            acc &= (1 << bits) - 1;
        }
    }
    Some(out)
}

fn write_to(ctx: &mut Ctx, dest: Option<&str>, file: &PathBuf, data: &[u8]) -> Result<(), Failure> {
    match dest {
        Some("-") => ctx.out(data),
        Some(o) => {
            let p = ctx.path(o);
            std::fs::write(&p, data).map_err(|e| Failure::new(format!("{}: {e}", p.display())))?;
        }
        None => std::fs::write(file, data).map_err(|e| Failure::new(format!("{}: {e}", file.display())))?,
    }
    Ok(())
}

fn raw(v: &Value) -> Result<String, Failure> {
    Ok(match v {
        Value::String(s) => s.clone(),
        Value::Boolean(b) => b.to_string(),
        Value::Integer(i) => i.to_string(),
        Value::Real(r) => format!("{r}"),
        Value::Date(d) => d.to_xml_format(),
        Value::Data(_) => return Err(Failure::new("raw output of data is not supported")),
        Value::Array(a) => a.len().to_string(),
        Value::Dictionary(d) => {
            let mut keys: Vec<&String> = d.keys().collect();
            keys.sort();
            keys.iter().map(|k| k.as_str()).collect::<Vec<_>>().join("\n")
        }
        _ => return Err(Failure::new("unsupported value")),
    })
}

fn type_name(v: &Value) -> &'static str {
    match v {
        Value::String(_) => "string",
        Value::Boolean(_) => "bool",
        Value::Integer(_) => "integer",
        Value::Real(_) => "float",
        Value::Date(_) => "date",
        Value::Data(_) => "data",
        Value::Array(_) => "array",
        Value::Dictionary(_) => "dictionary",
        _ => "unknown",
    }
}

pub fn main(ctx: &mut Ctx, args: &[String]) -> AppletResult {
    let a: Vec<&str> = args.iter().map(String::as_str).collect();
    let Some(&cmd) = a.first() else { return Err(Failure::usage("no command given")) };
    // The command's positional arguments come first and may look like options (a string value "-x", a negative
    // integer), so they are taken by position: -insert/-replace <keypath> -<type> [<value>], -remove <keypath>,
    // -extract <keypath> <format>, -convert <format>.
    let mut pos = 1;
    let mut take = |what: &str| -> Result<&str, Failure> {
        let v = a.get(pos).copied().ok_or_else(|| Failure::usage(format!("missing {what}")))?;
        pos += 1;
        Ok(v)
    };
    let mut keypath = "";
    let mut value: Option<Value> = None;
    let mut fmt_name = "";
    match cmd {
        "-insert" | "-replace" => {
            keypath = take("key path")?;
            let ty = take("value type")?;
            let val = if matches!(ty, "-array" | "-dictionary") { None } else { Some(take("value")?) };
            value = Some(typed_value(ty, val)?);
        }
        "-remove" => keypath = take("key path")?,
        "-extract" => { keypath = take("key path")?; fmt_name = take("format")?; }
        "-convert" => fmt_name = take("format")?,
        _ => {}
    }
    // Options and files; `--` ends the options.
    let mut files: Vec<&str> = vec![];
    let mut it = a[pos..].iter().copied();
    let mut done = false;
    let mut output: Option<&str> = None;
    let mut readable = false;
    let mut expect: Option<&str> = None;
    let mut append = false;
    while let Some(x) = it.next() {
        if done || !x.starts_with('-') || x == "-" { files.push(x); continue; }
        match x {
            "--" => done = true,
            "-o" => output = Some(it.next().ok_or_else(|| Failure::usage("-o needs a path"))?),
            "-e" => { it.next(); }
            "-r" => readable = true,
            "-s" => {}
            "-append" => append = true,
            "-expect" => expect = Some(it.next().ok_or_else(|| Failure::usage("-expect needs a type"))?),
            other => return Err(Failure::usage(format!("unknown option {other}"))),
        }
    }
    if files.is_empty() && !matches!(cmd, "-help" | "--help" | "-h") {
        return Err(Failure::usage("no files given"));
    }
    let stdin = ctx.inv.stdin.clone();
    match cmd {
        "-lint" => {
            let mut code = 0;
            for f in &files {
                match read(&ctx.path(f), &stdin) {
                    Ok(_) => ctx.out(format!("{f}: OK\n")),
                    Err(e) => { ctx.err(format!("{}\n", e.message)); code = 1; }
                }
            }
            Ok(code)
        }
        "-convert" => {
            let fmt = format_name(fmt_name)?;
            for f in &files {
                let p = ctx.path(f);
                let (v, _) = read(&p, &stdin)?;
                let data = encode(&v, fmt, readable)?;
                write_to(ctx, output, &p, &data)?;
            }
            Ok(0)
        }
        "-insert" | "-replace" | "-remove" => {
            for f in &files {
                let p = ctx.path(f);
                let (mut root, fmt) = read(&p, &stdin)?;
                match (cmd, &value) {
                    ("-remove", _) => remove(&mut root, keypath)?,
                    (_, Some(v)) => {
                        let edit = if cmd == "-insert" { Edit::Insert } else { Edit::Replace };
                        set(&mut root, keypath, v.clone(), edit, append)?;
                    }
                    _ => unreachable!(),
                }
                let data = encode(&root, fmt, false)?;
                write_to(ctx, output, &p, &data)?;
            }
            Ok(0)
        }
        "-extract" => {
            for f in &files {
                let p = ctx.path(f);
                let (mut root, _) = read(&p, &stdin)?;
                let v = lookup(&mut root, &split_keypath(keypath))
                    .ok_or_else(|| Failure::new(format!("Could not extract value, error: No value at that key path or invalid key path: {keypath}")))?
                    .clone();
                if let Some(t) = expect
                    && type_name(&v) != t {
                        return Err(Failure::new(format!("Value at [{keypath}] expected to be {t} but is {}", type_name(&v))));
                    }
                let data = if fmt_name == "raw" { format!("{}\n", raw(&v)?).into_bytes() } else {
                    encode(&v, format_name(fmt_name)?, readable)?
                };
                write_to(ctx, Some(output.unwrap_or("-")), &p, &data)?;
            }
            Ok(0)
        }
        "-p" => {
            for f in &files {
                let (v, _) = read(&ctx.path(f), &stdin)?;
                let data = encode(&v, Format::Xml, false)?;
                ctx.out(data);
            }
            Ok(0)
        }
        "-help" | "--help" | "-h" => {
            ctx.out("plutil (ounce-bridge): -lint, -convert, -insert, -replace, -remove, -extract, -p\n");
            Ok(0)
        }
        other => Err(Failure::usage(format!("unsupported command {other}"))),
    }
}
