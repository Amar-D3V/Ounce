"""Route nxnative's subprocess calls to Ounce's tool bridge (libounce_bridge), which runs them in-process.

iOS apps cannot start processes, so in the iPhone's embedded Python every `subprocess` call nxnative's scripts make
(`subprocess.run(['xcrun', 'metal', ...])`, `check_output(['plutil', ...])`, ...) goes through the bridge instead:
`install()` replaces `subprocess.Popen` with `BridgePopen`, which hands the command line to `ounce_bridge_run`.
nxnative's files stay untouched; `sitecustomize.py` beside this module calls `install()` at start-up.

On iOS every command goes to the bridge (a tool it lacks raises FileNotFoundError, as a missing executable does).
On the Mac only with OUNCE_BRIDGE=1, and then only the tools the bridge provides, for checking the pipeline with
the bridge's tools against Xcode's. The library is found through OUNCE_BRIDGE_LIB, else in the process itself
(the iOS app links it statically), else as libounce_bridge.dylib beside this file.
"""
import ctypes, io, os, subprocess, sys, threading

import ounce_inprocess

__all__ = ['run', 'provides', 'install', 'BridgePopen']


class _Output(ctypes.Structure):
    _fields_ = [('code', ctypes.c_int32), ('stdout_ptr', ctypes.POINTER(ctypes.c_uint8)), ('stdout_len', ctypes.c_size_t),
                ('stderr_ptr', ctypes.POINTER(ctypes.c_uint8)), ('stderr_len', ctypes.c_size_t)]


_lib = None
_lock = threading.Lock()


def _load():
    global _lib
    if _lib is not None: return _lib
    with _lock:
        if _lib is not None: return _lib
        candidates = [os.environ.get('OUNCE_BRIDGE_LIB'), None,
                      os.path.join(os.path.dirname(os.path.abspath(__file__)), 'libounce_bridge.dylib')]
        for c in candidates:
            if c == '': continue
            try:
                lib = ctypes.CDLL(c) if c else ctypes.CDLL(None)
                lib.ounce_bridge_run   # the symbol must be there
            except (OSError, AttributeError):
                continue
            lib.ounce_bridge_run.argtypes = [ctypes.POINTER(ctypes.c_char_p), ctypes.c_size_t, ctypes.c_char_p,
                                             ctypes.POINTER(ctypes.c_char_p), ctypes.c_char_p, ctypes.c_size_t, ctypes.POINTER(_Output)]
            lib.ounce_bridge_run.restype = ctypes.c_int32
            lib.ounce_bridge_output_free.argtypes = [ctypes.POINTER(_Output)]
            lib.ounce_bridge_provides.argtypes = [ctypes.c_char_p]
            lib.ounce_bridge_provides.restype = ctypes.c_int32
            _lib = lib
            return lib
        raise OSError('the Ounce bridge library was not found (set OUNCE_BRIDGE_LIB)')


def _b(s):
    return os.fsencode(s) if not isinstance(s, bytes) else s


def provides(name):
    """Whether the bridge provides the tool `name` (a command name or a path to one)."""
    return bool(_load().ounce_bridge_provides(_b(name)))


def run(argv, cwd=None, env=None, stdin=b''):
    """Run one command in-process: returns (exit code, stdout bytes, stderr bytes)."""
    lib = _load()
    argv = [_b(a) for a in argv]
    c_argv = (ctypes.c_char_p * len(argv))(*argv)
    env = os.environ if env is None else env
    pairs = [_b(k) + b'=' + _b(v) for k, v in env.items()] + [None]
    c_env = (ctypes.c_char_p * len(pairs))(*pairs)
    out = _Output()
    data = stdin or b''
    lib.ounce_bridge_run(c_argv, len(argv), _b(cwd) if cwd else None, c_env, data, len(data), ctypes.byref(out))
    try:
        o = ctypes.string_at(out.stdout_ptr, out.stdout_len) if out.stdout_len else b''
        e = ctypes.string_at(out.stderr_ptr, out.stderr_len) if out.stderr_len else b''
    finally:
        lib.ounce_bridge_output_free(ctypes.byref(out))
    return out.code, o, e


_RealPopen = subprocess.Popen
_ON_IOS = sys.platform == 'ios' or os.environ.get('OUNCE_ON_IOS') == '1'   # the latter: simulate the iPhone on a Mac


def _argv(args, shell):
    if shell:
        raise OSError('the Ounce bridge has no shell for subprocess(shell=True) yet')
    if isinstance(args, (str, bytes, os.PathLike)):
        return [os.fsdecode(args)]
    return [os.fsdecode(a) for a in args]


# Commands Ounce runs with its own Python code in place of nxnative's shell scripts: the script's path (from the
# repository's root) → the module that replaces it (run like `python -m module <the script's arguments>`).
SCRIPT_STANDINS = {'dm/ios/tools/build_ipa.sh': 'ounce_ipa'}


def _standin(argv):
    """The module that runs this shell script command in Ounce's place, or None."""
    if len(argv) < 2 or os.path.basename(argv[0]) not in ('bash', 'sh'): return None
    script = argv[1].replace(os.sep, '/')
    return next((m for s, m in SCRIPT_STANDINS.items() if script.endswith('/' + s)), None)


def _wants_bridge(args, shell=False):
    if _ON_IOS: return True
    if os.environ.get('OUNCE_BRIDGE') != '1' or shell: return False
    try:
        argv = _argv(args, False)
    except OSError:
        return False
    return bool(argv) and provides(argv[0])


class BridgePopen(_RealPopen):
    """subprocess.Popen for commands the bridge runs. The command runs synchronously when its result is first asked
    for (communicate, wait, poll), after the caller has written its input; other commands go to the real Popen."""

    def __new__(cls, args, *a, **kw):
        if not _wants_bridge(args, kw.get('shell', False)):
            return _RealPopen(args, *a, **kw)
        return object.__new__(cls)

    def __init__(self, args, bufsize=-1, executable=None, stdin=None, stdout=None, stderr=None, preexec_fn=None,
                 close_fds=True, shell=False, cwd=None, env=None, universal_newlines=None, startupinfo=None,
                 creationflags=0, restore_signals=True, start_new_session=False, pass_fds=(), *, user=None, group=None,
                 extra_groups=None, encoding=None, errors=None, text=None, umask=-1, pipesize=-1, process_group=None):
        self.args = args
        self._argv = _argv(args, shell)
        if executable: self._argv[0] = os.fsdecode(executable)
        if not self._argv: raise ValueError('empty command')
        self._python = _ON_IOS and (ounce_inprocess.is_python(self._argv[0]) or _standin(self._argv) is not None)
        if _ON_IOS and not self._python and not provides(self._argv[0]):
            raise FileNotFoundError(2, f'No such file or directory (not provided by the Ounce bridge): {self._argv[0]!r}', self._argv[0])
        self._cwd = os.fspath(cwd) if cwd is not None else os.getcwd()
        self._env = dict(env) if env is not None else dict(os.environ)
        self.text_mode = bool(text or universal_newlines or encoding or errors)
        self._encoding = encoding or 'utf-8'
        self._errors = errors or 'strict'
        self._dest = (stdout, stderr)
        self.pid = -1
        self.returncode = None
        self._input = io.BytesIO() if stdin == subprocess.PIPE else None
        self._stdin_src = stdin
        self.stdin = self._wrap(self._input) if self._input is not None else None
        self.stdout = None
        self.stderr = None
        self._out = (b'', b'')

    def _wrap(self, buf):
        return io.TextIOWrapper(buf, encoding=self._encoding, errors=self._errors, write_through=True) if self.text_mode else buf

    def _stdin_bytes(self, input=None):
        if input is not None:
            return input.encode(self._encoding, self._errors) if isinstance(input, str) else input
        if self._input is not None: return self._input.getvalue()
        src = self._stdin_src
        if src in (None, subprocess.DEVNULL): return b''
        if isinstance(src, int): return os.read(src, 1 << 30) if src >= 0 else b''
        data = src.read()
        return data.encode() if isinstance(data, str) else data

    @staticmethod
    def _send(data, dest):   # output to a file descriptor or file object (not PIPE / DEVNULL / None)
        if dest in (subprocess.PIPE, subprocess.DEVNULL) or not data: return
        if isinstance(dest, int):
            os.write(dest, data)
            return
        if hasattr(dest, 'flush'): dest.flush()
        os.write(dest.fileno(), data)

    def stream_lines(self):
        """A Python command's output lines (bytes) as it writes them, its standard error among them: the command runs
        in a thread of its own meanwhile (run_python keeps the caller's other output apart). Afterwards it is done, as
        after wait(); its output stays readable."""
        import queue
        q, end, failure = queue.SimpleQueue(), object(), []

        def work():
            try: self._execute(on_output=q.put)
            except BaseException as e: failure.append(e)
            finally: q.put(end)
        threading.Thread(target=work, name='ounce-run', daemon=True).start()
        while (line := q.get()) is not end:
            yield line
        if failure: raise failure[0]

    def _execute(self, input=None, on_output=None):
        if self.returncode is not None: return
        if self._python:   # Python started as a new process, or a shell script Ounce runs in Python: in this interpreter
            m = _standin(self._argv)
            argv = [sys.executable, '-m', m, *self._argv[2:]] if m else self._argv
            code, out, err = ounce_inprocess.run_python(argv, self._cwd, self._env, self._stdin_bytes(input), on_output)
        else:
            code, out, err = run(self._argv, self._cwd, self._env, self._stdin_bytes(input))
        so, se = self._dest
        if se == subprocess.STDOUT:
            out, err, se = out + err, b'', subprocess.DEVNULL
        for data, dest, std, fd in ((out, so, sys.stdout, 1), (err, se, sys.stderr, 2)):
            if dest is None:   # inherited: the caller's own stdout / stderr (sys.stdout may be the Ounce app's stream, not fd 1)
                if data:
                    buf = getattr(std, 'buffer', None)
                    if buf is not None: std.flush(); buf.write(data); buf.flush()
                    else: std.write(data.decode('utf-8', 'replace')); std.flush()
            else:
                self._send(data, dest)
        self._out = (out if so == subprocess.PIPE else None, err if se == subprocess.PIPE else None)
        if so == subprocess.PIPE: self.stdout = self._wrap(io.BytesIO(out))
        if se == subprocess.PIPE: self.stderr = self._wrap(io.BytesIO(err))
        self.returncode = code

    def communicate(self, input=None, timeout=None):
        self._execute(input)
        dec = (lambda b: b.decode(self._encoding, self._errors).replace('\r\n', '\n')) if self.text_mode else (lambda b: b)
        return tuple(None if b is None else dec(b) for b in self._out)

    def wait(self, timeout=None):
        self._execute()
        return self.returncode

    def poll(self):
        self._execute()
        return self.returncode

    def send_signal(self, sig): pass
    def terminate(self): pass
    def kill(self): pass

    def __enter__(self): return self

    def __exit__(self, *exc):
        self._execute()
        return False

    def __del__(self): pass


def install():
    """Make subprocess (and modules that use it, such as nxnative's proc_group) run bridge commands in-process."""
    subprocess.Popen = BridgePopen
    if _ON_IOS: _install_which()


def _install_which():
    """shutil.which for a tool file nxnative keeps for the Mac (dm/gfx/tools/spirv_cross_bin/spirv-cross): iOS does not
    let an app execute a file it wrote, so the real which finds none; the bridge runs that tool by its name."""
    import shutil
    real = shutil.which

    def which(cmd, mode=os.F_OK | os.X_OK, path=None):
        found = real(cmd, mode, path)
        if found is None and os.path.dirname(os.fspath(cmd)) and os.path.isfile(cmd) and provides(os.path.basename(os.fspath(cmd))):
            return os.fspath(cmd)
        return found
    shutil.which = which
