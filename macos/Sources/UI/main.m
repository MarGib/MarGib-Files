#import "MGMain.h"
#import <sys/resource.h>

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], MG_LOOK)) return MGDirectory.hasFullAccess ? 0 : 1;
#ifdef MG_UPDATE_BROKEN   // ./build.sh test-update: a version that ends before it shows anything
        return 1;
#endif
        // Copying and measuring in parallel need more open files than the 256 that programs start with.
        struct rlimit limit;
        if (!getrlimit(RLIMIT_NOFILE, &limit)) { limit.rlim_cur = MIN((rlim_t)4096, limit.rlim_max); setrlimit(RLIMIT_NOFILE, &limit); }
        NSApplication *app = NSApplication.sharedApplication;
        MGMain *main = [MGMain new];
        app.delegate = main;
        [app run];
    }
}
