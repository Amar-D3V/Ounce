// The Python embedded in the Ounce app (OuncePython.m).
#import <Foundation/Foundation.h>

/// Starts the interpreter (once; later calls return the first result). NO with a reason when it cannot start.
BOOL ounce_python_start(NSString **error);

/// Runs `module` as `python -m module args...` would, on the calling thread (runs are serialized). Its standard output
/// and error go to `output` piece by piece, as written. Returns the exit code (SystemExit's, 0 when the module returns,
/// 1 for an uncaught exception, whose traceback goes to `output`).
int ounce_python_run_module(NSString *module, NSArray<NSString *> *args, void (^output)(NSString *));

/// The bundle's copy of nxnative's scripts and profiles (read-only).
NSString *ounce_python_nxnative_root(void);
