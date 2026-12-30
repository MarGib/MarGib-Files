#import "MGFrameHeader.h"

@implementation MGFrameHeader
- (void)layout {
    [super layout];
    enum { Gap = 8, LeastName = 60 };
    CGFloat width = self.bounds.size.width, middle = self.bounds.size.height / 2, left = self.window.styleMask & NSWindowStyleMaskFullScreen ? 16 : 90, right = width - 12, all = 0;
    NSMutableArray<MGGitButton *> *seen = [NSMutableArray array];
    for (MGGitButton *b in self.buttons) if (!b.hidden) { [seen addObject:b]; b.imagePosition = NSImageLeading; b.title = b.accessibilityLabel; all += b.fittingSize.width + Gap; }
    CGFloat name = self.name.intrinsicContentSize.width + 6, pill = [self.pill fit:1000];
    for (int round = 0; round < 2; round++) for (MGGitButton *b in seen) {
        if (left + 28 + MIN(name, 160) + MIN(pill, 300) + all + 5 * Gap <= width || !b.title.length || b.stressed != round) continue;
        all -= b.fittingSize.width;
        b.title = @"";
        b.imagePosition = NSImageOnly;
        all += MAX(34, b.fittingSize.width);
    }
    for (MGGitButton *b in seen.reverseObjectEnumerator) {
        NSSize size = b.fittingSize;
        size.width = MAX(size.width, 34);
        b.frame = NSMakeRect(right - size.width, floor(middle - size.height / 2), size.width, size.height);
        right -= size.width + Gap;
    }
    self.sign.frame = NSMakeRect(left, floor(middle - 11), 22, 22);
    left += 28;
    CGFloat room = right - 2 * Gap - left, high = self.name.intrinsicContentSize.height;
    name = MIN(name, MAX(LeastName, room - pill - Gap));
    self.name.frame = NSMakeRect(left, floor(middle - high / 2), name, high);
    left += name + Gap;
    self.pill.frame = NSMakeRect(left, floor(middle - 12), [self.pill fit:MAX(0, right - Gap - left)], 24);
}
- (BOOL)mouseDownCanMoveWindow { return YES; }
@end
