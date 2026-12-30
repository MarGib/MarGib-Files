// The window that shows which version each chosen place has, and lets the user take one of the newer ones.
#import "MGUI.h"

/// Looks again when `look` is set, and fills the lines as the answers come. Otherwise it shows the last check.
void MGChooseUpdate(NSWindow *parent, BOOL look, MGBlock closed);
