"""What an iOS app cannot do and nxnative's scripts do: start Python as a new process, and fork worker processes.

- run_python(argv, cwd, env, stdin): a command that starts Python (`sys.executable script.py ...`, `-m module`, `-c code`)
  runs in this interpreter instead, as a fresh program would: nxnative's own modules are imported anew for it (their
  state stays apart from the caller's), it gets its own sys.argv, sys.path, working directory, environment and
  standard streams, and its atexit handlers run when it ends. Runs are serialized (a nested run is allowed).
- install_pools(): multiprocessing pools and concurrent.futures.ProcessPoolExecutor become their thread-based
  counterparts, and signal.signal outside the main thread is a no-op (it would raise there), so scripts written for
  worker processes run their jobs in threads.

ounce_bridge.BridgePopen sends Python commands here; sitecustomize.py calls install_pools() on iOS (or with
OUNCE_ON_IOS=1, which simulates the iPhone on a Mac).
"""
import atexit, io, os, runpy, sys, sysconfig, threading, traceback

__all__ = ['is_python', 'run_python', 'install_pools']

_lock = threading.RLock()
_PY_NAMES = {'python', 'python3', f'python3.{sys.version_info[1]}'}


def is_python(arg0):
    """Whether a command's argv[0] starts Python."""
    if not arg0: return True   # an embedded interpreter's sys.executable can be empty
    a = os.fspath(arg0)
    if sys.executable and os.path.abspath(a) == os.path.abspath(sys.executable): return True
    return os.path.basename(a) in _PY_NAMES


def _shared_dirs():
    """Folders whose modules a run shares with the caller: the standard library, installed packages and Ounce's own."""
    dirs = {sysconfig.get_path(k) for k in ('stdlib', 'platstdlib', 'purelib', 'platlib')}
    dirs.add(os.path.dirname(os.path.abspath(__file__)))
    dirs.update(p for p in sys.path if p and os.path.basename(p.rstrip('/')) in ('app_packages', 'site-packages', 'lib-dynload'))
    return tuple(os.path.realpath(d) + os.sep for d in dirs if d)


def _own_module(m, shared):
    f = getattr(m, '__file__', None)
    if not f: return False   # built in, or a namespace package
    return not os.path.realpath(f).startswith(shared)


class _Exit(Exception):
    def __init__(self, code): self.code = code


def _parse(argv):
    """(kind, target, args): kind 'script', 'module' or 'code'; Python's own options before it are dropped (-u, -I, -B, -E, -s, -S, -O, -X opt, -W opt)."""
    i = 1
    while i < len(argv):
        a = argv[i]
        if a in ('-c', '-m'):
            if i + 1 >= len(argv): raise ValueError(f'{a} needs a value')
            return ('code' if a == '-c' else 'module'), argv[i + 1], argv[i + 2:]
        if a in ('-X', '-W'): i += 2; continue
        if a.startswith('-') and a != '-' and not a.startswith('--'): i += 1; continue
        return 'script', a, argv[i + 1:]
    raise ValueError('an interactive Python is not available in the Ounce app')


def run_python(argv, cwd=None, env=None, stdin=b''):
    """Run a Python command in this interpreter: returns (exit code, stdout bytes, stderr bytes)."""
    kind, target, args = _parse([os.fsdecode(a) for a in argv])
    with _lock:
        shared = _shared_dirs()
        saved_modules = {k: m for k, m in sys.modules.items() if _own_module(m, shared)}
        for k in saved_modules: del sys.modules[k]
        saved = (sys.argv, list(sys.path), sys.stdin, sys.stdout, sys.stderr, os.getcwd(), dict(os.environ), atexit.register)
        out, err = io.BytesIO(), io.BytesIO()
        handlers = []
        code = 0
        try:
            if env is not None:
                os.environ.clear(); os.environ.update({os.fsdecode(k): os.fsdecode(v) for k, v in env.items()})
            if cwd: os.chdir(cwd)
            sys.stdin = io.TextIOWrapper(io.BytesIO(stdin or b''), encoding='utf-8')
            sys.stdout = io.TextIOWrapper(out, encoding='utf-8', errors='backslashreplace', write_through=True)
            sys.stderr = io.TextIOWrapper(err, encoding='utf-8', errors='backslashreplace', write_through=True)
            atexit.register = lambda f, *a, **k: (handlers.append((f, a, k)), f)[1]
            if kind == 'script':
                path = os.path.abspath(target)
                sys.argv = [target, *args]
                sys.path[0:0] = [os.path.dirname(path)]
                runpy.run_path(path, run_name='__main__')
            elif kind == 'module':
                sys.argv = [target, *args]   # runpy puts the module's file name here
                sys.path[0:0] = [os.getcwd()]
                runpy.run_module(target, run_name='__main__', alter_sys=True)
            else:
                sys.argv = ['-c', *args]
                sys.path[0:0] = ['']
                exec(compile(target, '<string>', 'exec'), {'__name__': '__main__', '__builtins__': __builtins__})
        except SystemExit as e:
            if e.code is None: code = 0
            elif isinstance(e.code, int): code = e.code
            else: print(e.code, file=sys.stderr); code = 1
        except BaseException:
            traceback.print_exc()
            code = 1
        finally:
            for f, a, k in reversed(handlers):
                try: f(*a, **k)
                except BaseException: traceback.print_exc()
            for s in (sys.stdout, sys.stderr):
                try: s.flush()
                except Exception: pass
            o, e = out.getvalue(), err.getvalue()
            sys.argv, sys.path[:], sys.stdin, sys.stdout, sys.stderr = saved[0], saved[1], saved[2], saved[3], saved[4]
            atexit.register = saved[7]
            try: os.chdir(saved[5])
            except OSError: pass
            if env is not None:
                os.environ.clear(); os.environ.update(saved[6])
            for k in [k for k, m in sys.modules.items() if _own_module(m, shared)]: del sys.modules[k]
            sys.modules.update(saved_modules)
        return code, o, e


# ---- worker processes as threads ----

class _Notifier:
    """A thread pool's wake-up queue. Pool makes it a process queue (a pipe with process locks, which iOS's Python lacks:
    no _multiprocessing); its worker handler waits on the queue's reader and then empties the queue. Here: a pipe that
    carries one byte per item, beside a thread-safe queue that carries the items."""

    class _Reader:
        def __init__(self, fd): self.fd = fd
        def fileno(self): return self.fd

    def __init__(self):
        import queue
        self._q = queue.SimpleQueue()
        self._r, self._w = os.pipe()
        self._reader = self._Reader(self._r)

    def put(self, item):
        self._q.put(item)
        os.write(self._w, b'.')

    def get(self):
        os.read(self._r, 1)
        return self._q.get()

    def empty(self): return self._q.empty()

    def close(self):
        for fd in (self._r, self._w):
            try: os.close(fd)
            except OSError: pass
        self._r = self._w = -1

    def __del__(self): self.close()


class _ThreadContext:
    """The context a thread pool is given instead of a process one: only the wake-up queue comes from it."""
    def SimpleQueue(self): return _Notifier()
    def get_context(self): return self


def install_pools():
    import concurrent.futures as cf, multiprocessing, multiprocessing.pool, signal

    class ThreadPool(multiprocessing.pool.ThreadPool):
        """multiprocessing's ThreadPool without process primitives (see _Notifier)"""
        def __init__(self, processes=None, initializer=None, initargs=()):
            multiprocessing.pool.Pool.__init__(self, processes, initializer, initargs, context=_ThreadContext())
    multiprocessing.pool.ThreadPool = ThreadPool   # also multiprocessing.dummy.Pool's

    class ThreadProcessPool(cf.ThreadPoolExecutor):
        """ProcessPoolExecutor's interface over threads (mp_context and max_tasks_per_child are accepted and ignored)."""
        def __init__(self, max_workers=None, mp_context=None, initializer=None, initargs=(), *, max_tasks_per_child=None):
            super().__init__(max_workers=max_workers, initializer=initializer, initargs=initargs)

    def thread_pool(processes=None, initializer=None, initargs=(), maxtasksperchild=None, context=None):
        return ThreadPool(processes, initializer, initargs)

    cf.ProcessPoolExecutor = ThreadProcessPool
    try:
        import concurrent.futures.process as cfp
        cfp.ProcessPoolExecutor = ThreadProcessPool
    except ImportError:
        pass
    multiprocessing.Pool = thread_pool
    for ctx in {multiprocessing.get_context(m) for m in multiprocessing.get_all_start_methods()} | {multiprocessing.get_context()}:
        ctx.Pool = lambda *a, _p=thread_pool, **k: _p(*a, **k)
    real_get_context = multiprocessing.get_context

    def get_context(method=None):
        try: return real_get_context(method)
        except ValueError:   # 'fork' is not offered on iOS: the default context, whose Pool is the thread pool
            return real_get_context()
    multiprocessing.get_context = get_context

    real_signal = signal.signal

    def signal_anywhere(signum, handler):
        if threading.current_thread() is threading.main_thread():
            return real_signal(signum, handler)
        return signal.getsignal(signum)
    signal.signal = signal_anywhere
