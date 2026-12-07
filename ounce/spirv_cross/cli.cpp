// SPIRV-Cross's command-line tool (its main.cpp, at nxnative's pinned commit with nxnative's patch) as a library the Ounce tool bridge calls in-process: iOS
// apps cannot start executables. ounce_spirv_cross_run runs main() with the command's arguments in the command's working directory; what it prints is
// collected from the process's standard output and error, which point to temporary files for the length of a run (runs are serialized). The tool's exit()
// calls end the run with that code instead of the app.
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

#define exit ounce_tool_exit
#define main ounce_spirv_cross_main
#include "main.cpp"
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

extern "C" __attribute__((visibility("default")))
int ounce_spirv_cross_run(const char *tool, const char *const *argv, int argc, const char *cwd, const char *const *envp,
                          unsigned char **out_ptr, long *out_len, unsigned char **err_ptr, long *err_len) {
    (void)tool; (void)envp;   // SPIRV-Cross reads no environment
    static std::mutex lock;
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
