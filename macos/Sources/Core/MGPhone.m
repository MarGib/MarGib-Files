#import "MGPhone.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import <ImageCaptureCore/ImageCaptureCore.h>
#import <IOKit/IOKitLib.h>

/// An answer that a background thread waits for.
@interface MGReply : NSObject {
@public
    dispatch_semaphore_t arrived;
    NSData *data;
    NSError *error;
    void (^progress)(int64_t);
    _Atomic(CFAbsoluteTime) lastSign;
}
@end
@implementation MGReply
- (instancetype)init { if ((self = [super init])) { arrived = dispatch_semaphore_create(0); lastSign = CFAbsoluteTimeGetCurrent(); } return self; }
@end

@interface MGPhone () <ICCameraDeviceDelegate, ICCameraDeviceDownloadDelegate>
@property (readwrite) NSString *name, *identity;
@property (readwrite) BOOL isCamera;
@property (atomic, readwrite) MGPhoneState state;
@property (atomic, readwrite) NSArray<MGPhoto *> *photos;
@property (atomic, readwrite) BOOL usesCloud, mayDelete;
@property (atomic, readwrite) NSUInteger found;
@end

@implementation MGPhone {
    ICCameraDevice *_device;                            // nil while the phone is away; main thread only
    NSMutableDictionary<NSString *, NSMutableArray<MGPhoto *> *> *_paths;   // guarded by self
    NSMapTable<MGPhoto *, ICCameraFile *> *_files;      // main thread only
    NSInteger _users;
    int _adding;                                        // counts the news about files that came later
    BOOL _listed;                                       // the phone said that its list is complete
    int _reading;                                       // counts the lists, only the last one is of use
    NSCountedSet<NSString *> *_had;                     // folders with files in the last list that was believed; nil before the first
    int _doubts;                                        // lists in a row that were not believed
    MGReply *_download;
    _Atomic(int64_t) _most;                             // one answer brings no more than this; 0 when that is not known
    _Atomic(int) _silences;                             // calls in a row that did not come back
}

/// Seconds without a sign of life after which a call counts as lost.
static const double Patience = 45;

static void OnMain(dispatch_block_t block) { if (NSThread.isMainThread) block(); else dispatch_async(dispatch_get_main_queue(), block); }

/// Deleting works with every phone that was invented for the tests. It stays off until it was tried with files made for that on a real one.
static const BOOL Deletes = NO;

- (void)attach:(ICCameraDevice *)device {
    _device = device;
    device.delegate = self;
    self.name = device.name ?: L(@"Phone");
    self.isCamera = ![[device.productKind ?: @"" lowercaseString] containsString:@"phone"] && ![[device.productKind ?: @"" lowercaseString] containsString:@"pad"] && [device.systemSymbolName containsString:@"camera"];
    self.state = device.accessRestrictedAppleDevice ? MGPhoneLocked : MGPhoneListing;
    _silences = 0;
    _most = 0;
    [self begin];
}

- (void)detach {
    _reading++;
    _listed = NO;
    _device.delegate = nil;
    _device = nil;
    _files = nil;
    self.state = MGPhoneAway;
}

#pragma mark Session

- (void)open { OnMain(^{ if (!self->_users++) [self begin]; }); }
- (void)close {
    OnMain(^{
        if (--self->_users > 0) return;
        if (self->_device.hasOpenSession) [self->_device requestCloseSession];
        self->_files = nil;
        if (self->_device) self.state = self->_device.accessRestrictedAppleDevice ? MGPhoneLocked : MGPhoneListing;
    });
}

- (void)reconnect {
    OnMain(^{
        if (!self->_device || (self.state != MGPhoneReady && self.state != MGPhoneSilent && self.state != MGPhoneEmpty)) return;
        self.state = MGPhoneListing;
        self->_files = nil;
        self->_listed = NO;
        self->_reading++;
        if (self->_device.hasOpenSession) [self->_device requestCloseSession];   // opened again when it is closed
        else [self begin];
    });
}

/// Asks for a session, which makes the phone say what it has.
- (void)begin {
    if (!_device || !_users || self.state == MGPhoneStuck) return;
    if (_device.accessRestrictedAppleDevice) { self.state = MGPhoneLocked; [self beginLater]; return; }
    if (self.state != MGPhoneSilent && !_doubts) self.state = MGPhoneListing;
    // The originals. By default phones turn HEIC and HEVC into JPEG and H.264 while copying, which is slow, loses quality
    // and is what most often makes long copies break off.
    if ([_device.capabilities containsObject:ICCameraDeviceSupportsHEIF]) _device.mediaPresentation = ICMediaPresentationOriginalAssets;
    [_device requestOpenSession];
    // The driver may hang as well. A second try does not help then, only the cable.
    ICCameraDevice *asked = _device;
    __weak MGPhone *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * Patience * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MGPhone *phone = me;
        if (phone && phone->_device == asked && phone->_users && !asked.hasOpenSession && (phone.state == MGPhoneListing || phone.state == MGPhoneEmpty)) phone.state = MGPhoneStuck;
    });
}

- (void)beginLater {
    // Another program is left in peace for longer and longer.
    static const double Pauses[] = { 2, 5, 15, 30 };
    double pause = Pauses[MIN(MAX(_doubts, 1), 4) - 1] * MGImport.patience;
    __weak MGPhone *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(pause * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MGPhone *phone = me;
        if (phone && phone->_device && !phone->_device.hasOpenSession && phone.state != MGPhoneReady) [phone begin];
    });
}

- (void)device:(ICDevice *)device didOpenSessionWithError:(NSError *)error {
    if (device != _device) return;
    if (!error || error.code == ICReturnConnectionSessionAlreadyOpen) {
        if (self.state != MGPhoneReady && !_doubts) self.state = MGPhoneListing;
        if (error && _device.contentCatalogPercentCompleted >= 100) [self deviceDidBecomeReadyWithCompleteContentCatalog:_device];
        return;
    }
    BOOL locked = error.code == ICReturnDeviceIsPasscodeLocked || error.code == ICReturnConnectionNotAuthorizedToOpenDevice || error.code == ICReturnDeviceCouldNotPair || _device.accessRestrictedAppleDevice;
    BOOL busy = error.code == ICReturnConnectionFailedToOpenDevice || error.code == ICReturnConnectionFailedToOpen;
    self.state = locked ? MGPhoneLocked : busy ? MGPhoneBusy : MGPhoneSilent;
    [self beginLater];
}

- (void)device:(ICDevice *)device didCloseSessionWithError:(NSError *)error {
    if (device != _device || !_users) return;
    if (self.state == MGPhoneReady) self.state = MGPhoneListing;
    [self beginLater];
}

- (void)deviceDidBecomeReadyWithCompleteContentCatalog:(ICCameraDevice *)device {
    if (device != _device || !_users) return;
    _listed = YES;
    NSMapTable *files = [NSMapTable mapTableWithKeyOptions:NSMapTableStrongMemory | NSMapTableObjectPointerPersonality valueOptions:NSMapTableStrongMemory];
    NSHashTable *seen = [NSHashTable hashTableWithOptions:NSHashTableObjectPointerPersonality];
    NSMutableDictionary<NSString *, NSMutableArray<MGPhoto *> *> *paths = [NSMutableDictionary dictionary];
    NSMapTable<ICCameraFolder *, NSString *> *folders = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableArray<MGPhoto *> *photos = [NSMutableArray array];
    NSString *(^clean)(NSString *) = ^(NSString *name) {   // a name is only a name, never a way to another folder
        return [[name stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByReplacingOccurrencesOfString:@"\0" withString:@""];
    };
    NSString *(^folderOf)(ICCameraItem *) = ^(ICCameraItem *item) {
        ICCameraFolder *folder = item.parentFolder;
        NSString *path = folder ? [folders objectForKey:folder] : @"";
        if (path) return path;
        path = @"";
        int depth = 0;
        for (ICCameraFolder *f = folder; f && f != (id)f.parentFolder && depth++ < 32; f = f.parentFolder) if (f.name.length) path = [clean(f.name) stringByAppendingPathComponent:path];
        [folders setObject:path forKey:folder];
        return path;
    };
    void (^add)(ICCameraItem *) = ^(ICCameraItem *item) {
        if (![item isKindOfClass:ICCameraFile.class] || [seen containsObject:item]) return;
        [seen addObject:item];
        ICCameraFile *file = (ICCameraFile *)item;
        NSString *own = clean(file.name ?: file.originalFilename), *name = clean(file.originalFilename ?: file.name);
        if (!own.length || [name hasPrefix:@"."] || [own hasPrefix:@"."]) return;   // also ".temp-….mp4", with which a camera begins a film
        // PTP tells sizes in 32 bits: the largest number means "larger than that".
        MGPhoto *p = [MGPhoto path:[folderOf(item) stringByAppendingPathComponent:own] size:file.fileSize == UINT32_MAX || file.fileSize < 0 ? MGUnknownSize : file.fileSize
                              date:(time_t)(file.fileModificationDate ?: file.modificationDate ?: file.creationDate).timeIntervalSince1970];
        if (name.length) p->name = name;
        [files setObject:file forKey:p];
        NSMutableArray *same = paths[p->path];
        if (same) [same addObject:p]; else paths[p->path] = [NSMutableArray arrayWithObject:p];
        [photos addObject:p];
    };
    NSArray<ICCameraItem *> *items = device.mediaFiles;
    int turn = ++_reading;
    [self take:items from:0 turn:turn add:add done:^{
        if (!device.hasOpenSession) return;   // it went away meanwhile, and the list may be torn off
        NSCountedSet<NSString *> *has = [NSCountedSet set];
        for (MGPhoto *p in photos) [has addObject:p.folder];
        if ([self doubts:has]) {
            self->_doubts++;
            self->_listed = NO;
            self->_files = nil;
            self.state = MGPhoneEmpty;
            [device requestCloseSession];   // the next one begins after a pause and brings a new list
            return;
        }
        self->_doubts = 0;
        self->_had = has;
        self->_files = files;
        @synchronized (self) { self->_paths = paths; }
        self.found = photos.count;
        self.usesCloud = device.iCloudPhotosEnabled;
        // Nobody has tried yet what an iPhone does with the other files of a photo, so its files stay.
        NSString *kind = device.productKind.lowercaseString;
        BOOL apple = device.usbVendorID == 0x05ac || [kind hasPrefix:@"ip"];
        self.mayDelete = Deletes && !apple && [device.capabilities containsObject:ICCameraDeviceCanDeleteOneFile];
        self.photos = photos;
        self.state = MGPhoneReady;
    }];
}

/// While another program reads from a phone, some phones give an empty list, and no error. So a phone without any files is never believed,
/// except when this program has deleted the last one. A folder that has lost all its files is, when it stays so: they may have been deleted.
- (BOOL)doubts:(NSCountedSet<NSString *> *)has {
    if (!has.count) return !_had || _had.count;
    if (_doubts >= 3) return NO;
    for (NSString *folder in _had) if (![has containsObject:folder]) return YES;
    return NO;
}

/// Fifty thousand files take a moment, and the window must not wait: a few milliseconds of work, then it is the turn of the others.
- (void)take:(NSArray<ICCameraItem *> *)items from:(NSUInteger)i turn:(int)turn add:(void (^)(ICCameraItem *))add done:(dispatch_block_t)done {
    for (CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + 0.004; i < items.count && CFAbsoluteTimeGetCurrent() < end; i++) {
        @autoreleasepool {
            ICCameraItem *item = items[i];
            add(item);
            // The film of a Live Photo, the RAW next to a JPEG, the edits.
            if ([item isKindOfClass:ICCameraFile.class]) for (ICCameraItem *more in ((ICCameraFile *)item).sidecarFiles) add(more);
        }
    }
    if (i >= items.count) { done(); return; }
    dispatch_async(dispatch_get_main_queue(), ^{ if (turn == self->_reading && self->_device && self->_users) [self take:items from:i turn:turn add:add done:done]; });
}

- (NSArray<MGPhoto *> *)at:(NSString *)path { @synchronized (self) { return _paths[path].copy; } }

- (void)cameraDeviceDidRemoveAccessRestriction:(ICDevice *)device {
    if (device != _device) return;
    self.state = MGPhoneListing;
    if (_device.hasOpenSession) [self reopen]; else [self begin];
}
- (void)cameraDeviceDidEnableAccessRestriction:(ICDevice *)device { if (device == _device) self.state = MGPhoneLocked; }
/// After a lock the files of the old session may no longer answer.
- (void)reopen { [_device requestCloseSession]; }

- (void)didRemoveDevice:(ICDevice *)device { if (device == _device) [self detach]; }
/// Some phones call their list complete and go on with it. It is taken again when nothing more comes.
- (void)cameraDevice:(ICCameraDevice *)camera didAddItems:(NSArray<ICCameraItem *> *)items {
    if (camera != _device || !_listed) return;
    int turn = ++_adding;
    __weak MGPhone *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        MGPhone *phone = me;
        if (phone && turn == phone->_adding && phone->_listed && phone->_device == camera && camera.hasOpenSession) [phone deviceDidBecomeReadyWithCompleteContentCatalog:camera];
    });
}
- (void)cameraDevice:(ICCameraDevice *)camera didRemoveItems:(NSArray<ICCameraItem *> *)items {}
- (void)cameraDevice:(ICCameraDevice *)camera didRenameItems:(NSArray<ICCameraItem *> *)items {}
- (void)cameraDevice:(ICCameraDevice *)camera didReceiveThumbnail:(CGImageRef)thumbnail forItem:(ICCameraItem *)item error:(NSError *)error {}
- (void)cameraDevice:(ICCameraDevice *)camera didReceiveMetadata:(NSDictionary *)metadata forItem:(ICCameraItem *)item error:(NSError *)error {}
- (BOOL)cameraDevice:(ICCameraDevice *)camera shouldGetThumbnailOfItem:(ICCameraItem *)item { return NO; }
- (BOOL)cameraDevice:(ICCameraDevice *)camera shouldGetMetadataOfItem:(ICCameraItem *)item { return NO; }
- (void)cameraDeviceDidChangeCapability:(ICCameraDevice *)camera {}
- (void)cameraDevice:(ICCameraDevice *)camera didReceivePTPEvent:(NSData *)event {}

#pragma mark Files

/// NO when nothing came: too late, or the phone went away.
- (BOOL)wait:(MGReply *)reply {
    while (dispatch_semaphore_wait(reply->arrived, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5))) {
        if (self.state == MGPhoneAway || self.state == MGPhoneStuck) return NO;
        if (CFAbsoluteTimeGetCurrent() - reply->lastSign < Patience) continue;
        // The call is left alone. One new session may help; when that one does not answer either, its driver hangs.
        OnMain(^{
            if (!self->_device) return;
            self.state = ++self->_silences > 1 ? MGPhoneStuck : MGPhoneSilent;
            [self reconnect];
        });
        return NO;
    }
    if (!reply->error) _silences = 0;
    return YES;
}

/// The file of this session; photos from an older one are found by their path. Main thread.
- (ICCameraFile *)fileOf:(MGPhoto *)photo {
    ICCameraFile *file = [_files objectForKey:photo];
    if (file || !_device) return file;
    MGPhoto *same = nil;
    for (MGPhoto *p in _paths[photo->path]) if (p->size == photo->size && p->date == photo->date) same = p;
    return same ? [_files objectForKey:same] : nil;
}

- (NSData *)read:(MGPhoto *)photo at:(int64_t)offset length:(int64_t)length error:(NSError **)error {
    while (YES) {
        int64_t most = _most, now = most ? MIN(most, length) : length;
        MGReply *reply = [MGReply new];
        dispatch_async(dispatch_get_main_queue(), ^{
            ICCameraFile *file = [self fileOf:photo];
            if (!file) { reply->error = MGError(L(@"The photo is no longer on the phone.")); dispatch_semaphore_signal(reply->arrived); return; }
            [self->_device requestReadDataFromFile:file atOffset:offset length:now readDelegate:self
                               didReadDataSelector:@selector(didReadData:fromFile:error:contextInfo:) contextInfo:(void *)CFBridgingRetain(reply)];
        });
        if (![self wait:reply]) return nil;
        if (reply->error.code == ICReturnCodeObjectDataRequestTooLarge && now > 64 << 10) { _most = now / 2; continue; }
        if (error) *error = reply->error;
        return reply->error ? nil : reply->data;
    }
}

- (void)didReadData:(NSData *)data fromFile:(ICCameraFile *)file error:(NSError *)error contextInfo:(void *)context {
    MGReply *reply = CFBridgingRelease(context);
    reply->data = data;
    reply->error = error;
    dispatch_semaphore_signal(reply->arrived);
}

- (BOOL)fetch:(MGPhoto *)photo to:(NSString *)path progress:(void (^)(int64_t))progress error:(NSError **)error {
    MGReply *reply = [MGReply new];
    reply->progress = progress;
    dispatch_async(dispatch_get_main_queue(), ^{
        ICCameraFile *file = [self fileOf:photo];
        if (!file) { reply->error = MGError(L(@"The photo is no longer on the phone.")); dispatch_semaphore_signal(reply->arrived); return; }
        self->_download = reply;
        NSDictionary *options = @{ ICDownloadsDirectoryURL: [NSURL fileURLWithPath:path.stringByDeletingLastPathComponent], ICSaveAsFilename: path.lastPathComponent, ICOverwrite: @YES };
        [self->_device requestDownloadFile:file options:options downloadDelegate:self
                       didDownloadSelector:@selector(didDownloadFile:error:options:contextInfo:) contextInfo:(void *)CFBridgingRetain(reply)];
    });
    if (![self wait:reply]) {
        // Only for a phone that does not answer anyway: one that is interrupted may never answer again.
        OnMain(^{ if (self->_download == reply) { self->_download = nil; [self->_device cancelDownload]; } });
        return NO;
    }
    if (error) *error = reply->error;
    return !reply->error;
}

- (void)didReceiveDownloadProgressForFile:(ICCameraFile *)file downloadedBytes:(off_t)bytes maxBytes:(off_t)max {
    if (!_download) return;
    _download->lastSign = CFAbsoluteTimeGetCurrent();
    if (_download->progress) _download->progress(bytes);
}

- (void)didDownloadFile:(ICCameraFile *)file error:(NSError *)error options:(NSDictionary *)options contextInfo:(void *)context {
    MGReply *reply = CFBridgingRelease(context);
    if (_download == reply) _download = nil;
    // The system may have chosen another name.
    NSString *folder = [options[ICDownloadsDirectoryURL] path], *saved = options[ICSavedFilename], *wanted = options[ICSaveAsFilename];
    if (!error && saved && wanted && ![saved isEqualToString:wanted]) {
        NSString *to = [folder stringByAppendingPathComponent:wanted];
        [MGFileOps rename:[folder stringByAppendingPathComponent:saved.lastPathComponent] to:to error:&error];
    }
    reply->error = error;
    dispatch_semaphore_signal(reply->arrived);
}

- (BOOL)remove:(MGPhoto *)photo error:(NSError **)error {
    MGReply *reply = [MGReply new];
    dispatch_async(dispatch_get_main_queue(), ^{
        ICCameraFile *file = [self fileOf:photo];
        if (!file || !self.mayDelete) { reply->error = MGError(L(@"The photo is no longer on the phone.")); dispatch_semaphore_signal(reply->arrived); return; }
        [self->_device requestDeleteFiles:@[file] deleteFailed:^(NSDictionary *failed) {} completion:^(NSDictionary<ICDeleteResult, NSArray<ICCameraItem *> *> *result, NSError *e) {
            reply->error = e ?: [result[ICDeleteSuccessful] containsObject:file] ? nil : MGError(L(@"The phone did not delete it."));
            if (!reply->error) [self->_had removeObject:photo.folder];
            dispatch_semaphore_signal(reply->arrived);
        }];
    });
    if (![self wait:reply]) return NO;
    if (error) *error = reply->error;
    return !reply->error;
}

- (NSData *)pictureOf:(MGPhoto *)photo {
    MGReply *reply = [MGReply new];
    dispatch_async(dispatch_get_main_queue(), ^{
        ICCameraFile *file = [self fileOf:photo];
        if (!file) { dispatch_semaphore_signal(reply->arrived); return; }
        [file requestThumbnailDataWithOptions:nil completion:^(NSData *data, NSError *error) {
            reply->data = data;
            dispatch_semaphore_signal(reply->arrived);
        }];
    });
    return [self wait:reply] ? reply->data : nil;
}
@end

@interface MGPhones () <ICDeviceBrowserDelegate>
@end

@implementation MGPhones {
    ICDeviceBrowser *_browser;
    NSMutableArray<MGPhone *> *_phones;
    NSMapTable<NSString *, MGPhone *> *_known;   // a phone that comes back is the same object, so a waiting copy goes on
}

+ (MGPhones *)shared {
    static MGPhones *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [self new]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) { _phones = [NSMutableArray array]; _known = [NSMapTable strongToWeakObjectsMapTable]; }
    return self;
}
- (NSArray *)phones { return _phones.copy; }

- (MGPhone *)phone:(NSString *)identity name:(NSString *)name {
    MGPhone *phone = [_known objectForKey:identity];
    if (phone) return phone;
    phone = [MGPhone new];
    phone.identity = identity;
    phone.name = name;
    [_known setObject:phone forKey:identity];
    return phone;
}

- (void)start {
    if (_browser) return;
    _browser = [ICDeviceBrowser new];
    _browser.delegate = self;
    _browser.browsedDeviceTypeMask = (ICDeviceTypeMask)(ICDeviceTypeMaskCamera | ICDeviceLocationTypeMaskLocal);
    [_browser start];
}

static NSString *Identity(ICDevice *d) { return d.serialNumberString ?: d.persistentIDString ?: d.UUIDString ?: d.name ?: @""; }

- (void)deviceBrowser:(ICDeviceBrowser *)browser didAddDevice:(ICDevice *)device moreComing:(BOOL)more {
    if (![device isKindOfClass:ICCameraDevice.class]) return;
    // Memory cards are disks and shown as such.
    if ([device.transportType isEqualToString:ICTransportTypeMassStorage]) return;
    NSString *identity = Identity(device);
    MGPhone *phone = [_known objectForKey:identity] ?: [MGPhone new];
    [_known setObject:phone forKey:identity];
    phone.identity = identity;
    [phone attach:(ICCameraDevice *)device];
    if (![_phones containsObject:phone]) [_phones addObject:phone];
    if (self.changed) self.changed(phone);
}

- (void)deviceBrowser:(ICDeviceBrowser *)browser didRemoveDevice:(ICDevice *)device moreGoing:(BOOL)more {
    MGPhone *phone = [_known objectForKey:Identity(device)];
    if (!phone) return;
    [phone detach];
    [_phones removeObject:phone];
    if (self.changed) self.changed(nil);
}
@end

MGCableMaker MGPhoneOnCable(void) {
    // Makers of phones that make hardly anything else for USB
    static const int makers[] = { 0x18d1, 0x2717, 0x12d1, 0x2a70, 0x22d9, 0x0fce, 0x1004, 0x0bb4, 0x22b8, 0x0421, 0x2e04, 0x19d2, 0x2d95, 0x2ae5 };
    io_iterator_t all = 0;
    MGCableMaker found = MGCableNothing;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &all)) return found;
    for (io_service_t one; (one = IOIteratorNext(all)); IOObjectRelease(one)) {
        int vendor = [CFBridgingRelease(IORegistryEntryCreateCFProperty(one, CFSTR("idVendor"), NULL, 0)) intValue];
        int product = [CFBridgingRelease(IORegistryEntryCreateCFProperty(one, CFSTR("idProduct"), NULL, 0)) intValue];
        // Apple and Samsung make also keyboards, screens and disks.
        if (vendor == 0x05ac && product >> 8 == 0x12) found = MGCableApple;
        else if (vendor == 0x04e8 && product >> 8 == 0x68) found = MGCableOther;
        else for (size_t i = 0; i < sizeof makers / sizeof *makers; i++) if (makers[i] == vendor) found = MGCableOther;
    }
    IOObjectRelease(all);
    return found;
}
