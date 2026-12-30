// Text files: first for reading only (Space, F3), and after F4 or the button Edit for writing, in the same window at the same place.
#import <Cocoa/Cocoa.h>
#import "MGItem.h"

@interface MGEditor : NSWindowController <NSWindowDelegate, NSTextFieldDelegate>
/// YES when a text window shows more of this file than Quick Look does. Looks into the file.
+ (BOOL)reads:(MGItem *)item;
/// Opens a window, or brings forward the one that has this file. `failed` is called when it is no text.
+ (void)open:(NSString *)path editing:(BOOL)editing failed:(void (^)(NSError *error))failed;
/// For reading, with a place selected that a search has found. Lines and columns start at 1.
+ (void)open:(NSString *)path line:(NSUInteger)line column:(NSUInteger)column length:(NSUInteger)length failed:(void (^)(NSError *error))failed;
/// The same with the column that says who wrote the lines.
+ (void)openPeople:(NSString *)path failed:(void (^)(NSError *error))failed;
/// Closes the window that shows this file for reading. NO when there is none.
+ (BOOL)closeReading:(NSString *)path;
/// The window of a file, a line for it, and how a file is called that is only a copy.
+ (NSWindow *)windowOf:(NSString *)path;
+ (void)tell:(NSString *)text bad:(BOOL)bad about:(NSString *)path;
@property (class, copy) NSString *(^titled)(NSString *path);
/// The file of a server, a phone or the past of which this one is only a copy; nil when it is none.
/// Nobody writes into such a copy, because that would be lost: `original` opens the file itself, or says why it cannot be changed.
@property (class, copy) MGItem *(^origin)(NSString *path);
@property (class, copy) NSString *(^original)(MGItem *item, BOOL open);
/// NO when an editor with unsaved text wants to stay open.
+ (BOOL)allSaved;
@end
