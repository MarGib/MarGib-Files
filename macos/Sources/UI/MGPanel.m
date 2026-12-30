#import "MGPanel.h"
#import "MGPattern.h"
#import "MGCloud.h"
#import "MGArchiveSpace.h"
#import "MGCommanderWork.h"
#import "MGCompleter.h"
#import "MGFold.h"
#import "MGGoTo.h"
#import "MGGitPill.h"
#import "MGWebPill.h"
#import "MGFetched.h"
#import "MGIcons.h"
#import "MGLog.h"
#import "MGLocalization.h"
#import "MGTabs.h"
#import "MGUI.h"
#import "MGVisuals.h"
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <fcntl.h>
#import <stdatomic.h>
#import <sys/stat.h>

enum { IconSide = 20, SignWidth = 18 };

static NSColor *IconColor(MGItem *it) {
    MGTheme *theme = MGTheme.current;
    if (it->isFolder) return [MGTheme colorForTag:it->tag] ?: theme.accent;
    return [theme colorForKind:it->kind];
}

/// The title of the column that the list is sorted by stands out.
static void Embolden(NSTableColumn *c, BOOL sorted) {
    NSMutableParagraphStyle *line = [NSMutableParagraphStyle new];
    line.alignment = c.headerCell.alignment;
    line.lineBreakMode = NSLineBreakByTruncatingTail;
    c.headerCell.attributedStringValue = [[NSAttributedString alloc] initWithString:c.title attributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:sorted ? NSFontWeightBold : NSFontWeightRegular],
        NSForegroundColorAttributeName: NSColor.headerTextColor, NSParagraphStyleAttributeName: line }];
}

static NSNotificationName const IconReady = @"MGIconReady";

/// The icon of a file, already drawn in the size of the list.
static NSImage *SmallIcon(NSString *path) {
    enum { Sharp = 2 };
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:IconSide * Sharp pixelsHigh:IconSide * Sharp bitsPerSample:8 samplesPerPixel:4
                                                                      hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = NSMakeSize(IconSide, IconSide);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    [[NSWorkspace.sharedWorkspace iconForFile:path] drawInRect:NSMakeRect(0, 0, IconSide, IconSide)];
    [NSGraphicsContext restoreGraphicsState];
    NSImage *image = [[NSImage alloc] initWithSize:rep.size];
    [image addRepresentation:rep];
    return image;
}

/// `over` is the colour of the paper on a highlighted row, where the icon must stand out from the accent; nil elsewhere.
static NSImage *IconOver(MGItem *it, NSColor *over) {
    static NSCache<NSString *, NSImage *> *applications;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ applications = [NSCache new]; applications.countLimit = 500; });
    if (it->isPackage && !it->isRemote) {   // applications have icons of their own
        NSString *key = it.path;
        NSImage *icon = [applications objectForKey:key];
        if (icon) return icon;
        static NSMutableSet<NSString *> *asked;
        asked = asked ?: [NSMutableSet set];
        // Reading one takes a moment, and a folder of applications shows forty. The list does not wait for them.
        if (![asked containsObject:key]) {
            [asked addObject:key];
            __block NSImage *ready;
            MGBackground(^{ ready = SmallIcon(key); }, ^{
                [asked removeObject:key];
                [applications setObject:ready forKey:key];
                [NSNotificationCenter.defaultCenter postNotificationName:IconReady object:it];
            });
        }
        return MGFileIcon(MGKindApp, IconColor(it), over, IconSide);
    }
    if (it->isFolder) return MGFolderIcon(it->isRemote ? nil : MGFolderSymbol(it->directory, it->name), over ?: IconColor(it), IconSide);
    return MGFileIcon(it->kind, IconColor(it), over, IconSide);
}
NSImage *MGIconFor(MGItem *it) { return IconOver(it, nil); }

/// The folders of a home, in the language of the application; macOS may speak another one.
static NSString *HomeName(NSString *path) {
    if ([path isEqualToString:@"/Applications"]) return L(@"Applications|folder");
    if (![path.stringByDeletingLastPathComponent isEqualToString:NSHomeDirectory()]) return nil;
    return @{ @"Desktop": L(@"Desktop|folder"), @"Downloads": L(@"Downloads|folder"), @"Documents": L(@"Documents|folder"), @"Pictures": L(@"Pictures|folder"),
              @"Music": L(@"Music|folder"), @"Movies": L(@"Movies|folder") }[path.lastPathComponent];
}

/// The name as the Finder shows it. Disks are not asked: a server that does not answer would hold up the whole window.
NSString *MGDisplayName(NSString *path) {
    id<MGSpace> space = [MGSpaces of:path];
    if (space) return [space titleOf:path];
    return [path hasPrefix:@"/Volumes/"] ? path.lastPathComponent : HomeName(path) ?: [NSFileManager.defaultManager displayNameAtPath:path];
}

NSString *MGFolderName(NSString *path) {
    id<MGSpace> space = [MGSpaces of:path];
    return space ? [space titleOf:path] : HomeName(path) ?: path.lastPathComponent;
}
NSString *MGWritten(NSString *path) {
    MGServerSpace *server = [MGServerSpace at:path];
    return server ? [server addressOf:path] : [MGArchiveSpace at:path] ? [MGArchiveSpace plain:path].stringByAbbreviatingWithTildeInPath : path.stringByAbbreviatingWithTildeInPath;
}

NSPasteboardType const MGServerPaths = @"com.margib.server-path";
NSArray<NSString *> *MGPathsOn(NSPasteboard *board) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSPasteboardItem *item in board.pasteboardItems) {
        NSString *path = [item stringForType:MGServerPaths];
        if (path && [MGSpaces canCopy:path]) [paths addObject:path];
    }
    return paths.count ? paths : [[board readObjectsForClasses:@[NSURL.class] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }] valueForKey:@"path"];
}

/// A file of a server that is dragged. Another program says where it wants it, and it is fetched to there.
@interface MGServerFile : NSFilePromiseProvider <NSFilePromiseProviderDelegate>
@property (copy) NSString *path;
@property BOOL isFolder;
@end
@implementation MGServerFile
+ (instancetype)of:(MGItem *)item {
    UTType *type = item->isFolder ? UTTypeFolder : [UTType typeWithFilenameExtension:item->name.pathExtension] ?: UTTypeData;
    MGServerFile *f = [[self alloc] init];
    f.fileType = type.identifier;
    f.delegate = f;
    f.path = item.path;
    f.isFolder = item->isFolder;
    return f;
}
- (NSArray<NSPasteboardType> *)writableTypesForPasteboard:(NSPasteboard *)board { return [@[MGServerPaths] arrayByAddingObjectsFromArray:[super writableTypesForPasteboard:board]]; }
- (NSPasteboardWritingOptions)writingOptionsForType:(NSPasteboardType)type pasteboard:(NSPasteboard *)board { return [type isEqualToString:MGServerPaths] ? 0 : [super writingOptionsForType:type pasteboard:board]; }
- (id)pasteboardPropertyListForType:(NSPasteboardType)type { return [type isEqualToString:MGServerPaths] ? self.path : [super pasteboardPropertyListForType:type]; }
- (NSString *)filePromiseProvider:(NSFilePromiseProvider *)p fileNameForType:(NSString *)type { return self.path.lastPathComponent; }
- (void)filePromiseProvider:(NSFilePromiseProvider *)p writePromiseToURL:(NSURL *)url completionHandler:(void (^)(NSError *))done {
    dispatch_async(dispatch_get_main_queue(), ^{ [(id<MGPanelOwner>)NSApp.delegate fetch:self.path to:url.path done:done]; });
}
@end

@implementation MGPlace
+ (instancetype)path:(NSString *)path {
    MGPlace *p = [self new];
    p.path = path;
    return p;
}
- (id<MGSpace>)space { return [MGSpaces of:self.path]; }
- (MGServerSpace *)server { return [MGServerSpace at:self.path]; }
- (BOOL)isLocalFolder { return !self.found && !self.space; }
- (BOOL)isSpread { return self.found || self.flat || [self.space isAlbum:self.path]; }
- (BOOL)isSameAs:(MGPlace *)other { return [self.path isEqualToString:other.path] && self.found == other.found && self.flat == other.flat; }
- (NSString *)title {
    if (self.found) return self.changes ? L(@"Changed files") : L(@"Search results");
    return MGDisplayName(self.path);
}
@end

/// A folder as it was when the panel left it. It is shown again at once, while the disk is read for what changed meanwhile.
@interface MGListing : NSObject {
@public
    NSArray<MGItem *> *items;
    BOOL hidden;
    MGGitLook *look;
}
@end
@implementation MGListing
@end

@interface MGTab : NSObject
@property MGPlace *place;
@property NSMutableArray<MGPlace *> *back, *forward;
/// The order chosen by the user with a click; stays for every folder of the tab.
@property BOOL sorted, ascending;
@property MGSortKey sortKey;
/// Where it was among the others before it was closed.
@property NSInteger position;
/// What was chosen in its folder, the last at the end.
@property NSMutableArray<NSSet<NSString *> *> *chosen;
@end
@implementation MGTab
- (instancetype)init {
    if ((self = [super init])) { _back = [NSMutableArray array]; _forward = [NSMutableArray array]; _chosen = [NSMutableArray array]; }
    return self;
}
@end

#pragma mark Table

enum { ColName, ColExtension, ColSize, ColModified, ColAttributes, ColumnCount };
static const MGSortKey columnSort[ColumnCount] = { MGSortName, MGSortExtension, MGSortSize, MGSortModified, MGSortAttributes };

@interface MGTable : NSTableView
@property (weak) MGPanel *panel;
@end

/// Draws a whole row at once. One view per row instead of six keeps scrolling smooth in huge folders.
@interface MGRowView : NSTableRowView
@property (nonatomic) MGItem *item;
@property (weak) NSTableView *table;
@property (nonatomic) BOOL hovered;
/// Lights the row up for a file that has just arrived; `age` in seconds.
- (void)glow:(NSTimeInterval)age;
@end

@implementation MGRowView { CALayer *_light; }

- (void)setItem:(MGItem *)item { _item = item; _hovered = NO; [_light removeFromSuperlayer]; _light = nil; self.needsDisplay = YES; }
- (void)setHovered:(BOOL)hovered { if (_hovered != hovered) { _hovered = hovered; self.needsDisplay = YES; } }

- (void)glow:(NSTimeInterval)age {
    enum { Seconds = 2 };
    if (age >= Seconds || !MGMotion()) return;
    self.wantsLayer = YES;
    CAGradientLayer *light = [CAGradientLayer layer];
    NSColor *accent = MGTheme.current.accent;
    light.colors = @[(id)[accent colorWithAlphaComponent:0.55].CGColor, (id)[MGCompanion(accent) colorWithAlphaComponent:0.1].CGColor];
    light.startPoint = CGPointMake(0, 0.5);
    light.endPoint = CGPointMake(1, 0.5);
    light.frame = NSInsetRect(self.bounds, 4, 0.5);
    light.autoresizingMask = kCALayerWidthSizable;
    light.cornerRadius = 6;
    light.opacity = 0;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(1 - age / Seconds);
    fade.toValue = @0;
    fade.duration = Seconds - age;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
    [light addAnimation:fade forKey:@"fade"];
    [self.layer addSublayer:light];
    _light = light;
}

/// Kept for the last two colours, a plain row and a selected one.
static NSImage *Sign(NSString *name, NSColor *color) {
    enum { Kept = 4 };
    static NSColor *colors[Kept];
    static NSString *names[Kept];
    static NSImage *images[Kept];
    static int next;
    for (int i = 0; i < Kept; i++) if ([colors[i] isEqual:color] && [names[i] isEqualToString:name]) return images[i];
    int i = next;
    next = (next + 1) % Kept;
    colors[i] = color;
    names[i] = name;
    NSImageSymbolConfiguration *look = [[NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightMedium]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:color]];
    return images[i] = [MGSymbol(name, nil) imageWithSymbolConfiguration:look];
}

static void DrawText(NSString *text, NSRect cell, NSFont *font, NSColor *color, NSTextAlignment alignment) {
    static NSMutableParagraphStyle *styles[3];
    int i = alignment == NSTextAlignmentRight ? 1 : alignment == NSTextAlignmentCenter ? 2 : 0;
    if (!styles[i]) {
        styles[i] = [NSMutableParagraphStyle new];
        styles[i].alignment = alignment;
        styles[i].lineBreakMode = NSLineBreakByTruncatingMiddle;
    }
    CGFloat height = ceil(font.ascender - font.descender);
    cell.origin.y += floor((cell.size.height - height) / 2);
    cell.size.height = height + 2;
    [text drawWithRect:cell options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
            attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: styles[i] }
               context:nil];
}

- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    MGItem *it = self.item;
    NSTableView *table = self.table;
    NSInteger row = [table rowForView:self];
    if (!it || row < 0) return;

    NSRect bounds = self.bounds;
    [row & 1 ? theme.stripe : theme.background set];
    NSRectFill(bounds);
    NSColor *tint = it->compare == MGCompareUnique ? theme.uniqueTint : it->compare == MGCompareNewer ? theme.newerTint
                  : it->compare == MGCompareDifferent ? theme.differentTint : nil;
    if (tint) { [[tint colorWithAlphaComponent:0.2] set]; [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bounds, 4, 0.5) xRadius:6 yRadius:6] fill]; }

    if (self.hovered && !self.selected) {
        [[theme.text colorWithAlphaComponent:0.06] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bounds, 4, 0.5) xRadius:6 yRadius:6] fill];
    }
    BOOL selected = self.selected, strong = selected && self.emphasized;
    NSColor *over, *highlight = [theme selection:&over];
    if (selected) {
        [strong ? highlight : [theme.text colorWithAlphaComponent:0.1] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bounds, 4, 0.5) xRadius:6 yRadius:6] fill];
    }
    NSColor *dim = strong ? [over colorWithAlphaComponent:0.9] : tint ? theme.dimOnColor : theme.dim;
    NSColor *text = strong ? over : it->marked ? theme.marked : it->isParent ? theme.dim : theme.text;
    if (it->attributes & MGAttrHidden) text = [text colorWithAlphaComponent:0.75];
    if (it->ignored || it->skipped) { text = [text colorWithAlphaComponent:strong ? 0.7 : 0.5]; dim = [dim colorWithAlphaComponent:strong ? 0.7 : 0.6]; }
    NSFont *font = MGTheme.font, *digits = MGTheme.digits;

    for (NSInteger c = 0; c < table.numberOfColumns; c++) {
        NSTableColumn *column = table.tableColumns[c];
        NSRect cell = [self convertRect:[table frameOfCellAtColumn:c row:row] fromView:table];
        cell.origin.y = 0;
        cell.size.height = bounds.size.height;
        if (!NSIntersectsRect(cell, dirty)) continue;
        cell = NSInsetRect(cell, 4, 0);
        switch (column.identifier.integerValue) {
            case ColName: {
                NSImage *image = it->isParent ? [MGSymbol(@"arrow.turn.left.up", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:dim]]
                                              : IconOver(it, strong ? NSColor.whiteColor : nil);
                NSSize size = image.size;
                [image drawInRect:NSMakeRect(cell.origin.x + 1 + floor((IconSide - size.width) / 2), floor((cell.size.height - size.height) / 2), size.width, size.height)
                         fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:it->attributes & MGAttrHidden || it->ignored || it->skipped ? 0.5 : 1 respectFlipped:YES hints:nil];
                cell.origin.x += 28;
                cell.size.width -= 28;
                if (((MGTable *)table).panel.keeper) {
                    if (it->web) DrawText(it->web == '^' ? @"↑" : it->web == 'v' ? @"↓" : @"!", NSMakeRect(NSMaxX(cell) - 14, 0, 14, cell.size.height), MGTheme.signs, strong ? over : tint ? theme.text : [theme ink:it->web == '!' ? theme.warn : theme.info], NSTextAlignmentCenter);
                    cell.size.width -= SignWidth;
                }
                if (((MGTable *)table).panel.repo) {
                    if (it->sign) DrawText(MGSignLetter(it->sign), NSMakeRect(NSMaxX(cell) - 14, 0, 14, cell.size.height), MGTheme.signs, strong ? over : tint ? theme.text : [MGGitPill colorFor:it->sign], NSTextAlignmentCenter);
                    cell.size.width -= SignWidth;
                }
                NSColor *tag = [MGTheme colorForTag:it->tag];
                if (tag) {
                    [tag set];
                    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(cell) - 9, NSMidY(cell) - 4, 8, 8)] fill];
                    cell.size.width -= 14;
                }
                // Nothing is said by colour alone.
                NSString *sign = it->compare == MGCompareUnique ? @"+" : it->compare == MGCompareNewer ? @"↑" : it->compare == MGCompareDifferent ? @"≠" : nil;
                if (sign) {
                    DrawText(sign, cell, font, text, NSTextAlignmentRight);
                    cell.size.width -= 16;
                }
                if (it->marked) {
                    DrawText(@"✓", cell, font, text, NSTextAlignmentRight);
                    cell.size.width -= 16;
                }
                if (it->inCloud || it->copied) {
                    NSImage *state = it->inCloud ? Sign(@"icloud.and.arrow.down", dim) : Sign(@"checkmark.circle.fill", strong ? over : theme.good);
                    NSSize s = state.size;
                    [state drawInRect:NSMakeRect(NSMaxX(cell) - s.width, floor((cell.size.height - s.height) / 2), s.width, s.height)
                             fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
                    cell.size.width -= s.width + 6;
                }
                DrawText(it->name, cell, font, text, NSTextAlignmentLeft);
                NSString *folder = self.folder;
                if (folder.length) {
                    CGFloat used = ceil([it->name sizeWithAttributes:@{ NSFontAttributeName: font }].width) + 12;
                    cell.origin.x += used;
                    cell.size.width -= used;
                    if (cell.size.width > 30) DrawText(folder, cell, digits, dim, NSTextAlignmentLeft);
                }
                break;
            }
            case ColExtension: DrawText(it->extension.lowercaseString, cell, digits, dim, NSTextAlignmentLeft); break;
            case ColSize:
                if (it->sizeRatio > 0.06) {   // less would look like a speck
                    // A line under the number, never behind it. The longest belongs to the largest file.
                    CGFloat length = cell.size.width * it->sizeRatio;
                    NSRect bar = NSMakeRect(NSMaxX(cell) - length, bounds.size.height - 4.5, length, 2.5);
                    [[strong ? over : theme.accent colorWithAlphaComponent:strong ? 0.5 : 0.6] set];
                    [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:1.25 yRadius:1.25] fill];
                }
                DrawText(it.sizeText, cell, digits, dim, NSTextAlignmentRight);
                break;
            case ColModified: DrawText(it.modifiedText, cell, digits, dim, NSTextAlignmentLeft); break;
            case ColAttributes: if (it->attributes) DrawText(it.attributesText, cell, digits, dim, NSTextAlignmentCenter); break;
        }
    }
}

/// Where the file is, in lists that hold files of many folders.
- (NSString *)folder {
    MGPlace *place = ((MGTable *)self.table).panel.place;
    if (!place.isSpread || self.item->isParent) return nil;
    NSString *folder = self.item->directory, *top = [place.space isAlbum:place.path] ? place.space.key : place.path;
    if (![folder hasPrefix:top]) return folder;
    folder = [folder substringFromIndex:top.length];
    return [folder hasPrefix:@"/"] ? [folder substringFromIndex:1] : folder;
}

- (NSString *)accessibilityLabel {
    MGItem *it = self.item;
    if (it->isParent) return L(@"Parent folder");
    NSString *folder = self.folder;
    NSString *compared = it->compare == MGCompareUnique ? L(@"only here") : it->compare == MGCompareNewer ? L(@"newer|file") : it->compare == MGCompareDifferent ? L(@"different|file") : nil;
    NSString *git = it->ignored ? L(@"ignored by Git") : it->sign ? [@"Git: " stringByAppendingString:[MGGitPill wordFor:it->sign]] : nil;
    NSString *web = it->web ? it->web == '^' ? L(@"to send") : it->web == 'v' ? L(@"newer on the server") : L(@"needs your decision") : it->skipped ? L(@"never sent") : nil;
    return [NSString stringWithFormat:@"%@%@, %@, %@%@%@%@%@", it->name, folder.length ? [@", " stringByAppendingString:folder] : @"", it->isFolder ? L(@"folder") : it.sizeText, it.modifiedText,
            compared ? [@", " stringByAppendingString:compared] : it->inCloud ? [@", " stringByAppendingString:L(@"only in the cloud|file")] : it->copied ? [@", " stringByAppendingString:L(@"There is a copy on a disk")] : @"", it->marked ? [@", " stringByAppendingString:L(@"marked")] : @"",
            git ? [@", " stringByAppendingString:git] : @"", web ? [@", " stringByAppendingString:web] : @""];
}
@end

@interface MGPanel ()
- (void)openCursor;
- (BOOL)stopGoing;
- (BOOL)stopFiltering;
- (BOOL)leaveFlat;
- (void)tableGotFocus;
- (void)plainClick;
/// The name in full when its column cuts it.
- (NSString *)longNameAt:(NSInteger)row;
- (NSMenu *)menuForRow:(NSInteger)row;
@end

@implementation MGTable { NSTrackingArea *_pointer; __weak MGRowView *_hovered; }

- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok) [self.panel tableGotFocus];
    return ok;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}

- (void)hover:(NSInteger)row {
    MGRowView *view = row >= 0 ? [self rowViewAtRow:row makeIfNecessary:NO] : nil;
    if (view == _hovered) return;
    _hovered.hovered = NO;
    view.hovered = YES;
    _hovered = view;
    self.toolTip = [self.panel longNameAt:row];
}
- (void)mouseMoved:(NSEvent *)event { [super mouseMoved:event]; [self hover:[self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]]]; }
- (void)mouseExited:(NSEvent *)event { [super mouseExited:event]; [self hover:-1]; }

- (void)mouseDown:(NSEvent *)event {
    if (!(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift))) [self.panel plainClick];
    [super mouseDown:event];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    return [self.panel menuForRow:[self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]]];
}

// The window would answer Undo itself, with its list of typed text.
- (void)undo:(id)sender { [NSApp sendAction:_cmd to:NSApp.delegate from:sender]; }
- (void)redo:(id)sender { [NSApp sendAction:_cmd to:NSApp.delegate from:sender]; }
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if ((item.action == @selector(undo:) || item.action == @selector(redo:)) && [(id)item isKindOfClass:NSMenuItem.class])
        return [(id<NSMenuItemValidation>)NSApp.delegate validateMenuItem:(NSMenuItem *)item];
    return [super validateUserInterfaceItem:item];
}

/// Letters go to the filter while the arrow keys, Return and the F keys keep working in the list.
- (BOOL)typeIntoFilter:(NSEvent *)event {
    NSString *text = event.characters, *filter = self.panel.filter;
    if (text.length != 1 || (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) return NO;
    unichar c = [text characterAtIndex:0];
    if (filter.length && c == 0x1b) { self.panel.filter = @""; return YES; }
    if (filter.length && (c == NSDeleteCharacter || c == NSBackspaceCharacter)) {
        NSRange last = [filter rangeOfComposedCharacterSequenceAtIndex:filter.length - 1];
        self.panel.filter = [filter substringToIndex:last.location];
        return YES;
    }
    if (c <= ' ' || c == NSDeleteCharacter || (c >= 0xF700 && c <= 0xF8FF)) return NO;
    // On an empty filter, and always on the number pad, these mark files as in every commander.
    if (!filter.length || (event.modifierFlags & NSEventModifierFlagNumericPad)) {
        SEL mark = c == '+' ? @selector(selectPattern:) : c == '-' ? @selector(deselectPattern:) : c == '*' ? @selector(invertSelection:) : c == '/' && !filter.length ? @selector(restoreSelection:) : NULL;
        if (mark) return [NSApp sendAction:mark to:nil from:self];
    }
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"typeToFilter"]) return NO;
    self.panel.filter = [filter stringByAppendingString:text];
    return YES;
}

- (void)selectAll:(id)sender { [self.panel selectMatching:^BOOL(MGItem *item) { return YES; }]; }

/// Moves the selection, not only the view, as file managers do.
- (void)moveTo:(NSInteger)row extend:(BOOL)extend {
    row = MAX(0, MIN(row, self.numberOfRows - 1));
    if (!self.numberOfRows) return;
    NSIndexSet *set = [NSIndexSet indexSetWithIndex:row];
    if (extend && self.selectedRow >= 0) {
        NSInteger from = self.selectedRow;
        set = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(MIN(from, row), labs(from - row) + 1)];
    }
    [self selectRowIndexes:set byExtendingSelection:extend];
    [self scrollRowToVisible:row];
}

- (void)keyDown:(NSEvent *)event {
    // Windows habits: the Ctrl shortcuts of the original work next to the Command ones of the menus.
    static const struct { unichar key; BOOL shift; const char *action; } control[] = {
        { 'h', NO, "toggleHidden:" }, { 'q', NO, "togglePreview:" }, { 'f', NO, "focusFilter:" }, { 'r', NO, "refresh:" }, { 'd', NO, "duplicate:" },
        { 't', NO, "newTab:" }, { 'w', NO, "closeTab:" }, { 'a', NO, "selectAll:" }, { 'c', NO, "copy:" }, { 'x', NO, "cut:" }, { 'v', NO, "paste:" },
        { 'l', NO, "editPath:" }, { 'p', NO, "goTo:" }, { 'b', NO, "toggleFlat:" }, { 'i', NO, "metadata:" }, { 'k', NO, "comparePanels:" }, { 'o', NO, "openSelected:" }, { 'u', NO, "swapPanels:" },
        { 'z', NO, "undo:" }, { 'y', NO, "redo:" }, { ',', NO, "settings:" }, { '=', NO, "sameFolder:" }, { NSF5FunctionKey, NO, "refresh:" }, { NSF9FunctionKey, NO, "toggleCommandLine:" },
        { 'n', YES, "newFolder:" }, { 't', YES, "reopenTab:" }, { 'z', YES, "redo:" }, { 'v', YES, "pasteMove:" }, { 'c', YES, "copyPath:" }, { 'f', YES, "search:" },
        { 'm', NO, "multiRename:" }, { 'm', YES, "multiRename:" }, { 'k', YES, "syncFolders:" }, { 'i', YES, "photosFromPhone:" }, { 'l', YES, "toggleSidebar:" }, { NSF9FunctionKey, YES, "switchToolbar:" },
    };
    static const MGSortKey orders[] = { MGSortName, MGSortExtension, MGSortSize, MGSortModified, MGSortKind, MGSortAttributes };
    NSEventModifierFlags flags = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl);
    BOOL shift = flags & NSEventModifierFlagShift;
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers.lowercaseString characterAtIndex:0] : 0;
    if ((flags & ~NSEventModifierFlagShift) == NSEventModifierFlagControl) {
        if (key == NSTabCharacter || key == NSBackTabCharacter) { [self.panel nextTab:shift ? -1 : 1]; return; }
        if (!shift && key >= '1' && key <= '6') { [self.panel sortBy:orders[key - '1']]; return; }
        if (!shift && MGCommanderKeys() && (key == 'd' || key == 'l')) { [NSApp sendAction:key == 'd' ? @selector(bookmarks:) : @selector(folderSizes:) to:nil from:self]; return; }
        for (size_t i = 0; i < sizeof control / sizeof *control; i++)
            if (control[i].key == key && control[i].shift == shift && [NSApp sendAction:sel_registerName(control[i].action) to:nil from:self]) return;
    }
    if (!flags && key == 0x1b && ([self.panel stopGoing] || [self.panel stopFiltering] || [self.panel leaveFlat])) return;
    // The sign and not the place of the key: some keyboards need Shift for it.
    if ((flags & ~NSEventModifierFlagShift) == NSEventModifierFlagOption && (key == '+' || key == '-')) { [NSApp sendAction:key == '+' ? @selector(selectType:) : @selector(deselectType:) to:nil from:self]; return; }
    if (flags == NSEventModifierFlagOption && (key == NSCarriageReturnCharacter || key == NSEnterCharacter)) { [NSApp sendAction:@selector(finderInfo:) to:nil from:self]; return; }
    if (!shift && self.selectedRowIndexes.count > 1 && (key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey)) [self.panel noteSelection];
    if (flags == NSEventModifierFlagOption && key == NSLeftArrowFunctionKey) { [self.panel back]; return; }
    if (flags == NSEventModifierFlagOption && key == NSRightArrowFunctionKey) { [self.panel forward]; return; }
    if (flags == NSEventModifierFlagOption && key == NSDownArrowFunctionKey) { [NSApp sendAction:@selector(recentFolders:) to:nil from:self]; return; }
    if ([self typeIntoFilter:event]) return;
    if (!(flags & ~NSEventModifierFlagShift)) {
        NSInteger page = MAX(1, (NSInteger)(self.enclosingScrollView.contentView.bounds.size.height / (self.rowHeight + self.intercellSpacing.height)) - 1);
        NSInteger edge = [self.selectedRowIndexes indexGreaterThanIndex:self.selectedRow] == NSNotFound ? self.selectedRow : (NSInteger)self.selectedRowIndexes.lastIndex;
        switch (key) {
            case NSCarriageReturnCharacter: case NSEnterCharacter: [self.panel openCursor]; return;
            case NSTabCharacter: case NSBackTabCharacter: [NSApp sendAction:@selector(switchPanel:) to:nil from:self]; return;
            case NSDeleteCharacter: case NSBackspaceCharacter: [self.panel up]; return;
            case NSDeleteFunctionKey: [NSApp sendAction:shift ? @selector(deleteForever:) : @selector(moveToTrash:) to:nil from:self]; return;
            case ' ': if (shift) [self.panel markCursor]; else if (MGCommanderKeys()) [self.panel markHere]; else [NSApp sendAction:@selector(quickLook:) to:nil from:self]; return;
            case NSInsertFunctionKey: case NSHelpFunctionKey: [self.panel markCursor]; return;
            case NSHomeFunctionKey: [self moveTo:0 extend:shift]; return;
            case NSEndFunctionKey: [self moveTo:self.numberOfRows - 1 extend:shift]; return;
            case NSPageUpFunctionKey: [self moveTo:self.selectedRow - page extend:shift]; return;
            case NSPageDownFunctionKey: [self moveTo:edge + page extend:shift]; return;
        }
    }
    [super keyDown:event];
}
@end

#pragma mark Panel

@implementation MGPanel {
    NSView *_body;                                   // all that is not to be seen in a folded panel
    MGFoldStrip *_strip;
    MGButton *_foldButton;
    NSLayoutConstraint *_least, *_narrow, *_bodyEnd, *_bodyWide;
    __weak id<MGPanelOwner> _owner;
    NSString *_name, *_key;
    NSMutableArray<MGTab *> *_tabs;
    NSArray<MGItem *> *_all;          // before filtering
    MGTable *_table;
    MGTabs *_tabBar;
    NSMutableArray<MGTab *> *_closedTabs;   // the last one closed at the end
    MGButton *_star, *_filterButton, *_disk;
    NSArray<NSButton *> *_chips;      // above all photos of a phone: photos, films, large ones, those without a copy
    NSStackView *_chipRow;
    id<MGSpace> _space;               // knows that this panel shows it
    MGPathBar *_crumbs;
    NSArray<NSString *> *_way;   // the path behind each of its names
    MGGitPill *_pill;
    MGWebPill *_webPill;
    NSString *_inWeb;                 // the way here from the folder of the website
    NSArray *_webItems, *_webSkips;   // for which it is known what is never sent
    NSUInteger _leftOut;
    BOOL _hadWeb;
    MGButton *_make;
    MGGitLook *_look;                 // of the folder on screen; nil outside of a repository
    MGGitLook *_listedLook;           // the same, of the list that is being replaced
    NSMutableDictionary<NSString *, NSNumber *> *_arrived;   // path → when it appeared
    NSTextField *_pathField, *_status, *_free;
    MGCompleter *_completer;          // of the path field
    MGHint *_hint;
    MGButton *_again;                 // connects again
    NSError *_lost;                   // why the server that is shown does not answer any more
    NSSearchField *_filter;
    MGButton *_back, *_forward;
    NSBox *_frame;
    BOOL _ascending, _loading, _retired, _hadRoom;
    MGPlace *_going;                  // on the way there, nil when arrived
    NSString *_goingTo;               // the file to select there
    MGPlace *_listed;                 // the place whose files are in _all
    NSMutableDictionary<NSString *, MGListing *> *_left;   // folders left before
    NSMutableArray<NSString *> *_leftOrder;                // the oldest first
    NSUInteger _folders, _files;      // of _items
    int64_t _total;
    BOOL _showing;                    // the list is being exchanged; one report at the end is enough
    BOOL _listedHidden;
    CFAbsoluteTime _reloaded;
    NSInteger _drag;                  // the last drag looked into, and the folder it comes from
    NSSet<NSString *> *_dragFolders;
    BOOL _goingBack;                  // through the history, which must not record it
    NSSet<NSString *> *_wanted;       // to be shown by the next list
    dispatch_source_t _watcher;
    _Atomic(NSUInteger) _generation;  // changes with every load; older results are dropped
}

- (instancetype)initWithOwner:(id<MGPanelOwner>)owner name:(NSString *)name key:(NSString *)key tabs:(NSArray<NSString *> *)paths selected:(NSInteger)selected {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 500, 500)])) return nil;
    _owner = owner;
    _name = name;
    _key = key;
    _tabs = [NSMutableArray array];
    _closedTabs = [NSMutableArray array];
    NSArray<NSDictionary *> *states = [NSUserDefaults.standardUserDefaults arrayForKey:[key stringByAppendingString:@"State"]];
    for (NSString *p in paths) {
        MGTab *tab = [MGTab new];
        tab.place = [MGPlace path:p];
        NSDictionary *state = _tabs.count < states.count ? states[_tabs.count] : nil;
        NSInteger sort = [state[@"sort"] integerValue];
        if ([p isEqual:state[@"path"]] && sort >= MGSortKind && sort <= MGSortAttributes && state[@"sort"]) {
            tab.sorted = YES;
            tab.sortKey = sort;
            tab.ascending = [state[@"ascending"] boolValue];
        }
        [_tabs addObject:tab];
    }
    _selectedTab = MAX(0, MIN(selected, (NSInteger)_tabs.count - 1));
    [self useDefaultSort];
    [self build];
    [self showTabs];
    [self load:_tabs[_selectedTab].place record:NO select:[MGPanel savedFileFor:self.path key:key] keep:NO];
    return self;
}

- (void)dealloc { if (_watcher) dispatch_source_cancel(_watcher); [_space leave]; }

- (void)useDefaultSort {
    MGTab *tab = _tabs[_selectedTab];
    if (tab.sorted) { _sortKey = tab.sortKey; _ascending = tab.ascending; return; }
    NSInteger key = [NSUserDefaults.standardUserDefaults integerForKey:@"sortKey"];
    _sortKey = key >= MGSortKind && key <= MGSortAttributes ? key : MGSortModified;
    _ascending = _sortKey == MGSortModified ? [NSUserDefaults.standardUserDefaults boolForKey:@"sortOldest"] : _sortKey != MGSortSize;
}

- (void)build {
    MGTheme *theme = MGTheme.current;
    __weak MGPanel *me = self;

    _star = [MGNeonButton symbol:@"star" tip:L(@"Bookmarks") run:nil];
    __weak MGButton *star = _star;
    _star.block = ^{ [me open:[me ownerMenu] below:star]; };

    _back = [MGNeonButton symbol:@"chevron.left" tip:L(@"Back (⌘[)") run:^{ [me back]; }];
    _forward = [MGNeonButton symbol:@"chevron.right" tip:L(@"Forward (⌘])") run:^{ [me forward]; }];
    BOOL isLeft = [_key isEqualToString:@"left"];
    _disk = [MGNeonButton symbol:@"internaldrive" tip:[(isLeft ? L(@"Disk of the Left Panel…") : L(@"Disk of the Right Panel…")) stringByAppendingString:isLeft ? @" (⌥F1)" : @" (⌥F2)"] run:^{ [me showDisks]; }];
    _crumbs = [MGPathBar new];
    _crumbs.clicked = ^(NSUInteger index) { [me crumbClicked:index]; };
    _crumbs.emptyClicked = ^{ [me editPath]; };
    _pill = [MGGitPill title:@"" run:^{ [me pillClicked]; }];
    _pill.bordered = NO;
    _webPill = [MGWebPill new];
    _webPill.pressed = ^{ MGPanel *s = me; [s->_owner panel:s showsCardAt:s->_webPill]; };
    _webPill.switched = ^(BOOL on) { MGPanel *s = me; [s->_owner panel:s sendsAtOnce:on]; };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(webChanged:) name:MGWebMoved object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(webSent:) name:MGWebArrived object:nil];
    _crumbs.pill = _pill;
    _crumbs.tail = [MGNeonButton symbol:isLeft ? @"rectangle.righthalf.inset.filled.arrow.right" : @"rectangle.lefthalf.inset.filled.arrow.left"
                                    tip:[L(@"Show This Folder in the Other Panel") stringByAppendingString:@" (⌥⌘→)"] run:^{ [me syncOpposite]; }];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(gitChanged:) name:MGGitChanged object:nil];
    _pathField = MGField(@"", nil, 60);
    _pathField.target = self;
    _pathField.action = @selector(pathEntered:);
    _pathField.delegate = self;
    _pathField.hidden = YES;
    _filter = MGSearchField(L(@"Filter"));
    _filter.toolTip = L(@"Filter: part of a name, *.jpg, >10MB, <50KB (⌘F)");
    _filter.delegate = self;
    _filter.controlSize = NSControlSizeSmall;
    _filter.hidden = YES;
    [_filter.widthAnchor constraintEqualToConstant:120].active = YES;
    _filterButton = [MGNeonButton symbol:@"line.3.horizontal.decrease" tip:_filter.toolTip run:^{ [me focusFilter]; }];
    _foldButton = [MGNeonButton symbol:isLeft ? @"arrow.left.to.line" : @"arrow.right.to.line" tip:L(@"Fold This Panel") run:^{ MGPanel *s = me; [s->_owner panel:s wantsFold:YES]; }];
    _foldButton.hidden = YES;
    NSStackView *navigation = MGRow(@[_back, _forward,
        [MGNeonButton symbol:@"chevron.up" tip:L(@"Parent folder (⌘↑)") run:^{ [me up]; }],
        _disk, _crumbs, _pathField, _filter, _filterButton, _star,
        [MGNeonButton symbol:@"plus" tip:L(@"New tab (⌘T)") run:^{ [me newTab:nil]; }], _foldButton]);
    navigation.spacing = 1;
    navigation.detachesHiddenViews = YES;

    _tabBar = [MGTabs new];
    _tabBar.chosen = ^(NSInteger tab) { [me selectTab:tab]; [me focusList]; };
    _tabBar.dropped = ^NSDragOperation(NSInteger tab, id<NSDraggingInfo> info, BOOL done) { return [me drop:info on:tab done:done]; };
    _tabBar.closed = ^(NSInteger tab) { [me closeTab:tab]; };
    _tabBar.menuFor = ^(NSInteger tab) { return [me menuForTab:tab]; };

    _table = [MGTable new];
    _table.panel = self;
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.doubleAction = @selector(doubleClicked:);
    _table.style = NSTableViewStylePlain;
    _table.rowHeight = MGTheme.rowHeight;
    _table.intercellSpacing = NSMakeSize(4, 0);
    _table.allowsMultipleSelection = YES;
    _table.backgroundColor = theme.background;
    _table.columnAutoresizingStyle = NSTableViewNoColumnAutoresizing;   // see fitColumns
    _table.accessibilityLabel = _name;
    [_table registerForDraggedTypes:@[NSPasteboardTypeFileURL, MGServerPaths]];
    [_table setDraggingSourceOperationMask:NSDragOperationCopy | NSDragOperationMove | NSDragOperationGeneric forLocal:NO];
    [_table setDraggingSourceOperationMask:NSDragOperationCopy | NSDragOperationMove | NSDragOperationGeneric forLocal:YES];
    NSArray *titles = @[L(@"Name"), L(@"Ext"), L(@"Size"), L(@"Modified"), L(@"Attr")];
    const CGFloat widths[] = { 200, 50, 74, 122, 40 };
    enum { SortArrow = 12 };
    for (int i = 0; i < ColumnCount; i++) {
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@(i).stringValue];
        c.title = titles[i];
        c.width = widths[i] * (i ? MGTheme.font.pointSize / 13 : 1);
        if (i == ColSize) c.headerCell.alignment = NSTextAlignmentRight;
        Embolden(c, YES);   // the widest it gets
        c.minWidth = i ? MAX(34, MGTitleWidth(c) + (i == ColAttributes ? 0 : SortArrow)) : 90;
        [_table addTableColumn:c];
    }
    _table.autosaveName = _key;   // not the title: that one changes with the language
    _table.autosaveTableColumns = YES;
    NSScrollView *scroll = [NSScrollView new];
    scroll.documentView = _table;
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.borderType = NSNoBorder;
    scroll.backgroundColor = theme.background;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(iconReady:) name:IconReady object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(spaceChanged:) name:MGSpaceChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(fitColumns) name:NSViewFrameDidChangeNotification object:scroll.contentView];

    _hint = [MGHint in:_table];
    _status = MGLabel(@"", theme.dim);
    _free = MGLabel(@"", theme.dim);
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    _status.font = _free.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
    [_free setContentCompressionResistancePriority:300 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _again = [MGButton title:L(@"Connect Again") run:^{ [me.place.space forget]; [me reload]; }];
    _again.controlSize = NSControlSizeSmall;
    _again.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _again.hidden = YES;
    _make = [MGButton title:L(@"Create Folder") run:^{ MGPlace *p = me.place; if (p.make) p.make(); }];
    _make.controlSize = _again.controlSize;
    _make.font = _again.font;
    _make.hidden = YES;
    NSStackView *footer = MGRow(@[_status, MGSpacer(), _make, _again, _free]);

    _frame = [NSBox new];
    _frame.boxType = NSBoxCustom;
    _frame.cornerRadius = 12;
    _frame.borderWidth = 1;
    _frame.fillColor = theme.background;
    NSStackView *all = MGColumn(@[navigation, _tabBar, scroll, footer]);
    all.spacing = 4;
    all.detachesHiddenViews = YES;
    all.edgeInsets = NSEdgeInsetsMake(6, 1, 6, 1);
    for (NSLayoutConstraint *c in all.constraints)
        if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == all) c.constant = c.firstItem == scroll ? -2 : -16;
    all.alignment = NSLayoutAttributeCenterX;
    [_tabBar.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-16].active = YES;
    [scroll setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    [scroll setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    all.translatesAutoresizingMaskIntoConstraints = _frame.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_frame];
    [self addSubview:all];
    [NSLayoutConstraint activateConstraints:@[
        [_frame.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:3], [_frame.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-3],
        [_frame.topAnchor constraintEqualToAnchor:self.topAnchor], [_frame.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [all.leadingAnchor constraintEqualToAnchor:_frame.leadingAnchor constant:2], _bodyEnd = [all.trailingAnchor constraintEqualToAnchor:_frame.trailingAnchor constant:-2],
        [all.topAnchor constraintEqualToAnchor:_frame.topAnchor], [all.bottomAnchor constraintEqualToAnchor:_frame.bottomAnchor],
        _least = [self.widthAnchor constraintGreaterThanOrEqualToConstant:300]]];
    _narrow = [self.widthAnchor constraintEqualToConstant:MGFoldedWidth];
    _body = all;
    self.active = NO;
}

/// The names get the space that the other columns leave. When a panel is too narrow for whole names, the columns that
/// matter least are hidden: attributes, then the type, which the name shows anyway, then the date.
- (void)fitColumns {
    enum { GoodName = 175, LeastName = 130 };
    NSTableColumn *(^column)(int) = ^(int i) { return [self->_table tableColumnWithIdentifier:@(i).stringValue]; };
    CGFloat gap = _table.intercellSpacing.width, space = _table.enclosingScrollView.contentView.bounds.size.width - gap;
    for (int i = ColExtension; i < ColumnCount; i++) space -= column(i).width + gap;
    for (NSNumber *n in @[@(ColAttributes), @(ColExtension), @(ColModified)]) {
        NSTableColumn *c = column(n.intValue);
        BOOL hide = space < (n.intValue == ColModified ? LeastName : GoodName) || (n.intValue == ColAttributes && ![NSUserDefaults.standardUserDefaults boolForKey:@"attributes"]);
        if (hide) space += c.width + gap;
        if (c.hidden != hide) c.hidden = hide;
    }
    NSTableColumn *names = column(ColName);
    if (fabs(names.width - space) > 0.5) names.width = MAX(names.minWidth, space);
}

- (NSString *)longNameAt:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)_items.count) return nil;
    MGItem *it = _items[row];
    if (it->copied) return [NSString stringWithFormat:@"%@\n%@", it->name, L(@"There is a copy on a disk")];
    if (it->inCloud) return [NSString stringWithFormat:@"%@\n%@", it->name, L(@"Only in the cloud, to save space on this Mac. macOS downloads the whole file when you open it.")];
    CGFloat width = [it->name sizeWithAttributes:@{ NSFontAttributeName: MGTheme.font }].width;
    return width > [_table tableColumnWithIdentifier:@(ColName).stringValue].width - 40 - (_repo ? SignWidth : 0) - (_keeper ? SignWidth : 0) ? it->name : nil;
}

- (void)showDisks {
    [self focusList];   // the chosen disk opens here, and the keyboard is here also after Escape
    [self open:[_owner disksMenuForPanel:self] below:_disk];
}
/// The edge of the list below the edge of the button.
- (void)open:(NSMenu *)menu below:(NSView *)button { [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(button.bounds) + 7) inView:button]; }
- (NSMenu *)ownerMenu { return [_owner bookmarksMenuForPanel:self]; }
- (void)syncOpposite { [_owner panelWantsOppositeFolder:self]; }

- (void)setFolded:(BOOL)folded {
    if (_folded == folded) return;
    _folded = folded;
    _least.active = NO;
    _narrow.active = NO;
    // What is in it keeps its size, so nothing has to be laid out again.
    _bodyEnd.active = NO;
    if (folded) _bodyWide = [_body.widthAnchor constraintEqualToConstant:_body.frame.size.width];
    _bodyWide.active = folded;
    _bodyEnd.active = !folded;
    (folded ? _narrow : _least).active = YES;
    _body.hidden = _frame.hidden = folded;
    if (folded && !_strip) {
        __weak MGPanel *me = self;
        _strip = [[MGFoldStrip alloc] initWithFrame:self.bounds];
        _strip.panel = self;
        _strip.opensLeft = [_key isEqualToString:@"right"];
        _strip.pressed = ^{ MGPanel *s = me; [s->_owner panel:s wantsFold:NO]; [s focusList]; };
        _strip.dropped = ^NSDragOperation(id<NSDraggingInfo> info, BOOL done) { MGPanel *s = me; return s ? [s drop:info on:s->_selectedTab done:done] : NSDragOperationNone; };
        _strip.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_strip];
        [NSLayoutConstraint activateConstraints:@[[_strip.widthAnchor constraintEqualToConstant:MGFoldedWidth], [_strip.topAnchor constraintEqualToAnchor:self.topAnchor], [_strip.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            _strip.opensLeft ? [_strip.trailingAnchor constraintEqualToAnchor:self.trailingAnchor] : [_strip.leadingAnchor constraintEqualToAnchor:self.leadingAnchor]]];
    }
    _strip.hidden = !folded;
    _strip.needsDisplay = YES;
    if (!folded) [self measureNewFolders];
}
- (void)setCanFold:(BOOL)can { _canFold = can; self.needsLayout = YES; }
- (void)layout {
    enum { RoomForButton = 400 };
    BOOL hide = !self.canFold || self.bounds.size.width < RoomForButton;
    if (_foldButton.hidden != hide) _foldButton.hidden = hide;
    [super layout];
}
- (void)flashStrip { if (_folded) [_strip flash]; }

- (void)setActive:(BOOL)active {
    _active = active;
    _frame.borderColor = active ? MGTheme.current.accent : MGTheme.current.border;
    _frame.borderWidth = active ? 1.5 : 1;
}

- (void)iconReady:(NSNotification *)n {
    MGItem *ready = n.object;
    [_table enumerateAvailableRowViewsUsingBlock:^(MGRowView *view, NSInteger row) { if (view.item == ready || [view.item.path isEqualToString:ready.path]) view.needsDisplay = YES; }];
}

- (void)redraw {
    [_table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *view, NSInteger row) { view.needsDisplay = YES; }];
    [self showStatus];
}

#pragma mark Volumes

/// The bookmark of this folder came or went.
- (void)showBookmark {
    BOOL on = (self.place.isLocalFolder || self.place.space) && [MGBookmarks.paths containsObject:self.path];
    _star.image = MGSymbol(on ? @"star.fill" : @"star", _star.toolTip);
}

/// The filter is a button until it is used, which leaves the space to the path.
- (void)showFilterField:(BOOL)editing {
    BOOL show = editing || _filter.stringValue.length;
    if (_filter.hidden != show) return;
    _filter.hidden = !show;
    _filterButton.hidden = show;
}

- (MGPlace *)place { return _tabs[_selectedTab].place; }
- (NSString *)path { return self.place.path; }
- (void)go:(NSString *)path { [self goTo:[MGPlace path:path.stringByStandardizingPath] select:nil]; }
- (void)goTo:(MGPlace *)place select:(NSString *)name { [self load:place record:YES select:name keep:NO]; }
/// A name as it was asked for, and with "ó" as one sign or as two: the disk decides how it keeps it.
static NSSet<NSString *> *Forms(NSString *name) { return [NSSet setWithObjects:name, name.precomposedStringWithCanonicalMapping, name.decomposedStringWithCanonicalMapping, nil]; }

- (void)reload { [self reloadSelecting:nil]; }
- (void)reloadSelecting:(NSString *)name { [self load:self.place record:NO select:name keep:YES]; }

- (void)reloadShowing:(NSArray<NSString *> *)paths {
    NSMutableSet *wanted = [NSMutableSet set];
    for (NSString *path in paths)
        for (NSString *name in Forms(path.lastPathComponent)) [wanted addObject:[path.stringByDeletingLastPathComponent stringByAppendingPathComponent:name]];
    _wanted = wanted.count ? wanted : nil;
    [self reload];
}

/// The tabs belong to another panel now. A change in the folder must not bring them back to where this one was.
- (void)retire {
    ++_generation;
    _going = nil;
    _loading = NO;
    if (_watcher) dispatch_source_cancel(_watcher);
    _watcher = nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    _retired = YES;
}

- (void)continueFrom:(MGPanel *)old {
    _tabs = old->_tabs;
    _closedTabs = old->_closedTabs;
    _selectedTab = old->_selectedTab;
    MGItem *here = old.cursor;
    NSString *name = here ? here->name : nil;
    [old rememberListing];
    _left = old->_left;
    _leftOrder = old->_leftOrder;
    MGPlace *going = old->_going;
    NSString *to = old->_goingTo;
    BOOL back = old->_goingBack;
    [old retire];
    if (going) [self load:going record:!back select:to keep:NO]; else [self load:self.place record:NO select:name keep:NO];
}

- (void)forgetOrder {
    for (MGTab *t in _tabs) t.sorted = NO;
    [self useDefaultSort];
    [self reload];
}

- (void)leave:(NSString *)key {
    for (MGTab *t in _tabs) if ([[MGSpaces of:t.place.path].key isEqualToString:key]) t.place = [MGPlace path:NSHomeDirectory()];
    MGPlace *here = self.place;
    if ([_listed.space.key isEqualToString:key] || [_going.space.key isEqualToString:key]) [self load:here record:NO select:nil keep:NO];
    else [self showTabs];
}

- (void)unmark:(NSArray<NSString *> *)paths {
    NSSet *done = [NSSet setWithArray:paths];
    for (MGItem *it in _all) if (it->marked && [done containsObject:it.path]) it->marked = NO;
    [self redraw];
}

- (void)step:(NSMutableArray<MGPlace *> *)from to:(NSMutableArray<MGPlace *> *)to {
    MGPlace *place = from.lastObject;
    if (!place) return;
    [from removeLastObject];
    [to addObject:self.place];
    [self load:place record:NO select:place.cursor ?: self.path.lastPathComponent keep:NO];
}
- (void)back { MGTab *t = _tabs[_selectedTab]; [self step:t.back to:t.forward]; }
- (void)forward { MGTab *t = _tabs[_selectedTab]; [self step:t.forward to:t.back]; }

- (void)up {
    MGPlace *here = self.place;
    if (here.found) { [self back]; return; }
    if (here.flat) { [self toggleFlat]; return; }
    if (here.path.length <= 1) return;
    NSString *above = here.space ? [here.space above:here.path] : here.path.stringByDeletingLastPathComponent;
    if (!above) return;
    [self goTo:[MGPlace path:above] select:here.space ? here.title : here.path.lastPathComponent];
}

- (void)toggleFlat {
    if (!self.place.isLocalFolder && (!self.place.space || [self.place.space isAlbum:self.path])) return;
    MGPlace *place = [MGPlace path:self.path];
    place.flat = !self.place.flat;
    MGItem *here = self.cursor;
    [self goTo:place select:here ? here->name : nil];
}

/// Reads a folder in the background and shows it when it is ready; until then the old list stays.
- (void)load:(MGPlace *)place record:(BOOL)record select:(NSString *)name keep:(BOOL)keep {
    if (_retired) return;
    // A refresh must not call the user back who has just gone to another folder: the new one is read again instead.
    if (keep && _going) { place = _going; name = _goingTo; record = !_goingBack; keep = NO; }
    _going = keep ? nil : place;
    _goingTo = name;
    _goingBack = !record;
    BOOL hidden = [NSUserDefaults.standardUserDefaults boolForKey:@"showHidden"], folders = [NSUserDefaults.standardUserDefaults boolForKey:@"foldersFirst"];
    if (!keep) [self useDefaultSort];
    MGListing *known = keep || ![self remembers:place] || [place isSameAs:_listed] ? nil : _left[place.path];
    if (known && known->hidden == hidden) {
        NSMutableArray<MGItem *> *items = [known->items mutableCopy];
        [MGDirectory sort:items by:_sortKey ascending:_ascending foldersFirst:folders];
        ++_generation;
        [self useLook:known->look];
        [self useWeb:place];
        NSSet *names = name ? Forms(name) : nil;
        BOOL there = !name || [items indexOfObjectPassingTest:^BOOL(MGItem *it, NSUInteger i, BOOL *stop) { return [names containsObject:it->name]; }] != NSNotFound;
        [self arrive:place with:items hidden:hidden record:record select:name keep:NO];
        [self placeChanged];
        keep = YES;
        if (there) name = nil;
    }
    NSUInteger ticket = ++_generation;
    MGSortKey key = _sortKey;
    BOOL ascending = _ascending;
    _loading = YES;
    self.lost = nil;
    MGServerSpace *server = place.server;
    if (server && !server.server.isConnected) {
        _status.stringValue = L(@"Connecting…");
        [self performSelector:@selector(showWaiting:) withObject:@(ticket) afterDelay:3];
    } else if (!keep) [self performSelector:@selector(showReading:) withObject:@(ticket) afterDelay:0.4];
    BOOL (^stale)(void) = ^BOOL { return self->_generation != ticket; };
    // A disk that sleeps must not hold up the way to another one.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (self->_generation != ticket) return;
        NSError *error;
        NSMutableArray<MGItem *> *items;
        NSArray<MGItem *> *seen;
        // Before the list is read, so that no change can fall between the two.
        dispatch_source_t watcher = place.isLocalFolder ? [self watcherFor:place.path] : nil;
        if (place.found) {
            items = [NSMutableArray arrayWithObject:[MGItem parentItemForDirectory:place.path remote:NO]];
            for (MGItem *old in place.found) {
                MGItem *it = old->isRemote ? old : [MGItem itemAtPath:old.path];   // drops files that are gone
                if (it) { [it prepareSortKey]; [items addObject:it]; }
            }
            [MGDirectory updateSizeRatios:items];
        } else if (place.space) {
            items = [place.space list:place.path flat:place.flat cancelled:stale error:&error];
            if (server && !place.flat) seen = [items copy];   // with the hidden ones
            if (!hidden) [items removeObjectsAtIndexes:[items indexesOfObjectsPassingTest:^BOOL(MGItem *it, NSUInteger i, BOOL *stop) { return (it->attributes & MGAttrHidden) != 0; }]];
        }
        else if (place.flat) items = [MGDirectory listTree:place.path showHidden:hidden cancelled:stale error:&error];
        else items = [MGDirectory list:place.path showHidden:hidden error:&error];
        [MGDirectory sort:items by:key ascending:ascending foldersFirst:folders];
        MGGitLook *look = place.space || error ? nil : [MGGitLook at:place.path];   // reads three small files
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_generation != ticket) { if (watcher) dispatch_source_cancel(watcher); return; }
            self->_loading = NO;
            self->_going = nil;
            if (error && !keep) { if (watcher) dispatch_source_cancel(watcher); }   // still in the old folder
            else {
                if (self->_watcher) dispatch_source_cancel(self->_watcher);
                self->_watcher = watcher;
            }
            if (error) { [self failed:error place:place reload:keep]; return; }
            place.missing = nil;
            [self useLook:look];
            [self useWeb:place];
            if (seen && self->_keeper) [self->_keeper saw:seen in:self->_inWeb];
            if (keep && !name && !self->_wanted && Same(items, self->_all)) {   // nothing to draw again
                [self showGit];
                [self showWeb];
                [self->_repo refresh:look.folder];
                [self showStatus];
                [self showFreeSpace];
                [self measureNewFolders];
                if (server) [self->_owner panelChangedFolder:self];   // connected again
                return;
            }
            [self arrive:place with:items hidden:hidden record:record select:name keep:keep];
            [self placeChanged];
            [self->_repo refresh:look.folder];
        });
    });
}

/// Whether a list read again tells nothing new.
static BOOL Same(NSArray<MGItem *> *a, NSArray<MGItem *> *b) {
    NSUInteger n = a.count;
    if (n != b.count) return NO;
    for (NSUInteger i = 0; i < n; i++) {
        MGItem *x = a[i], *y = b[i];
        if (x->size != y->size || x->modified != y->modified || x->attributes != y->attributes || x->tag != y->tag || x->inCloud != y->inCloud || x->copied != y->copied || x->handle != y->handle || x->isFolder != y->isFolder
            || x->sizeKnown != y->sizeKnown || ![x->name isEqualToString:y->name] || ![x->directory isEqualToString:y->directory]) return NO;
    }
    return YES;
}

- (BOOL)remembers:(MGPlace *)place { return place.isLocalFolder && !place.flat; }

/// Keeps the list on screen for the way back. A few dozen folders, and never a mountain of files.
- (void)rememberListing {
    enum { MostFolders = 40, MostFiles = 100000 };
    if (!_all || !_listed || ![self remembers:_listed]) return;
    MGItem *here = self.cursor;
    _listed.cursor = here && !here->isParent ? here->name : nil;
    for (MGItem *it in _all) { it->marked = NO; it->compare = MGCompareNone; }
    MGListing *l = [MGListing new];
    l->items = _all;
    l->hidden = _listedHidden;
    l->look = _listedLook;
    _left = _left ?: [NSMutableDictionary dictionary];
    _leftOrder = _leftOrder ?: [NSMutableArray array];
    [_leftOrder removeObject:_listed.path];
    [_leftOrder addObject:_listed.path];
    _left[_listed.path] = l;
    NSUInteger files = 0;
    for (MGListing *each in _left.allValues) files += each->items.count;
    while (_leftOrder.count > MostFolders || (files > MostFiles && _leftOrder.count > 1)) {
        files -= _left[_leftOrder[0]]->items.count;
        [_left removeObjectForKey:_leftOrder[0]];
        [_leftOrder removeObjectAtIndex:0];
    }
}

- (void)arrive:(MGPlace *)place with:(NSArray<MGItem *> *)items hidden:(BOOL)hidden record:(BOOL)record select:(NSString *)name keep:(BOOL)keep {
    MGTab *tab = _tabs[_selectedTab];
    MGPlace *old = tab.place;
    if (!keep) [self rememberListing];
    if (record && ![old isSameAs:place]) { [tab.back addObject:old]; [tab.forward removeAllObjects]; }
    if (![old isSameAs:place]) [tab.chosen removeAllObjects];
    tab.place = place;
    _going = nil;
    _listed = place;
    _listedLook = _look;
    id<MGSpace> space = place.space;
    if (space != _space) { [space enter]; [_space leave]; _space = space; }
    if (!keep) { for (NSButton *chip in _chips) chip.state = NSControlStateValueOff; }
    [self showChips:[space isAlbum:place.path]];
    _listedHidden = hidden;
    if (!keep) { _filter.stringValue = @""; [self showFilterField:NO]; }
    [self show:items select:name keep:keep];
}

/// The phone came, went or has read its list. The cursor is where it was when the files come back.
- (void)spaceChanged:(NSNotification *)n {
    MGPlace *here = self.place;
    if (n.object != here.space) return;
    MGItem *cursor = self.cursor;
    if (cursor && !cursor->isParent) here.cursor = cursor->name;
    BOOL back = !here.space.waits && _items.count < 2 && here.cursor;
    [self load:here record:NO select:back ? here.cursor : nil keep:YES];
}

/// The server was there and does not answer any more: the list is grey, and one click tries again.
- (void)setLost:(NSError *)error {
    if (!error && !_lost) return;
    _lost = error;
    _table.alphaValue = error ? 0.45 : 1;
    _again.hidden = !error;
    _free.hidden = error != nil;
    [self showStatus];
}
- (void)showWaiting:(NSNumber *)ticket { if (_going.server && _generation == ticket.unsignedIntegerValue) _status.stringValue = L(@"Waiting for the server…"); }

/// Only when a disk takes its time.
- (void)showReading:(NSNumber *)ticket { if (_going && _generation == ticket.unsignedIntegerValue) _status.stringValue = L(@"Reading the folder…"); }

/// The user does not want to wait for a slow disk any longer.
- (BOOL)stopGoing {
    if ([MGFetched.shared stop]) return YES;
    if (!_going || !_all) return NO;
    ++_generation;
    _going = nil;
    _loading = NO;
    [self showStatus];
    return YES;
}

- (void)failed:(NSError *)error place:(MGPlace *)place reload:(BOOL)reload {
    if (reload && place.missing && !MGIsLost(error)) return;   // it is still not there
    if (place.absent && !MGIsLost(error) && !MGIsCancelled(error) && !(place.server && [MGServer needsUser:error])) { [self goMissing:place.path text:place.absent make:place.make]; return; }
    // What was read last from a server stays, and is grey. It asks nothing by itself: each question may count as a wrong login.
    if (place.server && _all && place.server == self.place.server && (reload || MGIsLost(error))) { [MGLog error:error area:@"server" path:place.path to:nil]; self.lost = error; return; }
    if (MGIsCancelled(error) && _all) { [self showStatus]; return; }
    // The folder shown here was deleted or its disk was ejected: go to the nearest one that still exists.
    if (place.isLocalFolder && ![NSFileManager.defaultManager fileExistsAtPath:place.path] && (reload || !_all)) {
        NSString *p = place.path;
        while (p.length > 1 && ![NSFileManager.defaultManager fileExistsAtPath:p]) p = p.stringByDeletingLastPathComponent;
        if ([p isEqualToString:@"/Volumes"]) p = NSHomeDirectory();
        [self load:[MGPlace path:p] record:NO select:nil keep:NO];
        return;
    }
    // A version that is not there any more: the folder of today, when a tab is opened again.
    NSString *instead = [place.space respondsToSelector:@selector(instead:)] ? [place.space instead:place.path] : nil;
    if (instead && (!_all || [place isSameAs:self.place])) { [self load:[MGPlace path:instead] record:NO select:nil keep:NO]; return; }
    if (!_all) [self show:@[[MGItem parentItemForDirectory:place.path remote:place.space != nil]] select:nil keep:NO];
    [self showStatus];
    [self placeChanged];
    [_owner panel:self failed:error];
}

- (void)placeChanged {
    MGTab *tab = _tabs[_selectedTab];
    _back.enabled = tab.back.count > 0;
    _forward.enabled = tab.forward.count > 0;
    [self showCrumbs];
    [self showBookmark];
    [self showTabs];
    [self showFreeSpace];
    [self measureNewFolders];
    _strip.needsDisplay = YES;
    [_owner panelChangedFolder:self];
}

- (void)measureNewFolders { if (!_folded && [NSUserDefaults.standardUserDefaults boolForKey:@"autoSizes"]) [self measureFolders:NO]; }

/// Asked in the background: a sleeping or distant disk may take its time to answer.
- (void)showFreeSpace {
    MGPlace *place = self.place;
    id<MGSpace> space = place.space;
    if (place.found || (space && ![space respondsToSelector:@selector(freeAt:)])) { _free.stringValue = !place.found && [space respondsToSelector:@selector(note)] && space.note ? space.note : @""; _free.toolTip = nil; return; }
    NSString *path = place.path;
    // On the disk of this Mac there is always another number than in the account.
    MGCloud *cloud = space ? nil : [MGClouds.shared cloudOf:path];
    __block NSString *free, *shorter;
    __weak MGPanel *me = self;
    MGBackground(^{
        int64_t room = 0;
        if (space) {
            room = [space freeAt:path];
            free = shorter = room < 0 ? @"" : MGFormatSpace(room, 0);
            return;
        }
        if (cloud) return;
        [MGDirectory spaceAt:path free:&room];
        shorter = MGFormatSpace(room, 0);
        free = [MGDirectory freeSpaceText:path];
    }, ^{
        MGPanel *panel = me;
        if (!panel || panel.place.found || ![panel.path isEqualToString:path]) return;
        NSString *text = cloud ? cloud.free >= 0 ? [NSString stringWithFormat:L(@"%@ free in the account"), MGFormatSpace(cloud.free, 0)] : @"" : free.length ? [NSString stringWithFormat:L(@"Free %@"), shorter] : @"";
        if (![panel->_free.stringValue isEqualToString:text]) panel->_free.stringValue = text;
        panel->_free.toolTip = free;
    });
}

- (void)cloudsChanged { [self showCrumbs]; [self showFreeSpace]; }

- (NSView *)pathBar { return _crumbs; }

/// What the path is called outside of this program; nil when the path itself is the best there is.
static NSString *AddressOf(MGPlace *place) { return place.server ? [place.server addressOf:place.path] : [MGArchiveSpace at:place.path] ? [MGArchiveSpace plain:place.path] : nil; }

- (void)showCrumbs {
    MGPlace *place = self.place;
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSString *> *symbols = [NSMutableDictionary dictionary];
    NSMutableIndexSet *files = [NSMutableIndexSet indexSet];
    _way = nil;
    MGCloud *cloud = nil;
    if (place.found) { [titles addObject:place.title]; symbols[@0] = place.changes ? @"arrow.triangle.branch" : @"magnifyingglass"; }
    else {
        NSString *home = NSHomeDirectory(), *root;
        cloud = [MGClouds.shared cloudOf:place.path root:&root];
        NSArray<NSString *> *way = WayTo(place.path);
        NSUInteger start = cloud ? [way indexOfObject:root] : 0;
        if (start == NSNotFound) { start = 0; cloud = nil; }
        for (NSString *path in _way = [way subarrayWithRange:NSMakeRange(start, way.count - start)]) {
            id<MGSpace> space = [MGSpaces of:path];
            if ([path isEqualToString:home]) symbols[@(titles.count)] = @"house";
            else if ([MGArchiveSpace at:path]) { if ([space.key isEqualToString:path]) [files addIndex:titles.count]; }
            else if (!titles.count) symbols[@0] = space.symbol;   // the button before the path shows the disk
            [titles addObject:cloud && !titles.count ? cloud.title : space ? [space titleOf:path] : path.length > 1 ? path.lastPathComponent : MGDisplayName(path)];
        }
        if (place.flat) { symbols[@(titles.count)] = @"list.bullet.indent"; [titles addObject:L(@"All files inside")]; }
    }
    _disk.image = MGSymbol(cloud ? @"cloud" : @"internaldrive", _disk.toolTip);
    _crumbs.titles = titles;
    _crumbs.symbols = symbols;
    _crumbs.files = files;
    [self showPill];
    [_crumbs update];
    _crumbs.toolTip = _crumbs.accessibilityLabel = place.space ? [titles componentsJoinedByString:@" / "] : place.path;
    if (AddressOf(place)) _crumbs.toolTip = AddressOf(place);
}

/// Every folder on the way to a path. An archive in a folder is one of them.
static NSArray<NSString *> *WayTo(NSString *path) {
    NSMutableArray<NSString *> *way = [NSMutableArray array];
    MGArchiveSpace *archive = [MGArchiveSpace at:path];
    if (archive) [way addObjectsFromArray:WayTo(archive.path.stringByDeletingLastPathComponent)];
    NSString *at = @"";
    for (NSString *part in path.pathComponents) [way addObject:at = [at stringByAppendingPathComponent:part]];
    return way;
}

- (void)crumbClicked:(NSUInteger)index {
    if (index + 1 == _way.count && self.place.flat) { [self toggleFlat]; [self focusList]; return; }
    if (index + 1 >= _way.count) return;
    NSString *next = _way[index + 1];
    [self goTo:[MGPlace path:_way[index]] select:[MGSpaces of:next] ? MGDisplayName(next) : next.lastPathComponent];
    [self focusList];
}

- (void)editPath {
    _pathField.stringValue = AddressOf(self.place) ?: self.path;
    _crumbs.hidden = YES;
    _pathField.hidden = NO;
    if (!_completer) {
        __weak MGPanel *me = self;
        _completer = [[MGCompleter alloc] initWithField:_pathField];
        _completer.base = ^{ return me.path; };
    }
    _completer.waits = YES;
    [self.window makeFirstResponder:_pathField];
}

- (void)endPathEditing {
    [_completer close];
    _pathField.hidden = YES;
    _crumbs.hidden = NO;
}

- (void)pathEntered:(id)sender {
    if (_pathField.hidden) return;
    NSString *text = [_pathField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    [self endPathEditing];
    [self focusList];
    if (!text.length) return;
    // An address of a server works in every panel. On a server a path is one of the server.
    NSString *path = [MGCompleter pathOf:text from:self.path];
    if (path) [self find:path];
}

- (void)find:(NSString *)path {
    if ([MGSpaces of:path]) { [self goTo:[MGPlace path:[MGArchiveSpace fromPlain:path] ?: path] select:nil]; return; }
    NSUInteger ticket = ++_generation;
    __block MGItem *file;
    __block NSString *inside;
    MGBackground(^{
        file = [MGItem itemAtPath:path];
        if (file ? !file->isFolder && [MGArchive isArchiveName:file->name] : YES) inside = [MGArchiveSpace fromPlain:path];
    }, ^{
        if (self->_generation != ticket) return;
        if (file && !file->isFolder && !inside) [self goTo:[MGPlace path:file->directory] select:file->name];
        else [self goTo:[MGPlace path:inside ?: path] select:nil];
    });
}

#pragma mark Tabs

- (NSInteger)tabCount { return _tabs.count; }

- (void)saveState {
    NSMutableArray *states = [NSMutableArray array];
    NSArray<NSString *> *paths = self.tabPaths;
    for (NSUInteger i = 0; i < _tabs.count; i++) {
        MGTab *t = _tabs[i];
        NSMutableDictionary *state = [@{ @"path": paths[i] } mutableCopy];
        if (t.sorted) { state[@"sort"] = @(t.sortKey); state[@"ascending"] = @(t.ascending); }
        MGItem *here = (NSInteger)i == _selectedTab && !self.place.server && !self.place.found ? self.cursor : nil;
        if (here && !here->isParent) state[@"file"] = here->name;
        [states addObject:state];
    }
    [NSUserDefaults.standardUserDefaults setObject:states forKey:[_key stringByAppendingString:@"State"]];
}

+ (NSString *)savedFileFor:(NSString *)path key:(NSString *)key {
    for (NSDictionary *state in [NSUserDefaults.standardUserDefaults arrayForKey:[key stringByAppendingString:@"State"]])
        if ([path isEqual:state[@"path"]] && state[@"file"]) return state[@"file"];
    return nil;
}

- (NSArray<MGPlace *> *)tabPlaces { return [_tabs valueForKey:@"place"]; }
- (NSArray<NSString *> *)tabPaths {
    NSMutableArray *paths = [NSMutableArray array];
    for (MGTab *t in _tabs) [paths addObject:[MGServerSpace at:[MGArchiveSpace onDisk:t.place.path]] ? NSHomeDirectory() : t.place.path];
    return paths;
}

/// Made for the first phone that is shown, not for everyone who never connects one.
- (void)showChips:(BOOL)shown {
    _chipRow.hidden = !shown;
    if (!shown || _chipRow) return;
    NSMutableArray<NSView *> *chips = [NSMutableArray array];
    for (NSString *title in @[L(@"Photos"), L(@"Videos"), L(@"Over 1 GB"), L(@"Without a copy")]) {
        NSButton *chip = [NSButton buttonWithTitle:title target:self action:@selector(chipChanged:)];
        chip.buttonType = NSButtonTypePushOnPushOff;
        chip.bezelStyle = NSBezelStyleAccessoryBar;
        chip.controlSize = NSControlSizeSmall;
        chip.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
        chip.refusesFirstResponder = YES;
        [chips addObject:chip];
    }
    _chips = chips.copy;
    [chips addObject:MGSpacer()];
    _chipRow = MGRow(chips);
    _chipRow.spacing = 6;
    NSStackView *all = (NSStackView *)_tabBar.superview;
    [all insertArrangedSubview:_chipRow atIndex:[all.arrangedSubviews indexOfObject:_tabBar] + 1];
    [_chipRow.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-16].active = YES;
}

- (void)showTabs {
    _tabBar.hidden = _tabs.count < 2;
    if (_tabBar.hidden) return;
    _tabBar.paths = [_tabs valueForKeyPath:@"place.path"];
    _tabBar.titles = [_tabs valueForKeyPath:@"place.title"];
    _tabBar.selected = _selectedTab;
}

- (void)selectTab:(NSInteger)index {
    _selectedTab = index;
    [self showTabs];
    [self load:_tabs[index].place record:NO select:_tabs[index].place.cursor keep:NO];
}

- (void)nextTab:(NSInteger)step { if (_tabs.count > 1) [self selectTab:(_selectedTab + step + _tabs.count) % _tabs.count]; }

- (void)newTab:(NSString *)path {
    MGTab *tab = [MGTab new];
    MGPlace *here = self.place;
    tab.place = path || here.found ? [MGPlace path:path ?: NSHomeDirectory()] : here;
    [_tabs insertObject:tab atIndex:_selectedTab + 1];
    [self selectTab:_selectedTab + 1];
    [self focusList];
}

- (void)closeTab { [self closeTab:_selectedTab]; }

- (void)closeTab:(NSInteger)index {
    enum { Remembered = 20 };
    if (_tabs.count < 2 || index < 0 || index >= (NSInteger)_tabs.count) return;
    MGTab *tab = _tabs[index];
    tab.position = index;
    [_closedTabs addObject:tab];
    if (_closedTabs.count > Remembered) [_closedTabs removeObjectAtIndex:0];
    [_tabs removeObjectAtIndex:index];
    if (index != _selectedTab) { if (index < _selectedTab) _selectedTab--; [self showTabs]; return; }
    [self selectTab:MIN(_selectedTab, (NSInteger)_tabs.count - 1)];
}

- (void)closeTabsExcept:(NSInteger)index {
    MGTab *kept = _tabs[index], *open = _tabs[_selectedTab];
    for (MGTab *t in [_tabs copy]) if (t != kept && t != open) [self closeTab:[_tabs indexOfObjectIdenticalTo:t]];
    if (open != kept) [self closeTab:[_tabs indexOfObjectIdenticalTo:open]];   // last, so that only one folder is read
}

- (BOOL)canReopenTab { return _closedTabs.count > 0; }
- (void)reopenTab {
    MGTab *tab = _closedTabs.lastObject;
    if (!tab) return;
    [_closedTabs removeLastObject];
    NSInteger index = MIN(tab.position, (NSInteger)_tabs.count);
    [_tabs insertObject:tab atIndex:index];
    [self selectTab:index];
    [self focusList];
}

- (NSMenu *)menuForTab:(NSInteger)index {
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    __weak MGPanel *me = self;
    void (^add)(NSString *, NSString *, BOOL, MGBlock) = ^(NSString *title, NSString *symbol, BOOL enabled, MGBlock run) {
        NSMenuItem *item = [menu addItemWithTitle:title action:@selector(runItem:) keyEquivalent:@""];
        item.target = me;
        item.image = MGSymbol(symbol, nil);
        item.enabled = enabled;
        item.representedObject = run;
    };
    add(L(@"Close Tab"), @"xmark", YES, ^{ [me closeTab:index]; });
    add(L(@"Close Other Tabs"), @"xmark.square", YES, ^{ [me closeTabsExcept:index]; });
    [menu addItem:NSMenuItem.separatorItem];
    add(L(@"Reopen Closed Tab"), @"arrow.uturn.backward.square", self.canReopenTab, ^{ [me reopenTab]; });
    return menu;
}
- (void)runItem:(NSMenuItem *)item { ((MGBlock)item.representedObject)(); }

#pragma mark List

- (BOOL)seesRow:(NSInteger)row {
    return row >= 0 && row < _table.numberOfRows && NSIntersectsRect([_table rectOfRow:row], _table.visibleRect);
}

- (NSView *)markAt:(NSRect *)rect {
    NSInteger row = _table.selectedRow;
    NSRect seen = _table.visibleRect;
    *rect = [self seesRow:row] ? NSIntersectionRect([_table rectOfRow:row], seen) : NSMakeRect(NSMidX(seen), NSMidY(seen), 1, 1);
    return _table;
}

/// The first of the files after `row`, or else the last one before it, that is still in the list.
- (NSUInteger)neighbourOf:(NSInteger)row among:(NSArray<MGItem *> *)old {
    if (row < 0 || row >= (NSInteger)old.count) return 0;
    NSMutableDictionary<NSString *, NSNumber *> *left = [NSMutableDictionary dictionaryWithCapacity:_items.count];
    [_items enumerateObjectsUsingBlock:^(MGItem *it, NSUInteger i, BOOL *stop) { left[[self key:it]] = @(i); }];
    for (NSInteger i = row; i < (NSInteger)old.count; i++) { NSNumber *found = left[[self key:old[i]]]; if (found) return found.unsignedIntegerValue; }
    for (NSInteger i = row - 1; i >= 0; i--) { NSNumber *found = left[[self key:old[i]]]; if (found) return found.unsignedIntegerValue; }
    return 0;
}

/// What tells the files of this list apart. In one folder the name does, and it need not be put together first.
- (NSString *)key:(MGItem *)it { return self.place.isSpread ? it.path : it->name; }

/// `keep` preserves the selection, the marks and the scroll position of the same folder.
- (void)show:(NSArray<MGItem *> *)items select:(NSString *)name keep:(BOOL)keep {
    NSMutableSet *selected = [NSMutableSet set], *marked = [NSMutableSet set];
    NSMutableDictionary<NSString *, NSNumber *> *compared = [NSMutableDictionary dictionary];
    NSInteger oldRow = _table.selectedRow;
    NSArray<MGItem *> *before = _items;
    MGPlace *place = self.place;
    BOOL paths = place.isSpread;
    NSString *(^key)(MGItem *) = ^(MGItem *it) { return paths ? it.path : it->name; };
    BOOL seen = [self seesRow:oldRow];
    NSSet<NSString *> *wanted = keep ? _wanted : nil;
    _wanted = nil;
    if (keep) {
        for (MGItem *it in [self itemsAt:_table.selectedRowIndexes]) [selected addObject:key(it)];
        if (items != _all) for (MGItem *it in _all) {
            if (it->marked) [marked addObject:key(it)];
            if (it->compare) compared[key(it)] = @(it->compare);
        }
    }
    NSPoint origin = _table.enclosingScrollView.contentView.bounds.origin;
    [self noteArrivals:items since:keep ? _all : nil];
    _all = items;
    if (marked.count || compared.count)
        for (MGItem *it in items) {
            it->marked = [marked containsObject:key(it)];
            it->compare = compared[key(it)].unsignedCharValue;
        }
    [self putSigns];
    [self putWeb];
    _showing = YES;
    [self applyFilter];
    [_table reloadData];
    [self followCloudIn:3];

    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    if (wanted) [_items enumerateObjectsUsingBlock:^(MGItem *it, NSUInteger i, BOOL *stop) { if (!it->isParent && [wanted containsObject:it.path]) [rows addIndex:i]; }];
    NSUInteger arrival = rows.firstIndex;
    if (arrival != NSNotFound && !self.active) [rows removeAllIndexes];
    NSSet *names = name ? Forms(name) : nil;
    if (!rows.count && (name || selected.count))
        [_items enumerateObjectsUsingBlock:^(MGItem *it, NSUInteger i, BOOL *stop) {
            if (name ? [names containsObject:it->name] : [selected containsObject:key(it)]) [rows addIndex:i];
        }];
    // After deleting or moving, the next file that is left.
    if (!rows.count && _items.count && !(keep && oldRow < 0)) [rows addIndex:keep ? [self neighbourOf:oldRow among:before] : 0];
    [_table selectRowIndexes:rows byExtendingSelection:NO];
    if (keep && !name) {
        [_table scrollPoint:origin];
        // The view follows the cursor, unless the user has scrolled away from it.
        if (arrival != NSNotFound) [_table scrollRowToVisible:arrival];
        else if (seen && rows.count) [self showCursor];
    } else [_table scrollRowToVisible:rows.firstIndex == NSNotFound ? 0 : rows.firstIndex];
    _showing = NO;
    [self showSortArrow];
    [self showStatus];
    [_owner panelListed:self];
    [_owner panelChangedSelection:self];
}

- (void)showCursor { if (_table.selectedRow >= 0) [_table scrollRowToVisible:_table.selectedRowIndexes.firstIndex]; }

/// Remembers which files are new in the folder on screen; their rows light up. Not when a lot changed at once.
- (void)noteArrivals:(NSArray<MGItem *> *)items since:(NSArray<MGItem *> *)old {
    enum { Most = 300, LargestList = 5000 };
    if (!old || old == items || items.count > LargestList) { if (!old) _arrived = nil; return; }
    NSMutableSet<NSString *> *known = [NSMutableSet setWithCapacity:old.count];
    for (MGItem *it in old) [known addObject:[self key:it]];
    NSMutableArray<NSString *> *fresh = [NSMutableArray array];
    for (MGItem *it in items) if (![known containsObject:[self key:it]]) [fresh addObject:it.path];
    if (!fresh.count || fresh.count > Most) return;
    _arrived = _arrived ?: [NSMutableDictionary dictionary];
    for (NSString *path in fresh) _arrived[path] = @(CFAbsoluteTimeGetCurrent());
}

- (NSString *)filter { return _filter.stringValue; }

- (void)setFilter:(NSString *)filter {
    _filter.stringValue = filter;
    [self showFilterField:NO];
    if (filter.length) [self filterChanged];
    else [self clearFilter];
}

/// All files again, with the cursor on the file that was found.
- (void)clearFilter {
    _filter.stringValue = @"";
    for (NSButton *chip in _chips) chip.state = NSControlStateValueOff;
    [self show:_all select:nil keep:YES];
    if (_table.selectedRow < 0 && _items.count) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [self showCursor];
}

- (BOOL)isFiltered {
    for (NSButton *chip in _chips) if (chip.state) return YES;
    return _filter.stringValue.length > 0;
}
- (BOOL)stopFiltering { if (!self.isFiltered) return NO; [self setFilter:@""]; return YES; }
- (BOOL)leaveFlat { if (!self.place.flat) return NO; [self toggleFlat]; return YES; }
- (void)chipChanged:(id)sender { [self filterChanged]; [self focusList]; }

- (void)filterChanged {
    _showing = YES;
    [self applyFilter];
    [_table reloadData];
    // The first match. Without one nothing is selected, so that Return does not leave the folder.
    NSUInteger first = _items.count && _items[0]->isParent ? 1 : 0;
    if (first < _items.count) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:first] byExtendingSelection:NO];
    else [_table deselectAll:nil];
    [_table scrollRowToVisible:0];
    _showing = NO;
    [self showStatus];
    [_owner panelChangedSelection:self];
}

- (void)applyFilter {
    [self filterItems];
    [self countItems];
}

- (void)countItems {
    _folders = _files = 0;
    _total = 0;
    for (MGItem *it in _items) {
        if (it->isParent) continue;
        if (it->isFolder) _folders++; else _files++;
        _total += it->size;
    }
}

- (void)filterItems {
    NSString *pattern = [_filter.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!self.isFiltered) { _items = _all; return; }
    // Photos and films together are the same as neither of them.
    BOOL photos = _chips[0].state, films = _chips[1].state, large = _chips[2].state, uncopied = _chips[3].state;
    BOOL special = [pattern rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?<>;!\""]].length > 0;
    MGPattern *rules = special ? [MGPattern of:pattern part:YES] : nil;
    NS_VALID_UNTIL_END_OF_SCOPE NSData *key = [MGItem searchKey:pattern];
    const void *bytes = key.bytes;
    NSUInteger length = key.length;
    // On all cores: with 100 000 files the list still follows every letter.
    _items = [MGDirectory filter:_all by:^BOOL(MGItem *it) {
        if (it->isParent) return YES;
        if ((photos != films && it->kind != (photos ? MGKindImage : MGKindVideo)) || (large && it->size <= 1 << 30) || (uncopied && it->copied)) return NO;
        return !length || (special ? [rules fits:it] : [it nameContains:bytes length:length]);
    }];
}

- (NSArray<MGItem *> *)itemsAt:(NSIndexSet *)rows {
    return [_items objectsAtIndexes:[rows indexesPassingTest:^BOOL(NSUInteger i, BOOL *stop) { return i < self->_items.count; }]];
}

- (NSArray<MGItem *> *)allItems { return _all; }

- (MGItem *)cursor {
    NSInteger row = _table.selectedRow;
    return row >= 0 && row < (NSInteger)_items.count ? _items[row] : nil;
}

- (void)point:(NSString *)path {
    NSString *name = path.lastPathComponent;
    NSUInteger row = [_items indexOfObjectPassingTest:^BOOL(MGItem *it, NSUInteger i, BOOL *stop) { return [it->name isEqualToString:name] && [it.path isEqualToString:path]; }];
    if (row == NSNotFound) return;
    if (_table.selectedRowIndexes.count < 2) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [_table scrollRowToVisible:row];
}

- (NSArray<MGItem *> *)targets {
    NSMutableArray *result = [NSMutableArray array];
    BOOL marks = NO;
    for (MGItem *it in _items) marks |= it->marked;
    NSIndexSet *rows = _table.selectedRowIndexes;
    if (!marks) {
        for (MGItem *it in [self itemsAt:rows]) if (!it->isParent) [result addObject:it];
        return result;
    }
    [_items enumerateObjectsUsingBlock:^(MGItem *it, NSUInteger i, BOOL *stop) {
        // With marks, a single selected row is only the cursor.
        if (!it->isParent && (it->marked || (rows.count > 1 && [rows containsIndex:i]))) [result addObject:it];
    }];
    return result;
}

- (NSArray<NSString *> *)targetPaths { return [self.targets valueForKey:@"path"]; }

- (void)showStatus {
    if (_going.server) return;   // it says that the server is being asked
    if (_lost) { _status.stringValue = _lost.localizedDescription; return; }
    NSUInteger folders = _folders, files = _files;
    int64_t total = _total, chosen = 0;
    NSArray<MGItem *> *targets = self.targets;
    for (MGItem *it in targets) chosen += it->size;
    NSString *text = [NSString stringWithFormat:L(@"Folders: %lu, files: %lu · %@"), folders, files, MGFormatBytes(total)];
    if (targets.count > 1) text = [NSString stringWithFormat:L(@"Selected %lu (%@) · %@"), targets.count, MGFormatBytes(chosen), text];
    NSString *git = self.gitText;
    if (git) text = [NSString stringWithFormat:@"%@ · %@", text, git];
    NSString *web = self.webText;
    if (web) text = [NSString stringWithFormat:@"%@ · %@", text, web];
    if (self.isFiltered) text = [NSString stringWithFormat:L(@"Shown: %lu, Esc clears the filter · %@"), folders + files, text];
    _status.stringValue = text;
    BOOL filtered = self.isFiltered;
    _hint.hidden = folders + files > 0;
    id<MGSpace> space = _hint.hidden ? nil : self.place.space;
    _make.hidden = !self.place.make || !self.place.missing;
    if (self.place.missing) { [_hint symbol:@"questionmark.folder" text:self.place.missing]; _status.stringValue = @""; }
    else if (space.waits) { [_hint symbol:space.symbol text:space.waits]; _status.stringValue = @""; }
    else if (!_hint.hidden) [_hint symbol:filtered ? @"line.3.horizontal.decrease.circle" : @"folder" text:filtered ? L(@"Nothing matches the filter") : L(@"This folder is empty")];
}

- (void)sortBy:(MGSortKey)key {
    if (key == _sortKey) _ascending = !_ascending;
    else { _sortKey = key; _ascending = key != MGSortModified && key != MGSortSize; }
    MGTab *tab = _tabs[_selectedTab];
    tab.sorted = YES;
    tab.sortKey = _sortKey;
    tab.ascending = _ascending;
    // A list that is still being read comes in the old order: it is asked for again in the new one.
    if (_going) { [self showSortArrow]; [self load:_going record:!_goingBack select:_goingTo keep:NO]; return; }
    if (_loading) [self reload];
    enum { AtOnce = 20000 };
    NSMutableArray *sorted = [_all mutableCopy];
    BOOL folders = [NSUserDefaults.standardUserDefaults boolForKey:@"foldersFirst"], up = _ascending;
    void (^show)(void) = ^{ [self show:sorted select:nil keep:YES]; [self showCursor]; };
    if (sorted.count <= AtOnce) { [MGDirectory sort:sorted by:key ascending:up foldersFirst:folders]; show(); return; }
    [self showSortArrow];
    NSArray *all = _all;
    MGBackground(^{ [MGDirectory sort:sorted by:key ascending:up foldersFirst:folders]; }, ^{ if (self->_all == all && self->_sortKey == key && self->_ascending == up) show(); });
}

- (void)showSortArrow {
    NSImageSymbolConfiguration *look = [[NSImageSymbolConfiguration configurationWithPointSize:8 weight:NSFontWeightBold]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:MGTheme.current.accent]];
    for (NSTableColumn *c in _table.tableColumns) {
        BOOL on = columnSort[c.identifier.integerValue] == _sortKey;
        Embolden(c, on);
        [_table setIndicatorImage:on ? [MGSymbol(_ascending ? @"chevron.up" : @"chevron.down", nil) imageWithSymbolConfiguration:look] : nil inTableColumn:c];
    }
    _table.headerView.needsDisplay = YES;
}

- (void)selectMatching:(BOOL (^)(MGItem *))test {
    [self noteSelection];
    [self clearMarks];
    NSIndexSet *rows = [_items indexesOfObjectsPassingTest:^BOOL(MGItem *it, NSUInteger i, BOOL *stop) { return !it->isParent && test(it); }];
    [_table selectRowIndexes:rows byExtendingSelection:NO];
    [self redraw];
}

- (void)markWhere:(BOOL (^)(MGItem *))test {
    [self noteSelection];
    [self mark:test];
}
- (void)mark:(BOOL (^)(MGItem *))test {
    for (MGItem *it in _items) it->marked = !it->isParent && test(it);
    if (_table.selectedRowIndexes.count > 1) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:_table.selectedRow] byExtendingSelection:NO];
    [self redraw];
    [_owner panelChangedSelection:self];
}

- (void)markCursor {
    NSInteger row = _table.selectedRow;
    MGItem *it = self.cursor;
    if (!it) return;
    if (!it->isParent) it->marked = !it->marked;
    [_table moveTo:row + 1 extend:NO];
    [self redraw];
}

/// Space of Total Commander: the cursor stays, and a folder tells how large it is.
- (void)markHere {
    MGItem *it = self.cursor;
    if (!it || it->isParent) return;
    it->marked = !it->marked;
    if (it->marked && it->isFolder && !it->sizeKnown && !(it->attributes & MGAttrLink)) [self measure:@[it] now:YES];
    [self redraw];
}

- (void)clearMarks { for (MGItem *it in _all) it->marked = NO; }
- (void)plainClick { [self noteSelection]; [self clearMarks]; [self redraw]; }

- (void)noteSelection {
    enum { Most = 20 };
    NSArray<MGItem *> *targets = self.targets;
    if (!targets.count || (targets.count == 1 && !targets[0]->marked)) return;
    NSMutableSet *names = [NSMutableSet setWithCapacity:targets.count];
    for (MGItem *it in targets) [names addObject:[self key:it]];
    NSMutableArray *all = _tabs[_selectedTab].chosen;
    if ([all.lastObject isEqual:names]) return;
    [all addObject:names];
    if (all.count > Most) [all removeObjectAtIndex:0];
}

- (NSUInteger)restoreSelection:(NSUInteger *)lost {
    NSMutableArray<NSSet<NSString *> *> *all = _tabs[_selectedTab].chosen;
    NSMutableSet *now = [NSMutableSet set];
    for (MGItem *it in self.targets) [now addObject:[self key:it]];
    while (all.lastObject && [all.lastObject isEqual:now]) [all removeLastObject];
    NSSet *names = all.lastObject;
    if (!names) return 0;
    [all removeLastObject];
    __block NSUInteger found = 0;
    [self mark:^BOOL(MGItem *it) { BOOL is = [names containsObject:[self key:it]]; found += is; return is; }];
    *lost = names.count - found;
    return found;
}
- (void)focusList { if (_folded) [_owner panel:self wantsFold:NO]; [self.window makeFirstResponder:_table]; }
- (void)focusFilter { if (_folded) [_owner panel:self wantsFold:NO]; [self showFilterField:YES]; [self.window makeFirstResponder:_filter]; }
- (void)tableGotFocus { [_owner panelBecameActive:self]; }

- (void)openItem:(MGItem *)it {
    if (!it) return;
    if (it->isParent) { [self up]; return; }
    if (it->isFolder && !it->isPackage) {
        [self goTo:[MGPlace path:it.path] select:nil];
    } else [_owner panel:self open:it];
}

- (void)openCursor { [self openItem:self.cursor]; }
- (void)doubleClicked:(id)sender { if (_table.clickedRow >= 0) [self openItem:_items[_table.clickedRow]]; }

- (NSMenu *)menuForRow:(NSInteger)row {
    if (row >= 0 && ![_table isRowSelected:row] && !_items[row]->marked) {
        [self clearMarks];
        [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    }
    return [_owner contextMenuForPanel:self];
}

#pragma mark Git

/// The list is on screen before Git is asked anything. Its signs come later, and what is known from before comes at once.
- (void)useLook:(MGGitLook *)look {
    _look = look;
    _repo = [MGGitRepo with:look];
    // Another folder of a repository that is already known.
    if (_repo.status && ![_repo ignoredIn:look.folder]) dispatch_async(dispatch_get_main_queue(), ^{ [self askIgnored]; });
}

- (NSString *)folderInRepository { return _look.folder; }
- (void)pillClicked { [_owner panel:self showsCardAt:_pill]; }
- (void)refreshGit { if (_repo) [_repo refresh:_look.folder]; }

- (void)showPill {
    MGArchive *archive = self.place.found ? nil : [MGArchiveSpace at:self.path].archive;
    BOOL web = _keeper && self.place.server;
    if (web) [_webPill show:_keeper];
    else if (archive) [_pill showArchive:archive];
    else [_pill show:_repo];
    _crumbs.pill = web ? _webPill : _pill;
}

#pragma mark Website

- (void)useWeb:(MGPlace *)place {
    NSString *inside;
    MGWeb *web = place.found || (place.space && !place.server) ? nil : [MGWeb at:place.path relative:&inside];
    _keeper = [MGWebKeeper of:web];
    _inWeb = inside;
    if (!web) return;
    [_keeper refresh];
    // What the server has is asked once, and never with a question for the user.
    if (place.server && web.compared && !_keeper.compared && !_keeper.isComparing) [_keeper compare:NO then:nil];
}
- (NSString *)folderInWebsite { return _keeper ? _inWeb : nil; }

- (void)goMissing:(NSString *)path text:(NSString *)text make:(MGBlock)make {
    MGPlace *place = [MGPlace path:path];
    place.missing = text;
    place.make = make;
    ++_generation;
    _loading = NO;
    if (_watcher) { dispatch_source_cancel(_watcher); _watcher = nil; }
    [self useLook:nil];
    [self useWeb:place];
    [self arrive:place with:@[[MGItem parentItemForDirectory:path remote:place.space != nil]] hidden:NO record:YES select:nil keep:NO];
    [self placeChanged];
}

- (void)webChanged:(NSNotification *)n { if (n.object == _keeper) [self showWeb]; }
/// Nothing tells about a change on a server, so the size and the time are asked for again.
- (void)webSent:(NSNotification *)n { if (n.object == _keeper && self.place.server) [self reloadSoon]; }
- (void)showWeb {
    [self showPill];
    _crumbs.needsLayout = YES;
    BOOL signs = [self putWeb], room = _keeper != nil;
    if (signs || room != _hadWeb) [self redraw]; else [self showStatus];
    _hadWeb = room;
}

/// Writes into the files of the list what waits. YES when something is new.
- (BOOL)putWeb {
    MGPlace *place = self.place;
    MGWeb *web = _keeper.web;
    BOOL changed = NO, look = web && (_webItems != _all || _webSkips != web.skipped), outside = look && _inWeb.length && [web skipsAnywhere:_inWeb];
    if (look) _leftOut = 0;
    NSString *top = place.path, *folder = nil, *base = nil;
    for (MGItem *it in _all) {
        if (it->isParent) continue;
        uint8_t sign = 0;
        BOOL skipped = web && !look && it->skipped;
        if (web) {
            if (folder != it->directory) {
                folder = it->directory;
                NSString *below = [folder isEqualToString:top] ? @"" : folder.length > top.length ? [folder substringFromIndex:top.length + ![top hasSuffix:@"/"]] : @"";
                base = !below.length ? _inWeb : [_inWeb stringByAppendingPathComponent:below];
            }
            NSString *path = base.length ? [NSString stringWithFormat:@"%@/%@", base, it->name] : it->name, *s = [_keeper signOf:path];
            sign = !s ? 0 : [s isEqualToString:@"↑"] ? '^' : [s isEqualToString:@"↓"] ? 'v' : '!';
            if (look) { skipped = outside || (place.flat ? [web skipsAnywhere:path] : [web skips:path]); _leftOut += skipped; }
        }
        if (it->web == sign && it->skipped == skipped) continue;
        it->web = sign;
        it->skipped = skipped;
        changed = YES;
    }
    _webItems = web ? _all : nil;
    _webSkips = web.skipped;
    return changed;
}

- (NSString *)webText {
    if (!_keeper) return nil;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (self.place.server) {
        MGJob *job = _keeper.job;
        if (_keeper.isComparing) [parts addObject:[NSString stringWithFormat:L(@"Checking the server… files: %@"), MGFormatCount(_keeper.seen)]];
        else if (_keeper.isSending && job.current.length) [parts addObject:[NSString stringWithFormat:L(@"Sending %@…"), job.current]];
        else if (_keeper.lastSent) [parts addObject:[NSString stringWithFormat:L(@"Sent: %@, %@"), _keeper.lastSent.lastPathComponent, [NSDateFormatter localizedStringFromDate:_keeper.lastTime dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle]]];
        if (_keeper.down) [parts addObject:[NSString stringWithFormat:L(@"Newer on the server: %@"), MGFormatCount(_keeper.down)]];
    } else {
        if (_keeper.up) [parts addObject:[NSString stringWithFormat:L(@"To send: %@"), MGFormatCount(_keeper.up)]];
        if (_leftOut) [parts addObject:[NSString stringWithFormat:L(@"Left out: %@"), MGFormatCount(_leftOut)]];
    }
    return parts.count ? [parts componentsJoinedByString:@" · "] : nil;
}

- (NSString *)gitText {
    MGGitStatus *status = _repo.status;
    if (!status) return nil;
    if (status.isPartial) return L(@"Git: large repository");
    if (status.changes.count) return [NSString stringWithFormat:L(@"Changed in Git: %lu"), (unsigned long)status.changes.count];
    return _repo.look.address.kind == MGGitServerNone ? L(@"Git: only on this Mac") : nil;
}

- (void)gitChanged:(NSNotification *)n {
    if (n.object != _repo) return;
    if (!_repo.look) { [self reload]; return; }   // the repository is gone, or another one is in its place
    [self showGit];
    [self askIgnored];
}

- (void)askIgnored {
    MGPlace *place = self.place;
    if (!_repo.status || place.found || place.flat || _going || ![NSUserDefaults.standardUserDefaults boolForKey:@"gitDim"]) return;
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:_all.count];
    for (MGItem *it in _all) if (!it->isParent) [names addObject:it->name];
    MGGitRepo *repo = _repo;
    __weak MGPanel *me = self;
    [repo ignoredIn:_look.folder names:names then:^{
        MGPanel *panel = me;
        if (panel && panel->_repo == repo && [panel putSigns]) [panel redraw];
    }];
}

/// Draws again only what is different.
- (void)showGit {
    [self showPill];
    _crumbs.needsLayout = YES;
    BOOL signs = [self putSigns], room = _repo != nil;   // for the signs beside the names
    if (signs || room != _hadRoom) [self redraw]; else [self showStatus];
    _hadRoom = room;
    [_owner panelChangedGit:self];
}

/// Writes the signs into the files of the list. YES when one of them is new.
- (BOOL)putSigns {
    enum { AtOnce = 5000 };
    NSArray<MGItem *> *items = _all;
    MGPlace *place = self.place;
    MGGitStatus *status = _repo.status;
    NSString *top = place.path, *inside = _look.folder;
    BOOL plain = !place.found && !place.flat, dims = [NSUserDefaults.standardUserDefaults boolForKey:@"gitDim"];
    NSSet<NSString *> *ignored = plain && dims && _repo ? [_repo ignoredIn:inside] : nil;
    NSUInteger n = items.count;
    uint8_t *signs = calloc(MAX(n, 1u), 1);
    void (^find)(void) = ^{
        enum { Ignored = 0x80 };
        NSString *folder = nil;
        MGGitSigns *known = plain ? [status signsIn:inside] : nil;
        if (plain && known.isEmpty && !ignored.count) return;
        for (NSUInteger i = 0; i < n; i++) {
            MGItem *it = items[i];
            if (it->isParent) continue;
            if (!plain && folder != it->directory && ![folder isEqualToString:it->directory]) {
                folder = it->directory;
                NSString *below = [folder isEqualToString:top] ? @"" : [folder hasPrefix:[top stringByAppendingString:@"/"]] ? [folder substringFromIndex:top.length + 1] : nil;
                known = !below ? nil : [status signsIn:!below.length ? inside : inside.length ? [NSString stringWithFormat:@"%@/%@", inside, below] : below];
            }
            signs[i] = [known signOf:it->name];
            if (ignored.count && !signs[i] && [ignored containsObject:it->name.precomposedStringWithCanonicalMapping]) signs[i] = Ignored;
        }
    };
    BOOL (^put)(void) = ^{
        BOOL changed = NO;
        for (NSUInteger i = 0; i < n; i++) {
            MGItem *it = items[i];
            BOOL pale = signs[i] & 0x80;
            uint8_t sign = pale ? 0 : signs[i];
            if (it->sign == sign && it->ignored == pale) continue;
            it->sign = sign;
            it->ignored = pale;
            changed = YES;
        }
        free(signs);
        return changed;
    };
    if (n <= AtOnce || !_repo) { if (_repo) find(); return put(); }
    __weak MGPanel *me = self;
    MGBackground(find, ^{
        MGPanel *panel = me;
        if (panel && panel->_all == items) { if (put()) [panel redraw]; } else free(signs);
    });
    return NO;
}

#pragma mark Watching and measuring

/// Refreshes the list when another program changes the folder.
/// A short delay turns a burst of changes into one refresh; the reload installs a new watcher.
- (void)reloadSoon {
    __weak MGPanel *me = self;
    NSUInteger ticket = _generation;
    BOOL calm = CFAbsoluteTimeGetCurrent() - _reloaded > 1;   // the first change after a while shows at once
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (calm ? 20 : 250) * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        MGPanel *panel = me;
        if (!panel || panel->_generation != ticket) return;
        panel->_reloaded = CFAbsoluteTimeGetCurrent();
        [panel reload];
    });
}

- (dispatch_source_t)watcherFor:(NSString *)path {
    int fd = open(path.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    dispatch_source_t watcher = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd,
        DISPATCH_VNODE_WRITE | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE, dispatch_get_main_queue());
    __weak MGPanel *me = self;
    dispatch_source_set_event_handler(watcher, ^{ [me reloadSoon]; });
    dispatch_source_set_cancel_handler(watcher, ^{ close(fd); });
    dispatch_resume(watcher);
    return watcher;
}

/// A download changes nothing in the folder that macOS would report, so the rows on screen are looked at while files are in the cloud.
- (void)followCloudIn:(NSTimeInterval)delay {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(followCloud) object:nil];
    for (MGItem *it in _all) if (it->inCloud) { [self performSelector:@selector(followCloud) withObject:nil afterDelay:delay]; return; }
}
- (void)followCloud {
    if (_table.window.occlusionState & NSWindowOcclusionStateVisible) {
        NSRange rows = [_table rowsInRect:_table.visibleRect];
        BOOL changed = NO;
        for (NSUInteger i = rows.location; i < MIN(NSMaxRange(rows), _items.count); i++) {
            MGItem *it = _items[i];
            struct stat st;
            if (!it->inCloud || lstat(it.path.fileSystemRepresentation, &st) || (st.st_flags & SF_DATALESS)) continue;
            it->inCloud = NO;
            changed = YES;
        }
        if (changed) { [self redraw]; [_owner panelChangedSelection:self]; }
    }
    [self followCloudIn:3];
}

- (void)computeSizes { [self measureFolders:YES]; }

- (void)measureFolders:(BOOL)all {
    id<MGSpace> space = self.place.space;
    if (space && (!all || ![space respondsToSelector:@selector(measure:cancelled:)])) return;   // a server is asked only when the user wants it
    NSMutableArray<MGItem *> *folders = [NSMutableArray array];
    for (MGItem *it in _all)
        if (it->isFolder && !it->isParent && !(it->attributes & MGAttrLink) && (all || (!it->sizeKnown && ![MGDirectory holdsGuarded:it.path]))) [folders addObject:it];
    [self measure:folders now:all];
}

/// `now`: somebody waits for it.
- (void)measure:(NSArray<MGItem *> *)folders now:(BOOL)now {
    id<MGSpace> space = self.place.space;
    if (!folders.count || (space && ![space respondsToSelector:@selector(measure:cancelled:)])) return;
    NSUInteger ticket = _generation;
    static NSOperationQueue *queue;
    if (!queue) {
        queue = [NSOperationQueue new];
        queue.maxConcurrentOperationCount = 4;
    }
    queue.qualityOfService = now ? NSQualityOfServiceUserInitiated : NSQualityOfServiceUtility;
    for (MGItem *it in folders) {
        NSString *path = it.path;
        [queue addOperationWithBlock:^{
            BOOL (^stale)(void) = ^BOOL { return self->_generation != ticket; };
            if (stale()) return;
            int64_t size = space ? [space measure:path cancelled:stale] : [MGDirectory measure:path cancelled:stale];
            if (size < 0) return;
            if (!space) [MGDirectory cacheSize:size of:path];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (stale()) return;
                it->size = size;
                it->sizeKnown = YES;
                [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(sizesChanged) object:nil];
                [self performSelector:@selector(sizesChanged) withObject:nil afterDelay:0.1];
            });
        }];
    }
}

- (void)sizesChanged {
    [self countItems];
    [MGDirectory updateSizeRatios:_all];
    if (_sortKey == MGSortSize) { [self show:({ NSMutableArray *a = [_all mutableCopy]; [MGDirectory sort:a by:_sortKey ascending:_ascending foldersFirst:[NSUserDefaults.standardUserDefaults boolForKey:@"foldersFirst"]]; a; }) select:nil keep:YES]; }
    else [self redraw];
}

#pragma mark Table delegate

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _items.count; }

- (NSTableRowView *)tableView:(NSTableView *)t rowViewForRow:(NSInteger)row {
    MGRowView *v = [t makeViewWithIdentifier:@"row" owner:nil];
    if (!v) {
        v = [MGRowView new];
        v.identifier = @"row";
        v.table = t;
    }
    v.item = _items[row];
    if (_arrived.count) {
        NSNumber *when = _arrived[_items[row].path];
        if (when) [v glow:CFAbsoluteTimeGetCurrent() - when.doubleValue];
    }
    return v;
}

/// No cell views: the row draws itself. The method must exist all the same, it is what makes a table use row views.
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row { return nil; }

- (NSString *)tableView:(NSTableView *)t typeSelectStringForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
    return c.identifier.integerValue == ColName ? _items[row]->name : nil;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n { if (_showing) return; [self showStatus]; [_owner panelChangedSelection:self]; }
- (void)tableView:(NSTableView *)t didClickTableColumn:(NSTableColumn *)c { [self sortBy:columnSort[c.identifier.integerValue]]; [self focusList]; }
- (void)tableViewColumnDidResize:(NSNotification *)n { if (_items) [self redraw]; }
- (void)tableViewColumnDidMove:(NSNotification *)n { [self redraw]; }

- (void)controlTextDidChange:(NSNotification *)n {
    if (n.object == _pathField) [_completer typed];
    if (n.object != _filter) return;
    [self filterChanged];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (control == _pathField) {
        if ([_completer command:command]) return YES;
        if (command != @selector(cancelOperation:)) return NO;
        [self endPathEditing];
    } else if (command == @selector(cancelOperation:)) {
        [self clearFilter];
    } else if (command != @selector(insertNewline:) && command != @selector(moveDown:) && command != @selector(insertTab:)) return NO;
    [self focusList];
    return YES;
}

- (void)controlTextDidEndEditing:(NSNotification *)n {
    if (n.object == _pathField) [self endPathEditing];
    else if (n.object == _filter) [self showFilterField:NO];
}

#pragma mark Drag and drop

- (id<NSPasteboardWriting>)tableView:(NSTableView *)t pasteboardWriterForRow:(NSInteger)row {
    MGItem *it = _items[row];
    if (!it->isParent && it->isRemote && [MGSpaces canCopy:it.path]) return [MGServerFile of:it];
    return it->isParent || it->isRemote ? nil : [NSURL fileURLWithPath:it.path isDirectory:it->isFolder];
}

/// The folder under the mouse, or the folder of the panel.
- (NSString *)dropFolder:(NSInteger)row operation:(NSTableViewDropOperation)operation {
    if (operation == NSTableViewDropOn && row >= 0 && row < (NSInteger)_items.count && _items[row]->isFolder && !_items[row]->isPackage) return _items[row].path;
    return self.place.found ? nil : self.path;
}

- (NSDragOperation)tableView:(NSTableView *)t validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation {
    NSString *folder = [self dropFolder:row operation:operation];
    if (!folder || [self.place.space refuses:MGNeedWrite]) return NSDragOperationNone;
    if ([folder isEqualToString:self.path]) [t setDropRow:-1 dropOperation:NSTableViewDropOn];
    if ([[self foldersOf:info] containsObject:folder]) return NSDragOperationNone;
    return MGMovesNow() ? NSDragOperationMove : NSDragOperationCopy;
}

/// Copy unless Shift or Command is held. The mask alone cannot tell: both sides allow everything.
static BOOL MGMovesNow(void) { return (NSEvent.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagCommand)) != 0; }

/// Where the files that are being dragged are now.
- (NSSet<NSString *> *)foldersOf:(id<NSDraggingInfo>)info {
    if (_dragFolders && _drag == info.draggingSequenceNumber) return _dragFolders;   // once for each drag, not for every step of the mouse
    _drag = info.draggingSequenceNumber;
    NSMutableSet *folders = [NSMutableSet set];
    for (NSString *path in MGPathsOn(info.draggingPasteboard)) [folders addObject:path.stringByDeletingLastPathComponent];
    return _dragFolders = folders;
}

/// Files dropped on a tab go to its folder. Phones have to be opened first.
- (NSDragOperation)drop:(id<NSDraggingInfo>)info on:(NSInteger)index done:(BOOL)done {
    MGPlace *place = _tabs[index].place;
    if (place.found || [place.space refuses:MGNeedWrite] || [[self foldersOf:info] containsObject:place.path] || !_dragFolders.count) return NSDragOperationNone;
    BOOL move = MGMovesNow();
    if (done) [_owner panel:self dropped:MGPathsOn(info.draggingPasteboard) to:place.path move:move];
    return move ? NSDragOperationMove : NSDragOperationCopy;
}

- (BOOL)tableView:(NSTableView *)t acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation {
    NSString *folder = [self dropFolder:row operation:operation];
    NSArray *paths = MGPathsOn(info.draggingPasteboard);
    if (!folder || !paths.count) return NO;
    [_owner panel:self dropped:paths to:folder move:MGMovesNow()];
    return YES;
}
@end
