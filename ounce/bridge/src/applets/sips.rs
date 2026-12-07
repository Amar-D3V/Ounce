//! `sips`: the image conversions nxnative asks macOS's sips for (the game icon: JPEG to PNG, scaled), with the `image`
//! crate. `sips [-s format png|jpeg] [-z <height> <width>] [-Z <max size>] <input> --out <output>` (`-o` too).

use crate::{AppletResult, Ctx, Failure};
use image::{imageops::FilterType, ImageFormat};

pub fn main(ctx: &mut Ctx, args: &[String]) -> AppletResult {
    let (mut format, mut size, mut max, mut out, mut input) = (None::<ImageFormat>, None::<(u32, u32)>, None::<u32>, None::<String>, None::<String>);
    let mut i = 0;
    let num = |s: Option<&String>, what: &str| -> Result<u32, Failure> {
        s.and_then(|v| v.parse().ok()).ok_or_else(|| Failure::usage(format!("{what} needs a number")))
    };
    while i < args.len() {
        match args[i].as_str() {
            "-s" | "--setProperty" => {
                let (k, v) = (args.get(i + 1), args.get(i + 2));
                if k.map(String::as_str) != Some("format") { return Err(Failure::usage("only -s format <png|jpeg> is supported")); }
                format = Some(match v.map(|s| s.to_ascii_lowercase()).as_deref() {
                    Some("png") => ImageFormat::Png,
                    Some("jpeg" | "jpg") => ImageFormat::Jpeg,
                    other => return Err(Failure::usage(format!("unsupported format {}", other.unwrap_or("(none)")))),
                });
                i += 3;
            }
            "-z" | "--resampleHeightWidth" => { size = Some((num(args.get(i + 1), "-z")?, num(args.get(i + 2), "-z")?)); i += 3; }
            "-Z" | "--resampleHeightWidthMax" => { max = Some(num(args.get(i + 1), "-Z")?); i += 2; }
            "--out" | "-o" => { out = args.get(i + 1).cloned(); i += 2; }
            s if s.starts_with('-') => return Err(Failure::usage(format!("unsupported option {s}"))),
            s => { if input.replace(s.to_string()).is_some() { return Err(Failure::usage("one input image at a time")); } i += 1; }
        }
    }
    let input = input.ok_or_else(|| Failure::usage("no input image"))?;
    let src = ctx.path(&input);
    let mut img = image::open(&src).map_err(|e| Failure::new(format!("{}: {e}", src.display())))?;
    if let Some((h, w)) = size { img = img.resize_exact(w, h, FilterType::Lanczos3); }
    if let Some(m) = max { if img.width().max(img.height()) > m { img = img.resize(m, m, FilterType::Lanczos3); } }
    let dst = ctx.path(out.as_deref().unwrap_or(&input));
    let format = match format { Some(f) => f, None => ImageFormat::from_path(&dst).unwrap_or(ImageFormat::Png) };
    let img = if format == ImageFormat::Jpeg { image::DynamicImage::ImageRgb8(img.to_rgb8()) } else { img };
    img.save_with_format(&dst, format).map_err(|e| Failure::new(format!("{}: {e}", dst.display())))?;
    ctx.out(format!("{}\n  {}\n", src.display(), dst.display()));
    Ok(0)
}
