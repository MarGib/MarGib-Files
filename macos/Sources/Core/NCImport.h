// Copies photos and films from a phone or camera so that nothing can stop it for good: a pulled cable, a locked phone or a
// phone that falls silent only makes it wait, and it goes on in the middle of the file where it was.
#import "NCTransfer.h"

@interface NCPhoto : NSObject {
@public
    NSString *key;    // the same after the phone was away and came back
    NSString *name;
    int64_t size;
    time_t date;
}
@end

typedef NS_ENUM(NSInteger, NCPhoneState) {
    NCPhoneAway,      // not connected
    NCPhoneLocked,    // asks for its code, or whether it trusts this Mac
    NCPhoneSilent,    // connected and does not answer
    NCPhoneListing,   // says what it has
    NCPhoneReady,
};

/// Something that has photos. Asked on a background thread; every call may take its time but must return.
@protocol NCPhotoSource <NSObject>
@property (readonly) NSString *name;
@property (atomic, readonly) NCPhoneState state;
/// Complete when ready.
@property (atomic, readonly) NSArray<NCPhoto *> *photos;
/// Some originals may be in iCloud only.
@property (atomic, readonly) BOOL usesCloud;
/// Asks for the list, and again by itself whenever the phone comes back, until `close`.
- (void)open;
- (void)close;
/// Starts over with a phone that is there and does not do what it should.
- (void)reconnect;
/// May return less than asked for. nil or nothing after an error.
- (NSData *)read:(NCPhoto *)photo at:(int64_t)offset length:(int64_t)length error:(NSError **)error;
/// The other way to get a file: whole, written by the system.
- (BOOL)fetch:(NCPhoto *)photo to:(NSString *)path progress:(void (^)(int64_t bytes))progress error:(NSError **)error;
@end

/// What to tell the user while waiting; nil when ready.
NSString *NCPhoneMessage(NCPhoneState state);

@interface NCMissed : NSObject
@property NCPhoto *photo;
@property NSString *reason;
@end

@interface NCImport : NSObject
/// Files that `folder` has already are left alone. `byMonth` sorts into folders such as "2026-12".
/// `completion` runs on the main thread; `missed` lists every photo that did not arrive, with the reason.
+ (NCJob *)photos:(NSArray<NCPhoto *> *)photos from:(id<NCPhotoSource>)source to:(NSString *)folder byMonth:(BOOL)byMonth
       completion:(void (^)(NCJob *job, NSArray<NCMissed *> *missed))completion;
/// The first pause before another try, in seconds. It doubles every time.
@property (class) double patience;
@end
