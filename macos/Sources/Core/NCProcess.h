// Running the command-line tools that ship with macOS, and opening Terminal.
#import <Foundation/Foundation.h>

@interface NCProcess : NSObject
@property (readonly) int status;
@property (readonly) NSData *output;
@property (readonly) NSString *errorText;
/// Runs a tool to completion; arguments are passed as they are, with no shell in between. Call off the main thread.
+ (NCProcess *)run:(NSString *)tool arguments:(NSArray<NSString *> *)arguments folder:(NSString *)folder input:(NSData *)input;

/// Quotes a string for sh/zsh.
+ (NSString *)quote:(NSString *)text;
/// The script that runs `command` in `folder`; `{dir}` in the command stands for the folder.
+ (NSString *)scriptForCommand:(NSString *)command folder:(NSString *)folder;
/// Opens a Terminal window that runs `command` in `folder` and stays open.
+ (BOOL)runInTerminal:(NSString *)command folder:(NSString *)folder;
@end
