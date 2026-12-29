#import "MGPlayer.h"
#import "MGItem.h"
#import "MGLevels.h"
#import "MGLocalization.h"
#import "MGMovie.h"
#import "MGSubtitles.h"
#import "MGTools.h"
#import "MGUI.h"
#import "MGVisuals.h"
#import <AVFoundation/AVFoundation.h>
#import <Accelerate/Accelerate.h>
#import <MediaToolbox/MediaToolbox.h>
#import <VideoToolbox/VideoToolbox.h>
#import <stdatomic.h>
#import <sys/stat.h>

#pragma mark Sound samples

/// The latest samples. Written by the audio thread, read by the screen: a torn read costs one odd frame, a lock could cost a click.
@interface MGSamples : NSObject {
@public
    float ring[MGLevelSamples];
    _Atomic(uint32_t) position;
    double rate;
}
@end
@implementation MGSamples
@end

static void TapInit(MTAudioProcessingTapRef tap, void *info, void **storage) { *storage = info; }
static void TapFinalize(MTAudioProcessingTapRef tap) { CFRelease(MTAudioProcessingTapGetStorage(tap)); }
static void TapPrepare(MTAudioProcessingTapRef tap, CMItemCount max, const AudioStreamBasicDescription *format) {
    ((__bridge MGSamples *)MTAudioProcessingTapGetStorage(tap))->rate = format->mSampleRate;
}
static void TapUnprepare(MTAudioProcessingTapRef tap) {}

static void TapProcess(MTAudioProcessingTapRef tap, CMItemCount frames, MTAudioProcessingTapFlags flags, AudioBufferList *buffers,
                       CMItemCount *framesOut, MTAudioProcessingTapFlags *flagsOut) {
    if (MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, NULL, framesOut) != noErr || !buffers->mNumberBuffers) return;
    __unsafe_unretained MGSamples *s = (__bridge MGSamples *)MTAudioProcessingTapGetStorage(tap);
    const AudioBuffer *first = &buffers->mBuffers[0];
    if (!first->mData || !first->mNumberChannels) return;
    CMItemCount count = MIN(*framesOut, (CMItemCount)(first->mDataByteSize / sizeof(float) / first->mNumberChannels));
    uint32_t at = atomic_load_explicit(&s->position, memory_order_relaxed);
    for (CMItemCount i = 0; i < count; i++) s->ring[at++ & (MGLevelSamples - 1)] = ((const float *)first->mData)[i * first->mNumberChannels];
    atomic_store_explicit(&s->position, at, memory_order_release);
}

#pragma mark Spectrum

typedef NS_ENUM(NSInteger, MGSpectrumStyle) { MGSpectrumBars, MGSpectrumWave, MGSpectrumBoth };

@interface MGSpectrum : NSView
@property MGSamples *samples;
@property MGSpectrumStyle style;
@end

@implementation MGSpectrum {
    MGLevels *_levels;
    float _wave[MGLevelSamples];
    uint32_t _seen;
    CFAbsoluteTime _drawn, _moved;
    CGImageRef _glow;
    BOOL _light;
}

/// The sound since the last picture. When it stops, the bars sink instead of standing still.
- (void)listen {
    MGSamples *s = self.samples;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    uint32_t at = s ? atomic_load_explicit(&s->position, memory_order_acquire) : 0;
    if (at != _seen) { _seen = at; _moved = now; }
    BOOL sound = s && now - _moved < 0.25;
    if (sound) for (int i = 0; i < MGLevelSamples; i++) _wave[i] = s->ring[(at + i) & (MGLevelSamples - 1)];
    if (!_levels) _levels = [MGLevels new];
    [_levels take:sound ? _wave : NULL rate:s ? s->rate : 0 after:MIN(0.1, now - _drawn)];
    _drawn = now;
}

/// All bars at full height, pale at the foot and full at the top, so a bar glows when it rises. Drawn once; a picture only cuts out of it.
- (CGImageRef)glow:(CGSize)size step:(CGFloat)step light:(BOOL)light {
    CGFloat scale = self.window.backingScaleFactor ?: 2;
    if (_glow && light == _light && CGImageGetWidth(_glow) == (size_t)ceil(size.width * scale) && CGImageGetHeight(_glow) == (size_t)ceil(size.height * scale)) return _glow;
    CGImageRelease(_glow);
    _light = light;
    CGColorSpaceRef space = self.window.colorSpace.CGColorSpace;
    CGColorSpaceRef colors = space ? CGColorSpaceRetain(space) : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, ceil(size.width * scale), ceil(size.height * scale), 8, 0, colors, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
    CGContextScaleCTM(c, scale, scale);
    for (int b = 0; b < MGLevelBars; b++) {
        NSColor *color = [self color:b light:light];
        const CGFloat at[] = { 0, 0.45, 0.85, 1 };
        CGGradientRef g = CGGradientCreateWithColors(colors, (__bridge CFArrayRef)@[(id)[color colorWithAlphaComponent:0.3].CGColor, (id)[color colorWithAlphaComponent:0.62].CGColor, (id)color.CGColor, (id)color.CGColor], at);
        CGContextSaveGState(c);
        CGContextClipToRect(c, CGRectMake(b * step, 0, step, size.height));
        CGContextDrawLinearGradient(c, g, CGPointZero, CGPointMake(0, size.height), 0);
        CGContextRestoreGState(c);
        CGGradientRelease(g);
    }
    _glow = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CGColorSpaceRelease(colors);
    return _glow;
}
- (void)dealloc { CGImageRelease(_glow); }

- (NSColor *)color:(int)bar light:(BOOL)light {
    return [NSColor colorWithHue:0.85 * bar / MGLevelBars saturation:light ? 0.85 : 0.75 brightness:light ? 0.72 : 1 alpha:1];
}

- (void)drawBars:(NSRect)r {
    BOOL light = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameAqua];
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    CGFloat step = r.size.width / MGLevelBars, width = step * 0.72, full = r.size.height - 6;
    if (step <= 0 || full <= 0) return;
    // Only rectangles on whole pixels: such a cut costs far less than round shapes. Two short rows on top make a bar round.
    CGRect cut[3 * MGLevelBars];
    CGFloat pixel = 1 / (self.window.backingScaleFactor ?: 2);
    for (int b = 0; b < MGLevelBars; b++) {
        CGRect bar = [self backingAlignedRect:NSMakeRect(r.origin.x + b * step, r.origin.y, width, MAX(2, full * _levels.bars[b])) options:NSAlignAllEdgesNearest];
        CGFloat side = pixel < 1 && bar.size.width > 6 ? 3 : 1, top = CGRectGetMaxY(bar);
        cut[3 * b] = CGRectMake(bar.origin.x, bar.origin.y, bar.size.width, bar.size.height - side * pixel);
        cut[3 * b + 1] = CGRectMake(bar.origin.x + pixel, top - side * pixel, bar.size.width - 2 * pixel, (side - 1) * pixel);
        cut[3 * b + 2] = CGRectMake(bar.origin.x + side * pixel, top - pixel, bar.size.width - 2 * side * pixel, pixel);
        [[self color:b light:light] set];
        NSRectFill(NSMakeRect(bar.origin.x, r.origin.y + full * _levels.caps[b] + 4, bar.size.width, 2));
    }
    CGContextSaveGState(c);
    CGContextClipToRects(c, cut, 3 * MGLevelBars);
    CGContextDrawImage(c, CGRectMake(r.origin.x, r.origin.y, r.size.width, full), [self glow:CGSizeMake(r.size.width, full) step:step light:light]);
    CGContextRestoreGState(c);
}

- (void)drawRect:(NSRect)dirty {
    [self listen];
    NSRect r = NSInsetRect(self.bounds, 12, 12);
    if (self.style != MGSpectrumWave) [self drawBars:r];
    if (self.style != MGSpectrumBars) {
        NSBezierPath *line = [NSBezierPath bezierPath];
        for (int i = 0; i < MGLevelSamples; i += 8) {
            NSPoint p = NSMakePoint(r.origin.x + r.size.width * i / MGLevelSamples, NSMidY(r) + _wave[i] * r.size.height * 0.45);
            if (i) [line lineToPoint:p]; else [line moveToPoint:p];
        }
        line.lineWidth = 1.5;
        [MGTheme.current.text set];
        [line stroke];
    }
}
@end

#pragma mark Position

/// The position in the film. A click anywhere jumps there; the pointer shows the time and the picture of the place below it.
@interface MGSeekBar : NSSlider
/// The place below the pointer from 0 to 1, or -1 when it left.
@property (copy) void (^pointed)(double fraction);
- (double)fractionAt:(CGFloat)x;
- (CGFloat)xOf:(double)fraction;
@end
@implementation MGSeekBar { NSTrackingArea *_pointer; }
- (CGFloat)knob { return ((NSSliderCell *)self.cell).knobThickness; }
- (double)fractionAt:(CGFloat)x { return MIN(1, MAX(0, (x - self.knob / 2) / MAX(1, self.bounds.size.width - self.knob))); }
- (CGFloat)xOf:(double)f { return self.knob / 2 + f * (self.bounds.size.width - self.knob); }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}
- (void)mouseMoved:(NSEvent *)e { [super mouseMoved:e]; if (self.pointed) self.pointed([self fractionAt:[self convertPoint:e.locationInWindow fromView:nil].x]); }
- (void)mouseExited:(NSEvent *)e { if (self.pointed) self.pointed(-1); }
@end

/// Picture and time above the position bar.
@interface MGPeek : NSView
@property (readonly) NSImageView *picture;
@property (readonly) NSTextField *time;
@end
@implementation MGPeek
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    MGPlate *ground = [MGPlate color:MGTheme.current.chrome radius:8];
    ground.frame = self.bounds;
    ground.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:ground];
    _picture = [NSImageView new];
    _picture.imageScaling = NSImageScaleProportionallyUpOrDown;
    _time = [NSTextField labelWithString:@""];
    _time.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightSemibold];
    _time.textColor = MGTheme.current.text;
    _time.alignment = NSTextAlignmentCenter;
    [self addSubview:_picture];
    [self addSubview:_time];
    self.hidden = YES;
    return self;
}
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)layout {
    [super layout];
    NSSize s = self.bounds.size;
    _time.frame = NSMakeRect(0, 4, s.width, 16);
    _picture.frame = NSMakeRect(4, 22, s.width - 8, MAX(0, s.height - 26));
}
@end

#pragma mark Window

@interface MGVideoView : NSView
@property (nonatomic) AVPlayerLayer *video;
@property (nonatomic) int turns;
@property (copy) void (^clicked)(NSInteger count);
@end
@implementation MGVideoView
- (void)setTurns:(int)turns { _turns = turns & 3; self.needsLayout = YES; }
- (void)layout {
    [super layout];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    NSSize s = self.bounds.size;
    _video.affineTransform = CGAffineTransformIdentity;
    _video.bounds = _turns & 1 ? NSMakeRect(0, 0, s.height, s.width) : (NSRect){ .size = s };
    _video.position = NSMakePoint(s.width / 2, s.height / 2);
    _video.affineTransform = CGAffineTransformMakeRotation(-_turns * M_PI_2);
    [CATransaction commit];
}
- (void)mouseUp:(NSEvent *)e { if (self.clicked) self.clicked(e.clickCount); }
@end

/// Everything around the picture. Knows when the pointer moves, for controls that go away on their own.
@interface MGStage : NSView
@property (copy) MGBlock moved;
@end
@implementation MGStage { NSTrackingArea *_pointer; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}
- (void)mouseMoved:(NSEvent *)e { if (self.moved) self.moved(); }
@end

@interface MGPlayerWindow : NSWindow
@end
@implementation MGPlayerWindow
- (void)keyDown:(NSEvent *)event {
    if (![self.windowController performSelector:@selector(handleKey:) withObject:event]) [super keyDown:event];
}
@end

/// What lies on the film has the colour of the window and lets only a trace of a bright picture through.
static NSView *OnPlate(NSView *content, CGFloat radius) {
    NSView *plate = [MGPlate color:MGFade(MGTheme.current.chrome, 0.96) radius:radius];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [plate addSubview:content];
    [NSLayoutConstraint activateConstraints:@[[content.leadingAnchor constraintEqualToAnchor:plate.leadingAnchor], [content.trailingAnchor constraintEqualToAnchor:plate.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:plate.topAnchor], [content.bottomAnchor constraintEqualToAnchor:plate.bottomAnchor]]];
    return plate;
}

static double Seconds(CMTime t) { double s = CMTimeGetSeconds(t); return isfinite(s) ? s : 0; }

static NSString *Clock(double t) {
    int s = (int)t;
    return s >= 3600 ? [NSString stringWithFormat:@"%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60] : [NSString stringWithFormat:@"%d:%02d", s / 60, s % 60];
}

/// YES for a file whose content is only in the cloud. Opening it would wait, without a word, until macOS has downloaded all of it.
static BOOL InCloud(NSString *path) {
    struct stat st;
    return !lstat(path.fileSystemRepresentation, &st) && (st.st_flags & SF_DATALESS);
}

@implementation MGPlayer {
    NSString *_path;
    BOOL _sound;
    AVPlayer *_player;
    AVPlayerItem *_item;
    MGMovie *_movie;              // for films that macOS does not open by itself
    MGStage *_stage;
    MGVideoView *_videoView;
    MGSpectrum *_spectrum;
    NSView *_controls;
    MGSeekBar *_seek;
    NSSlider *_volume;
    NSTextField *_time, *_subtitle;
    NSLayoutConstraint *_subtitleLow, *_subtitleHigh;
    MGButton *_play, *_captions, *_mute;
    NSPopUpButton *_speed;
    NSTimer *_timer;
    float _rate;
    BOOL _ready, _closed;

    // Position
    double _target;               // where the user wants to be, NAN when the film is there
    BOOL _targetExact, _seeking, _dragging, _playAfterDrag;
    MGPeek *_peek;
    AVAssetImageGenerator *_pictures;
    double _peekAt;               // wanted picture in seconds, NAN for none
    BOOL _peeking;

    // Subtitles
    NSArray<MGCue *> *_cues;
    NSArray<NSString *> *_files;  // found beside the film
    NSString *_subtitleFile;
    MGTextTrack *_inside;         // or those from the film itself
    double _delay, _fps;
    AVMediaSelectionGroup *_texts, *_voices;

    // Messages in the middle
    NSView *_message;
    MGProgressBar *_bar;
    NSTextField *_amount;
    NSProgress *_download;
    id _subscriber;
    double _speedNow;
    int64_t _lastBytes;
    CFAbsoluteTime _lastTime, _movedAt;
    NSView *_note;
}

static NSMutableArray<MGPlayer *> *windows;

+ (BOOL)canPlay:(NSString *)path {
    MGKind kind = [MGItem itemWithName:path.lastPathComponent directory:@"" folder:NO]->kind;
    return kind == MGKindVideo || kind == MGKindAudio;
}

+ (void)open:(NSString *)path {
    if (!windows) windows = [NSMutableArray array];
    for (MGPlayer *p in windows) if ([p->_path isEqualToString:path] && !p->_closed) { [p.window makeKeyAndOrderFront:nil]; return; }
    MGPlayer *p = [[self alloc] initWithPath:path window:nil];
    [windows addObject:p];
    [p.window makeKeyAndOrderFront:nil];
}

static NSString *(^beside)(NSString *, NSInteger);
+ (NSString *(^)(NSString *, NSInteger))beside { return beside; }
+ (void)setBeside:(NSString *(^)(NSString *, NSInteger))block { beside = [block copy]; }

- (void)step:(NSInteger)by {
    NSString *path = beside ? beside(_path, by) : nil;
    if (!path) { NSBeep(); return; }
    for (MGPlayer *p in windows) if (p != self && !p->_closed && [p->_path isEqualToString:path]) { [p.window makeKeyAndOrderFront:nil]; return; }
    // The window goes on, so that full screen stays.
    MGPlayerWindow *w = (MGPlayerWindow *)self.window;
    [self finish];
    [windows addObject:[[MGPlayer alloc] initWithPath:path window:w]];
}

- (instancetype)initWithPath:(NSString *)path window:(MGPlayerWindow *)old {
    MGPlayerWindow *w = old ?: [[MGPlayerWindow alloc] initWithContentRect:NSMakeRect(0, 0, 960, 540)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
          backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    _path = [path copy];
    _rate = 1;
    _target = _peekAt = NAN;
    _sound = [MGItem itemWithName:path.lastPathComponent directory:@"" folder:NO]->kind == MGKindAudio;
    w.delegate = self;
    w.title = path.lastPathComponent;
    w.representedURL = [NSURL fileURLWithPath:path];
    w.backgroundColor = MGTheme.current.chrome;
    w.titlebarAppearsTransparent = YES;
    w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    w.contentMinSize = NSMakeSize(700, 300);
    w.releasedWhenClosed = NO;

    __weak MGPlayer *me = self;
    _stage = [MGStage new];
    _stage.wantsLayer = YES;
    _stage.layer.backgroundColor = NSColor.blackColor.CGColor;
    _stage.moved = ^{ [me showControls]; };
    NSView *content;
    if (_sound) {
        content = _spectrum = [MGSpectrum new];
        NSView *ground = [MGPlate color:MGTheme.current.background radius:0];
        ground.frame = _stage.bounds;
        ground.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [_stage addSubview:ground];
        _spectrum.style = [NSUserDefaults.standardUserDefaults integerForKey:@"spectrum"];
    } else {
        content = _videoView = [MGVideoView new];
        _videoView.wantsLayer = YES;
        _videoView.clicked = ^(NSInteger count) {
            [me togglePlay];                                              // the second click takes the first one back
            if (count == 2) [me.window toggleFullScreen:nil];
        };
    }
    _controls = [self controlsView];
    _subtitle = [NSTextField wrappingLabelWithString:@""];
    _subtitle.selectable = NO;
    _subtitle.textColor = NSColor.whiteColor;
    _subtitle.alignment = NSTextAlignmentCenter;
    _subtitle.shadow = ({ NSShadow *s = [NSShadow new]; s.shadowColor = NSColor.blackColor; s.shadowBlurRadius = 5; s.shadowOffset = NSMakeSize(0, -1); s; });
    _peek = [[MGPeek alloc] initWithFrame:NSMakeRect(0, 0, 176, 124)];
    for (NSView *v in @[content, _subtitle, _controls]) { v.translatesAutoresizingMaskIntoConstraints = NO; [_stage addSubview:v]; }
    [_stage addSubview:_peek];
    _subtitleHigh = [_subtitle.bottomAnchor constraintEqualToAnchor:_controls.topAnchor constant:-12];
    _subtitleLow = [_subtitle.bottomAnchor constraintEqualToAnchor:_stage.bottomAnchor constant:-24];
    _subtitleHigh.active = YES;
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:_stage.leadingAnchor], [content.trailingAnchor constraintEqualToAnchor:_stage.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:_stage.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:_sound ? _controls.topAnchor : _stage.bottomAnchor],
        [_controls.leadingAnchor constraintEqualToAnchor:_stage.leadingAnchor], [_controls.trailingAnchor constraintEqualToAnchor:_stage.trailingAnchor],
        [_controls.bottomAnchor constraintEqualToAnchor:_stage.bottomAnchor],
        [_subtitle.centerXAnchor constraintEqualToAnchor:_stage.centerXAnchor], [_subtitle.widthAnchor constraintLessThanOrEqualToAnchor:_stage.widthAnchor constant:-60]]];
    w.contentView = _stage;
    if (!old) {
        [w setContentSize:_sound ? NSMakeSize(760, 340) : NSMakeSize(960, 540)];
        [w center];
    }
    _timer = [NSTimer timerWithTimeInterval:_sound ? 1 / 60.0 : 0.1 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    if (InCloud(path)) [self waitForCloud]; else [self load];
    return self;
}

#pragma mark Opening

- (void)load {
    if (![MGMovie reads:_path]) { [self play:[AVURLAsset assetWithURL:self.window.representedURL]]; return; }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9);
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_AV1);
    });
    NSString *path = _path;
    __weak MGPlayer *me = self;
    __block MGMovie *movie;
    __block NSError *error;
    __block _Atomic(double) part = 0;
    MGBackground(^{ movie = [MGMovie open:path progress:^(double p) { part = p; } cancelled:^BOOL { MGPlayer *s = me; return !s || s->_closed; } error:&error]; }, ^{
        if (self->_closed) return;
        [self clearMessage];
        self->_bar = nil;
        self->_movie = movie;
        if (movie) [self play:[AVURLAsset assetWithURL:movie.url]]; else [self cannotPlay:error.localizedDescription];
    });
    // Usually over before anyone could read it. Large films on slow disks take a moment.
    __block void (^look)(void) = ^{
        MGPlayer *s = me;
        if (!s || s->_closed || movie || error) { look = nil; return; }
        if (!s->_message) {
            s->_bar = [MGProgressBar new];
            [s->_bar.widthAnchor constraintEqualToConstant:380].active = YES;
            [s->_bar.heightAnchor constraintEqualToConstant:8].active = YES;
            [s message:@"film" text:L(@"Finding every picture of the video…") views:@[s->_bar]];
        }
        s->_bar.fraction = part;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), look);
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), look);
}

- (void)clearMessage {
    [_message removeFromSuperview];
    _message = nil;
    _controls.hidden = NO;
}

- (void)play:(AVURLAsset *)asset {
    _item = [AVPlayerItem playerItemWithAsset:asset];
    _player = [AVPlayer playerWithPlayerItem:_item];
    _player.automaticallyWaitsToMinimizeStalling = NO;   // the file is here, there is nothing to wait for
    _player.volume = _volume.floatValue;
    [_item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew context:NULL];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(ended:) name:AVPlayerItemDidPlayToEndTimeNotification object:_item];
    if (_sound) {
        [asset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (!self->_closed) [self listenTo:tracks.firstObject item:self->_item]; });
        }];
        return;
    }
    _videoView.video = [AVPlayerLayer playerLayerWithPlayer:_player];
    [_videoView.layer addSublayer:_videoView.video];
    _videoView.needsLayout = YES;
    _pictures = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
    _pictures.appliesPreferredTrackTransform = YES;
    _pictures.maximumSize = NSMakeSize(336, 336);
    _pictures.requestedTimeToleranceBefore = _pictures.requestedTimeToleranceAfter = kCMTimePositiveInfinity;   // the nearest complete picture is at hand at once
    [asset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
        AVAssetTrack *track = tracks.firstObject;
        BOOL decodes = !track || track.decodable;
        double fps = track.nominalFrameRate;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_closed) return;
            self->_fps = fps;
            if (!decodes) [self cannotPlay:nil]; else [self findSubtitles];
        });
    }];
    void (^group)(AVMediaCharacteristic, void (^)(AVMediaSelectionGroup *)) = ^(AVMediaCharacteristic kind, void (^found)(AVMediaSelectionGroup *)) {
        [asset loadMediaSelectionGroupForMediaCharacteristic:kind completionHandler:^(AVMediaSelectionGroup *g, NSError *error) { dispatch_async(dispatch_get_main_queue(), ^{ found(g); }); }];
    };
    group(AVMediaCharacteristicLegible, ^(AVMediaSelectionGroup *g) { self->_texts = g; });
    group(AVMediaCharacteristicAudible, ^(AVMediaSelectionGroup *g) { self->_voices = g; });
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_closed || object != self->_item || self->_ready) return;
        if (self->_item.status == AVPlayerItemStatusFailed) [self cannotPlay:nil];
        if (self->_item.status == AVPlayerItemStatusReadyToPlay) { self->_ready = YES; [self opened]; }
    });
}

- (void)opened {
    NSSize size = _item.presentationSize;
    NSRect screen = (self.window.screen ?: NSScreen.mainScreen).visibleFrame;
    if (!_sound && size.width > 1 && size.height > 1 && !(self.window.styleMask & NSWindowStyleMaskFullScreen)) {
        CGFloat scale = MIN(1, MIN(screen.size.width * 0.75 / size.width, screen.size.height * 0.75 / size.height));
        [self.window setContentSize:NSMakeSize(MAX(700, size.width * scale), MAX(300, size.height * scale))];
        [self.window center];
    }
    double length = Seconds(_item.duration), before = [[NSUserDefaults.standardUserDefaults dictionaryForKey:@"played"][_path] doubleValue];
    if (before > 0 && before < length) {
        [self seekTo:before exact:YES];
        __weak MGPlayer *me = self;
        [self note:[NSString stringWithFormat:L(@"Continued at %@"), Clock(before)] button:L(@"From the Beginning") run:^{ [me seekTo:0 exact:YES]; }];
    }
    [_player playImmediatelyAtRate:_rate];
}

/// Films are continued where they were left. Short ones and those seen to the end start again.
- (void)rememberPosition {
    if (_sound || !_ready) return;
    double now = self.position, length = Seconds(_item.duration);
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *played = [[d dictionaryForKey:@"played"] mutableCopy] ?: [NSMutableDictionary dictionary];
    [played removeObjectForKey:_path];
    if (length > 300 && now > 30 && now < length * 0.95) {
        if (played.count >= 50) [played removeObjectForKey:played.allKeys.firstObject];
        played[_path] = @(now);
    }
    [d setObject:played forKey:@"played"];
}

/// Text, an optional bar and buttons in the middle instead of the picture.
- (void)message:(NSString *)symbol text:(NSString *)text views:(NSArray<NSView *> *)views {
    [_message removeFromSuperview];
    NSImageView *image = [NSImageView imageViewWithImage:MGSymbol(symbol, nil)];
    image.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:40 weight:NSFontWeightLight];
    image.contentTintColor = MGTheme.current.dim;
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.selectable = NO;
    label.font = [NSFont systemFontOfSize:14];
    label.textColor = MGTheme.current.text;
    label.alignment = NSTextAlignmentCenter;
    label.preferredMaxLayoutWidth = 440;
    NSStackView *all = [NSStackView stackViewWithViews:[@[image, label] arrayByAddingObjectsFromArray:views]];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.spacing = 14;
    all.edgeInsets = NSEdgeInsetsMake(18, 18, 18, 18);
    _message = OnPlate(all, 14);
    _message.translatesAutoresizingMaskIntoConstraints = NO;
    [_stage addSubview:_message];
    [NSLayoutConstraint activateConstraints:@[[_message.centerXAnchor constraintEqualToAnchor:_stage.centerXAnchor],
        [_message.centerYAnchor constraintEqualToAnchor:_stage.centerYAnchor constant:-30], [_message.widthAnchor constraintEqualToConstant:496]]];
    _controls.hidden = YES;
}

/// `why` is a sentence about this film, nil when only macOS knows.
- (void)cannotPlay:(NSString *)why {
    _ready = NO;
    [_player pause];
    __weak MGPlayer *me = self;
    NSURL *url = self.window.representedURL, *app = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:url];
    NSMutableArray *views = [NSMutableArray array];
    if (app && ![app isEqual:NSBundle.mainBundle.bundleURL])
        [views addObject:[MGButton title:[NSString stringWithFormat:L(@"Open in %@"), [NSFileManager.defaultManager displayNameAtPath:app.path].stringByDeletingPathExtension]
                                     run:^{ [NSWorkspace.sharedWorkspace openURL:url]; [me.window performClose:nil]; }]];
    [self message:@"film" text:why ?: [NSString stringWithFormat:L(@"macOS cannot play this %@ file by itself. Another program is needed for it."), _path.pathExtension.uppercaseString] views:views];
}

#pragma mark Cloud

- (void)waitForCloud {
    NSURL *url = self.window.representedURL;
    struct stat st;
    int64_t size = lstat(_path.fileSystemRepresentation, &st) ? 0 : st.st_size;
    NSNumber *free = nil;
    [[NSURL fileURLWithPath:NSHomeDirectory()] getResourceValue:&free forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (free && free.longLongValue < size) {
        [self message:@"externaldrive.badge.exclamationmark" text:[NSString stringWithFormat:L(@"This file is only in the cloud and needs %@ on this Mac. Only %@ are free."), MGFormatBytes(size), MGFormatBytes(free.longLongValue)] views:@[]];
        return;
    }
    _bar = [MGProgressBar new];
    _bar.fraction = -1;
    [_bar.widthAnchor constraintEqualToConstant:380].active = YES;
    [_bar.heightAnchor constraintEqualToConstant:8].active = YES;
    _amount = [NSTextField labelWithString:MGFormatBytes(size)];
    _amount.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    _amount.textColor = MGTheme.current.dim;
    __weak MGPlayer *me = self;
    [self message:@"icloud.and.arrow.down" text:L(@"This file is only in the cloud, to save space on this Mac. macOS downloads all of it before it can be played. You can go on working meanwhile.")
            views:@[_bar, _amount, [MGButton title:L(@"Stop Download") run:^{ [me stopDownload]; }]]];
    _subscriber = [NSProgress addSubscriberForFileURL:url withPublishingHandler:^NSProgressUnpublishingHandler(NSProgress *p) {
        dispatch_async(dispatch_get_main_queue(), ^{ MGPlayer *s = me; if (s) s->_download = p; });
        return nil;
    }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if ([NSFileManager.defaultManager startDownloadingUbiquitousItemAtURL:url error:nil]) return;
        // Clouds of other makers: a coordinated reading makes them bring the file.
        [[[NSFileCoordinator alloc] initWithFilePresenter:nil] coordinateReadingItemAtURL:url options:0 error:nil byAccessor:^(NSURL *u) {}];
    });
}

/// Called ten times a second while the window is open, also when it is covered.
- (void)checkCloud {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - _lastTime < 0.5) return;
    if (!InCloud(_path)) {
        [self endCloud];
        [self clearMessage];
        [self load];
        return;
    }
    NSError *problem = nil;
    NSURL *fresh = [NSURL fileURLWithPath:_path];
    [fresh getResourceValue:&problem forKey:NSURLUbiquitousItemDownloadingErrorKey error:nil];
    int64_t done = _download.completedUnitCount;
    if (_lastTime && _lastBytes && done > _lastBytes) {
        double speed = (done - _lastBytes) / (now - _lastTime);
        _speedNow = _speedNow ? _speedNow * 0.85 + speed * 0.15 : speed;
    }
    _lastTime = now;
    if (done > _lastBytes) _lastBytes = done;
    if (problem) _amount.stringValue = problem.localizedDescription; else [self showDownload];
}

- (void)showDownload {
    int64_t done = _download.completedUnitCount, all = _download.totalUnitCount;
    if (all > 0 && done > 0) {
        _bar.fraction = (double)done / all;
        NSString *text = [NSString stringWithFormat:@"%.0f%%  ·  %@ / %@", 100.0 * done / all, MGFormatBytes(done), MGFormatBytes(all)];
        if (_speedNow > 1) text = [text stringByAppendingFormat:@"  ·  %@/s  ·  %@", MGFormatBytes((int64_t)_speedNow), [NSString stringWithFormat:L(@"%@ left|time"), Clock((all - done) / _speedNow)]];
        _amount.stringValue = text;
    }
}

- (void)endCloud {
    if (_subscriber) [NSProgress removeSubscriber:_subscriber];
    _subscriber = nil;
    _download = nil;
    _bar = nil;
}

- (void)stopDownload {
    [_download cancel];
    [self.window performClose:nil];
}

#pragma mark Controls

- (NSView *)controlsView {
    __weak MGPlayer *me = self;
    _seek = [MGSeekBar sliderWithValue:0 minValue:0 maxValue:1 target:self action:@selector(seek:)];
    _seek.accessibilityLabel = L(@"Position|playback");
    _seek.pointed = ^(double fraction) { [me peek:fraction]; };
    _time = MGLabel(@"0:00 / 0:00", MGTheme.current.text);
    _time.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    [_time setContentCompressionResistancePriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _volume = [NSSlider sliderWithValue:[NSUserDefaults.standardUserDefaults doubleForKey:@"volume"] minValue:0 maxValue:1 target:self action:@selector(volume:)];
    _volume.accessibilityLabel = L(@"Volume|sound");
    [_volume.widthAnchor constraintEqualToConstant:80].active = YES;
    _play = [MGButton symbol:@"pause.fill" tip:L(@"Play / pause (Space)") run:^{ [me togglePlay]; }];
    _mute = [MGButton symbol:@"speaker.wave.2.fill" tip:L(@"Mute (M)") run:^{ [me mute]; }];
    _speed = [NSPopUpButton new];
    for (NSString *s in @[@"0.5×", @"0.75×", @"1×", @"1.25×", @"1.5×", @"2×"]) [_speed addItemWithTitle:MGDecimal(s)];
    [_speed selectItemAtIndex:2];
    _speed.target = self;
    _speed.action = @selector(speed:);
    _speed.toolTip = _speed.accessibilityLabel = L(@"Speed");
    _speed.refusesFirstResponder = _seek.refusesFirstResponder = _volume.refusesFirstResponder = YES;   // the keys belong to the player
    NSMutableArray<NSView *> *views = [@[
        [MGButton symbol:@"gobackward.60" tip:L(@"60 s back (⇧←)") run:^{ [me skip:-60]; }],
        [MGButton symbol:@"gobackward.10" tip:L(@"10 s back (←)") run:^{ [me skip:-10]; }], _play,
        [MGButton symbol:@"stop.fill" tip:@"Stop" run:^{ [me stop]; }],
        [MGButton symbol:@"goforward.10" tip:L(@"10 s forward (→)") run:^{ [me skip:10]; }],
        [MGButton symbol:@"goforward.60" tip:L(@"60 s forward (⇧→)") run:^{ [me skip:60]; }],
        _time, MGSpacer(), _speed] mutableCopy];
    if (_sound) {
        NSSegmentedControl *style = [NSSegmentedControl segmentedControlWithLabels:@[L(@"Bars"), L(@"Wave"), L(@"Both|spectrum")]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(style:)];
        style.selectedSegment = _spectrum.style;
        style.accessibilityLabel = L(@"Picture of the sound");
        [views addObject:style];
    } else {
        _captions = [MGButton symbol:@"captions.bubble" tip:L(@"Subtitles and languages (C)") run:^{ [me showCaptionsMenu]; }];
        [views addObjectsFromArray:@[_captions,
            [MGButton symbol:@"rotate.right" tip:L(@"Rotate (R, Shift+R)") run:^{ [me rotate:1]; }],
            [MGButton symbol:@"arrow.up.left.and.arrow.down.right" tip:L(@"Full screen (F)") run:^{ [me.window toggleFullScreen:nil]; }]]];
    }
    [views addObjectsFromArray:@[_mute, _volume]];
    for (MGButton *b in views) if ([b isKindOfClass:MGButton.class]) {
        b.contentTintColor = MGTheme.current.text;
        b.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:b == _play ? 20 : 15 weight:NSFontWeightMedium];
        [b.widthAnchor constraintGreaterThanOrEqualToConstant:28].active = YES;
    }
    NSStackView *column = MGColumn(@[MGRow(@[_seek]), MGRow(views)]);
    column.edgeInsets = NSEdgeInsetsMake(8, 14, 10, 14);
    for (NSLayoutConstraint *c in column.constraints) if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == column) c.constant = -28;
    [column setHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationVertical];
    return OnPlate(column, 0);
}

/// Over a film the controls go away after a moment without the pointer.
- (void)showControls {
    _movedAt = CFAbsoluteTimeGetCurrent();
    [self hideControls:NO];
}
- (void)hideControls:(BOOL)hide {
    if (_sound || _message || (_controls.alphaValue < 0.5) == hide) return;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = MGMotion() ? 0.2 : 0;
        self->_controls.animator.alphaValue = hide ? 0 : 1;
    }];
    _subtitleHigh.active = _subtitleLow.active = NO;
    (hide ? _subtitleLow : _subtitleHigh).active = YES;
    if (hide) { [self hidePeek]; [NSCursor setHiddenUntilMouseMoves:YES]; }
}

/// A line at the top that goes away by itself.
- (void)note:(NSString *)text button:(NSString *)title run:(MGBlock)run {
    [_note removeFromSuperview];
    NSTextField *label = MGLabel(text, MGTheme.current.text);
    NSMutableArray *views = [NSMutableArray arrayWithObject:label];
    __weak MGPlayer *me = self;
    if (title) [views addObject:[MGButton title:title run:^{ MGPlayer *s = me; run(); if (s) [s->_note removeFromSuperview]; }]];
    NSStackView *row = [NSStackView stackViewWithViews:views];
    row.spacing = 12;
    row.edgeInsets = NSEdgeInsetsMake(8, 14, 8, title ? 8 : 14);
    _note = OnPlate(row, 10);
    _note.translatesAutoresizingMaskIntoConstraints = NO;
    [_stage addSubview:_note];
    [NSLayoutConstraint activateConstraints:@[[_note.centerXAnchor constraintEqualToAnchor:_stage.centerXAnchor], [_note.topAnchor constraintEqualToAnchor:_stage.topAnchor constant:16],
        [_note.widthAnchor constraintLessThanOrEqualToAnchor:_stage.widthAnchor constant:-40]]];
    __weak NSView *shown = _note;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (title ? 6 : 2) * (int64_t)NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [shown removeFromSuperview]; });
}

- (void)listenTo:(AVAssetTrack *)track item:(AVPlayerItem *)item {
    if (!track) return;
    MGSamples *samples = [MGSamples new];
    MTAudioProcessingTapCallbacks callbacks = { kMTAudioProcessingTapCallbacksVersion_0, (void *)CFBridgingRetain(samples),
        TapInit, TapFinalize, TapPrepare, TapUnprepare, TapProcess };
    MTAudioProcessingTapRef tap = NULL;
    if (MTAudioProcessingTapCreate(NULL, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) != noErr) {
        CFRelease(callbacks.clientInfo);
        return;
    }
    AVMutableAudioMixInputParameters *input = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    input.audioTapProcessor = tap;
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[input];
    item.audioMix = mix;
    CFRelease(tap);
    _spectrum.samples = samples;
}

#pragma mark Subtitles

- (void)findSubtitles {
    NSString *path = _path;
    __block NSArray *files;
    __block NSUInteger sure = 0;
    MGBackground(^{ files = [MGSubtitles filesFor:path sure:&sure]; }, ^{
        if (self->_closed) return;
        self->_files = files;
        if (sure) { [self useSubtitles:files[0]]; return; }
        // Subtitles in the language of the user, unless that is what is spoken.
        NSString *mine = [MGLanguage.current componentsSeparatedByString:@"-"][0];
        if (![self->_movie.soundLanguage hasPrefix:mine]) for (MGTextTrack *t in self->_movie.texts) if ([t.language hasPrefix:mine]) { [self useInside:t]; break; }
    });
}

- (void)useSubtitles:(NSString *)file {
    _subtitleFile = file;
    _inside = nil;
    _delay = 0;
    double fps = _fps;
    __block NSArray *cues;
    MGBackground(^{   // the file may be in the cloud as well
        NSData *data = [NSData dataWithContentsOfFile:file];
        cues = data ? [MGSubtitles read:[MGTools textFromData:data encoding:NULL] fps:fps] : nil;
    }, ^{
        if (self->_closed || ![self->_subtitleFile isEqualToString:file]) return;
        self->_cues = cues;
        [self note:cues.count ? [NSString stringWithFormat:L(@"Subtitles: %@"), file.lastPathComponent] : L(@"There are no subtitles in this file.") button:nil run:nil];
    });
}

- (void)useInside:(MGTextTrack *)track {
    _inside = track;
    _cues = track.cues;
    _delay = 0;
    [self note:[NSString stringWithFormat:L(@"Subtitles: %@"), track.name] button:nil run:nil];
}

- (void)noSubtitles {
    _cues = nil;
    _inside = nil;
    _subtitleFile = nil;
    if (_texts) [_item selectMediaOption:nil inMediaSelectionGroup:_texts];
}

- (void)chooseSubtitles {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.message = L(@"Choose a file with subtitles");
    panel.directoryURL = [NSURL fileURLWithPath:_path.stringByDeletingLastPathComponent];
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) { if (r == NSModalResponseOK) [self useSubtitles:panel.URL.path]; }];
}

- (NSMenu *)captionsMenu {
    NSMenu *menu = [NSMenu new];
    NSMenuItem *(^add)(NSString *, SEL, id, BOOL) = ^(NSString *title, SEL action, id value, BOOL on) {
        NSMenuItem *i = [menu addItemWithTitle:title action:action keyEquivalent:@""];
        i.target = self;
        i.representedObject = value;
        i.state = on ? NSControlStateValueOn : NSControlStateValueOff;
        return i;
    };
    AVMediaSelectionOption *inside = _texts ? [_item.currentMediaSelection selectedMediaOptionInMediaSelectionGroup:_texts] : nil;
    add(L(@"No Subtitles"), @selector(pickNone:), nil, !_subtitleFile && !inside && !_inside);
    for (MGTextTrack *t in _movie.texts) add(t.name, @selector(pickText:), t, t == _inside);
    for (NSString *f in _files.count > 20 ? [_files subarrayWithRange:NSMakeRange(0, 20)] : _files) add(f.lastPathComponent, @selector(pickFile:), f, [f isEqualToString:_subtitleFile]);
    if (_subtitleFile && ![_files containsObject:_subtitleFile]) add(_subtitleFile.lastPathComponent, @selector(pickFile:), _subtitleFile, YES);
    for (AVMediaSelectionOption *o in _texts.options) add(o.displayName, @selector(pickInside:), o, [o isEqual:inside]);
    add(L(@"Subtitles from a file…"), @selector(chooseSubtitles), nil, NO);
    if (_cues) {
        [menu addItem:NSMenuItem.separatorItem];
        add(L(@"Subtitles 0.5 s earlier (G)"), @selector(earlier), nil, NO);
        add(L(@"Subtitles 0.5 s later (H)"), @selector(later), nil, NO);
        add(L(@"Larger subtitles"), @selector(larger), nil, NO);
        add(L(@"Smaller subtitles"), @selector(smaller), nil, NO);
    }
    if (_voices.options.count > 1) {
        [menu addItem:NSMenuItem.separatorItem];
        AVMediaSelectionOption *voice = [_item.currentMediaSelection selectedMediaOptionInMediaSelectionGroup:_voices];
        for (AVMediaSelectionOption *o in _voices.options) add([NSString stringWithFormat:L(@"Sound: %@"), o.displayName], @selector(pickVoice:), o, [o isEqual:voice]);
    }
    return menu;
}
- (void)showCaptionsMenu { if (_captions) [self.captionsMenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, _captions.bounds.size.height + 4) inView:_captions]; }
- (void)pickNone:(NSMenuItem *)i { [self noSubtitles]; }
- (void)pickFile:(NSMenuItem *)i { [self noSubtitles]; [self useSubtitles:i.representedObject]; }
- (void)pickInside:(NSMenuItem *)i { [self noSubtitles]; [_item selectMediaOption:i.representedObject inMediaSelectionGroup:_texts]; }
- (void)pickText:(NSMenuItem *)i { [self noSubtitles]; [self useInside:i.representedObject]; }
- (void)pickVoice:(NSMenuItem *)i { [_item selectMediaOption:i.representedObject inMediaSelectionGroup:_voices]; }
- (void)delay:(double)by {
    if (!_cues) return;
    _delay += by;
    [self note:[NSString stringWithFormat:L(@"Subtitles shifted by %+.1f s"), _delay] button:nil run:nil];
}
- (void)earlier { [self delay:-0.5]; }
- (void)later { [self delay:0.5]; }
- (void)resize:(double)by {
    double scale = [NSUserDefaults.standardUserDefaults doubleForKey:@"subtitleScale"] ?: 1;
    [NSUserDefaults.standardUserDefaults setDouble:MIN(2.5, MAX(0.5, scale * by)) forKey:@"subtitleScale"];
}
- (void)larger { [self resize:1.2]; }
- (void)smaller { [self resize:1 / 1.2]; }

- (void)showSubtitleAt:(double)now {
    NSString *text = [MGSubtitles textIn:_cues at:now - _delay] ?: @"";
    double scale = [NSUserDefaults.standardUserDefaults doubleForKey:@"subtitleScale"] ?: 1;
    CGFloat size = round(MAX(16, _stage.bounds.size.height * 0.045) * scale);
    if (_subtitle.font.pointSize != size) _subtitle.font = [NSFont systemFontOfSize:size weight:NSFontWeightSemibold];
    if (![_subtitle.stringValue isEqualToString:text]) _subtitle.stringValue = text;
}

#pragma mark Playing

/// Where the film is, or will be when the last jump has arrived.
- (double)position { return isnan(_target) ? Seconds(_player.currentTime) : _target; }

- (void)tick:(NSTimer *)timer {
    if (_bar) { [self checkCloud]; return; }
    if (!_ready || !(self.window.occlusionState & NSWindowOcclusionStateVisible)) return;
    [self showTime];
    NSString *symbol = _player.rate > 0 || (_dragging && _playAfterDrag) ? @"pause.fill" : @"play.fill";
    if (![_play.image.name isEqualToString:symbol] && ![_play.identifier isEqualToString:symbol]) { _play.image = MGSymbol(symbol, _play.toolTip); _play.identifier = symbol; }
    _spectrum.needsDisplay = YES;
    if (_player.rate > 0 && !_dragging && CFAbsoluteTimeGetCurrent() - _movedAt > 2.5) {
        NSPoint p = [_controls convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
        if (!NSPointInRect(p, _controls.bounds)) [self hideControls:YES];
    } else if (_player.rate == 0) [self hideControls:NO];
}

- (void)showTime {
    double now = self.position, length = Seconds(_item.duration);
    if (length > 0 && !_dragging) _seek.doubleValue = now / length;
    NSString *time = [NSString stringWithFormat:@"%@ / %@", Clock(now), Clock(length)];
    if (![_time.stringValue isEqualToString:time]) _time.stringValue = time;
    [self showSubtitleAt:now];
}

/// Jumps never queue up: while one is on its way only the latest wish is kept. That is why dragging stays smooth in files of any size.
- (void)seekTo:(double)t exact:(BOOL)exact {
    if (!_ready) return;
    double length = Seconds(_item.duration);
    _target = MAX(0, length > 0 ? MIN(t, length - 0.05) : t);
    _targetExact = exact;
    [self showTime];
    if (!_seeking) [self chase];
}
- (void)chase {
    double t = _target;
    BOOL exact = _targetExact;
    _seeking = YES;
    CMTime slack = exact ? kCMTimeZero : kCMTimePositiveInfinity;
    [_player seekToTime:CMTimeMakeWithSeconds(t, 60000) toleranceBefore:slack toleranceAfter:slack completionHandler:^(BOOL finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_seeking = NO;
            if (self->_closed) return;
            if (self->_target != t || self->_targetExact != exact) [self chase];
            else if (!self->_dragging) self->_target = NAN;
        });
    }];
}

/// While the knob moves the nearest complete picture is enough; letting go takes the exact one.
- (void)seek:(id)sender {
    if (!_ready) return;
    BOOL up = NSApp.currentEvent.type != NSEventTypeLeftMouseDragged && NSApp.currentEvent.type != NSEventTypeLeftMouseDown;
    if (!up && !_dragging) {
        _dragging = YES;
        _playAfterDrag = _player.rate > 0;
        [_player pause];
    }
    double fraction = _seek.doubleValue;
    BOOL play = up && _dragging && _playAfterDrag;
    if (up) _dragging = NO;
    [self seekTo:fraction * Seconds(_item.duration) exact:up];
    [self peek:up ? -1 : fraction];
    if (play) [_player playImmediatelyAtRate:_rate];
    _movedAt = CFAbsoluteTimeGetCurrent();
}

- (void)hidePeek {
    _peek.hidden = YES;
    _peekAt = NAN;
    _subtitleHigh.constant = -12;
}
/// Time and picture of a place, -1 hides them. The subtitles make room for them.
- (void)peek:(double)fraction {
    double length = Seconds(_item.duration);
    _movedAt = CFAbsoluteTimeGetCurrent();
    if (fraction < 0 || length <= 0) { [self hidePeek]; return; }
    NSSize picture = _item.presentationSize;
    BOOL film = _pictures && picture.width > 1 && !_dragging;   // while dragging the film itself is the picture
    CGFloat width = film ? 176 : 76, height = film ? 26 + MIN(168, 168 * picture.height / picture.width) : 24;
    CGFloat x = [_seek convertPoint:NSMakePoint([_seek xOf:fraction], 0) toView:_stage].x - width / 2;
    _peek.frame = NSMakeRect(MIN(MAX(6, x), _stage.bounds.size.width - width - 6), NSMaxY(_controls.frame) + 6, width, height);
    _peek.time.stringValue = Clock(fraction * length);
    _peek.picture.hidden = !film;
    _peek.needsLayout = YES;
    _peek.hidden = NO;
    _subtitleHigh.constant = -height - 14;
    if (!film) return;
    _peekAt = fraction * length;
    if (!_peeking) [self fetchPicture];
}
- (void)fetchPicture {
    double t = _peekAt;
    _peeking = YES;
    [_pictures generateCGImageAsynchronouslyForTime:CMTimeMakeWithSeconds(t, 600) completionHandler:^(CGImageRef image, CMTime actual, NSError *error) {
        NSImage *picture = image ? [[NSImage alloc] initWithCGImage:image size:NSZeroSize] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_peeking = NO;
            if (self->_closed) return;
            if (picture) self->_peek.picture.image = picture;
            if (!isnan(self->_peekAt) && self->_peekAt != t) [self fetchPicture];
        });
    }];
}

- (void)skip:(double)s { [self seekTo:self.position + s exact:YES]; [self showControls]; }
- (void)volume:(id)sender {
    _player.volume = _volume.floatValue;
    _player.muted = NO;
    [NSUserDefaults.standardUserDefaults setDouble:_volume.doubleValue forKey:@"volume"];
    [self showVolume];
}
- (void)mute { _player.muted = !_player.muted; [self showVolume]; }
- (void)showVolume { _mute.image = MGSymbol(_player.muted || _volume.doubleValue == 0 ? @"speaker.slash.fill" : @"speaker.wave.2.fill", _mute.toolTip); }
- (void)rotate:(int)turns { _videoView.turns += turns; }
- (void)stop { [_player pause]; [self seekTo:0 exact:YES]; }
- (void)ended:(NSNotification *)n { dispatch_async(dispatch_get_main_queue(), ^{ [self stop]; }); }
- (void)style:(NSSegmentedControl *)sender {
    _spectrum.style = sender.selectedSegment;
    [NSUserDefaults.standardUserDefaults setInteger:sender.selectedSegment forKey:@"spectrum"];
}
- (void)togglePlay {
    if (!_ready) return;
    if (_player.rate > 0) [_player pause]; else [_player playImmediatelyAtRate:_rate];
    [self showControls];
}
- (void)speed:(id)sender {
    _rate = [_speed.titleOfSelectedItem stringByReplacingOccurrencesOfString:@"," withString:@"."].floatValue;
    if (_player.rate > 0) _player.rate = _rate;
}

- (id)handleKey:(NSEvent *)event {
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    double step = event.modifierFlags & NSEventModifierFlagShift ? 60 : 10;
    if (event.modifierFlags & NSEventModifierFlagCommand) return nil;
    switch (key) {
        case ' ': [self togglePlay]; break;
        case NSLeftArrowFunctionKey: [self skip:-step]; break;
        case NSRightArrowFunctionKey: [self skip:step]; break;
        case NSUpArrowFunctionKey: _volume.floatValue += 0.05; [self volume:nil]; break;
        case NSDownArrowFunctionKey: _volume.floatValue -= 0.05; [self volume:nil]; break;
        case NSHomeFunctionKey: [self seekTo:0 exact:YES]; break;
        case NSEndFunctionKey: [self seekTo:Seconds(_item.duration) - 5 exact:YES]; break;
        case '0' ... '9': [self seekTo:Seconds(_item.duration) * (key - '0') / 10 exact:YES]; [self showControls]; break;
        case ',': case '.': [_player pause]; [_item stepByCount:key == '.' ? 1 : -1]; break;
        case 'c': [self showCaptionsMenu]; break;
        case 'g': [self earlier]; break;
        case 'h': [self later]; break;
        case 'r': [self rotate:1]; break;
        case 'R': [self rotate:-1]; break;
        case 'f': if (_videoView) [self.window toggleFullScreen:nil]; break;
        case 'm': [self mute]; break;
        case 'n': [self step:1]; break;
        case 'b': [self step:-1]; break;
        case 0x1B: if (self.window.styleMask & NSWindowStyleMaskFullScreen) [self.window toggleFullScreen:nil]; else [self.window close]; break;
        default: return nil;
    }
    return self;
}

- (void)closeTab:(id)sender { [self.window performClose:sender]; }

- (void)windowWillClose:(NSNotification *)n { [self finish]; }
- (void)finish {
    if (_closed) return;
    [self rememberPosition];
    _closed = YES;
    [_timer invalidate];
    [self endCloud];
    [_pictures cancelAllCGImageGeneration];
    [_player pause];
    [_item removeObserver:self forKeyPath:@"status"];
    [_player replaceCurrentItemWithPlayerItem:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    dispatch_async(dispatch_get_main_queue(), ^{ [windows removeObject:self]; });
}
@end
