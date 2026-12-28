// The places on the left: favourites, bookmarks, cloud drives and disks. One list for both panels.
#import <Cocoa/Cocoa.h>
#import "MGImport.h"

/// A row that marks the current place softly in the colour of the theme.
@interface MGSpotRow : NSTableRowView
@end

@interface MGSidebar : NSView <NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate>
/// `other` is YES when the user held Option: the folder goes to the panel that is not active.
@property (copy) void (^opened)(NSString *path, BOOL other);
@property (copy) void (^dropped)(NSArray<NSString *> *paths, NSString *folder, BOOL move);
@property (copy) void (^failed)(NSError *error);
/// Phones and cameras on a cable.
@property (nonatomic, copy) NSArray<id<MGPhotoSource>> *phones;
@property (copy) void (^phoneChosen)(id<MGPhotoSource> phone);
/// Names of phones whose copying was not finished.
@property (nonatomic, copy) NSArray<NSString *> *unfinished;
@property (copy) void (^finishChosen)(NSUInteger index);
/// After a change of disks or bookmarks.
- (void)reload;
/// Asks the disks how full they are. It also happens by itself every few seconds while the window can be seen.
- (void)measure;
/// Highlights the place that contains `path`, or none for nil.
- (void)showPath:(NSString *)path;
@end
