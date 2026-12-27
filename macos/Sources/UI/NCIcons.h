// The icons of folders, files and disks. Drawn here as shapes, so they are sharp at every size, take the colour of the theme and add no pictures to the application.
#import <Cocoa/Cocoa.h>
#import "NCItem.h"

typedef NS_ENUM(NSInteger, NCDisk) { NCDiskInternal, NCDiskExternal, NCDiskStick, NCDiskCard, NCDiskNetwork, NCDiskImage };

/// `symbol` is pressed into the front of the folder; may be nil.
NSImage *NCFolderIcon(NSString *symbol, NSColor *color, CGFloat side);
/// A sheet of paper in the colour of the type. `paper` replaces that colour on a highlighted row, where the sign takes it over; may be nil.
NSImage *NCFileIcon(NCKind kind, NSColor *color, NSColor *paper, CGFloat side);
NSImage *NCDiskIcon(NCDisk disk, CGFloat side);
/// A symbol filled with a gradient.
NSImage *NCGlyphIcon(NSString *symbol, NSColor *color, CGFloat side);
/// What the theme looks like, for menus.
NSImage *NCSwatch(NSColor *background, NSColor *accent);

/// The sign of a folder that everybody has (Downloads, Pictures, Applications...); nil for others.
NSString *NCFolderSymbol(NSString *directory, NSString *name);
/// Never waits for a network disk.
NCDisk NCDiskKind(NSString *path);
/// The same from what DiskArbitration says about the disk.
NCDisk NCDiskKindOf(NSDictionary *facts);
NSImage *NCPhoneIcon(BOOL camera, CGFloat side);
