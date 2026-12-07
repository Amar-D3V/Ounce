#!/bin/bash
# Checks ounce-embed against Apple's assembler and linker on assembly shaped like gen_embed.py's, then loads its dylib
# with dyld and reads the sections back. Usage: ounce/bridge/tests/embed_mac.sh <ounce-tool>
set -eu
T=$1; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; cd "$W"
head -c 40000 /dev/urandom > m.bin
cat > e.S <<'S'
// shaped like dm/ios/tools/gen_embed.py's output
    .section __TEXT,__dmmainx0
    .p2align 14
    .incbin "m.bin", 0x0, 0x4000
    .p2align 14
    .section __DMmainW,__img
    .p2align 14
    .incbin "m.bin", 0x4000, 0x5c40
    .space 0x3c0
    .p2align 14
    .section __TEXT,__dmmainx1
    .p2align 14
    .incbin "m.bin", 0x8000
    .p2align 14
    .section __DATA,__dm_nro_tab
    .p2align 3
    .ascii "abc"
    .space 29
    .quad 0x0, 0x4000
S
fail=0
xcrun -sdk iphoneos clang -target arm64-apple-ios17.4 -dynamiclib -nostdlib -lSystem e.S -o ref.dylib -Wl,-segprot,__DMmainW,rw,rw -install_name @rpath/Game.framework/Game
"$T" ounce-embed e.S -o ours.dylib -Wl,-segprot,__DMmainW,rw,rw -target arm64-apple-ios17.4
if cmp -s <(tail -c +16385 ref.dylib) <(tail -c +16385 ours.dylib); then echo "ok   sections and __LINKEDIT byte-identical to Apple's ld"; else echo "FAIL contents differ from Apple's ld"; fail=1; fi
# Load commands: the same, apart from ld's empty __text section, tool versions and the UUID
norm() { otool -lv "$1" | sed 1d | python3 -c 'import sys,re
blocks=re.split(r"(?m)^(?=Section$|Load command)", sys.stdin.read())
print("".join(b for b in blocks if not re.search(r"sectname __text\n", b)))' | grep -vE 'uuid|sdk|time stamp|version|cmdsize|nsects'; }
if diff <(norm ref.dylib) <(norm ours.dylib) > diff.txt; then echo "ok   load commands match Apple's ld"; else echo "FAIL load commands differ:"; head -20 diff.txt; fail=1; fi
"$T" ounce-embed e.S -o mac.dylib -Wl,-segprot,__DMmainW,rw,rw -target arm64-apple-macos14.0 -install_name @rpath/Game
"$T" codesign -s - mac.dylib
cat > l.c <<'C'
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>
int main(void) {
  if (!dlopen("./mac.dylib", RTLD_NOW)) { printf("FAIL dlopen: %s\n", dlerror()); return 1; }
  static unsigned char m[40000]; FILE *f = fopen("m.bin", "rb"); fread(m, 1, sizeof m, f); fclose(f);
  for (uint32_t i = 0; i < _dyld_image_count(); i++) if (strstr(_dyld_get_image_name(i), "mac.dylib")) {
    const struct mach_header_64 *mh = (const void *)_dyld_get_image_header(i); unsigned long a, b, c, d;
    unsigned char *x0 = getsectiondata(mh, "__TEXT", "__dmmainx0", &a), *w = getsectiondata(mh, "__DMmainW", "__img", &b);
    unsigned char *x1 = getsectiondata(mh, "__TEXT", "__dmmainx1", &c), *t = getsectiondata(mh, "__DATA", "__dm_nro_tab", &d);
    int ok = x0 && a == 0x4000 && !memcmp(x0, m, a) && w && b == 0x8000 && !memcmp(w, m + 0x4000, 0x5c40)
          && x1 && c == 0x4000 && !memcmp(x1, m + 0x8000, 40000 - 0x8000) && t && d == 48 && !memcmp(t, "abc", 3);
    if (ok) w[0] ^= 1;   /* the W segment is writable */
    printf("%s dyld loads it and every section reads back\n", ok ? "ok  " : "FAIL"); return !ok;
  }
  printf("FAIL image not found\n"); return 1;
}
C
clang -w l.c -o l && ./l || fail=1
exit $fail
