//! `xcrun`: runs a tool by name (`xcrun [-sdk <sdk>] <tool> <args>`) through the bridge, and answers the SDK
//! queries the pipeline makes. There is no Xcode on iOS: the SDK facts come from the environment
//! (`OUNCE_SDK_<SDK>_PATH`, `OUNCE_SDK_<SDK>_VERSION`, `OUNCE_SDK_<SDK>_BUILD_VERSION`, e.g. `OUNCE_SDK_IPHONEOS_VERSION`),
//! which the Ounce app sets from what it ships; `--find <tool>` answers `$OUNCE_TOOL_DIR/<tool>` for tools the
//! bridge provides.

use crate::{AppletResult, Ctx, Failure, Invocation};

fn sdk_fact(ctx: &Ctx, sdk: &str, fact: &str) -> Result<String, Failure> {
    let key = format!("OUNCE_SDK_{}_{fact}", sdk.to_ascii_uppercase().replace(['.', '-'], "_"));
    ctx.inv.env.get(&key).cloned()
        .ok_or_else(|| Failure::new(format!("SDK \"{sdk}\" cannot be located ({key} is not set)")))
}

pub fn main(ctx: &mut Ctx, args: &[String]) -> AppletResult {
    let mut sdk = ctx.inv.env.get("SDKROOT").cloned().unwrap_or_else(|| "macosx".into());
    let mut i = 0;
    while i < args.len() {
        let a = args[i].as_str();
        let next = |i: usize| args.get(i + 1).cloned().ok_or_else(|| Failure::usage(format!("{a} needs a value")));
        match a {
            "-sdk" | "--sdk" => { sdk = next(i)?; i += 2; }
            "--toolchain" => { next(i)?; i += 2; }
            "--kill-cache" | "-k" | "-l" | "--log" | "-v" | "--verbose" | "-n" | "--no-cache" | "-r" | "--run" => i += 1,
            "--show-sdk-path" => { let v = sdk_fact(ctx, &sdk, "PATH")?; ctx.out(format!("{v}\n")); return Ok(0); }
            "--show-sdk-version" => { let v = sdk_fact(ctx, &sdk, "VERSION")?; ctx.out(format!("{v}\n")); return Ok(0); }
            "--show-sdk-build-version" => { let v = sdk_fact(ctx, &sdk, "BUILD_VERSION")?; ctx.out(format!("{v}\n")); return Ok(0); }
            "--show-sdk-platform-path" => { let v = sdk_fact(ctx, &sdk, "PLATFORM_PATH")?; ctx.out(format!("{v}\n")); return Ok(0); }
            "-f" | "--find" => {
                let tool = next(i)?;
                if !crate::provides(&tool) {
                    return Err(Failure::new(format!("unable to find utility \"{tool}\", not a developer tool or in PATH")));
                }
                let dir = ctx.inv.env.get("OUNCE_TOOL_DIR").cloned().unwrap_or_else(|| "/ounce/bin".into());
                ctx.out(format!("{dir}/{tool}\n"));
                return Ok(0);
            }
            "--version" => { ctx.out("xcrun version 70 (ounce-bridge)\n"); return Ok(0); }
            s if s.starts_with('-') => return Err(Failure::usage(format!("unsupported option {s}"))),
            _ => break,
        }
    }
    let Some(tool) = args.get(i) else { return Err(Failure::usage("no tool given")) };
    let mut env = ctx.inv.env.clone();
    env.insert("SDKROOT".into(), sdk);
    let inv = Invocation { argv: args[i..].to_vec(), cwd: ctx.inv.cwd.clone(), env, stdin: ctx.inv.stdin.clone() };
    let o = crate::run(&inv);
    if o.code == crate::NOT_PROVIDED && !crate::provides(tool) {
        return Err(Failure { code: 72, message: format!("unable to find utility \"{tool}\", not a developer tool or in PATH") });
    }
    ctx.out(o.stdout);
    ctx.err(o.stderr);
    Ok(o.code)
}
