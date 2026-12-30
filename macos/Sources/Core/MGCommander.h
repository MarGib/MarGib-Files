// Favourite folders and FTP servers from the settings of Total Commander. The files are only read, and a password is dropped
// with its line before anything else sees it.
#import <Foundation/Foundation.h>

@interface MGBrought : NSObject
@property NSString *name, *path, *letter;      // a folder; the letter is empty when there is none
@property NSString *protocol, *host, *user;    // a server; `path` is its folder there
@property int port;
@property BOOL passive;
@end

@interface MGCommander : NSObject
/// The text of such a file. `page` is a code page like 1250, for whatever is neither UTF-8 nor UTF-16.
+ (NSString *)textOf:(NSData *)data page:(int)page;
/// The code page of Windows in the country of a language.
+ (int)pageOf:(NSString *)language;
/// Folders of the menu Ctrl+D. `skipped` gets the names of what is a command and no folder, `redirect` another file that has them.
+ (NSArray<MGBrought *> *)foldersIn:(NSString *)text environment:(NSDictionary<NSString *, NSString *> *)environment skipped:(NSArray<NSString *> **)skipped redirect:(NSString **)redirect;
+ (NSArray<MGBrought *> *)serversIn:(NSString *)text redirect:(NSString **)redirect;
@end
