#import "NCPlayer.h"
#import "NCItem.h"
#import "NCLocalization.h"
#import "NCTools.h"
#import "NCUI.h"
#import <AVFoundation/AVFoundation.h>
#import <Accelerate/Accelerate.h>
#import <MediaToolbox/MediaToolbox.h>
#import <stdatomic.h>

enum { FFTSize = 2048, Bars = 56 };

#pragma mark Sound samples

/// The latest samples. Written by the audio thread, read by the screen: a torn read costs one odd frame, a lock could cost a click.
@interface NCSamples : NSObject {
@public
    float ring[FFTSize];
    _Atomic(uint32_t) position;
    double rate;
}
@end
@implementation NCSamples
@end

static void TapInit(MTAudioProcessingTapRef tap, void *info, void **storage) { *storage = info; }
static void TapFinalize(MTAudioProcessingTapRef tap) { CFRelease(MTAudioProcessingTapGetStorage(tap)); }
static void TapPrepare(MTAudioProcessingTapRef tap, CMItemCount max, const AudioStreamBasicDescription *format) {
    ((__bridge NCSamples *)MTAudioProcessingTapGetStorage(tap))->rate = format->mSampleRate;
}
static void TapUnprepare(MTAudioProcessingTapRef tap) {}

static void TapProcess(MTAudioProcessingTapRef tap, CMItemCount frames, MTAudioProcessingTapFlags flags, AudioBufferList *buffers,
                       CMItemCount *framesOut, MTAudioProcessingTapFlags *flagsOut) {
    if (MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, NULL, framesOut) != noErr || !buffers->mNumberBuffers) return;
    __unsafe_unretained NCSamples *s = (__bridge NCSamples *)MTAudioProcessingTapGetStorage(tap);
    const AudioBuffer *first = &buffers->mBuffers[0];
    if (!first->mData || !first->mNumberChannels) return;
    CMItemCount count = MIN(*framesOut, (CMItemCount)(first->mDataByteSize / sizeof(float) / first->mNumberChannels));
    uint32_t at = atomic_load_explicit(&s->position, memory_order_relaxed);
    for (CMItemCount i = 0; i < count; i++) s->ring[at++ & (FFTSize - 1)] = ((const float *)first->mData)[i * first->mNumberChannels];
    atomic_store_explicit(&s->position, at, memory_order_release);
}

#pragma mark Spectrum

typedef NS_ENUM(NSInteger, NCSpectrumStyle) { NCSpectrumBars, NCSpectrumWave, NCSpectrumBoth };

@interface NCSpectrum : NSView
@property NCSamples *samples;
@property NCSpectrumStyle style;
@end

@implementation NCSpectrum {
    vDSP_DFT_Setup _dft;
    float _window[FFTSize], _wave[FFTSize], _level[Bars], _cap[Bars];
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _dft = vDSP_DFT_zop_CreateSetup(NULL, FFTSize, vDSP_DFT_FORWARD);
        vDSP_hann_window(_window, FFTSize, vDSP_HANN_NORM);
    }
    return self;
}
- (void)dealloc { if (_dft) vDSP_DFT_DestroySetup(_dft); }

- (void)analyse {
    NCSamples *s = self.samples;
    if (!s || !_dft) return;
    uint32_t at = atomic_load_explicit(&s->position, memory_order_acquire);
    for (int i = 0; i < FFTSize; i++) _wave[i] = s->ring[(at + i) & (FFTSize - 1)];
    float in[FFTSize], zero[FFTSize] = {0}, re[FFTSize], im[FFTSize];
    vDSP_vmul(_wave, 1, _window, 1, in, 1, FFTSize);
    vDSP_DFT_Execute(_dft, in, zero, re, im);
    double bin = (s->rate ?: 44100) / FFTSize;
    for (int b = 0; b < Bars; b++) {   // logarithmic bands from 40 Hz to 16 kHz
        int from = MAX(1, (int)(40 * pow(400, (double)b / Bars) / bin)), to = MAX(from + 1, (int)(40 * pow(400, (b + 1.0) / Bars) / bin));
        float peak = 0;
        for (int i = from; i < to && i < FFTSize / 2; i++) peak = MAX(peak, hypotf(re[i], im[i]) / (FFTSize / 2));
        float level = MIN(1, MAX(0, (20 * log10f(peak + 1e-7f) + 70) / 60));
        _level[b] = level > _level[b] ? level : _level[b] * 0.86f;
        _cap[b] = MAX(_level[b], _cap[b] - 0.012f);
    }
}

- (void)drawRect:(NSRect)dirty {
    [self analyse];
    NSRect r = NSInsetRect(self.bounds, 12, 12);
    if (self.style != NCSpectrumWave) {
        CGFloat step = r.size.width / Bars;
        for (int b = 0; b < Bars; b++) {
            [[NSColor colorWithHue:0.85 * b / Bars saturation:0.75 brightness:1 alpha:1] set];
            CGFloat x = r.origin.x + b * step;
            NSRectFill(NSMakeRect(x, r.origin.y, step * 0.72, MAX(2, r.size.height * 0.94 * _level[b])));
            NSRectFill(NSMakeRect(x, r.origin.y + r.size.height * 0.94 * _cap[b] + 4, step * 0.72, 2));
        }
    }
    if (self.style != NCSpectrumBars) {
        NSBezierPath *line = [NSBezierPath bezierPath];
        for (int i = 0; i < FFTSize; i += 4) {
            NSPoint p = NSMakePoint(r.origin.x + r.size.width * i / FFTSize, NSMidY(r) + _wave[i] * r.size.height * 0.45);
            if (i) [line lineToPoint:p]; else [line moveToPoint:p];
        }
        line.lineWidth = 1.5;
        [NSColor.whiteColor set];
        [line stroke];
    }
}
@end

#pragma mark Subtitles

@interface NCCue : NSObject { @public double from, to; NSString *text; }
@end
@implementation NCCue
@end

/// Reads .srt and .vtt: both have "time --> time" lines followed by text.
static NSArray<NCCue *> *CuesFrom(NSString *text) {
    double (^seconds)(NSString *) = ^double(NSString *t) {
        double total = 0;
        t = [[t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] componentsSeparatedByString:@" "].firstObject;
        for (NSString *part in [[t stringByReplacingOccurrencesOfString:@"," withString:@"."] componentsSeparatedByString:@":"]) total = total * 60 + part.doubleValue;
        return total;
    };
    NSMutableArray *cues = [NSMutableArray array];
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    for (NSString *block in [text componentsSeparatedByString:@"\n\n"]) {
        NSArray<NSString *> *lines = [block componentsSeparatedByString:@"\n"];
        for (NSUInteger i = 0; i < lines.count; i++) {
            NSArray *times = [lines[i] componentsSeparatedByString:@"-->"];
            if (times.count != 2) continue;
            NCCue *cue = [NCCue new];
            cue->from = seconds(times[0]);
            cue->to = seconds(times[1]);
            NSString *body = [[lines subarrayWithRange:NSMakeRange(i + 1, lines.count - i - 1)] componentsJoinedByString:@"\n"];
            cue->text = [body stringByReplacingOccurrencesOfString:@"<[^>]*>|\\{[^}]*\\}" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, body.length)];
            [cues addObject:cue];
            break;
        }
    }
    return cues;
}

#pragma mark Window

@interface NCVideoView : NSView
@property (nonatomic) AVPlayerLayer *video;
@property (nonatomic) int turns;
@end
@implementation NCVideoView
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
@end

@interface NCPlayerWindow : NSWindow
@end
@implementation NCPlayerWindow
- (void)keyDown:(NSEvent *)event {
    if (![self.windowController performSelector:@selector(handleKey:) withObject:event]) [super keyDown:event];
}
@end

@implementation NCPlayer {
    AVPlayer *_player;
    NCVideoView *_videoView;
    NCSpectrum *_spectrum;
    NSSlider *_seek, *_volume;
    NSTextField *_time, *_subtitle;
    NCButton *_play;
    NSPopUpButton *_speed;
    NSTimer *_timer;
    NSArray<NCCue *> *_cues;
    float _rate;
}

static NSMutableArray<NCPlayer *> *windows;

+ (BOOL)canPlay:(NSString *)path {
    return [@[@"mp4", @"mov", @"m4v", @"3gp", @"mp3", @"m4a", @"aac", @"wav", @"aiff", @"aif", @"flac", @"caf"] containsObject:path.pathExtension.lowercaseString];
}

+ (void)open:(NSString *)path {
    if (!windows) windows = [NSMutableArray array];
    NCPlayer *p = [[self alloc] initWithPath:path];
    [windows addObject:p];
    [p.window makeKeyAndOrderFront:nil];
}

- (instancetype)initWithPath:(NSString *)path {
    NCPlayerWindow *w = [[NCPlayerWindow alloc] initWithContentRect:NSMakeRect(0, 0, 860, 540)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
          backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    NSURL *url = [NSURL fileURLWithPath:path];
    _rate = 1;
    w.delegate = self;
    w.title = path.lastPathComponent;
    w.representedURL = url;
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    w.contentMinSize = NSMakeSize(620, 300);

    AVURLAsset *asset = [AVURLAsset assetWithURL:url];
    AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:asset];
    _player = [AVPlayer playerWithPlayerItem:item];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(ended:) name:AVPlayerItemDidPlayToEndTimeNotification object:item];

    BOOL sound = [NCItem itemWithName:path.lastPathComponent directory:@"" folder:NO]->kind == NCKindAudio;
    NSView *stage;
    if (sound) {
        stage = _spectrum = [NCSpectrum new];
        _spectrum.style = [NSUserDefaults.standardUserDefaults integerForKey:@"spectrum"];
        [asset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self listenTo:tracks.firstObject item:item]; });
        }];
    } else {
        stage = _videoView = [NCVideoView new];
        _videoView.wantsLayer = YES;
        _videoView.video = [AVPlayerLayer playerLayerWithPlayer:_player];
        [_videoView.layer addSublayer:_videoView.video];
        [self loadSubtitles:path];
    }
    stage.wantsLayer = YES;
    stage.layer.backgroundColor = NSColor.blackColor.CGColor;
    [stage setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];

    _subtitle = [NSTextField wrappingLabelWithString:@""];
    _subtitle.font = [NSFont systemFontOfSize:22 weight:NSFontWeightSemibold];
    _subtitle.textColor = NSColor.whiteColor;
    _subtitle.alignment = NSTextAlignmentCenter;
    _subtitle.shadow = ({ NSShadow *s = [NSShadow new]; s.shadowColor = NSColor.blackColor; s.shadowBlurRadius = 4; s; });
    _subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    [stage addSubview:_subtitle];
    [NSLayoutConstraint activateConstraints:@[
        [_subtitle.centerXAnchor constraintEqualToAnchor:stage.centerXAnchor], [_subtitle.bottomAnchor constraintEqualToAnchor:stage.bottomAnchor constant:-18],
        [_subtitle.widthAnchor constraintLessThanOrEqualToAnchor:stage.widthAnchor constant:-40]]];

    NSStackView *all = NCColumn(@[stage, [self controlsForSound:sound]]);
    all.spacing = 0;
    [stage.widthAnchor constraintEqualToAnchor:all.widthAnchor].active = YES;
    w.contentView = all;
    if (sound) [w setContentSize:NSMakeSize(720, 340)];
    [w center];
    _timer = [NSTimer timerWithTimeInterval:sound ? 1 / 60.0 : 0.1 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    [_player play];
    return self;
}

- (NSView *)controlsForSound:(BOOL)sound {
    __weak NCPlayer *me = self;
    _seek = [NSSlider sliderWithValue:0 minValue:0 maxValue:1 target:self action:@selector(seek:)];
    _seek.accessibilityLabel = L(@"Position", @"Pozycja");
    _time = NCLabel(@"0:00 / 0:00", nil);
    _time.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    [_time setContentCompressionResistancePriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _volume = [NSSlider sliderWithValue:1 minValue:0 maxValue:1 target:self action:@selector(volume:)];
    _volume.accessibilityLabel = L(@"Volume", @"Głośność");
    [_volume.widthAnchor constraintEqualToConstant:80].active = YES;
    _play = [NCButton symbol:@"pause.fill" tip:L(@"Play / pause (Space)", @"Odtwórz / pauza (Spacja)") run:^{ [me togglePlay]; }];
    _speed = [NSPopUpButton new];
    for (NSString *s in @[@"0.5×", @"0.75×", @"1×", @"1.25×", @"1.5×", @"2×"]) [_speed addItemWithTitle:s];
    [_speed selectItemAtIndex:2];
    _speed.target = self;
    _speed.action = @selector(speed:);
    _speed.toolTip = L(@"Speed", @"Prędkość");
    NSMutableArray *views = [@[
        [NCButton symbol:@"gobackward.60" tip:L(@"60 s back", @"60 s wstecz") run:^{ [me skip:-60]; }],
        [NCButton symbol:@"gobackward.10" tip:L(@"10 s back (←)", @"10 s wstecz (←)") run:^{ [me skip:-10]; }], _play,
        [NCButton symbol:@"stop.fill" tip:@"Stop" run:^{ [me stop]; }],
        [NCButton symbol:@"goforward.10" tip:L(@"10 s forward (→)", @"10 s dalej (→)") run:^{ [me skip:10]; }],
        [NCButton symbol:@"goforward.60" tip:L(@"60 s forward", @"60 s dalej") run:^{ [me skip:60]; }],
        _time, NCSpacer(), _speed] mutableCopy];
    if (sound) {
        NSSegmentedControl *style = [NSSegmentedControl segmentedControlWithLabels:@[L(@"Bars", @"Słupki"), L(@"Wave", @"Fala"), L(@"Both", @"Oba")]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(style:)];
        style.selectedSegment = _spectrum.style;
        [views addObject:style];
    } else
        [views addObjectsFromArray:@[
            [NCButton symbol:@"captions.bubble" tip:L(@"Subtitles from a file…", @"Napisy z pliku…") run:^{ [me chooseSubtitles]; }],
            [NCButton symbol:@"rotate.right" tip:L(@"Rotate (R, Shift+R)", @"Obróć (R, Shift+R)") run:^{ [me rotate:1]; }],
            [NCButton symbol:@"arrow.up.left.and.arrow.down.right" tip:L(@"Full screen (F)", @"Pełny ekran (F)") run:^{ [me.window toggleFullScreen:nil]; }]]];
    [views addObjectsFromArray:@[[NCButton symbol:@"speaker.wave.2" tip:L(@"Mute (M)", @"Wycisz (M)") run:^{ [me mute]; }], _volume]];
    NSStackView *seekRow = NCRow(@[_seek]);
    NSStackView *column = NCColumn(@[seekRow, NCRow(views)]);
    column.edgeInsets = NSEdgeInsetsMake(8, 14, 10, 14);
    for (NSLayoutConstraint *c in column.constraints) if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == column) c.constant = -28;
    [column setHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationVertical];
    return column;
}

- (void)listenTo:(AVAssetTrack *)track item:(AVPlayerItem *)item {
    if (!track) return;
    NCSamples *samples = [NCSamples new];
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

- (void)loadSubtitles:(NSString *)video {
    for (NSString *ext in @[@"srt", @"vtt"]) {
        NSData *data = [NSData dataWithContentsOfFile:[video.stringByDeletingPathExtension stringByAppendingPathExtension:ext]];
        if (data) { _cues = CuesFrom([NCTools textFromData:data encoding:NULL] ?: @""); return; }
    }
}

- (void)chooseSubtitles {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.message = L(@"Choose an .srt or .vtt file", @"Wybierz plik .srt lub .vtt");
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        NSData *data = r == NSModalResponseOK ? [NSData dataWithContentsOfURL:panel.URL] : nil;
        if (data) self->_cues = CuesFrom([NCTools textFromData:data encoding:NULL] ?: @"");
    }];
}

static double Seconds(CMTime t) { double s = CMTimeGetSeconds(t); return isfinite(s) ? s : 0; }

static NSString *Clock(double t) {
    int s = (int)t;
    return s >= 3600 ? [NSString stringWithFormat:@"%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60] : [NSString stringWithFormat:@"%d:%02d", s / 60, s % 60];
}

- (void)tick:(NSTimer *)timer {
    if (!(self.window.occlusionState & NSWindowOcclusionStateVisible)) return;
    double now = Seconds(_player.currentTime), length = Seconds(_player.currentItem.duration);
    if (length > 0 && !(NSEvent.pressedMouseButtons & 1)) _seek.doubleValue = now / length;
    NSString *time = [NSString stringWithFormat:@"%@ / %@", Clock(now), Clock(length)];
    if (![_time.stringValue isEqualToString:time]) _time.stringValue = time;
    NSString *text = @"";
    for (NCCue *c in _cues) if (now >= c->from && now < c->to) { text = c->text; break; }
    if (![_subtitle.stringValue isEqualToString:text]) _subtitle.stringValue = text;
    _play.image = NCSymbol(_player.rate > 0 ? @"pause.fill" : @"play.fill", _play.toolTip);
    _spectrum.needsDisplay = YES;
}

- (void)seekTo:(double)t { [_player seekToTime:CMTimeMakeWithSeconds(MAX(0, t), 600) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero]; }
- (void)seek:(id)sender { [self seekTo:_seek.doubleValue * Seconds(_player.currentItem.duration)]; }
- (void)skip:(double)s { [self seekTo:Seconds(_player.currentTime) + s]; }
- (void)volume:(id)sender { _player.volume = _volume.floatValue; _player.muted = NO; }
- (void)mute { _player.muted = !_player.muted; }
- (void)rotate:(int)turns { _videoView.turns += turns; }
- (void)stop { [_player pause]; [self seekTo:0]; }
- (void)ended:(NSNotification *)n { dispatch_async(dispatch_get_main_queue(), ^{ [self stop]; }); }
- (void)style:(NSSegmentedControl *)sender {
    _spectrum.style = sender.selectedSegment;
    [NSUserDefaults.standardUserDefaults setInteger:sender.selectedSegment forKey:@"spectrum"];
}
- (void)togglePlay { if (_player.rate > 0) [_player pause]; else _player.rate = _rate; }
- (void)speed:(id)sender {
    _rate = _speed.titleOfSelectedItem.floatValue;
    if (_player.rate > 0) _player.rate = _rate;
}

- (id)handleKey:(NSEvent *)event {
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    switch (key) {
        case ' ': [self togglePlay]; break;
        case NSLeftArrowFunctionKey: [self skip:-10]; break;
        case NSRightArrowFunctionKey: [self skip:10]; break;
        case NSUpArrowFunctionKey: _volume.floatValue += 0.05; [self volume:nil]; break;
        case NSDownArrowFunctionKey: _volume.floatValue -= 0.05; [self volume:nil]; break;
        case 'r': [self rotate:1]; break;
        case 'R': [self rotate:-1]; break;
        case 'f': if (_videoView) [self.window toggleFullScreen:nil]; break;
        case 'm': [self mute]; break;
        case 0x1B: if (self.window.styleMask & NSWindowStyleMaskFullScreen) [self.window toggleFullScreen:nil]; else [self.window close]; break;
        default: return nil;
    }
    return self;
}

- (void)closeTab:(id)sender { [self.window performClose:sender]; }

- (void)windowWillClose:(NSNotification *)n {
    [_timer invalidate];
    [_player pause];
    [_player replaceCurrentItemWithPlayerItem:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    dispatch_async(dispatch_get_main_queue(), ^{ [windows removeObject:self]; });
}
@end
