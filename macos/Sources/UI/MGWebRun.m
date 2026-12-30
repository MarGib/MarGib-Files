#import "MGWebRun.h"
#import "MGLocalization.h"

@implementation MGWebRun

static NSCountedSet<MGWebKeeper *> *working;
+ (BOOL)works:(MGWebKeeper *)keeper { return [working containsObject:keeper]; }

+ (NSString *)namesOf:(NSArray<MGWebFile *> *)files {
    NSMutableArray *names = [NSMutableArray array];
    for (MGWebFile *f in files) { if (names.count == 8) { [names addObject:@"…"]; break; } [names addObject:f->path]; }
    return [names componentsJoinedByString:@"\n"];
}

static NSArray<MGWebTask *> *Tasks(NSArray<MGWebFile *> *files) {
    NSMutableArray *tasks = [NSMutableArray array];
    for (MGWebFile *f in files) [tasks addObject:[MGWebTask with:f]];
    return tasks;
}

+ (void)send:(NSArray<MGWebFile *> *)up remove:(NSArray<MGWebFile *> *)away fetch:(NSArray<MGWebFile *> *)down of:(MGWebKeeper *)keeper app:(MGMain *)app in:(NSWindow *)window then:(MGBlock)then {
    [self run:Tasks(up) remove:Tasks(away) fetch:Tasks(down) kind:MGWebByHand of:keeper app:app in:window then:then];
}

+ (void)restore:(NSString *)kept as:(MGWebFile *)file of:(MGWebKeeper *)keeper app:(MGMain *)app in:(NSWindow *)window then:(MGBlock)then {
    MGWebTask *t = [MGWebTask with:file];
    t->source = kept;
    [self run:@[t] remove:@[] fetch:@[] kind:MGWebRestored of:keeper app:app in:window then:then];
}

static NSUInteger Done(NSArray<MGWebTask *> *tasks) { NSUInteger n = 0; for (MGWebTask *t in tasks) n += t->done; return n; }

+ (void)run:(NSArray<MGWebTask *> *)up remove:(NSArray<MGWebTask *> *)away fetch:(NSArray<MGWebTask *> *)down kind:(MGWebKind)kind of:(MGWebKeeper *)keeper app:(MGMain *)app in:(NSWindow *)window then:(MGBlock)then {
    NSArray<MGWebTask *> *all = [[up arrayByAddingObjectsFromArray:away] arrayByAddingObjectsFromArray:down];
    if (!all.count) { if (then) then(); return; }
    MGWeb *web = keeper.web;
    MGJob *job = [MGJob new];
    job.area = @"server";
    NSString *(^count)(NSString *, NSArray *) = ^(NSString *text, NSArray *some) { return [NSString stringWithFormat:text, MGFormatCount(some.count)]; };
    job.title = all.count == 1 && up.count ? [NSString stringWithFormat:L(@"Sending %@…"), up[0]->file->path.lastPathComponent]
        : up.count && away.count ? [NSString stringWithFormat:L(@"Send: %@, delete on the server: %@"), MGFormatCount(up.count), MGFormatCount(away.count)]
        : up.count ? count(L(@"Send files: %@"), up) : away.count ? count(L(@"Delete on the server: %@"), away) : count(L(@"Download files: %@"), down);
    job.symbol = up.count ? @"arrow.up.to.line" : away.count ? @"trash" : @"arrow.down.to.line";
    [app.queue add:job];
    if (!working) working = [NSCountedSet set];
    [working addObject:keeper];
    [NSThread detachNewThreadWithBlock:^{ @autoreleasepool {
        if (up.count) [MGWebSend send:up of:web job:job kind:kind];
        if (away.count && [job proceed]) [MGWebSend remove:away of:web job:job];
        if (down.count && [job proceed]) [MGWebSend fetch:down of:web job:job];
        // What the user can decide about is asked below. A file that was changing while it was read is not a matter for a question.
        NSMutableArray<MGWebTask *> *changed = [NSMutableArray array], *large = [NSMutableArray array], *direct = [NSMutableArray array];
        BOOL cancelled = job.state == MGJobCancelled;
        for (MGWebTask *t in cancelled ? @[] : all) {
            if (t->done) continue;
            if (t->trouble == MGWebChanged && [t->error.domain isEqualToString:MGSftpDomain]) [changed addObject:t];
            else if (t->trouble == MGWebNoCopy) [large addObject:t];
            else if (t->trouble == MGWebUnsafe) [direct addObject:t];
            else if (t->error) [job report:t->error];
        }
        NSUInteger done = Done(all);
        [job endWithDetail:done ? [NSString stringWithFormat:L(@"Done (%@)"), [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(done)]] : @""];
        dispatch_async(dispatch_get_main_queue(), ^{
            [working removeObject:keeper];
            [keeper did:all];
            for (MGWebTask *t in up.reverseObjectEnumerator) if (t->done) { keeper.lastSent = t->file->path; keeper.lastTime = NSDate.date; break; }
            [app reloadBoth];
            if (job.state == MGJobFailed) MGShowError(window, MGError(job.detail));
            [self settle:changed large:large direct:direct up:up away:away down:down kind:kind of:keeper app:app in:window then:then];
        });
    } }];
}

/// One question after the other, and then everything that was agreed to goes at once.
+ (void)settle:(NSArray<MGWebTask *> *)changed large:(NSArray<MGWebTask *> *)large direct:(NSArray<MGWebTask *> *)direct up:(NSArray<MGWebTask *> *)up away:(NSArray<MGWebTask *> *)away down:(NSArray<MGWebTask *> *)down
          kind:(MGWebKind)kind of:(MGWebKeeper *)keeper app:(MGMain *)app in:(NSWindow *)window then:(MGBlock)then {
    if (!changed.count && !large.count && !direct.count) { if (then) then(); return; }
    NSMutableArray<MGWebTask *> *again = [NSMutableArray array];
    NSArray<MGWebFile *> *(^files)(NSArray<MGWebTask *> *) = ^(NSArray<MGWebTask *> *tasks) { NSMutableArray *some = [NSMutableArray array]; for (MGWebTask *t in tasks) [some addObject:t->file]; return some; };
    MGBlock go = ^{
        if (!again.count) { if (then) then(); return; }
        NSArray<MGWebTask *> *(^of)(NSArray<MGWebTask *> *) = ^(NSArray<MGWebTask *> *tasks) {
            NSMutableArray *some = [NSMutableArray array];
            for (MGWebTask *t in again) if ([tasks indexOfObjectIdenticalTo:t] != NSNotFound) { MGWebTask *n = [MGWebTask with:t->file]; n->source = t->source; n->withoutCopy = t->withoutCopy; [some addObject:n]; }
            return some;
        };
        [self run:of(up) remove:of(away) fetch:of(down) kind:kind of:keeper app:app in:window then:then];
    };
    MGBlock third = ^{
        if (!direct.count) { go(); return; }
        MGAsk(window, L(@"Write into Files"), L(@"This server cannot replace a file in one step. The program can write into the file itself: if the connection breaks, half of it stays there until the next attempt. The earlier version stays on this computer."),
              @[L(@"Write into Files"), L(@"Cancel")], YES, ^(NSInteger i) {
            if (!i) { keeper.web.direct = YES; if (keeper.web.isSaved) [keeper.web save]; [again addObjectsFromArray:direct]; }
            go();
        });
    };
    MGBlock second = ^{
        if (!large.count) { third(); return; }
        BOOL gone = [away indexOfObjectIdenticalTo:large[0]] != NSNotFound;
        MGAsk(window, gone ? L(@"The file is too large to keep its earlier version here.") : L(@"The earlier version is too large to keep it on this computer. Replace it without a copy?"), [self namesOf:files(large)],
              @[gone ? L(@"Delete") : L(@"Replace"), L(@"Cancel")], YES, ^(NSInteger i) {
            if (!i) { for (MGWebTask *t in large) t->withoutCopy = YES; [again addObjectsFromArray:large]; }
            third();
        });
    };
    if (!changed.count) { second(); return; }
    // How they are there now. It may have been this program itself, which sends at once.
    [keeper lookAt:[files(changed) valueForKey:@"path"] then:^(NSArray<MGWebFile *> *now, NSError *error) {
        if (error) { MGShowError(window, error); second(); return; }
        NSMutableDictionary<NSString *, MGWebFile *> *is = [NSMutableDictionary dictionary];
        for (MGWebFile *f in now) is[f->path] = f;
        NSMutableArray<MGWebTask *> *open = [NSMutableArray array];
        for (MGWebTask *t in changed) { MGWebFile *f = is[t->file->path]; if (f && f->state != MGWebSent) { t->file = f; [open addObject:t]; } }
        if (!open.count) { second(); return; }
        BOOL here = [down indexOfObjectIdenticalTo:open[0]] != NSNotFound, gone = [away indexOfObjectIdenticalTo:open[0]] != NSNotFound;
        MGAsk(window, open.count == 1 ? L(@"Somebody has changed this file on the server.") : [NSString stringWithFormat:L(@"Changed on the server in the meantime: %@"), MGFormatCount(open.count)],
              [NSString stringWithFormat:@"%@\n\n%@", [self namesOf:files(open)], L(@"The other version is not lost: the one from the server stays in the history, and the one from here goes to the Trash.")],
              @[here ? L(@"Take from Server") : gone ? L(@"Delete") : L(@"Replace with Mine"), L(@"Leave as It Is")], YES, ^(NSInteger i) {
            if (!i) [again addObjectsFromArray:open];
            second();
        });
    }];
}
@end
