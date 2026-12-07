// Ounce runtime: before the host starts, loads the game-code framework Ounce writes on the iPhone
// (Frameworks/Game.framework, made by the bridge's ounce-embed from nxnative's embed.S) and names it to nxnative's
// loader as the image the game's embedded sections are read from (dm_set_game_image_header, dm/host/front.h).
// Linked into the prebuilt host app; main.m and the loader stay as they are. An app without the framework (the
// sections linked into the executable, as nxnative builds it) is left alone.

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <os/log.h>
#include <string.h>

void dm_set_game_image_header(const void *mh);   // dm/host/front.h

__attribute__((constructor)) static void ounce_game_image_install(void) {
    @autoreleasepool {
        NSString *dir = NSBundle.mainBundle.privateFrameworksPath;
        NSString *path = [dir stringByAppendingPathComponent:@"Game.framework/Game"];
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) return;
        if (!dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL)) {
            os_log_error(OS_LOG_DEFAULT, "[RED] ounce: cannot load the game code %{public}s: %{public}s", path.fileSystemRepresentation, dlerror());
            return;
        }
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *n = _dyld_get_image_name(i);
            size_t len = strlen(n), want = strlen("/Game.framework/Game");
            if (len >= want && !strcmp(n + len - want, "/Game.framework/Game")) {
                dm_set_game_image_header(_dyld_get_image_header(i));
                return;
            }
        }
        os_log_error(OS_LOG_DEFAULT, "[RED] ounce: the game code is loaded but not among the images");
    }
}
