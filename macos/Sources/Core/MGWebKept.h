// What was on the server of a website before something new took its place, and when. All of it stays on this Mac: next to the pages of
// a site anybody could read it.
#import "MGWeb.h"

typedef NS_ENUM(uint8_t, MGWebKind) { MGWebByHand, MGWebByItself, MGWebRestored, MGWebRemoved, MGWebFetched };

@interface MGWebChange : NSObject
@property (readonly) NSString *path;
@property (readonly) NSString *before, *after;   // the sums of what was there, and of what is there since; nil for nothing, or for what was not kept
@property (readonly) BOOL lost;                  // something was there before, and nobody kept it
+ (instancetype)at:(NSString *)path before:(NSString *)before after:(NSString *)after lost:(BOOL)lost;
@end

@interface MGWebSending : NSObject
@property (readonly) NSDate *when;
@property (readonly) MGWebKind kind;
@property (readonly) NSArray<MGWebChange *> *changes;
@end

/// Safe on many threads.
@interface MGWebKept : NSObject
+ (instancetype)of:(MGWeb *)web;
/// The file with this content; nil when it is not kept any more.
- (NSString *)fileOf:(NSString *)sum;
/// Keeps a copy, which takes no room where the disk can share it. The sum of what is in it.
- (NSString *)keep:(NSString *)file sum:(NSString *)sum;
- (void)note:(NSArray<MGWebChange *> *)changes kind:(MGWebKind)kind;
/// The latest first.
@property (readonly) NSArray<MGWebSending *> *history;
/// Forgets what is older than 30 days and, from the oldest on, what is more than 500 MB. The last content that was sent stays.
- (void)tidy;
/// Everything but the last content.
- (void)clear;
@property (readonly) int64_t size;
@end
