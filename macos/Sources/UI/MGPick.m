#import "MGPick.h"
#import "MGArchiveSpace.h"
#import "MGArchiveWork.h"
#import "MGDirectory.h"
#import "MGLocalization.h"
#import "MGServerSpace.h"
#import <objc/runtime.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#pragma mark Patterns

static NSString *const Patterns = @"patterns";
enum { MostPatterns = 10, MostPrograms = 9, MostTypes = 5 };

@interface MGPatternField : NSComboBox <NSComboBoxDelegate>
@property (copy) MGBlock changed;
@end
@implementation MGPatternField
- (void)controlTextDidChange:(NSNotification *)n { self.changed(); }
- (void)comboBoxSelectionDidChange:(NSNotification *)n {
    // The field itself hears of it only later.
    self.stringValue = self.objectValueOfSelectedItem;
    self.changed();
}
@end

NSComboBox *MGPatternBox(NSString *value, CGFloat width, MGBlock changed) {
    MGPatternField *box = [MGPatternField new];
    box.changed = changed;
    box.delegate = box;
    box.stringValue = value;
    [box addItemsWithObjectValues:[NSUserDefaults.standardUserDefaults stringArrayForKey:Patterns] ?: @[]];
    box.numberOfVisibleItems = MostPatterns;
    box.toolTip = L(@"Recent patterns");
    [box.widthAnchor constraintGreaterThanOrEqualToConstant:width].active = YES;
    return box;
}

void MGKeepPattern(NSString *pattern) {
    pattern = [pattern stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!pattern.length) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray *all = [NSMutableArray arrayWithObject:pattern];
    for (NSString *old in [d stringArrayForKey:Patterns]) if (all.count < MostPatterns && ![old isEqualToString:pattern]) [all addObject:old];
    [d setObject:all forKey:Patterns];
}

#pragma mark Programs

@implementation MGOutside
static void (^opener)(NSArray<NSURL *> *, NSURL *);
static BOOL (^informer)(NSArray<NSURL *> *);
static void (^typist)(NSString *);
+ (void (^)(NSString *))terminal { return typist; }
+ (void)setTerminal:(void (^)(NSString *))block { typist = [block copy]; }
+ (void (^)(NSArray<NSURL *> *, NSURL *))open { return opener; }
+ (void)setOpen:(void (^)(NSArray<NSURL *> *, NSURL *))block { opener = [block copy]; }
+ (BOOL (^)(NSArray<NSURL *> *))info { return informer; }
+ (void)setInfo:(BOOL (^)(NSArray<NSURL *> *))block { informer = [block copy]; }

+ (NSArray<NSURL *> *)programsFor:(NSArray<MGItem *> *)items usual:(BOOL *)usual {
    NSWorkspace *space = NSWorkspace.sharedWorkspace;
    NSMutableDictionary<NSString *, MGItem *> *kinds = [NSMutableDictionary dictionary];
    for (MGItem *it in items) {
        // Without an ending the content decides, so each such file is a kind of its own.
        NSString *kind = it->isFolder && !it->isPackage ? @"/" : it->extension.length ? it->extension : [@"/" stringByAppendingString:it.path];
        kinds[kind] = kinds[kind] ?: it;
        if (kinds.count > MostTypes) return @[];
    }
    NSMutableOrderedSet<NSURL *> *common;
    NSURL *first;
    BOOL same = YES;
    for (MGItem *it in kinds.allValues) {
        NSURL *one;
        NSArray<NSURL *> *able;
        if (it->isRemote) {
            UTType *type = [UTType typeWithFilenameExtension:it->extension.lowercaseString] ?: UTTypeData;
            able = [space URLsForApplicationsToOpenContentType:type];
            one = [space URLForApplicationToOpenContentType:type];
        } else {
            NSURL *file = [NSURL fileURLWithPath:it.path isDirectory:it->isFolder];
            able = [space URLsForApplicationsToOpenURL:file];
            one = [space URLForApplicationToOpenURL:file];
        }
        NSMutableOrderedSet *these = [NSMutableOrderedSet orderedSetWithArray:able];
        if (one) [these insertObject:one atIndex:0];
        if (!common) { common = these; first = one; }
        else { [common intersectOrderedSet:these]; same &= [one isEqual:first]; }
    }
    [common removeObject:NSBundle.mainBundle.bundleURL];
    *usual = same && first && [common containsObject:first];
    if (*usual) [common moveObjectsAtIndexes:[NSIndexSet indexSetWithIndex:[common indexOfObject:first]] toIndex:0];
    // The same program in two places is offered once.
    NSMutableArray *result = [NSMutableArray array];
    NSMutableSet *names = [NSMutableSet set];
    for (NSURL *program in common) {
        if (result.count == MostPrograms + (*usual ? 1 : 0)) break;
        if ([names containsObject:program.lastPathComponent]) continue;
        [names addObject:program.lastPathComponent];
        [result addObject:program];
    }
    return result;
}
@end

/// Asks for the programs when the menu opens, and not before.
@interface MGPrograms : NSObject <NSMenuDelegate>
@end
@implementation MGPrograms { NSArray<MGItem *> *_items; NSUInteger _turn; }

- (void)say:(NSString *)text in:(NSMenu *)menu {
    [menu removeAllItems];
    [menu addItemWithTitle:text action:nil keyEquivalent:@""].enabled = NO;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    MGMain *app = (MGMain *)NSApp.delegate;
    NSArray<MGItem *> *items = _items = app.active.targets;
    NSUInteger turn = ++_turn;
    id<MGSpace> space = [MGSpaces of:items.firstObject.path];
    if (!items.count) { [self say:L(@"Select a file or folder first.") in:menu]; return; }
    if (space && ![MGArchiveSpace at:items[0].path]) { [self say:[space refuses:MGNeedRealPath] ?: L(@"Copy through a local folder.") in:menu]; return; }
    [self say:L(@"Looking for programs…") in:menu];
    __block NSArray<NSURL *> *programs;
    __block NSArray<NSImage *> *icons;
    __block NSArray<NSString *> *names;
    __block BOOL usual = NO;
    MGBackground(^{
        BOOL u = NO;
        programs = [MGOutside programsFor:items usual:&u];
        usual = u;
        NSMutableArray *i = [NSMutableArray array], *n = [NSMutableArray array];
        for (NSURL *p in programs) {
            [i addObject:[NSWorkspace.sharedWorkspace iconForFile:p.path]];
            [n addObject:[NSFileManager.defaultManager displayNameAtPath:p.path].stringByDeletingPathExtension];
        }
        icons = i;
        names = n;
    }, ^{
        if (turn != self->_turn) return;
        [menu removeAllItems];
        [programs enumerateObjectsUsingBlock:^(NSURL *p, NSUInteger i, BOOL *stop) {
            NSMenuItem *item = [menu addItemWithTitle:!i && usual ? [NSString stringWithFormat:@"%@ %@", names[i], L(@"(default)")] : names[i] action:@selector(openWith:) keyEquivalent:@""];
            item.target = self;
            item.representedObject = p;
            icons[i].size = NSMakeSize(16, 16);
            MGMenuImage(item, icons[i]);
            if (!i && usual && programs.count > 1) [menu addItem:NSMenuItem.separatorItem];
        }];
        if (programs.count) [menu addItem:NSMenuItem.separatorItem];
        [menu addItemWithTitle:L(@"Other Program…") action:@selector(chooseProgram:) keyEquivalent:@""].target = self;
    });
}

- (void)openWith:(NSMenuItem *)sender { [(MGMain *)NSApp.delegate open:_items with:sender.representedObject]; }

- (void)chooseProgram:(id)sender {
    MGMain *app = (MGMain *)NSApp.delegate;
    NSArray<MGItem *> *items = _items;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.directoryURL = [NSURL fileURLWithPath:@"/Applications" isDirectory:YES];
    panel.allowedContentTypes = @[UTTypeApplicationBundle];
    panel.prompt = L(@"Open");
    panel.message = items.count == 1 ? items[0]->name : [NSString stringWithFormat:L(@"Selected: %@"), MGFormatCount(items.count)];
    [panel beginSheetModalForWindow:app.window completionHandler:^(NSModalResponse answer) { if (answer == NSModalResponseOK) [app open:items with:panel.URL]; }];
}
@end

#pragma mark Commands

@implementation MGMain (Pick)

- (void)pick:(BOOL)on {
    MGPanel *panel = self.active;
    NSMutableArray<MGItem *> *items = [NSMutableArray array];
    for (MGItem *it in panel.items) if (!it->isParent) [items addObject:it];
    __block MGPattern *pattern;
    __block __weak NSWindow *sheet;
    __block __weak NSComboBox *field;
    __block __weak NSButton *button;
    NSTextField *status = MGLabel(@"", MGTheme.quiet);
    status.accessibilityLabel = L(@"Result");
    MGBlock count = ^{
        pattern = [MGPattern of:field.stringValue part:NO];
        BOOL wrong = pattern.mistake != nil;
        NSUInteger fit = wrong ? 0 : [MGDirectory filter:items by:^BOOL(MGItem *it) { return [pattern fits:it]; }].count;
        status.stringValue = wrong ? [NSString stringWithFormat:L(@"I do not understand: %@"), pattern.mistake] : [NSString stringWithFormat:L(@"%@ of %@ fit"), MGFormatCount(fit), MGFormatCount(items.count)];
        status.textColor = wrong ? [MGTheme.current ink:MGTheme.current.bad] : MGTheme.quiet;
        button.enabled = !wrong && !pattern.isEmpty;
    };
    NSComboBox *box = MGPatternBox(@"*.*", 360, count);
    box.accessibilityLabel = L(@"Pattern");
    field = box;
    MGButton *go = [MGButton title:on ? L(@"Select") : L(@"Deselect") run:^{
        MGKeepPattern(field.stringValue);
        MGPattern *chosen = pattern;
        MGEndSheet(sheet);
        NSSet *before = on ? nil : [NSSet setWithArray:panel.targets];
        [panel markWhere:^BOOL(MGItem *it) { return on ? it->marked || [chosen fits:it] : [before containsObject:it] && ![chosen fits:it]; }];
    }];
    button = go;
    sheet = MGSheet(self.window, on ? @"plus.magnifyingglass" : @"minus.magnifyingglass", on ? L(@"Select by pattern") : L(@"Deselect by pattern"),
                    MGColumn(@[box, MGNote(@"*.jpg; *.png     !copy*     >10MB     <7d"), status]), NSMakeSize(420, 0), @[go, [MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); }]]);
    count();
    [sheet makeFirstResponder:box];
    [box selectText:nil];
}
- (void)selectPattern:(id)sender { [self pick:YES]; }
- (void)deselectPattern:(id)sender { [self pick:NO]; }

- (void)type:(BOOL)on {
    MGPanel *panel = self.active;
    MGItem *like = panel.cursor;
    if (!like || like->isParent) return;
    BOOL folder = like->isFolder && !like->isPackage;
    NSSet *before = [NSSet setWithArray:panel.targets];
    [panel markWhere:^BOOL(MGItem *it) {
        BOOL same = (it->isFolder && !it->isPackage) == folder && (folder || [it->extension isEqualToString:like->extension]);
        // The row of the cursor alone is not a choice yet.
        return same ? on : it->marked || (before.count > 1 && [before containsObject:it]);
    }];
}
- (void)selectType:(id)sender { [self type:YES]; }
- (void)deselectType:(id)sender { [self type:NO]; }

- (void)restoreSelection:(id)sender {
    NSUInteger lost = 0, found = [self.active restoreSelection:&lost];
    if (lost) [self toast:[NSString stringWithFormat:L(@"Selected: %@. No longer there: %@"), MGFormatCount(found), MGFormatCount(lost)]];
}

- (NSMenu *)openWithMenu {
    static MGPrograms *programs;   // menus do not keep their delegate
    if (!programs) programs = [MGPrograms new];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:L(@"Open With")];
    menu.autoenablesItems = NO;
    menu.delegate = programs;
    [menu addItemWithTitle:L(@"Looking for programs…") action:nil keyEquivalent:@""].enabled = NO;
    return menu;
}

- (void)open:(NSArray<MGItem *> *)items with:(NSURL *)program {
    if ([MGArchiveSpace at:items.firstObject.path]) { for (MGItem *it in items) [self openPacked:it with:program]; return; }
    NSMutableArray *files = [NSMutableArray array];
    for (MGItem *it in items) [files addObject:[NSURL fileURLWithPath:it.path isDirectory:it->isFolder]];
    [self openFiles:files with:program];
}

- (void)openFiles:(NSArray<NSURL *> *)files with:(NSURL *)program {
    if (MGOutside.open) { MGOutside.open(files, program); return; }
    [NSWorkspace.sharedWorkspace openURLs:files withApplicationAtURL:program configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:^(NSRunningApplication *app, NSError *error) {
        if (error) dispatch_async(dispatch_get_main_queue(), ^{ MGShowError(self.window, error); });
    }];
}

- (void)finderInfo:(id)sender {
    NSArray<NSString *> *paths = self.active.targetPaths;
    if (!paths.count) paths = @[self.active.path];
    if ([MGSpaces of:paths[0]] || (self.active.place.found && !self.active.targets.count)) return;
    NSMutableArray<NSURL *> *files = [NSMutableArray array];
    for (NSString *path in paths) [files addObject:[NSURL fileURLWithPath:path]];
    BOOL shown;
    if (MGOutside.info) shown = MGOutside.info(files);
    else {
        NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
        [board writeObjects:files];
        // Asked in the old way too: the service of the Finder reads names of files.
        [board addTypes:@[@"NSFilenamesPboardType"] owner:nil];
        [board setPropertyList:paths forType:@"NSFilenamesPboardType"];
        shown = NSPerformService(@"Finder/Show Info", board);
        [board releaseGlobally];
    }
    if (!shown) [NSApp sendAction:@selector(metadata:) to:self from:nil];
}
@end
