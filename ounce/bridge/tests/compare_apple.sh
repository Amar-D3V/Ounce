#!/bin/sh
# Checks the bridge's tools against Apple's on a Mac: the same commands through Apple's plutil / codesign and
# through ounce-tool must give the same property lists, and signatures Apple's codesign accepts.
# Usage: tests/compare_apple.sh <path to ounce-tool>
set -u
T=$1; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fail=0; ok() { echo "ok   $*"; }; bad() { echo "FAIL $*"; fail=1; }
same_plist() {   # same content (as parsed), and say whether the bytes match too
    python3 -c 'import plistlib,sys; a,b=(plistlib.load(open(p,"rb")) for p in sys.argv[1:3]); sys.exit(a!=b)' "$1" "$2" || return 1
    cmp -s "$1" "$2" && echo bytes || echo content
}
cat > "$W/base.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>Ounce</string>
	<key>Nested</key><dict><key>a.b</key><integer>1</integer><key>list</key><array><string>x</string><string>y</string></array></dict>
	<key>Flag</key><false/>
</dict>
</plist>
P
run_both() {   # <name> <plutil args...> with FILE standing for the file to edit
    name=$1; shift
    for who in apple ours; do
        cp "$W/base.plist" "$W/$who.plist"
        args=$(printf '%s\n' "$@" | sed "s#^FILE\$#$W/$who.plist#")
        if [ $who = apple ]; then (IFS='
'; /usr/bin/plutil $args) > "$W/$who.out" 2>&1; else (IFS='
'; "$T" plutil $args) > "$W/$who.out" 2>&1; fi
        echo $? > "$W/$who.code"
    done
    if ! cmp -s "$W/apple.code" "$W/ours.code"; then bad "$name: exit $(cat "$W/apple.code") (Apple) vs $(cat "$W/ours.code")"; return; fi
    if r=$(same_plist "$W/apple.plist" "$W/ours.plist"); then ok "$name (exit $(cat "$W/ours.code"), file same $r)"; else bad "$name: files differ"; diff "$W/apple.plist" "$W/ours.plist" | head -5; fi
}
run_both 'replace string' -replace DMTitleID -string 0100000000010000 -- FILE
run_both 'replace bool' -replace MetalCaptureEnabled -bool true -- FILE
run_both 'replace negative integer' -replace Count -integer -5 FILE
run_both 'string that looks like an option' -replace Odd -string -x FILE
run_both 'insert existing fails' -insert CFBundleName -string X FILE
run_both 'nested key path' -replace Nested.list.1 -string z FILE
run_both "array index past the end fails" -replace Nested.list.9 -string z FILE
run_both 'escaped dot' -replace 'Nested.a\.b' -integer 7 FILE
run_both 'remove' -remove Flag FILE
run_both 'remove missing fails' -remove Nope FILE
run_both 'convert binary1' -convert binary1 FILE
run_both 'convert xml1' -convert xml1 FILE
for who in apple ours; do
    if [ $who = apple ]; then P=/usr/bin/plutil; else P="$T plutil"; fi
    $P -convert json -o - "$W/base.plist" > "$W/$who.json" 2>&1
    $P -convert json -r -o - "$W/base.plist" > "$W/$who.rjson" 2>&1
    $P -extract Nested.list.0 raw "$W/base.plist" > "$W/$who.raw" 2>&1
    $P -extract Nested xml1 -o - "$W/base.plist" > "$W/$who.xml" 2>&1
done
for k in json rjson raw; do
    if python3 -c 'import json,sys; a,b=(open(p).read() for p in sys.argv[1:3]); sys.exit(not(a==b or (sys.argv[3]!="raw" and json.loads(a)==json.loads(b))))' "$W/apple.$k" "$W/ours.$k" "$k"; then
        cmp -s "$W/apple.$k" "$W/ours.$k" && ok "$k output (same bytes)" || ok "$k output (same value)"
    else bad "$k output differs"; diff "$W/apple.$k" "$W/ours.$k" | head -5; fi
done
r=$(same_plist "$W/apple.xml" "$W/ours.xml") && ok "extract xml1 (same $r)" || bad "extract xml1 differs"

# codesign: sign Mac and iOS executables ad hoc with entitlements; Apple's codesign must accept them and show them.
cat > "$W/ent.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.developer.kernel.increased-memory-limit</key><true/>
	<key>get-task-allow</key><true/>
</dict>
</plist>
P
printf 'int main(void){return 42;}\n' > "$W/m.c"
clang -O1 -o "$W/mac" "$W/m.c" && clang -target arm64-apple-ios15.0 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" -O1 -o "$W/ios" "$W/m.c" || { bad "test executables did not build"; exit 1; }
for b in mac ios; do
    codesign --remove-signature "$W/$b" 2>/dev/null
    "$T" codesign --sign - --entitlements "$W/ent.plist" "$W/$b" > "$W/s.out" 2>&1 || { bad "$b: ounce codesign failed: $(cat "$W/s.out")"; continue; }
    codesign -v "$W/$b" 2> "$W/v.out" && ok "$b: Apple's codesign verifies our signature" || bad "$b: Apple's codesign rejects it: $(cat "$W/v.out")"
    codesign -d --entitlements :- "$W/$b" 2>/dev/null > "$W/e.plist"
    python3 -c 'import plistlib,sys; sys.exit(plistlib.load(open(sys.argv[1],"rb"))!=plistlib.load(open(sys.argv[2],"rb")))' "$W/e.plist" "$W/ent.plist" && ok "$b: Apple's codesign reads our entitlements" || bad "$b: entitlements differ"
    codesign -d -vvv "$W/$b" 2>&1 | grep -q 'flags=0x2(adhoc)' && ok "$b: ad hoc" || bad "$b: not ad hoc: $(codesign -d -vvv "$W/$b" 2>&1 | grep flags)"
    "$T" codesign -d --entitlements - "$W/$b" > /dev/null 2>&1 && ok "$b: our codesign -d finds the entitlements (build_ipa.sh's check)" || bad "$b: our codesign -d"
    "$T" codesign --sign - "$W/$b" > /dev/null 2>&1 && bad "$b: signing a signed file without --force should fail" || ok "$b: refuses to re-sign without --force"
done
# Running needs a signature without entitlements: this macOS kills ad-hoc executables that claim any (Apple's own
# codesign output included), so the entitlement checks above stop at Apple's verification.
clang -o "$W/run" "$W/m.c" && codesign --remove-signature "$W/run" && "$T" codesign -s - "$W/run" > /dev/null 2>&1 && "$W/run"; [ $? = 42 ] && ok "mac: an executable we signed runs" || bad "mac: an executable we signed does not run"
clang -o "$W/run2" "$W/m.c" && codesign -f -s - "$W/run2" 2>/dev/null && "$T" codesign -f -s - "$W/run2" > /dev/null 2>&1 && codesign -v "$W/run2" 2>/dev/null && "$W/run2"; [ $? = 42 ] && ok "re-sign an Apple-signed executable with --force" || bad "re-sign with --force"
# xcrun dispatch
"$T" xcrun -sdk iphoneos plutil -lint "$W/base.plist" > /dev/null 2>&1 && ok "xcrun runs a bridge tool" || bad "xcrun dispatch"
"$T" xcrun nosuchtool > /dev/null 2>&1; [ $? = 72 ] && ok "xcrun: unknown tool gives exit 72 as Apple's" || bad "xcrun unknown tool exit"
exit $fail
