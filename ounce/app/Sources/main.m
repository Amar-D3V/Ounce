// Ounce, first part: the shader test. It answers, on the iPhone itself, whether the game shaders can be compiled there without Xcode's
// metal / metallib tools, and how fast.
//   1. Compiling MSL source with the device's own compiler (newLibraryWithSource) and making pipelines from it:
//      time per shader, first run against a second run (the system's shader cache).
//   2. Writing a .metallib file on the device: a dynamic library serialized with serializeToURL, then loaded back the
//      way nxnative's host loads its libraries (newLibraryWithData) and as a dynamic library.
//   3. Binary archives made on the device: serialized, reloaded, and a pipeline made from them with no compile.
//   4. Optionally a folder of real translated shaders (.metal) picked in Files: each compiled, with failures listed.
// The report is shown, saved as Documents/shader_test.txt (visible in Files) and can be shared.

#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <sys/utsname.h>
#include <mach/mach_time.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <dlfcn.h>
#import "OuncePython.h"

void ounce_metal_source_stats(uint64_t *count, uint64_t *nanoseconds);   // ounce/runtime/OunceMetalSource.m

static double now_ms(void) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6;
}

static NSString *docs(NSString *name) {
    NSString *d = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [d stringByAppendingPathComponent:name];
}

static NSString *const kVertex =
    @"#include <metal_stdlib>\nusing namespace metal;\n"
     "struct V { float4 pos [[position]]; float2 uv; };\n"
     "vertex V probe_vs(uint vid [[vertex_id]], constant float4 *p [[buffer(0)]]) {\n"
     "  V o; o.pos = p[vid]; o.uv = p[vid].xy * 0.5 + 0.5; return o; }\n";

// A fragment shader the size of a typical translated one: texture reads, a loop, branches. `seed` makes each unique
// so the system's shader cache cannot answer for it.
static NSString *fragment_source(int seed) {
    return [NSString stringWithFormat:
        @"#include <metal_stdlib>\nusing namespace metal;\n"
         "struct V { float4 pos [[position]]; float2 uv; };\n"
         "struct U { float4 c[16]; };\n"
         "fragment float4 probe_fs(V in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> t0 [[texture(0)]],\n"
         "                         texture2d<float> t1 [[texture(1)]], sampler s [[sampler(0)]]) {\n"
         "  float4 acc = float4(0.0);\n"
         "  float2 uv = in.uv * %d.0 / 97.0;\n"
         "  for (int i = 0; i < 12; i++) {\n"
         "    float4 a = t0.sample(s, uv + float2(i) * 0.01 + u.c[i & 15].xy);\n"
         "    float4 b = t1.sample(s, uv.yx - float2(i) * 0.02);\n"
         "    acc += (a.x > b.y) ? a * b * u.c[(i + %d) & 15] : mix(a, b, fract(acc.w + %d.0 * 0.001));\n"
         "    uv = float2(dot(acc.xy, float2(%d.0, 1.0)), length(acc.zw)) * 0.001 + uv;\n"
         "  }\n"
         "  float l = dot(acc.rgb, float3(0.299, 0.587, 0.114));\n"
         "  return float4(pow(max(acc.rgb, 0.0), float3(1.0 / 2.2)) * (1.0 + l * %d.0 * 1e-4), 1.0);\n"
         "}\n", seed + 1, seed % 7, seed, seed % 13, seed];
}

static NSString *const kKernel =
    @"#include <metal_stdlib>\nusing namespace metal;\n"
     "extern float probe_scale(float x);\n"
     "kernel void probe_cs(device float *o [[buffer(0)]], uint i [[thread_position_in_grid]]) { o[i] = probe_scale(float(i)); }\n";

static NSString *const kDynamic =
    @"#include <metal_stdlib>\nusing namespace metal;\n"
     "float probe_scale(float x) { return x * 2.0 + 1.0; }\n"
     "kernel void probe_dyn_cs(device float *o [[buffer(0)]], uint i [[thread_position_in_grid]]) { o[i] = float(i) * 3.0; }\n";

@interface ShaderTest : NSObject
@property (nonatomic, strong) id<MTLDevice> dev;
@property (nonatomic, strong) NSMutableString *log;
@property (nonatomic, copy) void (^onLine)(NSString *);
@end

@implementation ShaderTest

- (instancetype)init {
    if ((self = [super init])) { _dev = MTLCreateSystemDefaultDevice(); _log = [NSMutableString new]; }
    return self;
}

- (void)line:(NSString *)fmt, ... NS_FORMAT_FUNCTION(1, 2) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    [self.log appendFormat:@"%@\n", s];
    [self.log writeToFile:docs(@"shader_test.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    if (self.onLine) self.onLine(s);
}

- (MTLRenderPipelineDescriptor *)pipelineWithVertex:(id<MTLFunction>)vs fragment:(id<MTLFunction>)fs {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = vs; d.fragmentFunction = fs;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    return d;
}

- (void)header {
    struct utsname u; uname(&u);
    NSInteger runs = [NSUserDefaults.standardUserDefaults integerForKey:@"runs"] + 1;
    [NSUserDefaults.standardUserDefaults setInteger:runs forKey:@"runs"];
    [self line:@"Ounce shader test, run %ld", (long)runs];
    [self line:@"Device %s, %@ %@, GPU %@", u.machine, UIDevice.currentDevice.systemName, UIDevice.currentDevice.systemVersion, self.dev.name];
    [self line:@"Apple GPU families: 7 %d, 8 %d, 9 %d; dynamic libraries supported: %d",
        [self.dev supportsFamily:MTLGPUFamilyApple7], [self.dev supportsFamily:MTLGPUFamilyApple8],
        [self.dev supportsFamily:MTLGPUFamilyApple9], self.dev.supportsDynamicLibraries];
}

// 1. Source compile: unique shaders (no cache), then the same ones again (in-process), and across runs.
- (void)sourceCompile {
    [self line:@"\n[1] Compiling MSL source on the device"];
    NSError *e = nil;
    id<MTLLibrary> vlib = [self.dev newLibraryWithSource:kVertex options:nil error:&e];
    if (!vlib) { [self line:@"FAIL vertex shader: %@", e]; return; }
    id<MTLFunction> vs = [vlib newFunctionWithName:@"probe_vs"];
    const int n = 60;
    double tLib = 0, tPso = 0, worst = 0; int ok = 0;
    for (int i = 0; i < n; i++) {
        double t0 = now_ms();
        id<MTLLibrary> lib = [self.dev newLibraryWithSource:fragment_source(i + 1000 * (int)[NSUserDefaults.standardUserDefaults integerForKey:@"runs"]) options:nil error:&e];
        double t1 = now_ms();
        if (!lib) { [self line:@"FAIL fragment %d: %@", i, e]; continue; }
        id<MTLRenderPipelineState> pso = [self.dev newRenderPipelineStateWithDescriptor:[self pipelineWithVertex:vs fragment:[lib newFunctionWithName:@"probe_fs"]] error:&e];
        double t2 = now_ms();
        if (!pso) { [self line:@"FAIL pipeline %d: %@", i, e]; continue; }
        ok++; tLib += t1 - t0; tPso += t2 - t1; worst = MAX(worst, t2 - t0);
    }
    [self line:@"%d/%d unique shaders: library %.1f ms, pipeline %.1f ms on average, slowest %.1f ms in all", ok, n, tLib / MAX(ok, 1), tPso / MAX(ok, 1), worst];
    [self line:@"Estimate for 10,000 shaders on one thread: %.0f s (library and pipeline)", (tLib + tPso) / MAX(ok, 1) * 10000 / 1000];
    // The same source again: the compiler's cache.
    double t0 = now_ms();
    for (int i = 0; i < 20; i++) [self.dev newLibraryWithSource:fragment_source(7) options:nil error:nil];
    [self line:@"Same source again: %.2f ms per library (cached)", (now_ms() - t0) / 20];
    // A fixed shader every run: on the second run this shows whether the system cache survives relaunches.
    t0 = now_ms();
    id<MTLLibrary> fixed = [self.dev newLibraryWithSource:fragment_source(424242) options:nil error:&e];
    id<MTLRenderPipelineState> pso = fixed ? [self.dev newRenderPipelineStateWithDescriptor:[self pipelineWithVertex:vs fragment:[fixed newFunctionWithName:@"probe_fs"]] error:&e] : nil;
    [self line:@"Fixed shader (same every run): %.1f ms%@", now_ms() - t0, pso ? @"" : @" FAILED"];
    // In parallel on every core.
    NSUInteger cores = NSProcessInfo.processInfo.activeProcessorCount;
    __block double sum = 0; __block int pok = 0;
    NSLock *lock = [NSLock new];
    int base = 5000 + 1000 * (int)[NSUserDefaults.standardUserDefaults integerForKey:@"runs"];
    t0 = now_ms();
    dispatch_apply(n, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
        NSError *err = nil;
        id<MTLLibrary> l = [self.dev newLibraryWithSource:fragment_source(base + (int)i) options:nil error:&err];
        id<MTLRenderPipelineState> p = l ? [self.dev newRenderPipelineStateWithDescriptor:[self pipelineWithVertex:vs fragment:[l newFunctionWithName:@"probe_fs"]] error:&err] : nil;
        [lock lock]; if (p) pok++; [lock unlock];
    });
    sum = now_ms() - t0;
    [self line:@"Parallel (%lu cores): %d/%d in %.0f ms, %.1f ms per shader -> 10,000 shaders in about %.0f s", (unsigned long)cores, pok, n, sum, sum / n, sum / n * 10000 / 1000];
}

// 2. A .metallib written on the device.
- (void)deviceMetallib {
    [self line:@"\n[2] Writing a .metallib on the device"];
    if (!self.dev.supportsDynamicLibraries) { [self line:@"SKIP: this GPU has no dynamic libraries"]; return; }
    NSError *e = nil;
    MTLCompileOptions *o = [MTLCompileOptions new];
    o.libraryType = MTLLibraryTypeDynamic;
    o.installName = @"@executable_path/test_dyn.metallib";
    id<MTLLibrary> lib = [self.dev newLibraryWithSource:kDynamic options:o error:&e];
    if (!lib) { [self line:@"FAIL dynamic library source: %@", e]; return; }
    id<MTLDynamicLibrary> dyn = [self.dev newDynamicLibrary:lib error:&e];
    if (!dyn) { [self line:@"FAIL newDynamicLibrary: %@", e]; return; }
    NSURL *url = [NSURL fileURLWithPath:docs(@"test_dyn.metallib")];
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    if (![dyn serializeToURL:url error:&e]) { [self line:@"FAIL serializeToURL: %@", e]; return; }
    NSData *bytes = [NSData dataWithContentsOfURL:url];
    const uint8_t *b = bytes.bytes;
    [self line:@"ok   serialized: %lu bytes, magic %c%c%c%c", (unsigned long)bytes.length, b[0], b[1], b[2], b[3]];
    // As nxnative's host loads its libraries.
    dispatch_data_t dd = dispatch_data_create(bytes.bytes, bytes.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    id<MTLLibrary> back = [self.dev newLibraryWithData:dd error:&e];
    if (!back) [self line:@"FAIL newLibraryWithData on it: %@", e];
    else {
        [self line:@"ok   newLibraryWithData: type %@, functions %@", back.type == MTLLibraryTypeDynamic ? @"dynamic" : @"executable", [back.functionNames componentsJoinedByString:@", "]];
        if (back.type == MTLLibraryTypeDynamic) {
            // Metal aborts (MTLReportFailure in -[_MTLFunction initWithName:...]) when asked for a function of a
            // dynamic library, so the serialized file cannot stand in for an executable shader library.
            [self line:@"FAIL it loads as a dynamic library: no entry function can be made from it (Metal aborts)"];
        } else {
            id<MTLFunction> f = [back newFunctionWithName:@"probe_dyn_cs"];
            id<MTLComputePipelineState> p = f ? [self.dev newComputePipelineStateWithFunction:f error:&e] : nil;
            [self line:@"%@ compute pipeline straight from that library%@", p ? @"ok  " : @"FAIL", p ? @"" : [NSString stringWithFormat:@": %@", e]];
            if (p) [self line:@"     %@", [self runCompute:p expect:3.0f add:0.0f]];
        }
    }
    id<MTLDynamicLibrary> dyn2 = [self.dev newDynamicLibraryWithURL:url error:&e];
    [self line:@"%@ newDynamicLibraryWithURL%@", dyn2 ? @"ok  " : @"FAIL", dyn2 ? @"" : [NSString stringWithFormat:@": %@", e]];
    if (dyn2) {   // Linked into an executable library, as a precompiled helper would be.
        MTLCompileOptions *k = [MTLCompileOptions new];
        k.libraries = @[dyn2];
        id<MTLLibrary> exe = [self.dev newLibraryWithSource:kKernel options:k error:&e];
        id<MTLFunction> f = [exe newFunctionWithName:@"probe_cs"];
        MTLComputePipelineDescriptor *cd = [MTLComputePipelineDescriptor new];
        cd.computeFunction = f; cd.preloadedLibraries = @[dyn2];
        id<MTLComputePipelineState> p = f ? [self.dev newComputePipelineStateWithDescriptor:cd options:0 reflection:nil error:&e] : nil;
        [self line:@"%@ executable library linked against the reloaded one%@", p ? @"ok  " : @"FAIL", p ? @"" : [NSString stringWithFormat:@": %@", e]];
        if (p) [self line:@"     %@", [self runCompute:p expect:2.0f add:1.0f]];
    }
}

- (NSString *)runCompute:(id<MTLComputePipelineState>)p expect:(float)mul add:(float)add {
    id<MTLBuffer> buf = [self.dev newBufferWithLength:64 * sizeof(float) options:MTLResourceStorageModeShared];
    id<MTLCommandQueue> q = [self.dev newCommandQueue];
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
    [enc setComputePipelineState:p]; [enc setBuffer:buf offset:0 atIndex:0];
    [enc dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [enc endEncoding]; [cb commit]; [cb waitUntilCompleted];
    float *f = buf.contents;
    for (int i = 0; i < 64; i++) if (f[i] != i * mul + add) return [NSString stringWithFormat:@"WRONG result at %d: %g", i, f[i]];
    return @"result correct on the GPU";
}

// 3. Binary archives (pipeline binaries) made on the device.
- (void)binaryArchive {
    [self line:@"\n[3] Binary archive made on the device"];
    NSError *e = nil;
    id<MTLLibrary> vlib = [self.dev newLibraryWithSource:kVertex options:nil error:&e];
    id<MTLLibrary> flib = [self.dev newLibraryWithSource:fragment_source(31337) options:nil error:&e];
    MTLRenderPipelineDescriptor *d = [self pipelineWithVertex:[vlib newFunctionWithName:@"probe_vs"] fragment:[flib newFunctionWithName:@"probe_fs"]];
    MTLBinaryArchiveDescriptor *ad = [MTLBinaryArchiveDescriptor new];
    id<MTLBinaryArchive> ar = [self.dev newBinaryArchiveWithDescriptor:ad error:&e];
    if (!ar || ![ar addRenderPipelineFunctionsWithDescriptor:d error:&e]) { [self line:@"FAIL adding a pipeline: %@", e]; return; }
    NSURL *url = [NSURL fileURLWithPath:docs(@"test_archive.bin")];
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    if (![ar serializeToURL:url error:&e]) { [self line:@"FAIL serialize: %@", e]; return; }
    ad.url = url;
    id<MTLBinaryArchive> back = [self.dev newBinaryArchiveWithDescriptor:ad error:&e];
    d.binaryArchives = @[back];
    double t0 = now_ms();
    id<MTLRenderPipelineState> p = back ? [self.dev newRenderPipelineStateWithDescriptor:d options:MTLPipelineOptionFailOnBinaryArchiveMiss reflection:nil error:&e] : nil;
    [self line:@"%@ pipeline from the reloaded archive without compiling (%.1f ms)%@", p ? @"ok  " : @"FAIL", now_ms() - t0, p ? @"" : [NSString stringWithFormat:@": %@", e]];
}

// 4. Real shaders from a folder.
- (void)compileFolder:(NSURL *)dir {
    [self line:@"\n[4] Shaders from %@", dir.lastPathComponent];
    BOOL scoped = [dir startAccessingSecurityScopedResource];
    NSDirectoryEnumerator *en = [NSFileManager.defaultManager enumeratorAtURL:dir includingPropertiesForKeys:nil options:0 errorHandler:nil];
    NSMutableArray<NSURL *> *files = [NSMutableArray new];
    for (NSURL *u in en) if ([u.pathExtension isEqualToString:@"metal"]) [files addObject:u];
    [files sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) { return [a.path compare:b.path]; }];
    __block int ok = 0, failed = 0; __block double total = 0, worst = 0; __block NSString *worstName = @"";
    NSLock *lock = [NSLock new];
    MTLCompileOptions *o = [MTLCompileOptions new];
    o.preserveInvariance = YES;   // as nxnative's host compiles its runtime sources
    if (@available(iOS 18.0, *)) o.mathMode = MTLMathModeRelaxed;
    double t0 = now_ms();
    dispatch_apply(files.count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
        NSString *src = [NSString stringWithContentsOfURL:files[i] encoding:NSUTF8StringEncoding error:nil];
        double a = now_ms(); NSError *err = nil;
        id<MTLLibrary> l = src ? [self.dev newLibraryWithSource:src options:o error:&err] : nil;
        double t = now_ms() - a;
        [lock lock];
        if (l) { ok++; total += t; if (t > worst) { worst = t; worstName = files[i].lastPathComponent; } }
        else if (failed++ < 10) [self line:@"FAIL %@: %@", files[i].lastPathComponent, [err.localizedDescription substringToIndex:MIN(300u, err.localizedDescription.length)]];
        [lock unlock];
    });
    double wall = now_ms() - t0;
    if (scoped) [dir stopAccessingSecurityScopedResource];
    [self line:@"%d compiled, %d failed of %lu; %.0f ms wall time, %.1f ms per shader on one thread, slowest %.0f ms (%@)", ok, failed, (unsigned long)files.count, wall, total / MAX(ok, 1), worst, worstName];
}

// 5. An Ounce source container (made by the bridge's metal / metallib), loaded as nxnative's host loads a .metallib:
// the Ounce runtime (ounce/runtime/OunceMetalSource.m, linked into this app) compiles it with the device's compiler.
- (void)sourceContainer {
    [self line:@"\n[5] Ounce source container through the runtime"];
    NSURL *url = [NSBundle.mainBundle URLForResource:@"container_test" withExtension:@"metallib"];
    NSData *bytes = url ? [NSData dataWithContentsOfURL:url] : nil;
    if (!bytes) { [self line:@"FAIL container_test.metallib is not in the app"]; return; }
    NSError *e = nil;
    dispatch_data_t d = dispatch_data_create(bytes.bytes, bytes.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    double t0 = now_ms();
    id<MTLLibrary> a = [self.dev newLibraryWithData:d error:&e];
    double t1 = now_ms();
    id<MTLLibrary> b = [self.dev newLibraryWithURL:url error:&e];
    double t2 = now_ms();
    for (id<MTLLibrary> lib in @[a ?: (id)NSNull.null, b ?: (id)NSNull.null]) {
        NSString *how = lib == a ? @"newLibraryWithData:" : @"newLibraryWithURL:";
        if ((id)lib == NSNull.null) { [self line:@"FAIL %@: %@", how, e]; continue; }
        id<MTLFunction> f = [lib newFunctionWithName:@"ounce_container_k"];
        id<MTLComputePipelineState> p = f ? [self.dev newComputePipelineStateWithFunction:f error:&e] : nil;
        [self line:@"%@ %@ (%.1f ms): %@", p ? @"ok  " : @"FAIL", how, lib == a ? t1 - t0 : t2 - t1, p ? [self runCompute:p expect:2.0f add:1.0f] : e];
    }
    uint64_t n = 0, ns = 0;
    ounce_metal_source_stats(&n, &ns);
    [self line:@"     the runtime compiled %llu container(s) in %.1f ms", n, ns / 1e6];
}

// 6. A game-code framework written by the bridge's ounce-embed (no assembler, no linker), loaded as nxnative's loader
// does when dm_set_game_image_header names it: its __TEXT code runs in place and after a vm_remap to another address
// (loader.c remaps the pieces), and its W segment is writable.
- (void)gameFramework {
    [self line:@"\n[6] Game-code framework made by ounce-embed"];
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"GameTest.framework/GameTest"];
    double t0 = now_ms();
    void *h = dlopen(path.fileSystemRepresentation, RTLD_NOW);
    if (!h) { [self line:@"FAIL dlopen: %s", dlerror()]; return; }
    const struct mach_header_64 *mh = NULL;
    for (uint32_t i = 0; i < _dyld_image_count(); i++)
        if (strstr(_dyld_get_image_name(i), "GameTest.framework/GameTest")) mh = (const void *)_dyld_get_image_header(i);
    if (!mh) { [self line:@"FAIL loaded, but not among the images"]; return; }
    [self line:@"ok   dlopen (%.1f ms)", now_ms() - t0];
    unsigned long xs = 0, ws = 0;
    uint8_t *x0 = getsectiondata(mh, "__TEXT", "__dmmainx0", &xs);
    uint8_t *w = getsectiondata(mh, "__DMmainW", "__img", &ws);
    [self line:@"%@ sections: x0 %lu bytes, W %lu bytes", x0 && w && xs == 0x4000 && ws == 0x4000 ? @"ok  " : @"FAIL", xs, ws];
    if (!x0 || !w) return;
    int (*f)(void) = (int (*)(void))x0;
    [self line:@"%@ code in its __TEXT runs in place: %d", f() == 42 ? @"ok  " : @"FAIL", f()];
    vm_address_t to = 0;
    vm_allocate(mach_task_self(), &to, 0x8000, VM_FLAGS_ANYWHERE);
    vm_address_t a = to; vm_prot_t cur = 0, max = 0;
    kern_return_t kr = vm_remap(mach_task_self(), &a, 0x4000, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(), (vm_address_t)x0, FALSE, &cur, &max, VM_INHERIT_NONE);
    if (kr != KERN_SUCCESS) { [self line:@"FAIL vm_remap: %d", kr]; return; }
    int (*g)(void) = (int (*)(void))a;
    [self line:@"%@ remapped to another address (prot %#x) it runs too: %d", g() == 42 ? @"ok  " : @"FAIL", cur, g()];
    w[0] = 'X';
    [self line:@"%@ W segment writable, holds the data (%c%c)", w[0] == 'X' && w[1] == 'W' ? @"ok  " : @"FAIL", w[0], w[1]];
}

// 7. The embedded Python that runs nxnative's build scripts: the modules the pipeline needs, the tool bridge behind
// subprocess, and nxnative's build script itself (ounce/python/app/ounce_selfcheck.py).
- (void)python {
    [self line:@"\n[7] Embedded Python for nxnative's build scripts"];
    double t0 = now_ms();
    NSString *err = nil;
    if (!ounce_python_start(&err)) { [self line:@"FAIL Python does not start: %@", err]; return; }
    [self line:@"ok   interpreter started (%.0f ms)", now_ms() - t0];
    NSMutableString *pending = [NSMutableString string];
    int code = ounce_python_run_module(@"ounce_selfcheck", @[ounce_python_nxnative_root()], ^(NSString *s) {
        [pending appendString:s];
        NSRange r;
        while ((r = [pending rangeOfString:@"\n"]).location != NSNotFound) {
            [self line:@"%@", [pending substringToIndex:r.location]];
            [pending deleteCharactersInRange:NSMakeRange(0, r.location + 1)];
        }
    });
    if (pending.length) [self line:@"%@", pending];
    [self line:@"%@ self-check exit code %d (%.0f ms in all)", code ? @"FAIL" : @"ok  ", code, now_ms() - t0];
}

// 8. A game's build with nxnative's own script, run on this device (ounce/python/app/ounce_build.py):
// `--ounce-build <build_ipa_from_nsp.py's arguments>`, where an argument that starts with Documents/ names a path in
// the app's Documents folder. The output goes to the screen and to Documents/build.txt; the screen stays on meanwhile
// (a locked phone suspends the app).
- (void)build:(NSArray<NSString *> *)raw {
    NSString *documents = docs(@"");
    NSMutableArray<NSString *> *args = [NSMutableArray array];
    for (NSString *a in raw) {
        if (![a hasPrefix:@"Documents/"]) { [args addObject:a]; continue; }
        NSString *p = [documents stringByAppendingString:[a substringFromIndex:9]];   // keeps a trailing /: an output folder, made here
        if ([p hasSuffix:@"/"]) [NSFileManager.defaultManager createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:nil];
        [args addObject:p];
    }
    NSString *path = docs(@"build.txt");
    [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil];
    NSFileHandle *f = [NSFileHandle fileHandleForWritingAtPath:path];
    dispatch_sync(dispatch_get_main_queue(), ^{ UIApplication.sharedApplication.idleTimerDisabled = YES; });
    double t0 = now_ms();
    NSMutableString *pending = [NSMutableString string];
    void (^out)(NSString *) = ^(NSString *s) {
        [f writeData:[s dataUsingEncoding:NSUTF8StringEncoding]];
        [pending appendString:s];
        NSRange r;
        while ((r = [pending rangeOfString:@"\n"]).location != NSNotFound) {
            NSString *l = [pending substringToIndex:r.location];
            [pending deleteCharactersInRange:NSMakeRange(0, r.location + 1)];
            [self.log appendFormat:@"%@\n", l];
            if (self.log.length > 200000) [self.log deleteCharactersInRange:NSMakeRange(0, self.log.length - 150000)];
            if (self.onLine) self.onLine(l);
        }
    };
    out([NSString stringWithFormat:@"[8] Build on this device: ounce_build %@\n", [args componentsJoinedByString:@" "]]);
    int code = ounce_python_run_module(@"ounce_build", args, out);
    if (pending.length) out(@"\n");
    out([NSString stringWithFormat:@"%@ build exit code %d (%.0f s)\n", code ? @"FAIL" : @"ok  ", code, (now_ms() - t0) / 1000]);
    [f closeFile];
    dispatch_async(dispatch_get_main_queue(), ^{ UIApplication.sharedApplication.idleTimerDisabled = NO; });
}

- (void)runAll {
    NSArray<NSString *> *argv = NSProcessInfo.processInfo.arguments;
    NSUInteger b = [argv indexOfObject:@"--ounce-build"];
    if (b != NSNotFound) { [self build:[argv subarrayWithRange:NSMakeRange(b + 1, argv.count - b - 1)]]; return; }
    [self header];
    // `--ounce-python`: only the Python step (the others take a while)
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--ounce-python"]) {
        [self python];
        [self line:@"\nDone. The report is in Files: On My iPhone / Ounce / shader_test.txt"];
        return;
    }
    [self sourceCompile];
    [self deviceMetallib];
    [self binaryArchive];
    [self sourceContainer];
    [self gameFramework];
    [self python];
    [self line:@"\nDone. The report is in Files: On My iPhone / Ounce / shader_test.txt"];
}
@end

@interface VC : UIViewController <UIDocumentPickerDelegate>
@property (nonatomic, strong) UITextView *text;
@property (nonatomic, strong) ShaderTest *test;
@end

@implementation VC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.test = [ShaderTest new];
    __weak VC *w = self;
    self.test.onLine = ^(NSString *s) { dispatch_async(dispatch_get_main_queue(), ^{ w.text.text = w.test.log; }); };
    UIButton *(^button)(NSString *, SEL) = ^(NSString *t, SEL a) {
        UIButton *b = [UIButton buttonWithConfiguration:UIButtonConfiguration.filledButtonConfiguration primaryAction:nil];
        [b setTitle:t forState:UIControlStateNormal];
        [b addTarget:w action:a forControlEvents:UIControlEventTouchUpInside];
        return b;
    };
    UIStackView *bar = [[UIStackView alloc] initWithArrangedSubviews:@[button(@"Run", @selector(run)), button(@"Shader folder", @selector(pick)), button(@"Share", @selector(share))]];
    bar.distribution = UIStackViewDistributionFillEqually; bar.spacing = 8;
    self.text = [UITextView new];
    self.text.editable = NO;
    self.text.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    UIStackView *v = [[UIStackView alloc] initWithArrangedSubviews:@[bar, self.text]];
    v.axis = UILayoutConstraintAxisVertical; v.spacing = 8; v.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:v];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[v.topAnchor constraintEqualToAnchor:g.topAnchor constant:8], [v.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
        [v.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12], [v.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12]]];
    self.text.text = @"Tap Run. Then close the app completely, open it again and tap Run once more: the second run shows whether the shader cache survives.";
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // `--ounce-autorun` (xcrun devicectl device process launch ... --ounce-autorun): run the test at once, so it can
    // be driven from the Mac without touching the phone.
    static BOOL once;
    NSArray<NSString *> *argv = NSProcessInfo.processInfo.arguments;
    if (!once && ([argv containsObject:@"--ounce-autorun"] || [argv containsObject:@"--ounce-build"])) { once = YES; [self run]; }
}
- (void)run { dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [self.test runAll]; }); }
- (void)pick {
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder]];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *u = urls.firstObject;
    if (u) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [self.test compileFolder:u]; });
}
- (void)share {
    NSURL *u = [NSURL fileURLWithPath:docs(@"shader_test.txt")];
    UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:@[u] applicationActivities:nil];
    a.popoverPresentationController.sourceView = self.view;
    [self presentViewController:a animated:YES completion:nil];
}
@end

// iOS 27 requires the scene life cycle: a window made in application:didFinishLaunchingWithOptions: stays black.
@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation SceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [VC new];
    [self.window makeKeyAndVisible];
}
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation AppDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)opts { return YES; }
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session
                              options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:@"Default" sessionRole:session.role];
    c.delegateClass = SceneDelegate.class;
    return c;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class)); }
}
