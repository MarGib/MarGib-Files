// Running the command-line tools that ship with macOS, and opening Terminal.
#import <Foundation/Foundation.h>

@interface MGProcess : NSObject
@property (readonly) int status;
@property (readonly) NSData *output;
@property (readonly) NSString *errorText;
/// Runs a tool to completion; arguments are passed as they are, with no shell in between. Call off the main thread.
+ (MGProcess *)run:(NSString *)tool arguments:(NSArray<NSString *> *)arguments folder:(NSString *)folder input:(NSData *)input;

/// The same, with `watch` called ten times a second while the tool runs, to stop or suspend it.
+ (MGProcess *)run:(NSString *)tool arguments:(NSArray<NSString *> *)arguments folder:(NSString *)folder input:(NSData *)input watch:(void (^)(NSTask *task))watch;

/// Quotes a string for sh/zsh.
+ (NSString *)quote:(NSString *)text;
/// The script that runs `command` in `folder`; `{dir}` in the command stands for the folder.
+ (NSString *)scriptForCommand:(NSString *)command folder:(NSString *)folder;
/// Opens a Terminal window that runs `command` in `folder` and stays open.
+ (BOOL)runInTerminal:(NSString *)command folder:(NSString *)folder;
@end
