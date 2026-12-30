#import "MGHistory.h"

@implementation MGStep
@end

@implementation MGAction

+ (instancetype)title:(NSString *)title {
    MGAction *a = [self new];
    a.title = title;
    return a;
}

- (instancetype)init {
    if ((self = [super init])) _steps = [NSMutableArray array];
    return self;
}

- (void)add:(MGStepKind)kind from:(NSString *)from to:(NSString *)to {
    MGStep *s = [MGStep new];
    s->kind = kind;
    s->from = from;
    s->to = to;
    [_steps addObject:s];
}

- (void)moved:(NSString *)from to:(NSString *)to { [self add:MGStepMoved from:from to:to]; }
- (void)created:(NSString *)path { [self add:MGStepCreated from:nil to:path]; }
- (void)trashed:(NSString *)path to:(NSString *)trash { [self add:MGStepTrashed from:path to:trash]; }
- (void)removedFolder:(NSString *)path { [self add:MGStepFolderRemoved from:path to:nil]; }
- (void)madeFolder:(NSString *)path { [self add:MGStepFolderMade from:nil to:path]; }
- (void)changed:(NSString *)archive before:(uint64_t)before after:(uint64_t)after {
    [self add:MGStepPacked from:archive to:archive];
    _steps.lastObject->before = before;
    _steps.lastObject->after = after;
}
@end

NSNotificationName const MGFilesMoved = @"MGFilesMoved";

@implementation MGHistory { NSMutableArray<MGAction *> *_undo, *_redo; }

enum { MostActions = 100 };

- (instancetype)init {
    if ((self = [super init])) { _undo = [NSMutableArray array]; _redo = [NSMutableArray array]; }
    return self;
}

- (MGAction *)undoable { return _undo.lastObject; }
- (MGAction *)redoable { return _redo.lastObject; }

- (void)record:(MGAction *)action {
    if (!action.steps.count) return;
    [_undo addObject:action];
    [_redo removeAllObjects];
    if (_undo.count > MostActions) [_undo removeObjectAtIndex:0];
    [NSNotificationCenter.defaultCenter postNotificationName:MGFilesMoved object:self userInfo:@{ @"action": action, @"undone": @NO }];
}

- (void)forget:(MGAction *)action {
    [_undo removeObjectIdenticalTo:action];
    [_redo removeObjectIdenticalTo:action];
}

- (void)forgetArchive:(NSString *)path {
    for (NSMutableArray<MGAction *> *list in @[_undo, _redo]) for (MGAction *a in list.copy) {
        // As a whole: the rest of a move out of it would throw away the only copies.
        for (MGStep *s in a.steps) if (s->kind == MGStepPacked && [s->to isEqualToString:path]) { [list removeObjectIdenticalTo:a]; break; }
    }
}

- (MGAction *)takeForUndo:(BOOL)undo {
    NSMutableArray *list = undo ? _undo : _redo;
    MGAction *action = list.lastObject;
    if (action) [list removeLastObject];
    return action;
}

- (void)finished:(MGAction *)done failed:(MGAction *)failed of:(MGAction *)action undo:(BOOL)undo {
    if (failed.steps.count) [undo ? _undo : _redo addObject:failed];
    if (done.steps.count) [undo ? _redo : _undo addObject:done];
    [NSNotificationCenter.defaultCenter postNotificationName:MGFilesMoved object:self userInfo:@{ @"action": done, @"undone": @(undo), @"from": action }];
}
@end
