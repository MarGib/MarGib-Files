#import "NCInstall.h"
#import "NCFileOps.h"
#import "NCLocalization.h"
#import "NCUpdate.h"
#import <sys/mount.h>
#import <sys/xattr.h>

@implementation NCInstall

+ (BOOL)isTemporary:(NSString *)app {
    struct statfs disk;
    if (![app.pathExtension isEqualToString:@"app"] || statfs(app.fileSystemRepresentation, &disk)) return NO;
    if ([app containsString:@"/AppTranslocation/"]) return YES;
    if ([app hasPrefix:@"/Volumes/"] && (disk.f_flags & MNT_RDONLY)) return YES;
    NSString *downloads = NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES).firstObject;
    return downloads && [app hasPrefix:[downloads stringByAppendingString:@"/"]];
}

/// The disk image that the application came on. macOS may run a copy from elsewhere, so the image is found by its content.
static NSString *ImageWith(NSString *name) {
    for (NSURL *disk in [NSFileManager.defaultManager mountedVolumeURLsIncludingResourceValuesForKeys:nil options:0]) {
        struct statfs s;
        if (![disk.path hasPrefix:@"/Volumes/"] || statfs(disk.path.fileSystemRepresentation, &s) || !(s.f_flags & MNT_RDONLY)) continue;
        NSBundle *there = [NSBundle bundleWithPath:[disk.path stringByAppendingPathComponent:name]];
        if ([there.bundleIdentifier isEqualToString:NSBundle.mainBundle.bundleIdentifier]) return disk.path;
    }
    return nil;
}

+ (NSString *)install:(NSString *)app into:(NSString *)folder old:(NSURL **)old error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *target = [folder stringByAppendingPathComponent:app.lastPathComponent];
    NSString *copy = [folder stringByAppendingPathComponent:[NSString stringWithFormat:@".%@-%d", app.lastPathComponent, getpid()]];
    if (![fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    if (![fm copyItemAtPath:app toPath:copy error:error]) { [fm removeItemAtPath:copy error:nil]; return nil; }
    // The user has let macOS open this application. The copy is the same one and must not be asked about again.
    removexattr(copy.fileSystemRepresentation, "com.apple.quarantine", XATTR_NOFOLLOW);
    for (NSString *inside in [fm enumeratorAtPath:copy]) removexattr([copy stringByAppendingPathComponent:inside].fileSystemRepresentation, "com.apple.quarantine", XATTR_NOFOLLOW);
    BOOL free = ![NCFileOps exists:target] || [fm trashItemAtURL:[NSURL fileURLWithPath:target] resultingItemURL:old error:error];
    if (!free || ![fm moveItemAtPath:copy toPath:target error:error]) { [fm removeItemAtPath:copy error:nil]; return nil; }
    return target;
}

/// An older version that is still open would go on running from the Trash. It may ask about unsaved work, so it gets time.
static BOOL CloseOthers(void) {
    NSString *me = NSBundle.mainBundle.bundleIdentifier;
    NSArray<NSRunningApplication *> *(^others)(void) = ^{
        return [[NSRunningApplication runningApplicationsWithBundleIdentifier:me] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSRunningApplication *a, NSDictionary *b) { return a.processIdentifier != getpid(); }]];
    };
    for (NSRunningApplication *a in others()) [a terminate];
    for (int i = 0; i < 100 && others().count; i++) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    return !others().count;
}

+ (BOOL)offer {
    NSString *app = NSBundle.mainBundle.bundlePath;
    if (![self isTemporary:app]) return NO;
    // "Not Now" is an answer for good, for the place where the application is: it works and updates itself there as well. Only a disk image is no place to stay.
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *home = NCUpdate.home;
    if ([[d stringForKey:@"stays"] isEqualToString:home]) return NO;
    NSAlert *ask = [NSAlert new];
    ask.messageText = L(@"Move MarGib Files to the Applications folder?");
    ask.informativeText = L(@"There it is at home like every other application, and you find it in Spotlight and in the Dock. Your settings stay.");
    [ask addButtonWithTitle:L(@"Move to Applications")];
    [ask addButtonWithTitle:L(@"Not Now")].keyEquivalent = @"\033";
    [NSApp activateIgnoringOtherApps:YES];
    if ([ask runModal] != NSAlertFirstButtonReturn) {
        struct statfs disk;
        if (!statfs(home.fileSystemRepresentation, &disk) && !(disk.f_flags & MNT_RDONLY)) [d setObject:home forKey:@"stays"];
        return NO;
    }

    NSError *error;
    NSString *all = @"/Applications", *own = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"];
    NSString *target = nil;
    if (!CloseOthers()) error = NCError(L(@"Another MarGib Files is still open. Quit it and try again."));
    else target = [self install:app into:access(all.fileSystemRepresentation, W_OK) ? own : all old:nil error:&error];
    if (!target) {
        NSAlert *failed = [NSAlert new];
        failed.messageText = L(@"MarGib Files could not be moved.");
        failed.informativeText = error.localizedDescription ?: @"";
        [failed runModal];
        return NO;
    }
    NSString *image = ImageWith(app.lastPathComponent);
    if (!image && ![app containsString:@"/AppTranslocation/"]) [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:app] resultingItemURL:nil error:nil];
    // A shell waits for this one to end, opens the new one and puts the disk image away.
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    task.arguments = @[@"-c", @"while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; open \"$1\"; [ -z \"$2\" ] || hdiutil detach \"$2\" -quiet", @(getpid()).stringValue, target, image ?: @""];
    task.currentDirectoryURL = [NSURL fileURLWithPath:@"/"];
    [task launchAndReturnError:nil];
    return YES;
}
@end
