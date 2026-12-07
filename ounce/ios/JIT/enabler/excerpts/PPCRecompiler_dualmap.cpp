// SPDX-License-Identifier: MPL-2.0
// Verbatim excerpt of Ounce 7c20941c17bf774bdf7d89c7dc8808addc91c47c, src/Cafe/HW/Espresso/Recompiler/PPCRecompiler.h lines 19-26 and PPCRecompiler.cpp lines 65-481 (dual-mapped JIT memory, TXM handshake, JIT arena).

struct DualMapRegion
{
    void*  rwAlias  = nullptr;
    void*  rxAlias  = nullptr;
    size_t size     = 0;
};

struct JITAlloc { void* rw; void* rx; };

static bool s_dualMapJITEnabled = false;
static PPCRecompilerThreadPool s_threadPool;

bool PPCRecompiler_isDualMapJITEnabled()
{
    return s_dualMapJITEnabled;
}

#if defined(__APPLE__)
extern "C" int csops(pid_t pid, int ops, void* useraddr, size_t usersize);

constexpr uint32_t CS_DEBUGGED = 0x10000000;

bool checkDebugged() {
    int flags = 0;

    int result = csops(getpid(), 0, &flags, sizeof(flags));
    return (result == 0) && ((flags & CS_DEBUGGED) != 0);
}
#else
bool checkDebugged() {
    return true;
}
#endif

#if defined(__APPLE__) && defined(__aarch64__)

#include <fcntl.h>
#include <mach/mach.h>

extern "C" {

__attribute__((noinline, optnone, naked))
void* BreakGetJITMapping(void *addr, size_t len) {
    asm("mov x16, #1 \n"
        "brk #0xf00d \n"
        "ret");
}

__attribute__((noinline,optnone,naked))
void JIT26Detach(void) {
    asm("mov x16, #0 \n"
        "brk #0xf00d \n"
        "ret");
}

__attribute__((noinline,optnone,naked))
void* BreakMarkJITMapping(size_t bytes) {
    asm("brk #0x69 \n"
        "ret");
}

}

static int PPCRecompiler_readBoolEnvVar(const char* name)
{
    const char* value = std::getenv(name);
    if (value == nullptr || *value == '\0')
    {
        return -1;
    }

    if (strcmp(value, "1") == 0)
    {
        return 1;
    }

    if (strcmp(value, "0") == 0)
    {
        return 0;
    }

    return -1;
}

static int PPCRecompiler_getAppleOsMajorVersion()
{
#if BOOST_OS_IOS
    char versionBuffer[32] = {};
    size_t versionLength = sizeof(versionBuffer);

    if (sysctlbyname("kern.osproductversion", versionBuffer, &versionLength, nullptr, 0) != 0)
    {
        return 0;
    }

    versionBuffer[sizeof(versionBuffer) - 1] = '\0';
    return atoi(versionBuffer);
#else
    return 0;
#endif
}

static bool PPCRecompiler_shouldUseDualMapByDefault()
{
#if BOOST_OS_IOS
    return PPCRecompiler_getAppleOsMajorVersion() >= 26;
#else
    return false;
#endif
}

bool PPCRecompiler_readTXMEnvVar()
{
    if (!s_dualMapJITEnabled) { return false; }

    return PPCRecompiler_readBoolEnvVar("HAS_TXM") == 1;
}

// The TXM handshake is a brk that the debugger has to answer. When the debugger is attached but does not serve it
// yet (the JIT helper is still starting, or LiveContainer's debugger does not speak the protocol), the brk comes
// back as SIGTRAP and would kill the app. The handler turns that into "no mapping" so the start can retry or fall
// back to the interpreter.
static std::atomic<bool> s_jitBreakServed{false};
static std::atomic<bool> s_jitBreakGaveUp{false};
static volatile sig_atomic_t s_jitBreakUnanswered = 0;
static struct sigaction s_jitBreakPrevAction;

static void PPCRecompiler_jitBreakHandler(int sig, siginfo_t* info, void* context)
{
    auto* uc = (ucontext_t*)context;
    const uint64_t pc = __darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
    const uint64_t fn = (uint64_t)(uintptr_t)&BreakGetJITMapping;
    if (pc >= fn && pc < fn + 12)
    {
        s_jitBreakUnanswered = 1;
        uc->uc_mcontext->__ss.__x[0] = 0;
        __darwin_arm_thread_state64_set_pc_fptr(uc->uc_mcontext->__ss, (void*)(uintptr_t)(pc + 4));
        return;
    }
    if ((s_jitBreakPrevAction.sa_flags & SA_SIGINFO) && s_jitBreakPrevAction.sa_sigaction)
    {
        s_jitBreakPrevAction.sa_sigaction(sig, info, context);
        return;
    }
    signal(sig, SIG_DFL);
}

static void* PPCRecompiler_requestJitMapping(size_t size)
{
    if (s_jitBreakGaveUp.load())
        return nullptr;

    constexpr int kAttempts = 10;
    for (int attempt = 1; attempt <= kAttempts; attempt++)
    {
        struct sigaction act = {};
        act.sa_sigaction = PPCRecompiler_jitBreakHandler;
        act.sa_flags = SA_SIGINFO;
        sigemptyset(&act.sa_mask);

        s_jitBreakUnanswered = 0;
        sigaction(SIGTRAP, &act, &s_jitBreakPrevAction);
        void* mapping = BreakGetJITMapping(nullptr, size);
        sigaction(SIGTRAP, &s_jitBreakPrevAction, nullptr);

        if (!s_jitBreakUnanswered)
        {
            s_jitBreakServed = true;
            return mapping;
        }
        cemuLog_log(LogType::Force, "JIT: the debugger did not answer the memory request (try {} of {}), waiting", attempt, kAttempts);
        if (attempt < kAttempts)
            sleep(1);
    }

    s_jitBreakGaveUp = true;
    cemuLog_log(LogType::Force, "JIT: the debugger never answered, so the JIT cannot start. Running the interpreter instead.");
    return nullptr;
}

static void PPCRecompiler_finishJitMappingSession()
{
    static std::atomic<bool> s_txmDetached{false};
    if (PPCRecompiler_readTXMEnvVar() && s_jitBreakServed.load() && !s_txmDetached.exchange(true))
    {
        cemuLog_log(LogType::Force, "Recompiler: detaching TXM debugger after JIT mapping");
        JIT26Detach();
    }
}

DualMapRegion PPCRecompiler_allocateDualMap(size_t size)
{
    DualMapRegion r;
    r.size = size;

    void* rxPtr = nullptr;

    if (PPCRecompiler_readTXMEnvVar())
    {
        rxPtr = PPCRecompiler_requestJitMapping(size);
        if (s_jitBreakGaveUp.load())
            return r;
    }

    if (!rxPtr)
        rxPtr = mmap(nullptr, size, PROT_READ | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0);

    if (!rxPtr || rxPtr == MAP_FAILED)
        return r;

    vm_address_t rwAddr = 0;
    vm_prot_t curProt = VM_PROT_NONE, maxProt = VM_PROT_NONE;

    kern_return_t kr = vm_remap(
        mach_task_self(), &rwAddr, (vm_size_t)size, 0, VM_FLAGS_ANYWHERE,
        mach_task_self(), (vm_address_t)rxPtr, FALSE,
        &curProt, &maxProt, VM_INHERIT_NONE);

    cemuLog_log(LogType::Force, "[DualMap] vm_remap: kr={} rwAddr={:p} curProt={} maxProt={}",
        kr, (void*)rwAddr, curProt, maxProt);
    if (kr != KERN_SUCCESS)
    {
        munmap(rxPtr, size);
        return r;
    }

    kr = vm_protect(mach_task_self(), rwAddr, (vm_size_t)size, FALSE, VM_PROT_READ | VM_PROT_WRITE);
    cemuLog_log(LogType::Force, "[DualMap] vm_protect(RW): kr={}", kr);
    if (kr != KERN_SUCCESS)
    {
        vm_deallocate(mach_task_self(), rwAddr, (vm_size_t)size);
        munmap(rxPtr, size);
        return r;
    }

    r.rxAlias = rxPtr;
    r.rwAlias = (void*)rwAddr;

    return r;
}

#endif

#if !defined(__APPLE__) || !defined(__aarch64__)

static int PPCRecompiler_readBoolEnvVar(const char* name)
{
    const char* value = std::getenv(name);
    if (value == nullptr || *value == '\0')
    {
        return -1;
    }

    if (strcmp(value, "1") == 0)
    {
        return 1;
    }

    if (strcmp(value, "0") == 0)
    {
        return 0;
    }

    return -1;
}

static bool PPCRecompiler_shouldUseDualMapByDefault()
{
    return false;
}

DualMapRegion PPCRecompiler_allocateDualMap(size_t size)
{
    (void)size;
    return {};
}

#endif

void PPCRecompiler_flushInstructionCache(void* codePtr, size_t codeSize)
{
#if defined(_WIN32)
    FlushInstructionCache(GetCurrentProcess(), codePtr, codeSize);
#elif defined(__APPLE__) && defined(__aarch64__)
    sys_icache_invalidate(codePtr, codeSize);
#elif !defined(ARCH_X86_64)
    __builtin___clear_cache((char*)codePtr, (char*)codePtr + codeSize);
#else
    (void)codePtr;
    (void)codeSize;
#endif
}

struct DualMapArena
{
    DualMapRegion region;
    std::mutex mutex;
    std::map<size_t, size_t> freeRanges;

    bool init(size_t size)
    {
        region = PPCRecompiler_allocateDualMap(size);
        if (!region.rwAlias || !region.rxAlias)
        {
            cemuLog_log(LogType::Force, "JIT arena: allocation failed (rw={:p} rx={:p} size={}MB)",
                region.rwAlias, region.rxAlias, size / 1024 / 1024);
            region = {};
            return false;
        }
        reset();
        cemuLog_log(LogType::Force, "JIT arena: rw={:p} rx={:p} size={}MB",
            region.rwAlias, region.rxAlias, size / 1024 / 1024);
        return true;
    }

    DualMapRegion alloc(size_t size)
    {
        if (!size || size > std::numeric_limits<size_t>::max() - 15)
            return {};
        size = (size + 15) & ~size_t(15);
        std::lock_guard lock(mutex);
        for (auto it = freeRanges.begin(); it != freeRanges.end(); ++it)
        {
            if (it->second < size)
                continue;
            const size_t pos = it->first;
            auto range = freeRanges.extract(it);
            if (range.mapped() > size)
            {
                range.key() += size;
                range.mapped() -= size;
                freeRanges.insert(std::move(range));
            }
            return {(uint8*)region.rwAlias + pos, (uint8*)region.rxAlias + pos, size};
        }
        PerfTelemetry::Get().jitArenaAllocFails.fetch_add(1, std::memory_order_relaxed);
        cemuLog_log(LogType::Force, "JIT arena: no free range for {} bytes", size);
        return {};
    }

    void release(const DualMapRegion& allocation)
    {
        if (!allocation.rwAlias || !allocation.size)
            return;
        PerfTelemetry::Get().jitArenaReleases.fetch_add(1, std::memory_order_relaxed);
        const size_t pos = (uint8*)allocation.rwAlias - (uint8*)region.rwAlias;
        cemu_assert(pos <= region.size && allocation.size <= region.size - pos);
        std::lock_guard lock(mutex);
        auto next = freeRanges.lower_bound(pos);
        cemu_assert(next == freeRanges.end() || pos + allocation.size <= next->first);
        if (next != freeRanges.begin())
        {
            auto previous = std::prev(next);
            cemu_assert(previous->first + previous->second <= pos);
            if (previous->first + previous->second == pos)
            {
                previous->second += allocation.size;
                if (next != freeRanges.end() && previous->first + previous->second == next->first)
                {
                    previous->second += next->second;
                    freeRanges.erase(next);
                }
                return;
            }
        }
        if (next != freeRanges.end() && pos + allocation.size == next->first)
        {
            auto range = freeRanges.extract(next);
            range.key() = pos;
            range.mapped() += allocation.size;
            freeRanges.insert(std::move(range));
        }
        else
        {
            freeRanges.emplace(pos, allocation.size);
        }
    }

    void reset(bool releasePages = true)
    {
        std::lock_guard lock(mutex);
        freeRanges.clear();
        if (region.size)
            freeRanges.emplace(0, region.size);

#if BOOST_OS_IOS
        if (releasePages && region.rwAlias && region.size)
            madvise(region.rwAlias, region.size, MADV_FREE);
#else
        (void)releasePages;
#endif
    }

    size_t usedBytes()
    {
        std::lock_guard lock(mutex);
        size_t free = 0;
        for (const auto& r : freeRanges)
            free += r.second;
        return region.size > free ? region.size - free : 0;
    }
};

static DualMapArena s_jitArena;

DualMapRegion PPCRecompiler_allocateJitArena(size_t size)
{
    return s_jitArena.alloc(size);
}

void PPCRecompiler_releaseJitArena(const DualMapRegion& region)
{
    s_jitArena.release(region);
}

void PPCRecompiler_freeDualMap(const DualMapRegion& region)
{
#if defined(__APPLE__) && defined(__aarch64__)
    if (region.rwAlias)
        vm_deallocate(mach_task_self(), (vm_address_t)region.rwAlias, region.size);
    if (region.rxAlias)
        munmap(region.rxAlias, region.size);
#else
    (void)region;
#endif
}
