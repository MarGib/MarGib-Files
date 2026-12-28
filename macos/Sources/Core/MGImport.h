// Copies photos and films from a phone or camera so that nothing can stop it for good: a pulled cable, a locked phone or a
// phone that falls silent only makes it wait, and it goes on in the middle of the file where it was.
#import "MGTransfer.h"

@interface MGPhoto : NSObject {
@public
    NSString *key;    // the same after the phone was away and came back
    NSString *name;
    int64_t size;
    time_t date;
}
@end

typedef NS_ENUM(NSInteger, MGPhoneState) {
    MGPhoneAway,      // not connected
    MGPhoneLocked,    // asks for its code, or whether it trusts this Mac
    MGPhoneSilent,    // connected and does not answer
    MGPhoneListing,   // says what it has
    MGPhoneReady,
};

/// Something that has photos. Asked on a background thread; every call may take its time but must return.
@protocol MGPhotoSource <NSObject>
@property (readonly) NSString *name;
@property (atomic, readonly) MGPhoneState state;
/// Complete when ready.
@property (atomic, readonly) NSArray<MGPhoto *> *photos;
/// Some originals may be in iCloud only.
@property (atomic, readonly) BOOL usesCloud;
/// Asks for the list, and again by itself whenever the phone comes back, until `close`.
- (void)open;
- (void)close;
/// Starts over with a phone that is there and does not do what it should.
- (void)reconnect;
/// May return less than asked for. nil or nothing after an error.
- (NSData *)read:(MGPhoto *)photo at:(int64_t)offset length:(int64_t)length error:(NSError **)error;
/// The other way to get a file: whole, written by the system.
- (BOOL)fetch:(MGPhoto *)photo to:(NSString *)path progress:(void (^)(int64_t bytes))progress error:(NSError **)error;
@end

/// What to tell the user while waiting; nil when ready.
NSString *MGPhoneMessage(MGPhoneState state);

@interface MGMissed : NSObject
@property MGPhoto *photo;
@property NSString *reason;
@end

@interface MGImport : NSObject
/// Files that `folder` has already are left alone. `byMonth` sorts into folders such as "2026-12".
/// `completion` runs on the main thread; `missed` lists every photo that did not arrive, with the reason.
+ (MGJob *)photos:(NSArray<MGPhoto *> *)photos from:(id<MGPhotoSource>)source to:(NSString *)folder byMonth:(BOOL)byMonth
       completion:(void (^)(MGJob *job, NSArray<MGMissed *> *missed))completion;
/// The first pause before another try, in seconds. It doubles every time.
@property (class) double patience;
@end
