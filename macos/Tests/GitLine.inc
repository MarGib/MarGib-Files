// The line for commands in the window of Git.
#import "MGGitLine.h"

@interface NSObject (GitOutput)
+ (NSString *)commitIn:(NSString *)text at:(NSUInteger)at;
@end

static void TypeIn(MGGitLine *line, NSString *text) {
    if (!line.hasFocus) [line focus];
    NSTextView *editor = (NSTextView *)line.field.currentEditor;
    [editor selectAll:nil];
    [editor insertText:text replacementRange:editor.selectedRange];
}
static void KeyTo(NSWindow *w, unichar key, NSEventModifierFlags flags) {
    if (!(flags & NSEventModifierFlagCommand)) { WindowKey(w, key, flags); return; }
    NSString *s = [NSString stringWithCharacters:&key length:1];
    CHECK([w performKeyEquivalent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:w.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0]]);
}
/// Types a command and presses Return.
static void Enter(MGGitWindow *git, NSString *text) { TypeIn(git.line, text); KeyTo(git.window, '\r', 0); }
static NSArray<NSString *> *Suggested(MGGitLine *line) {
    NSMutableArray *all = [NSMutableArray array];
    if (!line.suggestions.hidden) for (NSUInteger i = 0; i < line.list.count; i++) [all addObject:line.list.spoken(i)];
    return all;
}
static MGGitWindow *OpenBook(NSString *book) {
    [app.left go:book];
    UNTIL(app.left.repo.status && [app.left.repo.place.root.stringByStandardizingPath isEqualToString:book.stringByStandardizingPath] && Row(app.left, @"menu.js"));
    [app.left focusList];
    MGGitWindow *git = [MGGitWindow open:app.left.repo page:MGGitPageChanges path:nil];
    [git.window setContentSize:NSMakeSize(1240, 760)];
    UNTIL(git.references.count > 1 && !git.isBusy);
    return git;
}

static void TestGitLine(void) {
    NSString *was = app.left.path, *book = MakeCookbook(P(home, @"Lines"));
    Put(book, @"menu.js", @"changed\n");
    Put(book, @"new file.txt", @"x\n");
    [NSFileManager.defaultManager createDirectoryAtPath:P(book, @"sub") withIntermediateDirectories:YES attributes:nil error:nil];
    MGGitWindow *git = OpenBook(book);
    NSWindow *w = git.window;
    MGGitLine *line = git.line;
    NSString *(^file)(NSString *) = ^NSString *(NSString *name) { return [NSString stringWithContentsOfFile:P(book, name) encoding:NSUTF8StringEncoding error:nil]; };
    BOOL (^ran)(void) = ^BOOL { return !line.isRunning && !git.isBusy && !w.attachedSheet; };
    CHECK(line.pane.hidden && line.suggestions.hidden && [line.field.toolTip containsString:@"cookbook"] && [line.field.accessibilityLabel isEqualToString:@"Git Command"]);

    // Suggestions
    KeyTo(w, 'l', NSEventModifierFlagCommand);
    CHECK(line.hasFocus);
    TypeIn(line, @"sw");
    UNTIL([Suggested(line).firstObject isEqualToString:@"switch change to another branch"]);
    CheckFits(w.contentView, @"window of Git, suggestions");
    KeyTo(w, '\t', 0);
    CHECK([line.field.stringValue isEqualToString:@"switch "] && line.hasFocus);
    UNTIL([Suggested(line).firstObject hasPrefix:@"main Alex Nowak, "] || [Suggested(line).firstObject hasPrefix:@"summer Alex Nowak, "]);
    ShotOf(w, @"git-line-branches");
    KeyTo(w, NSDownArrowFunctionKey, 0);
    CHECK(line.list.selected == 1);
    // Return runs what stands in the field, never what is marked in the list.
    TypeIn(line, @"stat");
    UNTIL([Suggested(line).firstObject hasPrefix:@"status "]);
    ShotOf(w, @"git-line-suggestions");
    KeyTo(w, '\r', 0);
    UNTIL(Holds(line.pane, @"There is no command stat. Did you mean status?"));
    ShotOf(w, @"git-line-unknown");
    [ButtonIn(w, @"git status") performClick:nil];
    CHECK([line.field.stringValue isEqualToString:@"status"] && line.hasFocus && line.pane.hidden);
    KeyTo(w, '\r', 0);
    UNTIL(ran() && [line.output.string containsString:@"modified:   menu.js"]);
    CHECK(!line.pane.hidden && !line.field.stringValue.length && [line.result.stringValue hasSuffix:@" s"] && [line.output.string containsString:@"new file.txt"]);
    // What is not recorded has the colour for what went wrong.
    NSUInteger at = [line.output.string rangeOfString:@"modified:"].location;
    NSColor *red = [[line.output.textStorage attribute:NSForegroundColorAttributeName atIndex:at effectiveRange:NULL] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    CHECK(red.redComponent > red.greenComponent + 0.3 && red.redComponent > red.blueComponent + 0.3);
    ShotOf(w, @"git-line-output");
    CheckFits(w.contentView, @"window of Git, output");
    // The first Esc closes the list, the second one goes back to the window.
    TypeIn(line, @"sw");
    UNTIL(!line.suggestions.hidden);
    KeyTo(w, 27, 0);
    CHECK(line.suggestions.hidden && line.hasFocus);
    KeyTo(w, 27, 0);
    CHECK(!line.hasFocus && w.visible);
    // The arrows go through what was typed before.
    [line focus];
    TypeIn(line, @"");
    KeyTo(w, NSUpArrowFunctionKey, 0);
    CHECK([line.field.stringValue isEqualToString:@"status"] && line.suggestions.hidden);
    KeyTo(w, NSDownArrowFunctionKey, 0);
    CHECK(!line.field.stringValue.length);
    // In the folder of the panel
    [app.left go:P(book, @"sub")];
    UNTIL([app.left.path isEqualToString:P(book, @"sub")]);
    [MGGitWindow open:git.repo page:MGGitPageChanges path:nil];
    CHECK([line.folder isEqualToString:P(git.repo.place.root, @"sub")]);
    Enter(git, @"rev-parse --show-prefix");
    UNTIL(ran() && [line.output.string isEqualToString:@"sub/\n"]);
    [app.left go:book];
    UNTIL([app.left.path isEqualToString:book]);
    [MGGitWindow open:git.repo page:MGGitPageChanges path:nil];

    // An identifier leads to its commit.
    Enter(git, @"log --oneline");
    UNTIL(ran() && [line.output.string containsString:@"Basil"]);
    Class output = line.output.class;
    CHECK([[output commitIn:@"* 1a2b3c4 x" at:4] isEqualToString:@"1a2b3c4"] && ![output commitIn:@"* 1a2b3c4-x" at:4] && ![output commitIn:@"defaced" at:2] && ![output commitIn:@"a 123" at:3]);
    line.openCommit([line.output.string substringToIndex:7]);
    UNTIL(git.page == MGGitPageHistory && git.history.list.selected >= 0 && [git.history.list.spoken(git.history.list.selected) containsString:@"Basil"]);
    ShotOf(w, @"git-line-commit");

    // No shell takes part.
    NSString *trap = P(home, @"trap");
    for (NSString *bad in @[[@"status; touch " stringByAppendingString:trap], [@"log | tee " stringByAppendingString:trap], [NSString stringWithFormat:@"log $(touch %@)", trap]]) {
        Enter(git, bad);
        CHECK(Holds(line.pane, @"This line is only for commands of Git.") && ButtonIn(w, @"Terminal") && !line.isRunning);
    }
    ShotOf(w, @"git-line-shell");
    Enter(git, @"commit -m 'x");
    CHECK(Holds(line.pane, @"A quotation mark has no other half."));
    Enter(git, @"commit");
    UNTIL(ran() && Holds(line.pane, @"This command opens an editor"));
    [ButtonIn(w, @"Open Changes") performClick:nil];
    CHECK(git.page == MGGitPageChanges);
    Enter(git, @"add -p");
    UNTIL(ran() && Holds(line.pane, @"This command asks questions"));
    Enter(git, @"-C /tmp status");
    UNTIL(ran() && Holds(line.pane, @"-C leads to another repository"));
    CHECK(!Exists(trap));

    // What gets lost is said before, and Return does not agree to it.
    Enter(git, @"reset --hard");
    UNTIL(w.attachedSheet != nil);
    CHECK(Holds(w.attachedSheet.contentView, @"git reset --hard") && Holds(w.attachedSheet.contentView, @"These files lose their changes: 1") && Holds(w.attachedSheet.contentView, @"You can bring everything back with Undo."));
    ShotOf(w.attachedSheet, @"git-line-lost");
    CheckFits(w.attachedSheet.contentView, @"question about lost changes");
    for (NSButton *b in @[ButtonIn(w.attachedSheet, @"Discard Changes"), ButtonIn(w.attachedSheet, @"Cancel")]) CHECK(![b.keyEquivalent isEqualToString:@"\r"]);
    [ButtonIn(w.attachedSheet, @"Cancel") performClick:nil];
    UNTIL(ran());
    CHECK([file(@"menu.js") isEqualToString:@"changed\n"] && [line.field.stringValue isEqualToString:@"reset --hard"]);
    KeyTo(w, '\r', 0);
    UNTIL(w.attachedSheet != nil);
    [ButtonIn(w.attachedSheet, @"Discard Changes") performClick:nil];
    UNTIL(ran() && ![file(@"menu.js") isEqualToString:@"changed\n"]);
    UNTIL(ButtonIn(w, @"Undo") != nil);
    [git undo];
    UNTIL(ran() && [file(@"menu.js") isEqualToString:@"changed\n"]);

    // Files that Git does not know can go to the Trash instead.
    Enter(git, @"clean -f");
    UNTIL(w.attachedSheet != nil);
    CHECK(ButtonIn(w.attachedSheet, @"Delete 1") && Holds(w.attachedSheet.contentView, @"This cannot be undone."));
    ShotOf(w.attachedSheet, @"git-line-clean");
    [ButtonIn(w.attachedSheet, @"Move to Trash") performClick:nil];
    UNTIL(ran() && !Exists(P(book, @"new file.txt")));
    Send(@"undo:");
    UNTIL(Exists(P(book, @"new file.txt")));

    // Much output does not hold up the window, and only its end is kept.
    NSMutableString *many = [NSMutableString string];
    for (int i = 0; i < 400000; i++) [many appendFormat:@"line number %d of a very long file\n", i];
    Put(book, @"long.txt", many);
    GitIn(book, @"add long.txt");
    GitIn(book, @"commit -q -m Long");
    double longest = 0, last = CFAbsoluteTimeGetCurrent();
    Enter(git, @"log -p");
    for (int i = 0; i < 3000 && (line.isRunning || git.isBusy || ![line.output.string containsString:@"Menu of the week"]); i++) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        double now = CFAbsoluteTimeGetCurrent();
        longest = MAX(longest, now - last);
        last = now;
    }
    UNTIL(ran() && line.output.string.length > 1000000);
    printf("13 MB of output: the window waited at most %.0f ms\n", longest * 1000);
    CHECK(longest < 0.4 && line.output.string.length <= 5300000 && Holds(line.pane, @"Only the last 5 MB are shown."));
    ShotOf(w, @"git-line-long");
    // It can be stopped.
    Enter(git, @"log -p --all --reverse");
    UNTIL(line.isRunning && ButtonIn(line.pane.window, @"Cancel"));
    [ButtonIn(w, @"Cancel") performClick:nil];
    UNTIL(ran());
    CHECK([line.result.stringValue hasSuffix:@"cancelled"] || [line.result.stringValue hasSuffix:@" s"]);
    // Another theme, another language: the output stays.
    Enter(git, @"status");
    UNTIL(ran() && [line.output.string containsString:@"modified:"]);
    [MGGitWindow refresh];
    CHECK(git.line == line && [line.output.string containsString:@"modified:"] && !line.pane.hidden && line.output.window == w);
    [ButtonIn(w, @"Close") performClick:nil];
    CHECK(line.pane.hidden && line.hasFocus);

    // Without trust nothing is typed.
    GitIn(book, @"config core.fsmonitor /usr/bin/false");
    UNTIL(git.repo.problem.code == MGGitNotTrusted && line.field.hidden);
    if (w.attachedSheet) { [ButtonIn(w.attachedSheet, @"I Do Not Trust It") performClick:nil]; UNTIL(!w.attachedSheet); }
    CHECK(Holds(line.bar, @"Git waits until you trust this repository.") && ButtonIn(w, @"I Trust It"));
    ShotOf(w, @"git-line-untrusted");
    GitIn(book, @"config --unset core.fsmonitor");
    [git.repo refresh];
    UNTIL(git.repo.status && !line.field.hidden);
    [w close];
    [MGProjects.shared remove:git.repo.place.root];
    [app.left go:was];
    UNTIL([app.left.path isEqualToString:was] && app.left.items.count);
}

/// The questions and explanations of the line, in one language.
static void TestLineWords(NSString *code) {
    NSString *was = app.left.path, *folder = P(home, @"LineWords"), *book = P(folder, @"cookbook");
    if (!Exists(book)) { MakeCookbook(folder); GitIn(book, @"tag v1 summer"); }
    Put(book, @"menu.js", @"changed\n");
    Put(book, @"new.txt", @"x\n");
    MGGitWindow *git = OpenBook(book);
    NSWindow *w = git.window;
    [w setContentSize:NSMakeSize(900, 560)];
    TypeIn(git.line, @"log --");
    UNTIL(Suggested(git.line).count > 4);
    [w layoutIfNeeded];
    CheckFits(w.contentView, [code stringByAppendingString:@", Git, line with suggestions"]);
    ShotOf(w, [code stringByAppendingString:@"-git-line"]);
    for (NSString *text in @[@"log | sh", @"commit", @"rebase -i main", @"stat"]) {
        Enter(git, text);
        UNTIL(!git.isBusy && !git.line.note.hidden && Holds(git.line.pane, [@"git " stringByAppendingString:text]));
        [w layoutIfNeeded];
        CheckFits(w.contentView, [NSString stringWithFormat:@"%@, Git, line, %@", code, text]);
    }
    ShotOf(w, [code stringByAppendingString:@"-git-line-why"]);
    for (NSString *text in @[@"reset --hard HEAD~1", @"clean -f", @"rm -f notes.txt", @"branch -D summer", @"tag -d v1", @"gc --prune=now", @"checkout --pathspec-from-file=x"]) {
        Enter(git, text);
        UNTIL(w.attachedSheet != nil);
        [w.attachedSheet layoutIfNeeded];
        CheckFits(w.attachedSheet.contentView, [NSString stringWithFormat:@"%@, Git, %@", code, text]);
        ShotOf(w.attachedSheet, [NSString stringWithFormat:@"%@-git-lost-%@", code, [text componentsSeparatedByString:@" "].firstObject]);
        [ButtonIn(w.attachedSheet, L(@"Cancel")) performClick:nil];
        UNTIL(!w.attachedSheet && !git.isBusy);
    }
    [w close];
    [MGProjects.shared remove:git.repo.place.root];
    [app.left go:was];
    UNTIL([app.left.path isEqualToString:was] && app.left.items.count);
}
