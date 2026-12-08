// The Python embedded in the Ounce app: it runs nxnative's build scripts on the iPhone. The interpreter starts once,
// isolated from the environment, with the standard library and the app's packages from the app bundle
// (ounce/python/install_in_app.sh lays them out), and Ounce's sitecustomize routes every subprocess call to the tool
// bridge (OunceBridge.framework, opened by ounce_bridge.py through OUNCE_BRIDGE_LIB).
// A run executes one module as `python -m <module> <args>` would, on the calling thread, with its output sent line by
// line to a block (ounce_app_runner.py); runs are serialized.

#import "OuncePython.h"
#import <Python/Python.h>

static void (^g_write)(NSString *);   // the running module's output, set for the length of a run

static PyObject *app_write(PyObject *self, PyObject *args) {
    const char *s = NULL;
    if (!PyArg_ParseTuple(args, "s", &s)) return NULL;
    void (^w)(NSString *) = g_write;
    if (w && s) {
        NSString *text = [NSString stringWithUTF8String:s];
        Py_BEGIN_ALLOW_THREADS
        w(text);
        Py_END_ALLOW_THREADS
    }
    Py_RETURN_NONE;
}

static PyMethodDef kAppMethods[] = {
    {"write", app_write, METH_VARARGS, "Hand one piece of the running module's output to the Ounce app."},
    {NULL, NULL, 0, NULL},
};
static struct PyModuleDef kAppModule = {PyModuleDef_HEAD_INIT, "_ounce_app", NULL, -1, kAppMethods};
static PyObject *init_app_module(void) { return PyModule_Create(&kAppModule); }

static NSString *bundle_path(NSString *rel) { return [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:rel]; }

static BOOL set_string(PyConfig *c, wchar_t **field, NSString *value, NSString **err) {
    PyStatus st = PyConfig_SetBytesString(c, field, value.fileSystemRepresentation);
    if (PyStatus_Exception(st)) { if (err) *err = [NSString stringWithFormat:@"%s", st.err_msg ?: "config"]; return NO; }
    return YES;
}

static BOOL start(NSString **err) {
    // The bridge, for ounce_bridge.py; a temporary folder Python and nxnative may write to
    setenv("OUNCE_BRIDGE_LIB", bundle_path(@"Frameworks/OunceBridge.framework/OunceBridge").fileSystemRepresentation, 1);
    setenv("OUNCE_DOTNET_LIB", bundle_path(@"Frameworks/OunceTools.framework/OunceTools").fileSystemRepresentation, 1);
    setenv("OUNCE_SPIRV_CROSS_LIB", bundle_path(@"Frameworks/OunceSpirvCross.framework/OunceSpirvCross").fileSystemRepresentation, 1);
    setenv("TMPDIR", NSTemporaryDirectory().fileSystemRepresentation, 1);
    setenv("HOME", NSHomeDirectory().fileSystemRepresentation, 1);
    // nxnative's tree in the bundle, which ounce_build.py copies to Application Support to write into; the hosts the
    // games' apps are made from (Application Support/Ounce/Hosts/Universal/DmIOS.app, unpacked by the home screen from the app's host.zip;
    // ounce_ipa.py)
    setenv("OUNCE_NXNATIVE_BUNDLE", bundle_path(@"nxnative").fileSystemRepresentation, 0);
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    [NSFileManager.defaultManager createDirectoryAtPath:support withIntermediateDirectories:YES attributes:nil error:nil];
    setenv("OUNCE_APP_SUPPORT", support.fileSystemRepresentation, 0);
    setenv("OUNCE_HOSTS", [support stringByAppendingPathComponent:@"Ounce/Hosts"].fileSystemRepresentation, 0);
    // capstone opens libcapstone.so by file name; it is a framework in the bundle (its path in libcapstone.fwork), so a
    // link under that name, made here (the bundle holds none: some sideloading apps turn a link into a plain file)
    NSString *fwork = [NSString stringWithContentsOfFile:bundle_path(@"python/app_packages/capstone/lib/libcapstone.fwork")
                                                encoding:NSUTF8StringEncoding error:nil];
    if (fwork.length) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *lib = [support stringByAppendingPathComponent:@"Ounce/Lib"], *link = [lib stringByAppendingPathComponent:@"libcapstone.so"];
        [fm createDirectoryAtPath:lib withIntermediateDirectories:YES attributes:nil error:nil];
        [fm removeItemAtPath:link error:nil];
        NSString *target = bundle_path([fwork stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
        if ([fm createSymbolicLinkAtPath:link withDestinationPath:target error:nil]) setenv("LIBCAPSTONE_PATH", lib.fileSystemRepresentation, 1);
    }
    if (PyImport_AppendInittab("_ounce_app", init_app_module) < 0) { if (err) *err = @"PyImport_AppendInittab failed"; return NO; }

    PyPreConfig pre;
    PyPreConfig_InitIsolatedConfig(&pre);
    pre.utf8_mode = 1;
    PyStatus st = Py_PreInitialize(&pre);
    if (PyStatus_Exception(st)) { if (err) *err = [NSString stringWithFormat:@"pre-initialization: %s", st.err_msg]; return NO; }

    PyConfig c;
    PyConfig_InitIsolatedConfig(&c);
    c.install_signal_handlers = 0;   // the app's, not Python's
    c.buffered_stdio = 0;
    c.write_bytecode = 0;            // the bundle is read-only
    c.use_system_logger = 1;         // anything printed outside a run (start-up messages) goes to the system log
    NSString *home = bundle_path(@"python");
    NSString *lib = [home stringByAppendingPathComponent:[NSString stringWithFormat:@"lib/python%d.%d", PY_MAJOR_VERSION, PY_MINOR_VERSION]];
    BOOL ok = set_string(&c, &c.home, home, err);
    c.module_search_paths_set = 1;
    for (NSString *p in @[lib, [lib stringByAppendingPathComponent:@"lib-dynload"], [home stringByAppendingPathComponent:@"app_packages"]]) {
        if (!ok) break;
        wchar_t *w = Py_DecodeLocale(p.fileSystemRepresentation, NULL);
        st = PyWideStringList_Append(&c.module_search_paths, w);
        PyMem_RawFree(w);
        if (PyStatus_Exception(st)) { ok = NO; if (err) *err = [NSString stringWithFormat:@"%s", st.err_msg]; }
    }
    if (ok) {
        st = Py_InitializeFromConfig(&c);
        if (PyStatus_Exception(st)) { ok = NO; if (err) *err = [NSString stringWithFormat:@"initialization: %s", st.err_msg]; }
    }
    PyConfig_Clear(&c);
    if (!ok) return NO;
    PyEval_SaveThread();   // release the GIL: each run takes it on its own thread
    return YES;
}

BOOL ounce_python_start(NSString **error) {
    static dispatch_once_t once;
    static BOOL ok;
    static NSString *why;
    dispatch_once(&once, ^{ NSString *e = nil; ok = start(&e); why = e; });
    if (!ok && error) *error = why ?: @"Python did not start";
    return ok;
}

NSString *ounce_python_nxnative_root(void) { return bundle_path(@"nxnative"); }

int ounce_python_run_module(NSString *module, NSArray<NSString *> *args, void (^output)(NSString *)) {
    NSString *err = nil;
    if (!ounce_python_start(&err)) {
        if (output) output([NSString stringWithFormat:@"[RED] Python: %@\n", err]);
        return 70;
    }
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    [lock lock];
    g_write = output;
    int code = 70;
    PyGILState_STATE g = PyGILState_Ensure();
    PyObject *runner = PyImport_ImportModule("ounce_app_runner");
    PyObject *argv = runner ? PyList_New(0) : NULL;
    for (NSString *a in args) {
        if (!argv) break;
        PyObject *s = PyUnicode_FromString(a.UTF8String);
        if (!s || PyList_Append(argv, s) < 0) Py_CLEAR(argv);
        Py_XDECREF(s);
    }
    PyObject *r = argv ? PyObject_CallMethod(runner, "run_module", "sO", module.UTF8String, argv) : NULL;
    if (r && PyLong_Check(r)) code = (int)PyLong_AsLong(r);
    else if (PyErr_Occurred()) {   // the runner itself failed: say why
        PyObject *exc = PyErr_GetRaisedException();
        PyObject *s = exc ? PyObject_Str(exc) : NULL;
        const char *msg = s ? PyUnicode_AsUTF8(s) : NULL;
        if (output) output([NSString stringWithFormat:@"[RED] Ounce's Python runner failed: %s\n", msg ?: "?"]);
        PyErr_Clear();
        Py_XDECREF(s); Py_XDECREF(exc);
    }
    Py_XDECREF(r); Py_XDECREF(argv); Py_XDECREF(runner);
    PyGILState_Release(g);
    g_write = nil;
    [lock unlock];
    return code;
}
