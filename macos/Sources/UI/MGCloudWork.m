// The commands for clouds: adding a folder, the list in the settings, and what to know before deleting there.
#import "MGCloud.h"
#import "MGLocalization.h"
#import "MGMain.h"

/// The kind of a chosen folder follows its name until the user chooses it.
@interface MGCloudChooser : NSObject <NSOpenSavePanelDelegate>
@property NSPopUpButton *service;
@property BOOL chosen;
@end
@implementation MGCloudChooser
- (void)choose:(id)sender { self.chosen = YES; }
- (void)panelSelectionDidChange:(NSOpenPanel *)panel {
    NSString *known = [MGClouds serviceOf:panel.URL.lastPathComponent];
    if (!self.chosen && known && [self.service itemWithTitle:known]) [self.service selectItemWithTitle:known];
}
@end

static __weak NSPopUpButton *settingsList;   // while the settings are open

@implementation MGMain (Clouds)

- (void)startClouds {
    __weak MGMain *me = self;
    if (MGClouds.shared.changed) return;
    MGClouds.shared.changed = ^{
        [me placesChanged];
        [me.left cloudsChanged];
        [me.right cloudsChanged];
        if (settingsList) [me fillClouds:settingsList];
    };
    [MGClouds.shared start];
}

- (void)addCloud:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.prompt = L(@"Add");
    NSString *lost = [sender isKindOfClass:NSString.class] ? sender : MGClouds.shared.lost.firstObject;   // the likely one is chosen already
    panel.message = L(@"A folder that was not found");
    MGCloudChooser *chooser = [MGCloudChooser new];
    NSPopUpButton *service = chooser.service = [NSPopUpButton new];
    for (NSString *name in MGClouds.services) if (![name isEqualToString:@"iCloud Drive"]) [service addItemWithTitle:name];
    [service.menu addItem:NSMenuItem.separatorItem];
    [service addItemWithTitle:L(@"Other…")];
    if (lost) [service selectItemWithTitle:lost];
    service.target = chooser;
    service.action = @selector(choose:);
    NSStackView *row = MGRow(@[MGLabel(L(@"Service:"), nil), service]);
    row.edgeInsets = NSEdgeInsetsMake(10, 16, 10, 16);
    row.frame = (NSRect){ .size = row.fittingSize };
    panel.accessoryView = row;
    panel.accessoryViewDisclosed = YES;
    panel.delegate = chooser;
    NSWindow *window = [sender isKindOfClass:NSMenuItem.class] && self.settingsWindow.visible ? self.settingsWindow : self.window;
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse answer) {
        BOOL other = service.indexOfSelectedItem == service.numberOfItems - 1;   // also keeps the chooser until now
        if (answer != NSModalResponseOK || !chooser) return;
        NSString *path = panel.URL.path;
        [self addCloud:path service:other ? path.lastPathComponent : service.titleOfSelectedItem];
    }];
}

- (void)addCloud:(NSString *)path service:(NSString *)service {
    MGCloud *there = [MGClouds.shared cloudOf:path];
    if ([there.path isEqualToString:path]) { [MGClouds.shared hide:there hidden:NO]; return; }
    [MGClouds.shared add:path service:service];
}

- (void)fillClouds:(NSPopUpButton *)list {
    MGClouds *clouds = MGClouds.shared;
    settingsList = list;
    [list removeAllItems];
    [list.menu addItemWithTitle:clouds.shown.count ? MGFormatCount(clouds.shown.count) : L(@"none|folders") action:nil keyEquivalent:@""];   // what the closed button shows
    list.autoenablesItems = NO;
    for (MGCloud *c in clouds.all) {
        NSMenuItem *item = [list.menu addItemWithTitle:c.title action:@selector(run:) keyEquivalent:@""];
        item.toolTip = c.path.stringByAbbreviatingWithTildeInPath;
        item.state = ![clouds isHidden:c];
        item.target = item.representedObject = [MGButton title:@"" run:^{
            [clouds hide:c hidden:![clouds isHidden:c]];
        }];
    }
    if (clouds.all.count) [list.menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *add = [list.menu addItemWithTitle:L(@"Add a Cloud Folder…") action:@selector(addCloud:) keyEquivalent:@""];
    add.target = self;
}

static MGCloud *CloudOfAny(NSArray<NSString *> *paths) {
    for (NSString *p in paths) { MGCloud *c = [MGClouds.shared cloudOf:p]; if (c) return c; }
    return nil;
}
- (NSString *)cloudWarning:(NSArray<NSString *> *)paths { return CloudOfAny(paths) ? [L(@"It also disappears from the account and from your other devices.") stringByAppendingString:@"\n\n"] : @""; }

- (void)beforeDeleting:(NSArray<NSString *> *)paths asked:(BOOL)asked then:(MGBlock)go {
    MGCloud *cloud = CloudOfAny(paths);
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSArray<NSString *> *known = [d stringArrayForKey:@"cloudsWarned"] ?: @[];
    if (!cloud || [known containsObject:cloud.path]) { go(); return; }
    MGBlock agreed = ^{ [d setObject:[known arrayByAddingObject:cloud.path] forKey:@"cloudsWarned"]; go(); };
    if (asked) { agreed(); return; }
    MGAsk(self.window, [NSString stringWithFormat:L(@"Delete from %@?"), cloud.title], L(@"It also disappears from the account and from your other devices."), @[L(@"Move to Trash"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) agreed(); });
}
@end
