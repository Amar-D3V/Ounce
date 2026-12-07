//! `ounce-embed`: turns the embedded-code assembly nxnative's `gen_embed.py` writes into a data-only Mach-O dylib
//! (the game framework's binary), with no assembler or linker.
//!
//! nxnative puts the rewritten game modules into sections of the app's executable (`clang` assembles `embed.S`,
//! `ld` links it with the host). Its loader can read those sections from any loaded image instead
//! (`dm_set_game_image_header`, dm/host/front.h), so Ounce keeps the host prebuilt and puts the game's sections in a
//! framework of their own. They are plain bytes without symbols or relocations, so this applet lays them out as
//! Apple's `ld` does for `clang -dynamiclib embed.S -lSystem -Wl,-segprot,...`: segments in the order __TEXT,
//! __DATA, then the others as they appear; every section aligned as asked (gen_embed.py: 16K).
//!
//! Accepted assembly (what gen_embed.py emits): comments, `.section <segment>,<section>`, `.p2align <n>`,
//! `.incbin "<file>", <offset>, <length>`, `.space <n>`, `.ascii "<text>"`, `.quad <v>, ...`.
//!
//! Usage: `ounce-embed <file.S> -o <out> [-install_name <name>] [-target arm64-apple-ios<version>|arm64-apple-macos<version>]
//! [-segprot <segment> <max> <init> | -Wl,-segprot,<segment>,<max>,<init>]...`. The output is unsigned: sign it with
//! `codesign` (the IPA step signs every binary).

use std::collections::BTreeMap;
use std::fs::File;
use std::io::{BufWriter, Read, Seek, SeekFrom, Write};

use crate::{AppletResult, Ctx, Failure};

const PAGE: u64 = 0x4000;
const VM_READ: u32 = 1;
const VM_WRITE: u32 = 2;
const VM_EXECUTE: u32 = 4;

fn r(x: u64, a: u64) -> u64 { (x + a - 1) & !(a - 1) }

/// A run of a section's bytes: part of a file, or zeros, or literal bytes.
#[derive(Debug, Clone, PartialEq)]
enum Piece {
    File { path: String, offset: u64, len: u64 },
    Zero(u64),
    Bytes(Vec<u8>),
}

impl Piece {
    fn len(&self) -> u64 {
        match self { Piece::File { len, .. } | Piece::Zero(len) => *len, Piece::Bytes(b) => b.len() as u64 }
    }
}

#[derive(Debug, Default)]
struct Section {
    segment: String,
    name: String,
    align: u32,
    size: u64,
    pieces: Vec<Piece>,
}

impl Section {
    fn push(&mut self, p: Piece) {
        self.size += p.len();
        self.pieces.push(p);
    }
}

fn number(s: &str) -> Result<u64, Failure> {
    let s = s.trim();
    let v = if let Some(h) = s.strip_prefix("0x").or_else(|| s.strip_prefix("0X")) { u64::from_str_radix(h, 16) } else { s.parse() };
    v.map_err(|_| Failure::new(format!("not a number: {s}")))
}

fn quoted(s: &str) -> Result<(String, &str), Failure> {
    let s = s.trim_start();
    let body = s.strip_prefix('"').ok_or_else(|| Failure::new(format!("expected a string: {s}")))?;
    let mut out = String::new();
    let mut chars = body.char_indices();
    while let Some((i, c)) = chars.next() {
        match c {
            '"' => return Ok((out, &body[i + 1..])),
            '\\' => match chars.next() {
                Some((_, 'n')) => out.push('\n'),
                Some((_, 't')) => out.push('\t'),
                Some((_, '0')) => out.push('\0'),
                Some((_, c)) => out.push(c),
                None => break,
            },
            c => out.push(c),
        }
    }
    Err(Failure::new(format!("unterminated string: {s}")))
}

/// The sections of the assembly, in the order they first appear.
fn parse(text: &str, file_len: &dyn Fn(&str) -> Result<u64, Failure>) -> Result<Vec<Section>, Failure> {
    let mut sections: Vec<Section> = vec![];
    let mut cur: Option<usize> = None;
    for (no, raw) in text.lines().enumerate() {
        let line = raw.split("//").next().unwrap().trim();
        if line.is_empty() { continue; }
        let at = |e: Failure| Failure::new(format!("line {}: {}", no + 1, e.message));
        let (dir, rest) = line.split_once(char::is_whitespace).unwrap_or((line, ""));
        let rest = rest.trim();
        if dir == ".section" {
            let mut parts = rest.split(',').map(str::trim);
            let (seg, sect) = (parts.next().unwrap_or(""), parts.next().unwrap_or(""));
            if seg.is_empty() || sect.is_empty() || seg.len() > 16 || sect.len() > 16 {
                return Err(at(Failure::new(format!("bad section {rest}"))));
            }
            cur = Some(match sections.iter().position(|s| s.segment == seg && s.name == sect) {
                Some(i) => i,
                None => {
                    sections.push(Section { segment: seg.into(), name: sect.into(), align: 0, ..Default::default() });
                    sections.len() - 1
                }
            });
            continue;
        }
        let s = &mut sections[cur.ok_or_else(|| at(Failure::new(format!("{dir} before any .section"))))?];
        match dir {
            ".p2align" => {
                let n = number(rest.split(',').next().unwrap()).map_err(at)? as u32;
                if n > 20 { return Err(at(Failure::new("alignment above 2^20"))); }
                s.align = s.align.max(n);
                let pad = r(s.size, 1 << n) - s.size;
                if pad > 0 { s.push(Piece::Zero(pad)); }
            }
            ".incbin" => {
                let (path, tail) = quoted(rest).map_err(at)?;
                let nums: Vec<&str> = tail.split(',').map(str::trim).filter(|x| !x.is_empty()).collect();
                let total = file_len(&path).map_err(at)?;
                let offset = nums.first().map(|n| number(n)).transpose().map_err(at)?.unwrap_or(0);
                let len = nums.get(1).map(|n| number(n)).transpose().map_err(at)?.unwrap_or(total.saturating_sub(offset));
                if offset + len > total {
                    return Err(at(Failure::new(format!("{path}: {offset:#x}+{len:#x} is past its end ({total:#x})"))));
                }
                if len > 0 { s.push(Piece::File { path, offset, len }); }
            }
            ".space" | ".zero" | ".skip" => {
                let n = number(rest.split(',').next().unwrap()).map_err(at)?;
                if n > 0 { s.push(Piece::Zero(n)); }
            }
            ".ascii" => {
                let (t, _) = quoted(rest).map_err(at)?;
                s.push(Piece::Bytes(t.into_bytes()));
            }
            ".quad" => {
                let mut b = vec![];
                for v in rest.split(',') { b.extend_from_slice(&number(v).map_err(at)?.to_le_bytes()); }
                s.push(Piece::Bytes(b));
            }
            d => return Err(at(Failure::new(format!("unsupported directive {d}")))),
        }
    }
    Ok(sections)
}

struct Segment {
    name: String,
    sections: Vec<usize>,
    vmaddr: u64,
    size: u64,
    maxprot: u32,
    initprot: u32,
}

fn prot(s: &str) -> Result<u32, Failure> {
    let mut p = 0;
    for c in s.chars() {
        p |= match c { 'r' => VM_READ, 'w' => VM_WRITE, 'x' => VM_EXECUTE, '-' => 0, _ => return Err(Failure::usage(format!("bad protection {s}"))) };
    }
    Ok(p)
}

fn name16(s: &str) -> [u8; 16] {
    let mut b = [0u8; 16];
    b[..s.len()].copy_from_slice(s.as_bytes());
    b
}

/// "17.4" as Mach-O's xxxx.yy.zz nibbles.
fn version(s: &str) -> Result<u32, Failure> {
    let mut it = s.split('.').map(|p| p.parse::<u32>().map_err(|_| Failure::usage(format!("bad version {s}"))));
    let (a, b, c) = (it.next().unwrap()?, it.next().transpose()?.unwrap_or(0), it.next().transpose()?.unwrap_or(0));
    Ok(a << 16 | b << 8 | c)
}

pub fn main(ctx: &mut Ctx, args: &[String]) -> AppletResult {
    let mut input = None;
    let mut out = None;
    let mut install = "@rpath/Game.framework/Game".to_string();
    let (mut platform, mut minos) = (2u32, version("17.4")?);   // PLATFORM_IOS
    let mut segprot: BTreeMap<String, (u32, u32)> = BTreeMap::new();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        let mut val = |n: &str| it.next().cloned().ok_or_else(|| Failure::usage(format!("{n} needs a value")));
        match a.as_str() {
            "-o" => out = Some(val("-o")?),
            "-install_name" => install = val("-install_name")?,
            "-target" => {
                let t = val("-target")?;
                let (p, v) = if let Some(v) = t.strip_prefix("arm64-apple-ios") { (2, v) }
                    else if let Some(v) = t.strip_prefix("arm64-apple-macos") { (1, v) }
                    else { return Err(Failure::usage(format!("unsupported target {t}"))) };
                platform = p;
                minos = version(v)?;
            }
            "-segprot" => {
                let (s, m, i) = (val("-segprot")?, val("-segprot")?, val("-segprot")?);
                segprot.insert(s, (prot(&m)?, prot(&i)?));
            }
            s if s.starts_with("-Wl,-segprot,") => {
                let p: Vec<&str> = s["-Wl,-segprot,".len()..].split(',').collect();
                let [seg, m, i] = p.as_slice() else { return Err(Failure::usage(format!("bad {s}"))) };
                segprot.insert(seg.to_string(), (prot(m)?, prot(i)?));
            }
            s if s.starts_with('-') => return Err(Failure::usage(format!("unsupported option {s}"))),
            s => input = Some(s.to_string()),
        }
    }
    let input = input.ok_or_else(|| Failure::usage("no assembly file given"))?;
    let out = out.ok_or_else(|| Failure::usage("no output given (-o)"))?;
    let text = std::fs::read_to_string(ctx.path(&input)).map_err(|e| Failure::new(format!("{input}: {e}")))?;
    let file_len = |p: &str| std::fs::metadata(ctx.path(p)).map(|m| m.len()).map_err(|e| Failure::new(format!("{p}: {e}")));
    let sections = parse(&text, &file_len)?;
    if sections.is_empty() { return Err(Failure::new(format!("{input}: no sections"))); }

    // Segments as ld orders them: __TEXT, __DATA, then the others in order of appearance.
    let mut order: Vec<String> = vec!["__TEXT".into(), "__DATA".into()];
    for s in &sections { if !order.contains(&s.segment) { order.push(s.segment.clone()); } }
    let mut segs: Vec<Segment> = order.iter().filter_map(|n| {
        let idx: Vec<usize> = (0..sections.len()).filter(|&i| &sections[i].segment == n).collect();
        if idx.is_empty() && n != "__TEXT" { return None; }
        let (maxprot, initprot) = match n.as_str() {
            "__TEXT" => (VM_READ | VM_EXECUTE, VM_READ | VM_EXECUTE),
            _ => segprot.get(n).copied().unwrap_or((VM_READ | VM_WRITE, VM_READ | VM_WRITE)),
        };
        Some(Segment { name: n.clone(), sections: idx, vmaddr: 0, size: 0, maxprot, initprot })
    }).collect();
    if let Some(n) = segprot.keys().find(|n| !segs.iter().any(|s| &s.name == *n)) {
        return Err(Failure::new(format!("-segprot names {n}, which has no sections")));
    }

    // Load commands, to know where __TEXT's sections can start.
    let ncmd_sects = sections.len() as u64;
    let id_size = r(24 + install.len() as u64 + 1, 8);
    let libsystem = "/usr/lib/libSystem.B.dylib";
    let ls_size = r(24 + libsystem.len() as u64 + 1, 8);
    let cmds_size = segs.len() as u64 * 72 + ncmd_sects * 80 + 72 /* __LINKEDIT */ + id_size + 16 + 16 + 24 + 80 + 24 + 32 + 16 + 24 + ls_size + 16 + 16;
    let header_end = 32 + cmds_size;

    // Addresses: the file mirrors the address space (vmaddr == fileoff), every segment 16K aligned.
    let mut addr = 0u64;
    let mut sect_addr = vec![0u64; sections.len()];
    for seg in segs.iter_mut() {
        seg.vmaddr = addr;
        let mut at = if seg.name == "__TEXT" { r(header_end, PAGE) } else { addr };
        for &i in &seg.sections {
            at = r(at, 1 << sections[i].align);
            sect_addr[i] = at;
            at += sections[i].size;
        }
        seg.size = r(at.max(addr + 1), PAGE) - addr;
        addr += seg.size;
    }
    let text_size = segs[0].size;
    let linkedit_off = addr;
    let nseg = segs.len() as u32;

    // __LINKEDIT, as ld writes it for an image with nothing to bind or export.
    let mut le = vec![];
    let starts_off = 0x20u32;
    let starts_len = 4 + 4 * (nseg + 1);   // seg_count, then an offset (0: no fixups) per segment, __LINKEDIT included
    let imports_off = starts_off + starts_len;
    for v in [0u32, starts_off, imports_off, imports_off, 0, 1, 0] { le.extend_from_slice(&v.to_le_bytes()); }
    le.resize(starts_off as usize, 0);
    le.extend_from_slice(&(nseg + 1).to_le_bytes());
    le.resize(r(le.len() as u64 + 4 * (nseg as u64 + 1), 8) as usize, 0);
    let fixups_len = le.len() as u32;
    let trie_off = le.len() as u32;
    le.extend_from_slice(&[0; 8]);
    let fstarts_off = le.len() as u32;
    le.extend_from_slice(&[0; 8]);
    let str_off = le.len() as u32;
    le.extend_from_slice(b" \0\0\0\0\0\0\0");
    let le_base = linkedit_off as u32;

    // UUID from the layout and every piece, so the same input gives the same binary.
    let uuid = {
        use std::hash::{DefaultHasher, Hash, Hasher};
        let mut h1 = DefaultHasher::new();
        let mut h2 = DefaultHasher::new();
        0x6f756e6365u64.hash(&mut h2);
        for (i, s) in sections.iter().enumerate() {
            (&s.segment, &s.name, sect_addr[i], s.size).hash(&mut h1);
            (&s.segment, &s.name, sect_addr[i], s.size).hash(&mut h2);
        }
        let mut u = [0u8; 16];
        u[..8].copy_from_slice(&h1.finish().to_le_bytes());
        u[8..].copy_from_slice(&h2.finish().to_le_bytes());
        u[6] = (u[6] & 0x0f) | 0x30;
        u[8] = (u[8] & 0x3f) | 0x80;
        u
    };

    let mut h: Vec<u8> = vec![];
    let w32 = |h: &mut Vec<u8>, v: u32| h.extend_from_slice(&v.to_le_bytes());
    let w64 = |h: &mut Vec<u8>, v: u64| h.extend_from_slice(&v.to_le_bytes());
    let ncmds = nseg + 1 + 12;
    for v in [0xfeedfacfu32, 0x0100000c, 0, 6 /* MH_DYLIB */, ncmds, cmds_size as u32, 0x0010_0085, 0] { w32(&mut h, v); }
    for seg in &segs {
        w32(&mut h, 0x19);
        w32(&mut h, 72 + 80 * seg.sections.len() as u32);
        h.extend_from_slice(&name16(&seg.name));
        for v in [seg.vmaddr, seg.size, seg.vmaddr, seg.size] { w64(&mut h, v); }
        for v in [seg.maxprot, seg.initprot, seg.sections.len() as u32, 0] { w32(&mut h, v); }
        for &i in &seg.sections {
            let s = &sections[i];
            h.extend_from_slice(&name16(&s.name));
            h.extend_from_slice(&name16(&s.segment));
            w64(&mut h, sect_addr[i]);
            w64(&mut h, s.size);
            for v in [sect_addr[i] as u32, s.align, 0, 0, 0, 0, 0, 0] { w32(&mut h, v); }
        }
    }
    w32(&mut h, 0x19); w32(&mut h, 72);
    h.extend_from_slice(&name16("__LINKEDIT"));
    for v in [linkedit_off, PAGE, linkedit_off, le.len() as u64] { w64(&mut h, v); }
    for v in [VM_READ, VM_READ, 0, 0] { w32(&mut h, v); }
    // LC_ID_DYLIB
    let start = h.len();
    for v in [0xdu32, id_size as u32, 24, 1, 0, 0] { w32(&mut h, v); }
    h.extend_from_slice(install.as_bytes());
    h.resize(start + id_size as usize, 0);
    for v in [0x8000_0034u32, 16, le_base, fixups_len] { w32(&mut h, v); }   // LC_DYLD_CHAINED_FIXUPS
    for v in [0x8000_0033u32, 16, le_base + trie_off, 8] { w32(&mut h, v); }  // LC_DYLD_EXPORTS_TRIE
    for v in [0x2u32, 24, le_base + str_off, 0, le_base + str_off, 8] { w32(&mut h, v); }   // LC_SYMTAB
    w32(&mut h, 0xb); w32(&mut h, 80); for _ in 0..18 { w32(&mut h, 0); }   // LC_DYSYMTAB
    w32(&mut h, 0x1b); w32(&mut h, 24); h.extend_from_slice(&uuid);          // LC_UUID
    for v in [0x32u32, 32, platform, minos, minos, 1, 3 /* TOOL_LD */, 0] { w32(&mut h, v); }   // LC_BUILD_VERSION
    w32(&mut h, 0x2a); w32(&mut h, 16); w64(&mut h, 0);                       // LC_SOURCE_VERSION
    for v in [0x2cu32, 24, PAGE as u32, (text_size - PAGE) as u32, 0, 0] { w32(&mut h, v); }   // LC_ENCRYPTION_INFO_64
    let start = h.len();
    for v in [0xcu32, ls_size as u32, 24, 2, 0x0001_0000, 0x0001_0000] { w32(&mut h, v); }   // LC_LOAD_DYLIB libSystem
    h.extend_from_slice(libsystem.as_bytes());
    h.resize(start + ls_size as usize, 0);
    for v in [0x26u32, 16, le_base + fstarts_off, 8] { w32(&mut h, v); }      // LC_FUNCTION_STARTS
    for v in [0x29u32, 16, le_base + str_off, 0] { w32(&mut h, v); }          // LC_DATA_IN_CODE
    if h.len() as u64 != header_end { return Err(Failure::new(format!("internal: header {} != {header_end}", h.len()))); }

    // Write: header, then each section at its address, then __LINKEDIT.
    let op = ctx.path(&out);
    let f = File::create(&op).map_err(|e| Failure::new(format!("{}: {e}", op.display())))?;
    let mut w = BufWriter::with_capacity(1 << 20, f);
    w.write_all(&h)?;
    let mut pos = h.len() as u64;
    let mut order_idx: Vec<usize> = (0..sections.len()).collect();
    order_idx.sort_by_key(|&i| sect_addr[i]);
    let zeros = vec![0u8; 1 << 16];
    let fill = |w: &mut BufWriter<File>, mut n: u64| -> std::io::Result<()> {
        while n > 0 { let k = n.min(zeros.len() as u64) as usize; w.write_all(&zeros[..k])?; n -= k as u64; }
        Ok(())
    };
    let mut open: Option<(String, File)> = None;
    for i in order_idx {
        fill(&mut w, sect_addr[i] - pos)?;
        pos = sect_addr[i];
        for p in &sections[i].pieces {
            match p {
                Piece::Zero(n) => fill(&mut w, *n)?,
                Piece::Bytes(b) => w.write_all(b)?,
                Piece::File { path, offset, len } => {
                    if open.as_ref().map(|(p, _)| p != path).unwrap_or(true) {
                        let pp = ctx.path(path);
                        open = Some((path.clone(), File::open(&pp).map_err(|e| Failure::new(format!("{}: {e}", pp.display())))?));
                    }
                    let f = &mut open.as_mut().unwrap().1;
                    f.seek(SeekFrom::Start(*offset))?;
                    let copied = std::io::copy(&mut f.take(*len), &mut w)?;
                    if copied != *len { return Err(Failure::new(format!("{path}: short read"))); }
                }
            }
            pos += p.len();
        }
    }
    fill(&mut w, linkedit_off - pos)?;
    w.write_all(&le)?;
    w.flush()?;
    Ok(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parses_gen_embed_output() {
        let s = "// x\n    .section __TEXT,__dmmainx0\n    .p2align 14\n    .incbin \"m.bin\", 0x0, 0x10\n    .space 0x4\n    .section __DATA,__dm_nro_tab\n    .ascii \"ab\"\n    .quad 0x1, 2\n";
        let secs = parse(s, &|_| Ok(0x100)).unwrap();
        assert_eq!(secs.len(), 2);
        assert_eq!((secs[0].align, secs[0].size), (14, 0x14));
        assert_eq!(secs[1].size, 2 + 16);
        assert!(parse("    .incbin \"m\", 0, 0x200\n", &|_| Ok(0x100)).is_err());
    }
}
