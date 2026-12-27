#import "NCHistory.h"

@implementation NCStep
@end

@implementation NCAction

+ (instancetype)title:(NSString *)title {
    NCAction *a = [self new];
    a.title = title;
    return a;
}

- (instancetype)init {
    if ((self = [super init])) _steps = [NSMutableArray array];
    return self;
}

- (void)add:(NCStepKind)kind from:(NSString *)from to:(NSString *)to {
    NCStep *s = [NCStep new];
    s->kind = kind;
    s->from = from;
    s->to = to;
    [_steps addObject:s];
}

- (void)moved:(NSString *)from to:(NSString *)to { [self add:NCStepMoved from:from to:to]; }
- (void)created:(NSString *)path { [self add:NCStepCreated from:nil to:path]; }
- (void)trashed:(NSString *)path to:(NSString *)trash { [self add:NCStepTrashed from:path to:trash]; }
- (void)removedFolder:(NSString *)path { [self add:NCStepFolderRemoved from:path to:nil]; }
@end

@implementation NCHistory { NSMutableArray<NCAction *> *_undo, *_redo; }

enum { MostActions = 100 };

- (instancetype)init {
    if ((self = [super init])) { _undo = [NSMutableArray array]; _redo = [NSMutableArray array]; }
    return self;
}

- (NCAction *)undoable { return _undo.lastObject; }
- (NCAction *)redoable { return _redo.lastObject; }

- (void)record:(NCAction *)action {
    if (!action.steps.count) return;
    [_undo addObject:action];
    [_redo removeAllObjects];
    if (_undo.count > MostActions) [_undo removeObjectAtIndex:0];
}

- (NCAction *)takeForUndo:(BOOL)undo {
    NSMutableArray *list = undo ? _undo : _redo;
    NCAction *action = list.lastObject;
    if (action) [list removeLastObject];
    return action;
}

- (void)finished:(NCAction *)done failed:(NCAction *)failed undo:(BOOL)undo {
    if (failed.steps.count) [undo ? _undo : _redo addObject:failed];
    if (done.steps.count) [undo ? _redo : _undo addObject:done];
}
@end
