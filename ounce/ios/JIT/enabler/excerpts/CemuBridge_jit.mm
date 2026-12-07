// SPDX-License-Identifier: MPL-2.0
// Verbatim excerpt of Ounce 7c20941c17bf774bdf7d89c7dc8808addc91c47c, src/ios/Bridge/CemuBridge.mm lines 101 and 871-982 (TXM detection, JIT environment, JIT probe).

int csops(pid_t pid, unsigned int ops, void* useraddr, size_t usersize);

bool ios_has_txm_classic()
{
    if ([NSProcessInfo processInfo].isiOSAppOnMac)
        return false;
    static NSString* const kImg4 = @"usr/standalone/firmware/FUD/Ap,TrustedExecutionMonitor.img4";
    if (NSString* boot = ios_first_entry_with_length(@"/System/Volumes/Preboot", 36))
    {
        if (NSString* file = ios_first_entry_with_length([boot stringByAppendingPathComponent:@"boot"], 96))
            return access([[file stringByAppendingPathComponent:kImg4] fileSystemRepresentation], F_OK) == 0;
    }
    if (NSString* preboot = ios_first_entry_with_length(@"/private/preboot", 96))
        return access([[preboot stringByAppendingPathComponent:kImg4] fileSystemRepresentation], F_OK) == 0;
    return false;
}

bool ios_chip(char& series, int& number)
{
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device)
        return false;
    NSString* name = device.name.uppercaseString;
    NSRegularExpression* re = [NSRegularExpression regularExpressionWithPattern:@"APPLE\\s+([MA])(\\d+)" options:0 error:nil];
    NSTextCheckingResult* m = [re firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
    if (!m)
        return false;
    series = (char)[[name substringWithRange:[m rangeAtIndex:1]] characterAtIndex:0];
    number = [[name substringWithRange:[m rangeAtIndex:2]] intValue];
    return true;
}

bool ios_os_at_least(NSInteger major, NSInteger minor)
{
    return [[NSProcessInfo processInfo] isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){major, minor, 0}];
}

bool ios_has_txm()
{
    char series = 0;
    int number = 0;
    const bool known = ios_chip(series, number);
    if (ios_os_at_least(27, 0))
    {
        if (known && series == 'A')
            return number > 12;
        return true;
    }
    if (ios_os_at_least(26, 6) && !ios_has_txm_classic())
    {
        if (!known)
            return false;
        return series == 'M' ? number >= 2 : number >= 15;
    }
    return ios_has_txm_classic();
}

void ios_configure_jit_environment()
{
    if (ios_os_at_least(19, 0))
    {
        const bool txm = ![NSProcessInfo processInfo].isiOSAppOnMac && ios_has_txm();
        setenv("DUAL_MAPPED_JIT", "1", 1);
        setenv("HAS_TXM", txm ? "1" : "0", 1);
    }
    else
    {
        setenv("HAS_TXM", "0", 1);
    }
    cemu_bridge_log_checkpoint((std::string("JIT environment: DUAL_MAPPED_JIT=") + (getenv("DUAL_MAPPED_JIT") ? getenv("DUAL_MAPPED_JIT") : "unset") +
        " HAS_TXM=" + (getenv("HAS_TXM") ? getenv("HAS_TXM") : "unset")).c_str());
}

bool ios_process_is_debugged(uint32_t& flagsOut)
{
    flagsOut = 0;
    return csops(getpid(), 0  , &flagsOut, sizeof(flagsOut)) == 0 && (flagsOut & 0x10000000u) != 0;
}

bool ios_jit_probe_impl()
{
    // CS_DEBUGGED stays set after the JIT helper let go, so the flag alone doesn't prove JIT works right now.
    // Where the recompiler maps its code like PPCRecompiler_allocateDualMap (not on TXM), map a page the same way.
    const char* dual = getenv("DUAL_MAPPED_JIT");
    const char* txm = getenv("HAS_TXM");
    if (!dual || strcmp(dual, "1") != 0 || (txm && strcmp(txm, "1") == 0))
        return true;
    const size_t size = 16384;
    void* rx = mmap(nullptr, size, PROT_READ | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (rx == MAP_FAILED)
    {
        cemu_bridge_log_checkpoint("JIT probe: the system refused executable memory");
        return false;
    }
    vm_address_t rw = 0;
    vm_prot_t curProt = VM_PROT_NONE, maxProt = VM_PROT_NONE;
    kern_return_t kr = vm_remap(mach_task_self(), &rw, (vm_size_t)size, 0, VM_FLAGS_ANYWHERE,
                                mach_task_self(), (vm_address_t)rx, FALSE, &curProt, &maxProt, VM_INHERIT_NONE);
    bool ok = false;
    if (kr == KERN_SUCCESS)
    {
        ok = vm_protect(mach_task_self(), rw, (vm_size_t)size, FALSE, VM_PROT_READ | VM_PROT_WRITE) == KERN_SUCCESS;
        vm_deallocate(mach_task_self(), rw, (vm_size_t)size);
    }
    munmap(rx, size);
    if (!ok)
        cemu_bridge_log_checkpoint("JIT probe: couldn't make a writable alias of executable memory");
    return ok;
}

namespace {
    struct IosDeviceFacts
    {
        std::string model;
