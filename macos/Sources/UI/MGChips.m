#import "MGChips.h"
#import "MGLocalization.h"

@implementation MGChips
- (BOOL)isFlipped { return YES; }
- (void)setWords:(NSArray<NSString *> *)words {
    _words = [words copy];
    __weak MGChips *me = self;
    NSMutableArray *views = [NSMutableArray array];
    for (NSString *p in words) {
        MGButton *b = [MGButton title:self.titleOf ? self.titleOf(p) : p run:^{ if (me.removed) me.removed(p); }];
        b.image = [MGSymbol(@"xmark", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:8 weight:NSFontWeightSemibold]];
        b.imagePosition = NSImageTrailing;
        b.bezelStyle = NSBezelStyleRecessed;
        b.showsBorderOnlyWhileMouseInside = NO;
        b.controlSize = NSControlSizeSmall;
        b.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
        b.toolTip = [NSString stringWithFormat:@"%@: %@", L(@"Remove"), p];
        b.accessibilityLabel = b.toolTip;
        [views addObject:b];
    }
    self.subviews = views;
    [self place];
}
- (void)place {
    enum { Gap = 6 };
    CGFloat x = 0, y = 0, high = 0, width = self.superview ? self.superview.bounds.size.width : self.bounds.size.width;
    for (NSView *v in self.subviews) {
        NSSize size = v.fittingSize;
        size.width = MIN(size.width, width);
        if (x && x + size.width > width) { x = 0; y += high + Gap; }
        v.frame = NSMakeRect(x, y, size.width, size.height);
        x += size.width + Gap;
        high = size.height;
    }
    NSSize all = NSMakeSize(width, y + high);
    if (!NSEqualSizes(all, self.frame.size)) [super setFrameSize:all];
}
- (void)resizeWithOldSuperviewSize:(NSSize)old { [self place]; }
@end
