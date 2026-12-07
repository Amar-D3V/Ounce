"""Runs one module for the Ounce app (OuncePython.m) as `python -m <module> <args>` would, in the app's interpreter.

Its standard output and error go to the app (the built-in module _ounce_app); sys.argv, the working directory and
the streams are restored afterwards, so runs follow one another in the same interpreter.
"""
import io, os, runpy, sys, traceback

import _ounce_app


class _AppStream(io.TextIOBase):
    """A text stream whose writes go to the app as they come (stdout and stderr share it, in order)."""

    encoding = 'utf-8'
    errors = 'replace'

    def writable(self): return True

    def write(self, s):
        if s: _ounce_app.write(s)
        return len(s)

    def isatty(self): return False


def run_module(name, argv):
    saved = sys.argv, sys.stdout, sys.stderr, os.getcwd()
    stream = _AppStream()
    sys.argv = [name, *argv]
    sys.stdout = sys.stderr = stream
    try:
        runpy.run_module(name, run_name='__main__', alter_sys=True)
        return 0
    except SystemExit as e:
        if e.code is None: return 0
        if isinstance(e.code, int): return e.code
        print(e.code, file=stream)
        return 1
    except BaseException:
        traceback.print_exc(file=stream)
        return 1
    finally:
        sys.argv, sys.stdout, sys.stderr = saved[:3]
        try: os.chdir(saved[3])
        except OSError: pass
