#import "NCMain.h"
#import <sys/resource.h>

int main(void) {
    @autoreleasepool {
        // Copying and measuring in parallel need more open files than the 256 that programs start with.
        struct rlimit limit;
        if (!getrlimit(RLIMIT_NOFILE, &limit)) { limit.rlim_cur = MIN((rlim_t)4096, limit.rlim_max); setrlimit(RLIMIT_NOFILE, &limit); }
        NSApplication *app = NSApplication.sharedApplication;
        NCMain *main = [NCMain new];
        app.delegate = main;
        [app run];
    }
}
