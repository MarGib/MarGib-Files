// What the main window does with backups to clouds: the group in the sidebar, the card with the state, and the dialogs.
#import "MGMain.h"
#import "MGBackupKeeper.h"

@interface MGMain (Backups)
/// Shows them in the sidebar and lets the clock run.
- (void)watchBackups;
/// "Backup to Clouds…" for the selected folders.
- (void)backup:(id)sender;
- (void)showBackupCard:(MGBackup *)backup;
/// Asks for the password when nobody knows it. `then` gets NO when the user gives up.
- (void)unlock:(MGBackup *)backup in:(NSWindow *)window then:(void (^)(BOOL known))then;
- (void)forgetBackup:(MGBackup *)backup in:(NSWindow *)window then:(MGBlock)then;
/// Copies without a preview; when somebody has to look first, the preview opens.
- (void)backUpNow:(MGBackup *)backup;
@end

@interface MGMain (BackupSheets)
/// A new one for nil.
- (void)settingsOfBackup:(MGBackup *)backup sources:(NSArray<NSString *> *)sources in:(NSWindow *)window then:(MGBlock)then;
- (void)restoreBackup:(MGBackup *)backup place:(NSUInteger)place version:(NSString *)version in:(NSWindow *)window;
/// Older than 30 days, in one cloud, with a list and a question.
- (void)clearVersionsOf:(MGBackup *)backup place:(NSUInteger)place in:(NSWindow *)window then:(MGBlock)then;
@end

/// "Every day"
NSString *MGBackupWhenName(MGBackupWhen when);
/// The colour of a state.
NSColor *MGBackupTone(MGBackupStand stand);
/// The clouds of a backup, for a choice.
NSPopUpButton *MGBackupPlaces(MGBackup *backup, NSUInteger chosen);
