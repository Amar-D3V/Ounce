// SPIRV-Cross's command-line tool (its main.cpp, at nxnative's pinned commit with nxnative's patch) as a library the Ounce tool bridge calls in-process: iOS
// apps cannot start executables. ounce_spirv_cross_run runs main() with the command's arguments in the command's working directory; what it prints is
// collected from the process's standard output and error, which point to temporary files for the length of a run (runs are serialized). The tool's exit()
// calls end the run with that code instead of the app.
// With OUNCE_PARALLEL_TOOLS=1 in the command's environment (the app's experimental setting) a run whose working directory is the process's runs alongside others, as
// the executables do on the Mac: SPIRV-Cross writes only through main.cpp's printf / fprintf(stderr), which go to the run's own files here (by thread), and the
// library keeps its state in the compiler objects of the run.
#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <limits>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <fcntl.h>
#include <unistd.h>

namespace {
struct ToolExit { int code; };
}
[[noreturn]] static void ounce_tool_exit(int code) { throw ToolExit{code}; }

#include "spirv_cpp.hpp"   // main.cpp's own includes first, so that the redirections below apply to main.cpp's code only
#include "spirv_cross_util.hpp"
#include "spirv_glsl.hpp"
#include "spirv_hlsl.hpp"
#include "spirv_msl.hpp"
#include "spirv_parser.hpp"
#include "spirv_reflect.hpp"

static thread_local FILE *ounce_run_out, *ounce_run_err;   // a parallel run's output files; null: the process's streams (a serialized run points those to its files)
static FILE *ounce_out() { return ounce_run_out ? ounce_run_out : stdout; }
static FILE *ounce_err() { return ounce_run_err ? ounce_run_err : stderr; }

#define exit ounce_tool_exit
#define main ounce_spirv_cross_main
#define printf(...) std::fprintf(ounce_out(), __VA_ARGS__)
#pragma push_macro("stderr")
#undef stderr
#define stderr ounce_err()
#include "main.cpp"
#pragma pop_macro("stderr")
#undef printf
#undef main
#undef exit

static std::vector<unsigned char> slurp(int fd) {
    std::vector<unsigned char> v;
    lseek(fd, 0, SEEK_SET);
    unsigned char buf[65536];
    ssize_t n;
    while ((n = read(fd, buf, sizeof buf)) > 0) v.insert(v.end(), buf, buf + n);
    return v;
}

static unsigned char *hand(const std::vector<unsigned char> &v, long *len) {
    auto *p = static_cast<unsigned char *>(std::malloc(v.empty() ? 1 : v.size()));
    if (!v.empty()) std::memcpy(p, v.data(), v.size());
    *len = static_cast<long>(v.size());
    return p;
}

static int temp_fd() {   // an unnamed temporary file in TMPDIR (the app's temporary folder)
    const char *dir = std::getenv("TMPDIR");
    std::string tmpl = std::string(dir && *dir ? dir : "/tmp") + "/ounce-spirv-cross-XXXXXX";
    std::vector<char> t(tmpl.begin(), tmpl.end());
    t.push_back(0);
    int fd = mkstemp(t.data());
    if (fd >= 0) unlink(t.data());
    return fd;
}

static std::mutex &serial_lock() { static std::mutex m; return m; }

static std::vector<std::string> args_of(int argc, const char *const *argv) {
    std::vector<std::string> store;
    store.emplace_back("spirv-cross");
    for (int i = 0; i < argc; i++) store.emplace_back(argv[i]);
    return store;
}

// A run alongside others: its output goes to files of its own through main.cpp's redirected streams, the process's standard streams and working directory stay.
static int run_alongside(int argc, const char *const *argv, unsigned char **out_ptr, long *out_len, unsigned char **err_ptr, long *err_len) {
    std::vector<std::string> store = args_of(argc, argv);
    std::vector<char *> args;
    for (auto &s : store) args.push_back(s.data());
    args.push_back(nullptr);
    int ofd = temp_fd(), efd = temp_fd();
    FILE *o = ofd >= 0 ? fdopen(ofd, "w+") : nullptr, *e = efd >= 0 ? fdopen(efd, "w+") : nullptr;
    if (!o || !e) {
        std::string m = std::string("spirv-cross: no temporary file for the output: ") + std::strerror(errno) + "\n";
        if (o) std::fclose(o); else if (ofd >= 0) close(ofd);
        if (e) std::fclose(e); else if (efd >= 0) close(efd);
        *out_ptr = hand({}, out_len);
        *err_ptr = hand(std::vector<unsigned char>(m.begin(), m.end()), err_len);
        return 1;
    }
    ounce_run_out = o; ounce_run_err = e;
    int code;
    try { code = ounce_spirv_cross_main(argc + 1, args.data()); }
    catch (const ToolExit &x) { code = x.code; }
    catch (const std::exception &x) { std::fprintf(e, "SPIRV-Cross threw an exception: %s\n", x.what()); code = 1; }
    ounce_run_out = nullptr; ounce_run_err = nullptr;
    std::fflush(o); std::fflush(e);
    *out_ptr = hand(slurp(fileno(o)), out_len);
    *err_ptr = hand(slurp(fileno(e)), err_len);
    std::fclose(o); std::fclose(e);
    return code;
}

extern "C" __attribute__((visibility("default")))
int ounce_spirv_cross_run(const char *tool, const char *const *argv, int argc, const char *cwd, const char *const *envp,
                          unsigned char **out_ptr, long *out_len, unsigned char **err_ptr, long *err_len) {
    (void)tool;   // SPIRV-Cross reads no environment
    bool parallel = false;
    for (const char *const *e = envp; e && *e; e++) if (!std::strcmp(*e, "OUNCE_PARALLEL_TOOLS=1")) parallel = true;
    if (parallel && cwd && *cwd) {   // only in the process's working directory: a run's relative paths are read from there
        char here[4096], there[4096];
        parallel = getcwd(here, sizeof here) && realpath(cwd, there) && realpath(here, here) && !std::strcmp(here, there);
    }
    if (parallel) return run_alongside(argc, argv, out_ptr, out_len, err_ptr, err_len);
    static std::mutex &lock = serial_lock();
    std::lock_guard<std::mutex> guard(lock);
    std::vector<std::string> store;
    store.emplace_back("spirv-cross");
    for (int i = 0; i < argc; i++) store.emplace_back(argv[i]);
    std::vector<char *> args;
    for (auto &s : store) args.push_back(s.data());
    args.push_back(nullptr);

    char oldcwd[4096];
    bool have_old = getcwd(oldcwd, sizeof oldcwd) != nullptr;
    if (cwd && *cwd && chdir(cwd) != 0) {
        std::string e = std::string("spirv-cross: cannot enter ") + cwd + ": " + std::strerror(errno) + "\n";
        *out_ptr = hand({}, out_len);
        *err_ptr = hand(std::vector<unsigned char>(e.begin(), e.end()), err_len);
        return 1;
    }
    int ofd = temp_fd(), efd = temp_fd();
    if (ofd < 0 || efd < 0) {
        std::string e = std::string("spirv-cross: no temporary file for the output: ") + std::strerror(errno) + "\n";
        if (ofd >= 0) close(ofd);
        if (efd >= 0) close(efd);
        if (have_old) (void)chdir(oldcwd);
        *out_ptr = hand({}, out_len);
        *err_ptr = hand(std::vector<unsigned char>(e.begin(), e.end()), err_len);
        return 1;
    }
    std::fflush(stdout); std::fflush(stderr);
    int saved_out = dup(1), saved_err = dup(2);
    dup2(ofd, 1); dup2(efd, 2);
    int code;
    try { code = ounce_spirv_cross_main(argc + 1, args.data()); }
    catch (const ToolExit &e) { code = e.code; }
    catch (const std::exception &e) { std::fprintf(stderr, "SPIRV-Cross threw an exception: %s\n", e.what()); code = 1; }
    std::fflush(stdout); std::fflush(stderr);
    dup2(saved_out, 1); dup2(saved_err, 2);
    close(saved_out); close(saved_err);
    if (have_old) (void)chdir(oldcwd);
    *out_ptr = hand(slurp(ofd), out_len);
    *err_ptr = hand(slurp(efd), err_len);
    close(ofd); close(efd);
    return code;
}

extern "C" __attribute__((visibility("default"))) void ounce_spirv_cross_free(unsigned char *p) { std::free(p); }
