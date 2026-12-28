#import "MGProcess.h"
#import <AppKit/AppKit.h>

@implementation MGProcess

+ (MGProcess *)run:(NSString *)tool arguments:(NSArray<NSString *> *)arguments folder:(NSString *)folder input:(NSData *)input {
    return [self run:tool arguments:arguments folder:folder input:input watch:nil];
}

+ (MGProcess *)run:(NSString *)tool arguments:(NSArray<NSString *> *)arguments folder:(NSString *)folder input:(NSData *)input watch:(void (^)(NSTask *task))watch {
    MGProcess *result = [self new];
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:tool];
    task.arguments = arguments;
    if (folder) task.currentDirectoryURL = [NSURL fileURLWithPath:folder];
    NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe], *in = input ? [NSPipe pipe] : nil;
    task.standardOutput = out;
    task.standardError = err;
    task.standardInput = in ?: NSFileHandle.fileHandleWithNullDevice;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
        result->_status = -1;
        result->_errorText = error.localizedDescription;
        return result;
    }
    dispatch_source_t clock;
    if (watch) {
        clock = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(clock, DISPATCH_TIME_NOW, NSEC_PER_SEC / 10, NSEC_PER_SEC / 50);
        dispatch_source_set_event_handler(clock, ^{ if (task.running) watch(task); });
        dispatch_resume(clock);
    }
    if (in) {
        [in.fileHandleForWriting writeData:input error:nil];
        [in.fileHandleForWriting closeAndReturnError:nil];
    }
    // Both pipes have to be drained at once, or a chatty tool would block on the full one.
    __block NSData *errors = nil;
    dispatch_group_t group = dispatch_group_create();
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        errors = [err.fileHandleForReading readDataToEndOfFileAndReturnError:nil];
    });
    result->_output = [out.fileHandleForReading readDataToEndOfFileAndReturnError:nil] ?: NSData.data;
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    [task waitUntilExit];
    if (clock) dispatch_source_cancel(clock);
    result->_status = task.terminationStatus;
    NSString *text = [[NSString alloc] initWithData:errors ?: NSData.data encoding:NSUTF8StringEncoding];
    result->_errorText = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return result;
}

+ (NSString *)quote:(NSString *)text {
    return [NSString stringWithFormat:@"'%@'", [text stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

+ (NSString *)scriptForCommand:(NSString *)command folder:(NSString *)folder {
    // The folder travels in a variable: pasted into the command, a name such as "$(...)" would be executed.
    for (NSString *placeholder in @[@"\"{dir}\"", @"'{dir}'", @"{dir}"])
        command = [command stringByReplacingOccurrencesOfString:placeholder withString:@"\"$MG_DIR\""];
    return [NSString stringWithFormat:@"#!/bin/zsh -l\nrm -f -- \"$0\"\nexport MG_DIR=%@\ncd -- \"$MG_DIR\" || exit 1\nclear\n%@\nexec \"${SHELL:-/bin/zsh}\" -l\n",
            [self quote:folder], command];
}

+ (BOOL)runInTerminal:(NSString *)command folder:(NSString *)folder {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"margib-%@.command", NSUUID.UUID.UUIDString]];
    NSData *script = [[self scriptForCommand:command folder:folder] dataUsingEncoding:NSUTF8StringEncoding];
    return [NSFileManager.defaultManager createFileAtPath:path contents:script attributes:@{ NSFilePosixPermissions: @0700 }]
        && [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
}
@end
