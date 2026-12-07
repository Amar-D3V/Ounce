// OunceBuild.framework's C interface, for Ounce's home screen (Swift, in LiveContainer's SwiftUI framework), which
// opens this framework only when a game is built: the embedded Python and everything it loads stay out of the app's
// process until then, and out of a game's process entirely (LiveContainer runs the games in the app's process).

#import "OuncePython.h"

typedef void (*ounce_build_line_fn)(const char *line, void *context);

/// Runs a Python module of the app (ounce_build, ounce_selfcheck, ...) as `python -m module argv...` would, on the
/// calling thread. Its output reaches `line` one line at a time, without the line break. Returns the exit code.
__attribute__((visibility("default")))
int ounce_build_run_module(const char *module, const char *const *argv, int argc, ounce_build_line_fn line, void *context) {
    @autoreleasepool {
        NSMutableArray<NSString *> *args = [NSMutableArray arrayWithCapacity:(NSUInteger)argc];
        for (int i = 0; i < argc; i++) [args addObject:[NSString stringWithUTF8String:argv[i]] ?: @""];
        NSMutableString *pending = [NSMutableString string];
        int code = ounce_python_run_module([NSString stringWithUTF8String:module], args, ^(NSString *s) {
            [pending appendString:s];
            NSRange r;
            while ((r = [pending rangeOfString:@"\n"]).location != NSNotFound) {
                if (line) line([pending substringToIndex:r.location].UTF8String, context);
                [pending deleteCharactersInRange:NSMakeRange(0, r.location + 1)];
            }
        });
        if (pending.length && line) line(pending.UTF8String, context);
        return code;
    }
}
