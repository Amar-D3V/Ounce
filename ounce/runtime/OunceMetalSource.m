// Ounce runtime: compiles the shader libraries Ounce's bridge packs as MSL source (its `metal` / `metallib` write an
// Ounce source container instead of AIR, which only Apple's offline compiler can make) with the device's own Metal
// compiler, when nxnative's host loads them. Linked into the game's executable next to the host; the host's files
// stay as they are: -[MTLDevice newLibraryWithData:error:] and -newLibraryWithURL:error: are wrapped on the device
// classes, and anything that is not a container goes to Metal unchanged.
// Container (little endian): "OUNCEMSL", u32 version 1, u32 flags, u32 source length, source (ounce/bridge/src/applets/metal.rs).

#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <os/log.h>
#include <stdio.h>
#include <stdatomic.h>
#include <string.h>

enum {
    OUNCE_METAL4 = 1u << 0,
    OUNCE_MATH_RELAXED = 1u << 1,
    OUNCE_MATH_SAFE = 1u << 2,
    OUNCE_PRESERVE_INVARIANCE = 1u << 3,
    OUNCE_WRAPV = 1u << 4,
    OUNCE_HEADER = 1u << 5,
};

static const char kMagic[8] = {'O', 'U', 'N', 'C', 'E', 'M', 'S', 'L'};
static atomic_uint_fast64_t g_compiled, g_compile_ns;

static uint32_t le32(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }

/// The source and flags of an Ounce container, or nil when the bytes are something else (a real metallib).
static NSString *container_source(const void *bytes, size_t len, uint32_t *flags) {
    const uint8_t *b = bytes;
    if (len < 20 || memcmp(b, kMagic, 8) || le32(b + 8) != 1) return nil;
    uint32_t n = le32(b + 16);
    if ((size_t)n > len - 20) return nil;
    *flags = le32(b + 12);
    return [[NSString alloc] initWithBytes:b + 20 length:n encoding:NSUTF8StringEncoding];
}

static MTLCompileOptions *options_for(uint32_t flags) {
    MTLCompileOptions *o = [MTLCompileOptions new];
    if (flags & OUNCE_METAL4) {
        if (@available(iOS 26.0, macOS 26.0, *)) o.languageVersion = MTLLanguageVersion4_0;
    } else if (@available(iOS 18.0, macOS 15.0, *)) {
        o.languageVersion = MTLLanguageVersion3_2;   // nxnative's iOS libraries target iOS 18 (ios_metal.py IOS_MIN_FLAG): MSL 3.2
    }
    if (@available(iOS 18.0, macOS 15.0, *)) {
        if (flags & OUNCE_MATH_RELAXED) o.mathMode = MTLMathModeRelaxed;
        else if (flags & OUNCE_MATH_SAFE) o.mathMode = MTLMathModeSafe;
    }
    o.preserveInvariance = (flags & OUNCE_PRESERVE_INVARIANCE) != 0;
    if (flags & OUNCE_WRAPV) {
        static atomic_flag once = ATOMIC_FLAG_INIT;
        if (!atomic_flag_test_and_set(&once))
            fprintf(stderr, "[ounce] shaders asked for -fwrapv, which Metal's runtime compiler does not offer: signed integer overflow is undefined in them\n");
    }
    return o;
}

static id<MTLLibrary> compile(id<MTLDevice> dev, NSString *src, uint32_t flags, NSError **err) {
    if (flags & OUNCE_HEADER) {
        if (err) *err = [NSError errorWithDomain:@"OunceMetalSource" code:1 userInfo:@{NSLocalizedDescriptionKey: @"an Ounce header container is not a library"}];
        return nil;
    }
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NSError *e = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:options_for(flags) error:&e];
    uint64_t dt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0;
    uint64_t n = atomic_fetch_add(&g_compiled, 1) + 1;
    uint64_t ns = atomic_fetch_add(&g_compile_ns, dt) + dt;
    // The host's log (stderr): every failure, and the running count at 1, 2, 4, 8, ... libraries
    if (!lib) fprintf(stderr, "[RED] [ounce] a shader source container does not compile: %s\n", e.localizedDescription.UTF8String ?: "?");
    else if ((n & (n - 1)) == 0) fprintf(stderr, "[ounce] compiled %llu shader source container(s) on this device, %.1f ms in all\n", n, ns / 1e6);
    if (err) *err = e;
    return lib;
}

// Both methods are in the "new" family: they return a retained object. The blocks below are not, so they return it
// as a retained raw pointer, and the originals are called through types that hand their +1 result on untouched.
typedef void *(*DataImp)(id, SEL, dispatch_data_t, NSError **);
typedef void *(*URLImp)(id, SEL, NSURL *, NSError **);

static void wrap(Class cls) {
    static NSMutableSet *done;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ done = [NSMutableSet new]; });
    @synchronized (done) {
        if ([done containsObject:cls]) return;
        [done addObject:cls];
    }
    SEL sd = @selector(newLibraryWithData:error:);
    Method md = class_getInstanceMethod(cls, sd);
    if (md) {
        DataImp orig = (DataImp)method_getImplementation(md);
        IMP imp = imp_implementationWithBlock(^void *(id self, dispatch_data_t data, NSError **err) {
            __block NSString *src = nil; __block uint32_t flags = 0;
            // Only the start is needed to tell a container; map it contiguously only then.
            size_t len = dispatch_data_get_size(data);
            if (len >= 20) {
                const void *bytes = NULL; size_t n = 0;
                dispatch_data_t mapped = dispatch_data_create_map(data, &bytes, &n);   // keeps bytes alive while used
                src = container_source(bytes, n, &flags);
                (void)mapped;
            }
            if (src) return (__bridge_retained void *)compile(self, src, flags, err);
            return orig(self, sd, data, err);
        });
        method_setImplementation(md, imp);
    }
    SEL su = @selector(newLibraryWithURL:error:);
    Method mu = class_getInstanceMethod(cls, su);
    if (mu) {
        URLImp orig = (URLImp)method_getImplementation(mu);
        IMP imp = imp_implementationWithBlock(^void *(id self, NSURL *url, NSError **err) {
            NSData *head = nil;
            NSFileHandle *fh = url.isFileURL ? [NSFileHandle fileHandleForReadingFromURL:url error:nil] : nil;
            if (fh) { head = [fh readDataUpToLength:8 error:nil]; [fh closeAndReturnError:nil]; }
            if (head.length == 8 && !memcmp(head.bytes, kMagic, 8)) {
                NSData *all = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:err];
                uint32_t flags = 0;
                NSString *src = all ? container_source(all.bytes, all.length, &flags) : nil;
                if (src) return (__bridge_retained void *)compile(self, src, flags, err);
            }
            return orig(self, su, url, err);
        });
        method_setImplementation(mu, imp);
    }
}

/// Libraries compiled from Ounce containers so far, and the time spent compiling them.
void ounce_metal_source_stats(uint64_t *count, uint64_t *nanoseconds) {
    if (count) *count = atomic_load(&g_compiled);
    if (nanoseconds) *nanoseconds = atomic_load(&g_compile_ns);
}

__attribute__((constructor)) static void ounce_metal_source_install(void) {
    @autoreleasepool {
#if TARGET_OS_OSX
        for (id<MTLDevice> d in MTLCopyAllDevices()) wrap(object_getClass(d));
#else
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        if (d) wrap(object_getClass(d));
#endif
    }
}
