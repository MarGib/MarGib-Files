// The icons of folders, files and disks. Drawn here as shapes, so they are sharp at every size, take the colour of the theme and add no pictures to the application.
#import <Cocoa/Cocoa.h>
#import "MGItem.h"

typedef NS_ENUM(NSInteger, MGDisk) { MGDiskInternal, MGDiskExternal, MGDiskStick, MGDiskCard, MGDiskNetwork, MGDiskImage };

/// `symbol` is pressed into the front of the folder; may be nil.
NSImage *MGFolderIcon(NSString *symbol, NSColor *color, CGFloat side);
/// A sheet of paper in the colour of the type. `paper` replaces that colour on a highlighted row, where the sign takes it over; may be nil.
NSImage *MGFileIcon(MGKind kind, NSColor *color, NSColor *paper, CGFloat side);
NSImage *MGDiskIcon(MGDisk disk, CGFloat side);
/// A symbol filled with a gradient.
NSImage *MGGlyphIcon(NSString *symbol, NSColor *color, CGFloat side);
/// What the theme looks like, for menus.
NSImage *MGSwatch(NSColor *background, NSColor *accent);

/// The sign of a folder that everybody has (Downloads, Pictures, Applications...); nil for others.
NSString *MGFolderSymbol(NSString *directory, NSString *name);
/// Never waits for a network disk.
MGDisk MGDiskKind(NSString *path);
/// The same from what DiskArbitration says about the disk.
MGDisk MGDiskKindOf(NSDictionary *facts);
NSImage *MGPhoneIcon(BOOL camera, CGFloat side);
