#import "MGMediaKeys.h"

// The framework is loaded with the first film, so that the program itself starts without it.
@protocol MGRemote <NSObject>
+ (id)sharedCommandCenter;
+ (id)defaultCenter;
- (id)togglePlayPauseCommand;
- (id)playCommand;
- (id)pauseCommand;
- (id)nextTrackCommand;
- (id)previousTrackCommand;
- (id)addTargetWithHandler:(NSInteger (^)(id event))handler;
- (void)removeTarget:(id)target;
- (void)setNowPlayingInfo:(NSDictionary *)info;
- (void)setPlaybackState:(NSUInteger)state;
@end

@implementation MGMediaKeys { NSMutableArray<NSArray *> *_held; }

static Class Named(NSString *name) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ [[NSBundle bundleWithPath:@"/System/Library/Frameworks/MediaPlayer.framework"] load]; });
    return NSClassFromString(name);
}

- (void)begin {
    if (_held || NSClassFromString(@"MGUITests")) return;
    id<MGRemote> center = [(id)Named(@"MPRemoteCommandCenter") sharedCommandCenter], playing = [(id)Named(@"MPNowPlayingInfoCenter") defaultCenter];
    if (!center) return;
    _held = [NSMutableArray array];
    __weak MGMediaKeys *me = self;
    void (^hear)(id, NSInteger) = ^(id command, NSInteger what) {
        id target = [command addTargetWithHandler:^NSInteger(id event) { dispatch_async(dispatch_get_main_queue(), ^{ if (me.pressed) me.pressed(what); }); return 0; }];
        [self->_held addObject:@[command, target]];
    };
    hear(center.togglePlayPauseCommand, 0);
    hear(center.playCommand, 0);
    hear(center.pauseCommand, 0);
    hear(center.nextTrackCommand, 1);
    hear(center.previousTrackCommand, -1);
    [playing setNowPlayingInfo:@{ @"title": @"MarGib Files" }];
    [playing setPlaybackState:1];
}

- (void)end {
    if (!_held) return;
    for (NSArray *pair in _held) [pair[0] removeTarget:pair[1]];
    _held = nil;
    id<MGRemote> playing = [(id)Named(@"MPNowPlayingInfoCenter") defaultCenter];
    [playing setPlaybackState:3];
    [playing setNowPlayingInfo:nil];
}
@end
