// The folders that programs of cloud services keep on this Mac, and how much is free in the account when that can be known.
// Nothing here signs in, opens a database of such a program or downloads a file.
#import <Foundation/Foundation.h>

@interface MGCloud : NSObject
@property (readonly) NSString *service;   // "Google Drive"
@property (readonly) NSString *account;   // an address or a firm; nil when it is not known
@property (readonly) NSString *path;
@property (readonly) NSArray<NSString *> *others;   // links that lead to the same folder
/// The service, and the firm or account when there are several of it. An address is never shown whole unless nothing else tells two rows apart.
@property (readonly) NSString *title;
@property (readonly) BOOL isAdded;        // by the user
@property (readonly) BOOL isDisk;         // a disk of its own, whose size is that of the account
@property (readonly) int64_t size, free;  // in the account; -1 when it is not known
@end

@interface MGClouds : NSObject
/// Every folder once, in an order that stays the same. Reads the disk: call off the main thread.
+ (NSArray<MGCloud *> *)cloudsIn:(NSString *)home added:(NSArray<NSDictionary<NSString *, NSString *> *> *)added disks:(NSArray<NSDictionary *> *)disks;
/// The disks of this Mac for the method above: path, kind, size and free. Never waits for one.
+ (NSArray<NSDictionary *> *)disks;
/// Which service a folder with this name belongs to; nil when the name does not say it.
+ (NSString *)serviceOf:(NSString *)name;
/// Whether what macOS tells about sending files there comes from this service. A folder of one cloud may lie in that of another, and the other one
/// speaks only for itself.
+ (BOOL)does:(NSString *)service speakIn:(NSString *)root;
/// All services that have a name here, for a choice.
@property (class, readonly) NSArray<NSString *> *services;
/// The number at the beginning of what `brctl quota` writes; -1 when there is none.
+ (int64_t)freeIn:(NSString *)answer;

/// The clouds of this user. Everything below belongs to the main thread.
@property (class, readonly) MGClouds *shared;
@property (readonly) NSArray<MGCloud *> *all;
/// Without the hidden ones.
@property (readonly) NSArray<MGCloud *> *shown;
/// MEGA and pCloud let their folder be anywhere: the ones whose program is here, but whose folder is not known.
@property (readonly) NSArray<NSString *> *lost;
+ (NSArray<NSString *> *)lostIn:(NSArray<MGCloud *> *)clouds programs:(NSArray<NSString *> *)folders;
- (void)forgetLost:(NSString *)service;
/// Called after something changed.
@property (copy) dispatch_block_t changed;
/// Looks again, in the background. When the last look is younger than `seconds`, only what changed the settings is looked at.
- (void)lookAfter:(NSTimeInterval)seconds;
/// The first look, for which the window may wait a moment, but never longer.
- (void)start;
/// The cloud that a path lies in; `root` gets the part of the path that is the cloud itself.
- (MGCloud *)cloudOf:(NSString *)path root:(NSString **)root;
- (MGCloud *)cloudOf:(NSString *)path;
- (BOOL)isHidden:(MGCloud *)cloud;
- (void)hide:(MGCloud *)cloud hidden:(BOOL)hidden;
- (void)add:(NSString *)folder service:(NSString *)service;
- (void)remove:(MGCloud *)cloud;
@end
