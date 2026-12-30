// What the main window does with websites: the card of a site, its commands, panels that walk together, and copies that go the way of the site.
#import "MGMain.h"
#import "MGWebKeeper.h"
#import "MGWebWindow.h"

@interface MGMain (Web)
/// Follows the sites, also those that no panel shows.
- (void)watchWebs;
/// Only for what needs the user. macOS asks once whether it may.
- (void)notify:(NSString *)ident title:(NSString *)title text:(NSString *)text;
/// The site of the active panel, or else of the other one.
@property (readonly) MGWebKeeper *website;
/// The two folders of the panels, when one is on this Mac and the other one on a server; a saved site, or only a pair. nil otherwise.
@property (readonly) MGWeb *webOfPanels;
- (void)showWebCard:(MGPanel *)panel at:(NSView *)pill;
/// The panel has another folder: the other one goes along when both stood at the same place of a site.
- (void)walkWith:(MGPanel *)panel;
/// Files between the two folders of a site that belong together. NO when it is another copy.
- (BOOL)carryWeb:(NSArray<NSString *> *)paths to:(NSString *)folder;
/// Deletes files of a site on its server and keeps the last versions here. NO when they belong to no site.
- (BOOL)removeWeb:(NSArray<MGItem *> *)items;
/// The file of this Mac when the one on the server of a site is the same; nil when it is not.
- (NSString *)twinOf:(MGItem *)item;
/// Asks about files that wait before the program ends. NO when there are none.
- (BOOL)websHoldEnd:(void (^)(BOOL goes))answer;
/// Some site is sending, or about to.
@property (readonly) BOOL websWork;
- (void)nameWeb:(NSMenuItem *)item;
- (BOOL)canWeb:(NSString *)action;
/// Both panels show the site.
- (void)openWebsiteFolders:(MGWeb *)web;
- (void)openPageOf:(MGWebKeeper *)keeper at:(NSString *)relative in:(NSWindow *)window;
- (void)terminalOf:(MGServer *)server at:(NSString *)folder in:(NSWindow *)window;
- (void)turnAtOnce:(BOOL)on of:(MGWebKeeper *)keeper in:(NSWindow *)window;
- (void)compareAndSend:(id)sender;
- (void)saveAsWebsite:(id)sender;
@end

@interface MGMain (WebSheets)
/// Its name, its address and what is left out. `then` runs when it was saved.
- (void)settingsOf:(MGWeb *)web in:(NSWindow *)window then:(MGBlock)then;
/// Asks, and takes it off the list; the files stay on both sides.
- (void)forgetWebsite:(MGWeb *)web in:(NSWindow *)window then:(MGBlock)then;
- (void)rights:(id)sender;
@end
