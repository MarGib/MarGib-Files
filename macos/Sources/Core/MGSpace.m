#import "MGSpace.h"

NSNotificationName const MGSpaceChanged = @"MGSpaceChanged";

@implementation MGSpaces
static NSMutableDictionary<NSString *, id<MGSpace>> *spaces;
static NSMutableDictionary<NSString *, id<MGSpace> (^)(NSString *)> *makers;

+ (void)initialize {
    if (spaces) return;
    spaces = [NSMutableDictionary dictionary];
    makers = [NSMutableDictionary dictionary];
}

+ (BOOL)canCopy:(NSString *)path { return [(id)[self of:path] conformsToProtocol:@protocol(MGLoads)]; }
+ (id<MGSpace>)of:(NSString *)path {
    if (!path.length || [path characterAtIndex:0] == '/') return nil;
    NSUInteger slash = [path rangeOfString:@"/"].location, colon = [path rangeOfString:@":"].location;
    if (colon == NSNotFound || slash < colon) return nil;
    NSString *key = slash == NSNotFound ? path : [path substringToIndex:slash];
    @synchronized (self) {
        id<MGSpace> space = spaces[key], (^make)(NSString *) = makers[[key substringToIndex:colon + 1]];
        if (!space && make && (space = make(key))) spaces[key] = space;
        return space;
    }
}

+ (void)add:(id<MGSpace>)space { @synchronized (self) { spaces[space.key] = space; } }
+ (void)kind:(NSString *)kind made:(id<MGSpace> (^)(NSString *))make { @synchronized (self) { makers[kind] = [make copy]; } }
@end
