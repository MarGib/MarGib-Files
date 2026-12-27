#import "NCPhone.h"
#import "NCFileOps.h"
#import "NCLocalization.h"
#import <ImageCaptureCore/ImageCaptureCore.h>

/// An answer that a background thread waits for.
@interface NCReply : NSObject {
@public
    dispatch_semaphore_t arrived;
    NSData *data;
    NSError *error;
    void (^progress)(int64_t);
    _Atomic(CFAbsoluteTime) lastSign;
}
@end
@implementation NCReply
- (instancetype)init { if ((self = [super init])) { arrived = dispatch_semaphore_create(0); lastSign = CFAbsoluteTimeGetCurrent(); } return self; }
@end

@interface NCPhone () <ICCameraDeviceDelegate, ICCameraDeviceDownloadDelegate>
@property (readwrite) NSString *name;
@property (readwrite) BOOL isCamera;
@property (atomic, readwrite) NCPhoneState state;
@property (atomic, readwrite) NSArray<NCPhoto *> *photos;
@property (atomic, readwrite) BOOL usesCloud;
@end

@implementation NCPhone {
    ICCameraDevice *_device;                            // nil while the phone is away; main thread only
    NSDictionary<NSString *, ICCameraFile *> *_files;   // main thread only
    NSInteger _users;
    NCReply *_download;
}

/// Seconds without a sign of life after which a reading counts as failed.
static const double Patience = 45;

static void OnMain(dispatch_block_t block) { if (NSThread.isMainThread) block(); else dispatch_async(dispatch_get_main_queue(), block); }

- (void)attach:(ICCameraDevice *)device {
    _device = device;
    device.delegate = self;
    self.name = device.name ?: L(@"Phone");
    self.isCamera = ![[device.productKind ?: @"" lowercaseString] containsString:@"phone"] && ![[device.productKind ?: @"" lowercaseString] containsString:@"pad"] && [device.systemSymbolName containsString:@"camera"];
    self.state = device.accessRestrictedAppleDevice ? NCPhoneLocked : NCPhoneListing;
    [self begin];
}

- (void)detach {
    _device.delegate = nil;
    _device = nil;
    _files = nil;
    self.state = NCPhoneAway;
}

#pragma mark Session

- (void)open { OnMain(^{ if (!self->_users++) [self begin]; }); }
- (void)close {
    OnMain(^{
        if (--self->_users > 0) return;
        if (self->_device.hasOpenSession) [self->_device requestCloseSession];
        self->_files = nil;
        if (self->_device) self.state = self->_device.accessRestrictedAppleDevice ? NCPhoneLocked : NCPhoneListing;
    });
}

- (void)reconnect {
    OnMain(^{
        if (!self->_device || self.state != NCPhoneReady) return;
        self.state = NCPhoneListing;
        self->_files = nil;
        if (self->_device.hasOpenSession) [self->_device requestCloseSession];   // opened again when it is closed
        else [self begin];
    });
}

/// Asks for a session, which makes the phone say what it has.
- (void)begin {
    if (!_device || !_users) return;
    if (_device.accessRestrictedAppleDevice) { self.state = NCPhoneLocked; [self beginLater]; return; }
    if (self.state != NCPhoneSilent) self.state = NCPhoneListing;
    // The originals. By default phones turn HEIC and HEVC into JPEG and H.264 while copying, which is slow, loses quality
    // and is what most often makes long copies break off.
    if ([_device.capabilities containsObject:ICCameraDeviceSupportsHEIF]) _device.mediaPresentation = ICMediaPresentationOriginalAssets;
    [_device requestOpenSession];
}

- (void)beginLater {
    __weak NCPhone *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NCPhone *phone = me;
        if (phone && phone->_device && !phone->_device.hasOpenSession && phone.state != NCPhoneReady) [phone begin];
    });
}

- (void)device:(ICDevice *)device didOpenSessionWithError:(NSError *)error {
    if (device != _device) return;
    if (!error || error.code == ICReturnConnectionSessionAlreadyOpen) {
        if (self.state == NCPhoneLocked || self.state == NCPhoneSilent) self.state = NCPhoneListing;
        if (error && _device.contentCatalogPercentCompleted >= 100) [self deviceDidBecomeReadyWithCompleteContentCatalog:_device];
        return;
    }
    BOOL locked = error.code == ICReturnDeviceIsPasscodeLocked || error.code == ICReturnConnectionNotAuthorizedToOpenDevice || error.code == ICReturnDeviceCouldNotPair || _device.accessRestrictedAppleDevice;
    self.state = locked ? NCPhoneLocked : NCPhoneSilent;
    [self beginLater];
}

- (void)device:(ICDevice *)device didCloseSessionWithError:(NSError *)error {
    if (device != _device || !_users) return;
    if (self.state == NCPhoneReady) self.state = NCPhoneListing;
    [self beginLater];
}

- (void)deviceDidBecomeReadyWithCompleteContentCatalog:(ICCameraDevice *)device {
    if (device != _device || !_users) return;
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    NSMutableArray<NCPhoto *> *photos = [NSMutableArray array];
    void (^add)(ICCameraItem *) = ^(ICCameraItem *item) {
        if (![item isKindOfClass:ICCameraFile.class]) return;
        ICCameraFile *file = (ICCameraFile *)item;
        NSString *name = file.originalFilename ?: file.name;
        // A name is only a name: nothing that comes from a phone may lead out of the chosen folder.
        name = [[name stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByReplacingOccurrencesOfString:@"\0" withString:@""];
        if (!name.length || [name hasPrefix:@"."]) return;
        NCPhoto *p = [NCPhoto new];
        p->name = name;
        p->size = file.fileSize;
        p->date = (time_t)(file.fileModificationDate ?: file.modificationDate ?: file.creationDate).timeIntervalSince1970;
        p->key = [NSString stringWithFormat:@"%@/%@/%lld/%ld", file.parentFolder.name, file.name, p->size, p->date];
        if (files[p->key]) return;
        files[p->key] = file;
        [photos addObject:p];
    };
    for (ICCameraItem *item in device.mediaFiles) {
        add(item);
        // The film of a Live Photo, the RAW next to a JPEG, the edits.
        if ([item isKindOfClass:ICCameraFile.class]) for (ICCameraItem *more in ((ICCameraFile *)item).sidecarFiles) add(more);
    }
    _files = files;
    self.usesCloud = device.iCloudPhotosEnabled;
    self.photos = photos;
    self.state = NCPhoneReady;
}

- (void)cameraDeviceDidRemoveAccessRestriction:(ICDevice *)device {
    if (device != _device) return;
    self.state = NCPhoneListing;
    if (_device.hasOpenSession) [self reopen]; else [self begin];
}
- (void)cameraDeviceDidEnableAccessRestriction:(ICDevice *)device { if (device == _device) self.state = NCPhoneLocked; }
/// After a lock the files of the old session may no longer answer.
- (void)reopen { [_device requestCloseSession]; }

- (void)didRemoveDevice:(ICDevice *)device { if (device == _device) [self detach]; }
- (void)cameraDevice:(ICCameraDevice *)camera didAddItems:(NSArray<ICCameraItem *> *)items {}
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
- (BOOL)wait:(NCReply *)reply {
    while (dispatch_semaphore_wait(reply->arrived, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5)))
        if (self.state != NCPhoneReady || CFAbsoluteTimeGetCurrent() - reply->lastSign > Patience) return NO;
    return YES;
}

- (NSData *)read:(NCPhoto *)photo at:(int64_t)offset length:(int64_t)length error:(NSError **)error {
    NCReply *reply = [NCReply new];
    dispatch_async(dispatch_get_main_queue(), ^{
        ICCameraFile *file = self->_files[photo->key];
        if (!file || !self->_device) { reply->error = NCError(L(@"The photo is no longer on the phone.")); dispatch_semaphore_signal(reply->arrived); return; }
        [self->_device requestReadDataFromFile:file atOffset:offset length:length readDelegate:self
                           didReadDataSelector:@selector(didReadData:fromFile:error:contextInfo:) contextInfo:(void *)CFBridgingRetain(reply)];
    });
    if (![self wait:reply]) return nil;
    if (error) *error = reply->error;
    return reply->error ? nil : reply->data;
}

- (void)didReadData:(NSData *)data fromFile:(ICCameraFile *)file error:(NSError *)error contextInfo:(void *)context {
    NCReply *reply = CFBridgingRelease(context);
    reply->data = data;
    reply->error = error;
    dispatch_semaphore_signal(reply->arrived);
}

- (BOOL)fetch:(NCPhoto *)photo to:(NSString *)path progress:(void (^)(int64_t))progress error:(NSError **)error {
    NCReply *reply = [NCReply new];
    reply->progress = progress;
    dispatch_async(dispatch_get_main_queue(), ^{
        ICCameraFile *file = self->_files[photo->key];
        if (!file || !self->_device) { reply->error = NCError(L(@"The photo is no longer on the phone.")); dispatch_semaphore_signal(reply->arrived); return; }
        self->_download = reply;
        NSDictionary *options = @{ ICDownloadsDirectoryURL: [NSURL fileURLWithPath:path.stringByDeletingLastPathComponent], ICSaveAsFilename: path.lastPathComponent, ICOverwrite: @YES };
        [self->_device requestDownloadFile:file options:options downloadDelegate:self
                       didDownloadSelector:@selector(didDownloadFile:error:options:contextInfo:) contextInfo:(void *)CFBridgingRetain(reply)];
    });
    if (![self wait:reply]) {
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
    NCReply *reply = CFBridgingRelease(context);
    if (_download == reply) _download = nil;
    // The system may have chosen another name.
    NSString *folder = [options[ICDownloadsDirectoryURL] path], *saved = options[ICSavedFilename], *wanted = options[ICSaveAsFilename];
    if (!error && saved && wanted && ![saved isEqualToString:wanted]) {
        NSString *to = [folder stringByAppendingPathComponent:wanted];
        [NCFileOps rename:[folder stringByAppendingPathComponent:saved.lastPathComponent] to:to error:&error];
    }
    reply->error = error;
    dispatch_semaphore_signal(reply->arrived);
}
@end

@interface NCPhones () <ICDeviceBrowserDelegate>
@end

@implementation NCPhones {
    ICDeviceBrowser *_browser;
    NSMutableArray<NCPhone *> *_phones;
    NSMapTable<NSString *, NCPhone *> *_known;   // a phone that comes back is the same object, so a waiting copy goes on
}

+ (NCPhones *)shared {
    static NCPhones *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [self new]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) { _phones = [NSMutableArray array]; _known = [NSMapTable strongToWeakObjectsMapTable]; }
    return self;
}
- (NSArray *)phones { return _phones.copy; }

- (void)start {
    if (_browser) return;
    _browser = [ICDeviceBrowser new];
    _browser.delegate = self;
    _browser.browsedDeviceTypeMask = (ICDeviceTypeMask)(ICDeviceTypeMaskCamera | ICDeviceLocationTypeMaskLocal);
    [_browser start];
}

static NSString *Identity(ICDevice *d) { return d.persistentIDString ?: d.serialNumberString ?: d.UUIDString ?: d.name ?: @""; }

- (void)deviceBrowser:(ICDeviceBrowser *)browser didAddDevice:(ICDevice *)device moreComing:(BOOL)more {
    if (![device isKindOfClass:ICCameraDevice.class]) return;
    // Memory cards are disks and shown as such.
    if ([device.transportType isEqualToString:ICTransportTypeMassStorage]) return;
    NSString *identity = Identity(device);
    NCPhone *phone = [_known objectForKey:identity] ?: [NCPhone new];
    [_known setObject:phone forKey:identity];
    [phone attach:(ICCameraDevice *)device];
    if (![_phones containsObject:phone]) [_phones addObject:phone];
    if (self.changed) self.changed(phone);
}

- (void)deviceBrowser:(ICDeviceBrowser *)browser didRemoveDevice:(ICDevice *)device moreGoing:(BOOL)more {
    NCPhone *phone = [_known objectForKey:Identity(device)];
    if (!phone) return;
    [phone detach];
    [_phones removeObject:phone];
    if (self.changed) self.changed(nil);
}
@end
