// What Git needs from outside: the program itself, and a sign-in to GitHub. Nothing of this happens before a click.
#import "MGGitWork.h"
#import "MGHelp.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import "MGVisuals.h"
#import <stdatomic.h>

static NSString *First(NSArray<NSString *> *paths) { for (NSString *path in paths) if (!access(path.fileSystemRepresentation, X_OK)) return path; return nil; }
/// A folder with programs of a test instead of those of this Mac.
static NSString *Tool(NSString *name) {
    NSString *test = NSProcessInfo.processInfo.environment[@"MG_TOOLS"];
    if (test) return First(@[[test stringByAppendingPathComponent:name]]);
    if ([name isEqualToString:@"xcode-select"]) return @"/usr/bin/xcode-select";
    return First(@[[@"/opt/homebrew/bin/" stringByAppendingString:name], [@"/usr/local/bin/" stringByAppendingString:name]]);
}

/// Looks every few seconds until `ready` says yes, an hour at most. One at a time.
static NSUInteger watch;
static void Await(NSUInteger turn, int left, BOOL (^ready)(void), MGBlock then) {
    if (turn != watch || !left) return;
    __block BOOL good = NO;
    MGBackground(^{ good = ready(); }, ^{
        if (turn != watch) return;
        if (good) { then(); return; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ Await(turn, left - 1, ready, then); });
    });
}

@implementation MGGitWork (SignIn)

#pragma mark Git

+ (void)howToInstallIn:(NSWindow *)window {
    NSString *old = MGGitProgram.tooOld, *brew = Tool(@"brew");
    NSString *title = old ? [NSString stringWithFormat:L(@"The installed Git (%@) is too old."), old] : L(@"Git is not installed on this Mac.");
    NSString *text = old ? L(@"Version 2.26 or newer is needed.") : L(@"This folder is a Git repository. To show branches and changes, the program Git is needed. It is free.");
    NSMutableArray *titles = [NSMutableArray arrayWithObject:L(@"Install from Apple")];
    if (brew) [titles addObject:L(@"Install with Homebrew")];
    [titles addObject:L(@"Close")];
    MGAsk(window, title, text, titles, NO, ^(NSInteger i) {
        if (i == (NSInteger)titles.count - 1) return;
        void (^wait)(void) = ^{
            Await(++watch, 1200, ^BOOL { [MGGitProgram forget]; return MGGitProgram.find != nil; }, ^{ [NSNotificationCenter.defaultCenter postNotificationName:MGGitInstalled object:nil]; });
            MGAlert(window, L(@"Git is being installed."), L(@"This usually takes some minutes. MarGib Files will notice Git by itself."));
        };
        if (i) { [MGProcess runInTerminal:[[MGProcess quote:brew] stringByAppendingString:@" install git"] folder:NSHomeDirectory()]; wait(); return; }
        __block MGProcess *p;
        MGBackground(^{ p = [MGProcess run:Tool(@"xcode-select") arguments:@[@"--install"] folder:nil input:nil]; }, ^{
            // The tools can be there already, and only their Git is not what is needed.
            if (p.status) MGAlert(window, L(@"The installation from Apple did not start."), p.errorText); else wait();
        });
    });
}

#pragma mark GitHub

+ (void)signInFor:(MGGitRepo *)repo in:(NSWindow *)window error:(NSError *)error again:(MGBlock)again {
    NSString *details = error.gitDetails;
    BOOL has = Tool(@"gh") != nil;
    NSMutableArray *titles = [NSMutableArray arrayWithObject:has ? L(@"Sign In with the Browser") : L(@"Install and Sign In")];
    if (!has) [titles addObject:L(@"I Have an SSH Key")];
    if (details.length) [titles addObject:L(@"Show Details")];
    [titles addObject:L(@"Close")];
    NSString *text = has ? L(@"The browser opens for it. The program gh of GitHub keeps the sign-in in your keychain, and writes into the settings of Git that it helps with signing in to GitHub.")
        : L(@"To sign in with the browser, a small free program of GitHub is needed. It is called gh.");
    MGAsk(window, L(@"GitHub did not let Git in."), text, titles, NO, ^(NSInteger i) {
        NSString *title = titles[i];
        if (!i && has) [self signInWith:Tool(@"gh") in:window repo:repo again:again];
        else if (!i) [self installThen:^{ [self signInWith:Tool(@"gh") in:window repo:repo again:again]; } in:window];
        else if (!has && i == 1) [MGHelp open:@"git"];
        else if ([title isEqualToString:L(@"Show Details")]) MGShowText(window, L(@"What Git says"), details);
    });
}

/// With Homebrew in Terminal, otherwise from the page of GitHub. Goes on as soon as the program is there.
+ (void)installThen:(MGBlock)then in:(NSWindow *)window {
    NSString *brew = Tool(@"brew");
    if (brew) [MGProcess runInTerminal:[[MGProcess quote:brew] stringByAppendingString:@" install gh"] folder:NSHomeDirectory()];
    else [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://cli.github.com"]];
    __block __weak NSWindow *sheet;
    NSUInteger turn = ++watch;
    NSTextField *note = MGNote(brew ? L(@"The installation runs in Terminal. After it you sign in here.") : L(@"Download gh from the page that is open now, and install it. After it you sign in here."));
    MGProgressBar *bar = [MGProgressBar new];
    bar.fraction = -1;
    sheet = MGSheet(window, @"arrow.down.circle", L(@"Waiting for gh…"), MGColumn(@[note, bar]), NSMakeSize(420, 150), @[[MGButton title:L(@"Cancel") run:^{ watch++; MGEndSheet(sheet); }]]);
    Await(turn, 1200, ^BOOL { return Tool(@"gh") != nil; }, ^{ MGEndSheet(sheet); then(); });
}

/// The code that gh prints, for the browser. It is all that this program sees of the sign-in.
+ (void)signInWith:(NSString *)gh in:(NSWindow *)window repo:(MGGitRepo *)repo again:(MGBlock)again {
    if (!gh) return;
    NSTextField *code = MGLabel(@"···· – ····", MGTheme.current.text);
    code.font = [NSFont monospacedSystemFontOfSize:30 weight:NSFontWeightSemibold];
    code.selectable = YES;
    code.accessibilityLabel = L(@"Code for the browser");
    NSTextField *note = MGNote(L(@"GitHub asks for this code on the page that opens. The code is only for this sign-in."));
    MGProgressBar *bar = [MGProgressBar new];
    bar.fraction = -1;
    __block __weak NSWindow *sheet;
    __block NSTask *task = [NSTask new];
    __block BOOL over = NO;
    __block NSString *found;
    MGButton *copy = [MGButton title:L(@"Copy the Code and Open the Browser") run:^{
        MGCopyText(found);
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://github.com/login/device"]];   // never an address from outside
    }];
    copy.enabled = NO;
    MGButton *cancel = [MGButton title:L(@"Cancel") run:^{ over = YES; if (task.running) [task terminate]; MGEndSheet(sheet); }];
    NSStackView *middle = MGRow(@[MGSpacer(), code, MGSpacer()]);
    sheet = MGSheet(window, @"person.badge.key", L(@"Sign in to GitHub"), MGColumn(@[middle, note, bar]), NSMakeSize(460, 210), @[copy, cancel]);

    NSMutableDictionary *surroundings = NSProcessInfo.processInfo.environment.mutableCopy;
    // gh looks for Git by its name, and the one in /usr/bin would open a window of macOS where the tools of Apple are missing.
    surroundings[@"PATH"] = [@[MGGitProgram.find.path.stringByDeletingLastPathComponent ?: @"/usr/bin", gh.stringByDeletingLastPathComponent, @"/usr/bin", @"/bin", @"/usr/sbin", @"/sbin"] componentsJoinedByString:@":"];
    surroundings[@"NO_COLOR"] = @"1";
    NSPipe *words = [NSPipe pipe];
    task.executableURL = [NSURL fileURLWithPath:gh];
    task.arguments = @[@"auth", @"login", @"--hostname", @"github.com", @"--git-protocol", @"https", @"--web"];
    task.environment = surroundings;
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = task.standardError = words;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *problem;
        NSMutableString *all = [NSMutableString string];
        BOOL started = [task launchAndReturnError:&problem];
        for (NSData *part; started && (part = [words.fileHandleForReading availableData]).length;) {
            [all appendString:[[NSString alloc] initWithData:part encoding:NSUTF8StringEncoding] ?: @""];
            NSRange r = [all rangeOfString:@"\\b[0-9A-Z]{4}-[0-9A-Z]{4}\\b" options:NSRegularExpressionSearch];
            if (!r.length) continue;
            NSString *now = [all substringWithRange:r];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (found || over) return;
                found = now;
                code.stringValue = now;
                copy.enabled = YES;
            });
        }
        if (started) [task waitUntilExit];
        BOOL good = started && !task.terminationStatus;
        if (good) {
            NSTask *setup = [NSTask new];
            setup.executableURL = task.executableURL;
            setup.arguments = @[@"auth", @"setup-git", @"--hostname", @"github.com"];
            setup.environment = surroundings;
            setup.standardInput = setup.standardOutput = setup.standardError = NSFileHandle.fileHandleWithNullDevice;
            good = [setup launchAndReturnError:&problem];
            if (good) { [setup waitUntilExit]; good = !setup.terminationStatus; }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (over) return;
            over = YES;
            MGEndSheet(sheet);
            // The words of gh are not shown: nobody can promise that there is no secret in them.
            if (!good) { MGAlert(window, L(@"The sign-in to GitHub did not work."), L(@"Try again, or sign in once in Terminal:\n\ngh auth login")); return; }
            repo.refused = NO;
            if (again) again();
        });
    });
}
@end
