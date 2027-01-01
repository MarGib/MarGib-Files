// Beside the picture or the film: the other files of the place with small pictures, and what is known about the one that is shown.
#import <Cocoa/Cocoa.h>
#import "MGGitViews.h"
#import "MGLookList.h"
#import "MGMedia.h"

@interface MGLookSide : NSView
@property (nonatomic) MGLookList *list;
/// Files of folders inside this one tell which one they are from.
@property (copy) NSString *base;
/// A press on a file, or the arrows in the list.
@property (copy) void (^picked)(NSUInteger index);
@property (copy) MGBlock wantsAll;
/// The commands for the file that is shown.
@property (copy) NSMenu *(^menuFor)(void);
/// Shows which file is current and brings it into view.
- (void)point;
/// The theme of the window is another.
- (void)repaint;
/// The files are others, or have other names.
- (void)refresh;
/// nil while the file is not read yet.
- (void)tell:(MGMedia *)media of:(MGItem *)item;
/// The same for a file without MGMedia: names and values below a heading.
- (void)tell:(NSArray<NSArray<NSString *> *> *)rows heading:(NSString *)heading of:(MGItem *)item;
@property (nonatomic) BOOL showsDetails;
/// Far away one small picture at a time is asked for, and none any more when it takes too long.
@property (nonatomic) BOOL isFar;
/// What is in the list already; nil when it is not.
- (CGImageRef)pictureOf:(NSString *)path;
@property (readonly) MGGitList *table;
@end
