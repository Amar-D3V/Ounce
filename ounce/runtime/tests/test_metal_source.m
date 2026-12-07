// Mac check of OunceMetalSource.m with containers made by the bridge's metal / metallib:
// loads them as nxnative's host does (newLibraryWithData:, newLibraryWithURL:), runs a kernel, and checks that a
// real metallib still loads through Metal unchanged. Usage: test_metal_source <container.metallib> <apple.metallib>
#import <Metal/Metal.h>
#include <stdio.h>
void ounce_metal_source_stats(uint64_t *count, uint64_t *nanoseconds);
static int fails;
static void check(const char *name, BOOL ok, NSError *e) {
    printf("%s %s%s%s\n", ok ? "ok  " : "FAIL", name, e ? ": " : "", e ? e.localizedDescription.UTF8String : "");
    fails += !ok;
}
static BOOL run(id<MTLDevice> dev, id<MTLLibrary> lib, float add) {
    id<MTLFunction> f = [lib newFunctionWithName:@"k"];
    id<MTLComputePipelineState> p = f ? [dev newComputePipelineStateWithFunction:f error:nil] : nil;
    if (!p) return NO;
    id<MTLBuffer> b = [dev newBufferWithLength:64 * 4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cb = [[dev newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
    [enc setComputePipelineState:p]; [enc setBuffer:b offset:0 atIndex:0];
    [enc dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [enc endEncoding]; [cb commit]; [cb waitUntilCompleted];
    float *v = b.contents;
    for (int i = 0; i < 64; i++) if (v[i] != i * 2.0f + add) return NO;
    return YES;
}
int main(int argc, char **argv) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        NSError *e = nil;
        NSData *d = [NSData dataWithContentsOfFile:@(argv[1])];
        dispatch_data_t dd = dispatch_data_create(d.bytes, d.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        id<MTLLibrary> lib = [dev newLibraryWithData:dd error:&e];
        check("container through newLibraryWithData:", lib != nil, e);
        if (lib) check("its kernel runs correctly", run(dev, lib, 1.0f), nil);
        e = nil;
        id<MTLLibrary> lib2 = [dev newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&e];
        check("container through newLibraryWithURL:", lib2 && run(dev, lib2, 1.0f), e);
        e = nil;
        NSData *a = [NSData dataWithContentsOfFile:@(argv[2])];
        dispatch_data_t ad = dispatch_data_create(a.bytes, a.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        id<MTLLibrary> real = [dev newLibraryWithData:ad error:&e];
        check("a real metallib still loads through Metal", real && run(dev, real, 1.0f), e);
        e = nil;
        const char junk[] = "OUNCEMSL\x01\0\0\0\0\0\0\0\xff\xff\0\0";
        dispatch_data_t jd = dispatch_data_create(junk, sizeof junk - 1, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        id<MTLLibrary> bad = [dev newLibraryWithData:jd error:&e];
        check("a truncated container is handed to Metal, which refuses it", bad == nil && e != nil, nil);
        uint64_t n, ns; ounce_metal_source_stats(&n, &ns);
        printf("     %llu compiled from source in %.1f ms\n", n, ns / 1e6);
    }
    return fails != 0;
}
