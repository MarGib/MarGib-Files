#import "MGMovie.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGSubtitles.h"
#import <CoreMedia/CoreMedia.h>
#import <compression.h>
#import <fcntl.h>
#import <stdatomic.h>
#import <sys/stat.h>

@implementation MGTextTrack
@end

#pragma mark Samples

/// A picture or a piece of sound. Times are in nanoseconds here.
typedef struct { int64_t offset, time; uint32_t size; uint32_t length; bool key; } Sample;

/// A list that grows.
typedef struct { Sample *all; size_t count, room; } Samples;
static void Push(Samples *s, Sample one) {
    if (s->count == s->room) s->all = reallocf(s->all, (s->room = MAX(s->room * 2, 256)) * sizeof(Sample));
    s->all[s->count++] = one;
}

/// No film is longer than twenty days; larger numbers come from broken files.
static const double Longest = 20 * 86400e9;

typedef NS_ENUM(int, MGMedia) { MGMediaVideo = 1, MGMediaAudio = 2, MGMediaText = 17 };

@interface MGTrack : NSObject {
@public
    MGMedia media;
    int number;
    NSString *codec, *language, *name;
    NSData *setup;                  // what the decoder needs to begin
    NSData *stripped;               // bytes left out at the start of every sample
    BOOL deflated, unreadable, preferred;
    int width, height, shownWidth, shownHeight, channels, bits;
    int primaries, transfer, matrix, range;
    double rate;
    int64_t frame, delay;           // length of one sample and what to skip at the start, in nanoseconds
    Samples samples;
    NSData *own;                    // samples that had to be put together; offsets are inside it
    int block;                      // plain sound: bytes for one moment; a sample is then a whole stretch
}
@end
@implementation MGTrack
- (void)dealloc { free(samples.all); }
@end

#pragma mark Reading

/// Reads through a small window, so that hopping from header to header costs one short read each.
typedef struct { int fd; int64_t size, at; ssize_t got; uint8_t window[4096]; } Reader;
static const uint8_t *Peek(Reader *r, int64_t offset, size_t length) {
    if (offset < 0 || length > sizeof r->window || offset + (int64_t)length > r->size) return NULL;
    if (offset < r->at || offset + (int64_t)length > r->at + r->got) {
        r->at = offset;
        r->got = pread(r->fd, r->window, sizeof r->window, offset);
        if (r->got < (ssize_t)length) { r->got = 0; return NULL; }
    }
    return r->window + (offset - r->at);
}
static NSData *Bytes(Reader *r, int64_t offset, int64_t length) {
    if (length < 0 || length > 64 << 20 || offset < 0 || offset + length > r->size) return nil;
    NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)length];
    return pread(r->fd, d.mutableBytes, (size_t)length, offset) == length ? d : nil;
}

#pragma mark Matroska

enum { UnknownSize = -1 };
typedef struct { uint32_t ident; int64_t body, size; } Element;

static int64_t Number(const uint8_t *p, int length) { uint64_t v = 0; while (length-- > 0) v = v << 8 | *p++; return (int64_t)v; }

/// A number whose length is in the leading zeros of its first byte. 0 when it is broken.
static int Vint(const uint8_t *p, const uint8_t *end, int64_t *value) {
    if (p >= end || !*p) return 0;
    int length = __builtin_clz(*p) - 23;
    if (p + length > end) return 0;
    uint64_t v = *p & (0xFF >> length);
    BOOL ones = v == (uint64_t)(0xFF >> length);
    for (int i = 1; i < length; i++) { v = v << 8 | p[i]; ones &= p[i] == 0xFF; }
    *value = ones ? UnknownSize : (int64_t)v;
    return length;
}

static BOOL Next(Reader *r, int64_t at, int64_t end, Element *e) {
    size_t most = (size_t)MIN(12, end - at);
    const uint8_t *p = at < end ? Peek(r, at, most) : NULL;
    if (!p || !*p) return NO;
    int length = __builtin_clz(*p) - 23;
    if (length > 4 || (size_t)length >= most) return NO;
    e->ident = (uint32_t)Number(p, length);
    int more = Vint(p + length, p + most, &e->size);
    if (!more) return NO;
    e->body = at + length + more;
    if (e->size == UnknownSize || e->body + e->size > end) e->size = e->size == UnknownSize ? UnknownSize : end - e->body;
    return YES;
}

/// Calls `each` for the parts of an element.
static void Parts(Reader *r, Element whole, void (^each)(Element e)) {
    int64_t end = whole.body + whole.size;
    Element e;
    for (int64_t at = whole.body; Next(r, at, end, &e) && e.size >= 0; at = e.body + e.size) each(e);
}
static int64_t Int(Reader *r, Element e) { const uint8_t *p = e.size <= 8 ? Peek(r, e.body, (size_t)e.size) : NULL; return p ? Number(p, (int)e.size) : 0; }
static double Real(Reader *r, Element e) {
    int64_t v = Int(r, e);
    if (e.size == 4) { union { uint32_t i; float f; } u = { .i = (uint32_t)v }; return u.f; }
    union { int64_t i; double f; } u = { .i = v };
    return e.size == 8 ? u.f : 0;
}
static NSString *Text(Reader *r, Element e) {
    NSString *s = [[NSString alloc] initWithData:Bytes(r, e.body, e.size) ?: NSData.data encoding:NSUTF8StringEncoding];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithRange:NSMakeRange(0, 1)]];
}

static NSString *Four(const uint8_t *p), *CodecOf(NSString *four);
static void ReadVops(MGTrack *t, int fd);

static MGTrack *ReadTrack(Reader *r, Element entry) {
    MGTrack *t = [MGTrack new];
    t->language = @"eng";
    t->preferred = YES;
    t->channels = 1;
    t->rate = 8000;
    t->primaries = t->transfer = t->matrix = 2;
    Parts(r, entry, ^(Element e) {
        switch (e.ident) {
            case 0xD7: t->number = (int)Int(r, e); break;
            case 0x83: t->media = (MGMedia)Int(r, e); break;
            case 0x88: t->preferred = Int(r, e) != 0; break;
            case 0x23E383: t->frame = Int(r, e); break;
            case 0x56AA: t->delay = Int(r, e); break;
            case 0x536E: t->name = Text(r, e); break;
            case 0x22B59C: t->language = Text(r, e); break;
            case 0x86: t->codec = Text(r, e); break;
            case 0x63A2: t->setup = Bytes(r, e.body, e.size); break;
            case 0xE0: { Parts(r, e, ^(Element v) {
                switch (v.ident) {
                    case 0xB0: t->width = (int)Int(r, v); break;
                    case 0xBA: t->height = (int)Int(r, v); break;
                    case 0x54B0: t->shownWidth = (int)Int(r, v); break;
                    case 0x54BA: t->shownHeight = (int)Int(r, v); break;
                    case 0x55B0: Parts(r, v, ^(Element c) {
                        if (c.ident == 0x55B1) t->matrix = (int)Int(r, c);
                        if (c.ident == 0x55B9) t->range = (int)Int(r, c);
                        if (c.ident == 0x55BA) t->transfer = (int)Int(r, c);
                        if (c.ident == 0x55BB) t->primaries = (int)Int(r, c);
                    }); break;
                }
            }); break; }
            case 0xE1: { Parts(r, e, ^(Element a) {
                if (a.ident == 0xB5) t->rate = Real(r, a);
                if (a.ident == 0x9F) t->channels = (int)Int(r, a);
                if (a.ident == 0x6264) t->bits = (int)Int(r, a);
            }); break; }
            case 0x6D80: { Parts(r, e, ^(Element encoding) { Parts(r, encoding, ^(Element c) {
                if (c.ident == 0x5035) t->unreadable = YES;   // encrypted
                if (c.ident != 0x5034) return;
                __block int64_t how = 0;
                __block NSData *bytes = nil;
                Parts(r, c, ^(Element s) { if (s.ident == 0x4254) how = Int(r, s); if (s.ident == 0x4255) bytes = Bytes(r, s.body, s.size); });
                if (how == 0) t->deflated = YES;
                else if (how == 3) t->stripped = bytes.length ? bytes : nil;
                else t->unreadable = YES;
            }); }); break; }
        }
    });
    return t;
}

/// One block: the track, a time relative to the cluster, and one or several samples.
static void ReadBlock(Reader *r, Element e, int64_t cluster, double scale, bool key, int64_t length, Samples *lists, const int *slots) {
    const uint8_t *p = Peek(r, e.body, (size_t)MIN(e.size, 1024));
    if (!p) return;
    const uint8_t *start = p, *end = p + MIN(e.size, 1024);
    int64_t number;
    int n = Vint(p, end, &number);
    if (!n || number < 0 || number > 127 || slots[number] < 0 || p + n + 3 > end) return;
    p += n;
    double moment = ((double)cluster + (int16_t)(p[0] << 8 | p[1])) * scale;
    if (!(fabs(moment) < Longest)) return;
    int64_t time = (int64_t)moment;
    int lacing = p[2] >> 1 & 3;
    p += 3;
    Samples *list = &lists[slots[number]];
    int64_t last = e.body + e.size;
    if (!lacing) {
        int64_t at = e.body + (p - start);
        if (last > at) Push(list, (Sample){ at, time, (uint32_t)(last - at), (uint32_t)MIN(length, UINT32_MAX), key });
        return;
    }
    if (p >= end) return;
    int count = *p++ + 1;
    int64_t sizes[256], total = 0;
    for (int i = 0; i < count - 1; i++) {
        if (lacing == 1) { sizes[i] = 0; uint8_t b; do { if (p >= end) return; sizes[i] += b = *p++; } while (b == 255); }
        else if (lacing == 3) {
            int64_t v;
            int k = Vint(p, end, &v);
            if (!k) return;
            sizes[i] = i ? sizes[i - 1] + v - ((1LL << (7 * k - 1)) - 1) : v;
            p += k;
        }
        if (lacing != 2 && sizes[i] < 0) return;
        if (lacing != 2) total += sizes[i];
    }
    int64_t at = e.body + (p - start), room = last - at;
    if (lacing == 2) for (int i = 0; i < count; i++) sizes[i] = room / count;
    else sizes[count - 1] = room - total;
    if (sizes[count - 1] < 0) return;
    for (int i = 0; i < count; i++) {   // only the first has a time
        Push(list, (Sample){ at, i ? INT64_MIN : time, (uint32_t)sizes[i], 0, key });
        at += sizes[i];
    }
}

static BOOL IsTop(uint32_t ident) { return ident == 0x1F43B675 || ident == 0x1C53BB6B || ident == 0x1254C367 || ident == 0x1043A770 || ident == 0x1941A469 || ident == 0x114D9B74 || ident == 0x1549A966 || ident == 0x1654AE6B; }

/// Reads the headers of a cluster and returns where it ends.
static int64_t ReadCluster(Reader *r, Element cluster, double scale, Samples *lists, const int *slots) {
    int64_t end = cluster.size == UnknownSize ? r->size : cluster.body + cluster.size;
    __block int64_t time = 0;
    Element e;
    int64_t at = cluster.body;
    for (; Next(r, at, end, &e); at = e.body + e.size) {
        if (e.size < 0 || IsTop(e.ident)) break;
        if (e.ident == 0xE7) time = Int(r, e);
        else if (e.ident == 0xA3) {
            const uint8_t *p = Peek(r, e.body, (size_t)MIN(e.size, 12));
            int64_t number;
            int n = p ? Vint(p, p + MIN(e.size, 12), &number) : 0;
            if (n && n + 2 < e.size) ReadBlock(r, e, time, scale, p[n + 2] & 0x80, 0, lists, slots);
        } else if (e.ident == 0xA0) {
            __block Element block = { 0 };
            __block BOOL key = YES;
            __block int64_t length = 0;
            Parts(r, e, ^(Element g) { if (g.ident == 0xA1) block = g; if (g.ident == 0xFB) key = NO; if (g.ident == 0x9B) length = Int(r, g); });
            if (block.ident) ReadBlock(r, block, time, scale, key, (int64_t)MIN(4e9, MAX(0, length * scale / 1000)), lists, slots);   // in microseconds, to fit
        }
    }
    return at;
}

static NSArray<MGTrack *> *ReadMatroska(int fd, int64_t size, void (^progress)(double), BOOL (^cancelled)(void)) {
    Reader r = { .fd = fd, .size = size }, *reader = &r;
    Element head, segment = { 0 }, e;
    if (!Next(reader, 0, size, &head) || head.ident != 0x1A45DFA3 || head.size < 0) return nil;
    for (int64_t at = head.body + head.size; Next(reader, at, size, &e); at = e.body + e.size) if (e.ident == 0x18538067 || e.size < 0) { segment = e; break; }
    if (segment.ident != 0x18538067) return nil;
    int64_t end = segment.size == UnknownSize ? size : segment.body + segment.size;

    __block double scale = 1e6;
    NSMutableArray<MGTrack *> *tracks = [NSMutableArray array];
    NSMutableData *clusters = [NSMutableData data];
    int slotted[128], *slots = slotted;
    memset(slots, -1, sizeof slotted);
    Samples live[128] = { 0 };   // of clusters without a length, which have to be read one after the other
    for (int64_t at = segment.body; Next(reader, at, end, &e); ) {
        if (cancelled && cancelled()) break;
        if (e.ident == 0x1549A966) Parts(reader, e, ^(Element i) { if (i.ident == 0x2AD7B1) scale = Int(reader, i) ?: 1e6; });
        if (e.ident == 0x1654AE6B && !tracks.count) Parts(reader, e, ^(Element t) {
            if (t.ident != 0xAE) return;
            MGTrack *track = ReadTrack(reader, t);
            if (track->number < 1 || track->number > 127) return;
            slots[track->number] = (int)tracks.count;
            [tracks addObject:track];
        });
        if (e.ident == 0x1F43B675 && e.size == UnknownSize) { at = MAX(ReadCluster(reader, e, scale, live, slots), e.body); continue; }
        if (e.ident == 0x1F43B675) [clusters appendBytes:&e length:sizeof e];
        if (e.size < 0) break;
        at = e.body + e.size;
    }

    // Most of the time goes into waiting for the disk, so many clusters are read at once.
    size_t count = clusters.length / sizeof(Element), used = tracks.count;
    const Element *list = clusters.bytes;
    enum { Together = 8 };
    size_t parts = (count + Together - 1) / Together;
    Samples *found = calloc(MAX(1, parts * used), sizeof(Samples));
    __block atomic_size_t done = 0;
    NSOperationQueue *queue = [NSOperationQueue new];
    queue.maxConcurrentOperationCount = 24;
    queue.qualityOfService = NSQualityOfServiceUserInitiated;
    double timeScale = scale;
    for (size_t part = 0; part < parts; part++) [queue addOperationWithBlock:^{
        if (cancelled && cancelled()) return;
        Reader *own = malloc(sizeof(Reader));
        own->fd = fd; own->size = size; own->at = own->got = 0;
        for (size_t c = part * Together; c < MIN(count, (part + 1) * Together); c++) ReadCluster(own, list[c], timeScale, found + part * used, slots);
        free(own);
        size_t so = atomic_fetch_add(&done, 1) + 1;
        if (progress && so % 16 == 0) progress((double)so / parts);
    }];
    [queue waitUntilAllOperationsAreFinished];
    for (size_t t = 0; t < used; t++) {
        Samples *all = &tracks[t]->samples;
        *all = live[t];
        for (size_t part = 0; part < parts; part++) {
            Samples *s = &found[part * used + t];
            if (s->count && all->count + s->count > all->room) all->all = reallocf(all->all, (all->room = (all->count + s->count) * 2) * sizeof(Sample));
            if (s->count) memcpy(all->all + all->count, s->all, s->count * sizeof(Sample));
            all->count += s->count;
            free(s->all);
        }
    }
    free(found);
    for (MGTrack *t in tracks) if ([t->codec isEqualToString:@"V_MS/VFW/FOURCC"] && t->setup.length >= 40) {
        t->codec = CodecOf(Four((const uint8_t *)t->setup.bytes + 16));
        t->setup = nil;
    }
    for (MGTrack *t in tracks) if ([t->codec hasPrefix:@"V_MPEG4/ISO/"] && ![t->codec isEqualToString:@"V_MPEG4/ISO/AVC"]) ReadVops(t, fd);
    return tracks;
}

#pragma mark AVI

static uint32_t Little(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static int Short(const uint8_t *p) { return p[0] | p[1] << 8; }
static NSString *Four(const uint8_t *p) { return [[NSString alloc] initWithBytes:p length:4 encoding:NSISOLatin1StringEncoding].uppercaseString; }

/// The picture inside, from the four letters of Video for Windows.
static NSString *CodecOf(NSString *four) {
    if ([@[@"XVID", @"DIVX", @"DX50", @"FMP4", @"MP4V", @"3IVX", @"M4S2", @"MP4S"] containsObject:four]) return @"V_MPEG4/ISO/ASP";
    if ([@[@"MJPG", @"AVRN", @"DMB1"] containsObject:four]) return @"V_MJPEG";
    if ([@[@"MPG2", @"MPEG"] containsObject:four]) return @"V_MPEG2";
    if ([@[@"MPG1"] containsObject:four]) return @"V_MPEG1";
    return [@"V_" stringByAppendingString:four];
}

/// Bits from the start of a frame.
static int Bits(const uint8_t *p, int at, int count) { int v = 0; while (count--) { v = v << 1 | (p[at >> 3] >> (7 - (at & 7)) & 1); at++; } return v; }

/// Does `work` for `count` things in stretches, many at once: most of the time goes into waiting for the disk.
static void Together(size_t count, void (^work)(size_t from, size_t to)) {
    enum { Stretch = 512 };
    NSOperationQueue *queue = [NSOperationQueue new];
    queue.maxConcurrentOperationCount = 24;
    queue.qualityOfService = NSQualityOfServiceUserInitiated;
    for (size_t at = 0; at < count; at += Stretch) [queue addOperationWithBlock:^{ work(at, MIN(count, at + Stretch)); }];
    [queue waitUntilAllOperationsAreFinished];
}

/// Whether macOS decodes this MPEG-4: only without camera movement and without quarter steps. `p` begins at the description.
static BOOL IsSimple(const uint8_t *p, int length) {
    int at = 0;
    while (at + 24 < length && (p[at] || p[at + 1] || p[at + 2] != 1 || (p[at + 3] & 0xF0) != 0x20)) at++;
    if (at + 24 >= length) return YES;
    at = (at + 4) * 8 + 9;                                   // random access, kind of object
    int version = 1;
    if (Bits(p, at++, 1)) { version = Bits(p, at, 4); at += 7; }
    if (Bits(p, at, 4) == 15) at += 16;                      // shape of a pixel, written out
    at += 4;
    if (Bits(p, at++, 1)) { at += 3; if (Bits(p, at++, 1)) at += 79; }   // colours, delay, buffer
    if (Bits(p, at, 2)) return NO;                           // not a rectangle
    at += 3;
    int steps = Bits(p, at, 16), width = 1;
    while (width < 16 && (steps - 1) >> width) width++;
    at += 17;
    if (Bits(p, at++, 1)) at += width;
    at += 1 + 13 + 1 + 13 + 1;                               // width and height between marks
    at += 2;                                                 // interlaced, no overlapping
    if (Bits(p, at, version == 1 ? 1 : 2)) return NO;        // camera movement
    at += version == 1 ? 1 : 2;
    if (Bits(p, at++, 1)) return YES;                        // more than 8 bits: the decoder decides
    if (Bits(p, at++, 1)) { if (Bits(p, at++, 1)) return YES; if (Bits(p, at++, 1)) return YES; }   // own tables
    return version == 1 || !Bits(p, at, 1);
}

/// MPEG-4 as DivX and Xvid write it. The description is in the first picture, and empty places stand for pictures left out.
static void ReadVops(MGTrack *t, int fd) {
    size_t count = t->samples.count, kept = 0;
    Sample *all = t->samples.all;
    if (!count) return;
    NSMutableData *head = [NSMutableData dataWithLength:MIN(all[0].size, 4096)];
    pread(fd, head.mutableBytes, head.length, all[0].offset);
    const uint8_t *h = head.bytes;
    NSUInteger at = 0;
    while (at + 4 < head.length && (h[at] || h[at + 1] || h[at + 2] != 1 || h[at + 3] != 0xB6)) at++;
    if (at && at + 4 < head.length && !t->setup.length) t->setup = [head subdataWithRange:NSMakeRange(0, at)];
    // The encoder writes its name there. "DivX503b1393p" has two pictures in one piece, and one of them is built from later ones.
    NSString *names = [[NSString alloc] initWithBytes:h length:MIN(at, head.length) encoding:NSISOLatin1StringEncoding];
    BOOL pairs = [names rangeOfString:@"DivX[0-9]+[Bb][0-9]+p" options:NSRegularExpressionSearch].location != NSNotFound;
    __block atomic_bool hard = pairs || !IsSimple(t->setup.bytes, (int)t->setup.length);
    int8_t *kinds = malloc(count);
    memset(kinds, -1, count);
    Together(count, ^(size_t from, size_t to) {
        uint8_t p[4096];
        for (size_t i = from; i < to && !hard; i++) {
            ssize_t got = pread(fd, p, MIN(all[i].size, i ? 64 : sizeof p), all[i].offset), k = 0;
            while (k + 4 < got && (p[k] || p[k + 1] || p[k + 2] != 1 || p[k + 3] != 0xB6)) k++;
            if (k + 4 >= got) continue;
            kinds[i] = p[k + 4] >> 6;
            if (kinds[i] > 1) hard = true;   // built from later pictures, or with camera movement
        }
    });
    t->unreadable = hard;
    for (size_t i = 0; i < count; i++) if (kinds[i] >= 0) { all[kept] = all[i]; all[kept++].key = kinds[i] == 0; }
    free(kinds);
    t->samples.count = kept;
}

/// Sound that was cut anywhere: put together and cut again where its pieces begin.
static void CutSound(MGTrack *t, int fd) {
    size_t count = t->samples.count, total = 0;
    const Sample *cuts = t->samples.all;
    size_t *places = calloc(count + 1, sizeof(size_t));
    for (size_t i = 0; i < count; i++) { places[i] = total; total += cuts[i].size; }
    NSMutableData *all = [NSMutableData dataWithLength:total];
    uint8_t *into = all.mutableBytes;
    if (into) Together(count, ^(size_t from, size_t to) { for (size_t i = from; i < to; i++) pread(fd, into + places[i], cuts[i].size, cuts[i].offset); });
    free(places);
    int64_t start = t->samples.count ? t->samples.all[0].time : 0;
    const uint8_t *p = all.bytes;
    size_t length = all.length;
    Samples out = { 0 };
    BOOL ac3 = [t->codec isEqualToString:@"A_AC3"];
    static const int rates[] = { 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640 };
    static const int mpeg[4][15] = { { 0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384 }, { 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 }, { 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 } };
    static const int hertz[] = { 44100, 48000, 32000 };
    for (size_t at = 0; at + 8 < length; ) {
        size_t size = 0;
        if (ac3 && p[at] == 0x0B && p[at + 1] == 0x77) {
            int rate = p[at + 4] >> 6, code = p[at + 4] & 63;
            if (rate < 3 && code < 38) {
                int bits = rates[code >> 1];
                size = 2 * (size_t)(rate == 0 ? bits * 2 : rate == 1 ? bits * 320 / 147 + (code & 1) : bits * 3);
                if (!out.count) t->rate = (const int[]){ 48000, 44100, 32000 }[rate];
            }
        } else if (!ac3 && p[at] == 0xFF && (p[at + 1] & 0xE0) == 0xE0) {
            int version = p[at + 1] >> 3 & 3, layer = 4 - (p[at + 1] >> 1 & 3), bits = p[at + 2] >> 4, rate = p[at + 2] >> 2 & 3;
            if (version != 1 && (layer == 2 || layer == 3) && bits && bits < 15 && rate < 3) {
                int hz = hertz[rate] >> (version == 3 ? 0 : version == 2 ? 1 : 2);
                int kilobits = mpeg[version == 3 ? layer - 2 : 2][bits];
                size = (size_t)((version != 3 && layer == 3 ? 72 : 144) * kilobits * 1000 / hz + (p[at + 2] >> 1 & 1));
                if (!out.count) t->rate = hz;
            }
        }
        if (!size) { at++; continue; }
        if (at + size > length) break;
        Push(&out, (Sample){ (int64_t)at, out.count ? INT64_MIN : start, (uint32_t)size, 0, true });
        at += size;
    }
    free(t->samples.all);
    t->samples = out;
    t->own = all;
}

static NSArray<MGTrack *> *ReadAvi(int fd, int64_t size, void (^progress)(double), BOOL (^cancelled)(void)) {
    NSMutableArray<MGTrack *> *tracks = [NSMutableArray array];
    Reader r = { .fd = fd, .size = size };
    int64_t movi = 0, moviEnd = 0;
    NSData *index = nil;
    NSMutableDictionary<NSNumber *, NSData *> *supers = [NSMutableDictionary dictionary];
    double scaleOf[100] = { 0 }, *scales = scaleOf;
    int bytesOf[100] = { 0 }, *sampled = bytesOf;
    for (int64_t at = 12; at + 8 <= size && !index; ) {   // the first part: headers, pictures and sound, index
        const uint8_t *p = Peek(&r, at, (size_t)MIN(12, size - at));
        if (!p) break;
        int64_t length = Little(p + 4);
        NSString *name = Four(p);
        if ([name isEqualToString:@"LIST"] && !memcmp(p + 8, "hdrl", 4)) {
            NSData *head = Bytes(&r, at + 12, MIN(length - 4, 1 << 20));
            const uint8_t *h = head.bytes;
            MGTrack *t = nil;
            for (int64_t k = 0; k + 8 <= (int64_t)head.length; ) {
                int64_t l = Little(h + k + 4);
                const uint8_t *b = h + k + 8;
                NSString *what = Four(h + k);
                if ([what isEqualToString:@"LIST"]) { k += 12; continue; }
                if (k + 8 + l > (int64_t)head.length) break;
                if ([what isEqualToString:@"STRH"] && l >= 48 && tracks.count < 99) {
                    t = [MGTrack new];
                    t->number = (int)tracks.count;
                    t->primaries = t->transfer = t->matrix = 2;
                    t->media = !memcmp(b, "vids", 4) ? MGMediaVideo : !memcmp(b, "auds", 4) ? MGMediaAudio : 0;
                    t->codec = CodecOf(Four(b + 4));
                    double rate = Little(b + 24);
                    scales[t->number] = rate ? Little(b + 20) / rate * 1e9 : 0;
                    t->frame = scales[t->number] < 1e12 ? (int64_t)scales[t->number] : 0;
                    sampled[t->number] = (int)Little(b + 44);
                    [tracks addObject:t];
                } else if ([what isEqualToString:@"STRF"] && t && t->media == MGMediaVideo && l >= 40) {
                    t->width = (int)Little(b + 4);
                    t->height = abs((int)Little(b + 8));
                    NSString *four = Four(b + 16);
                    if ([t->codec isEqualToString:@"V_\0\0\0\0"] || [CodecOf(four) hasPrefix:@"V_M"]) t->codec = CodecOf(four);
                } else if ([what isEqualToString:@"STRF"] && t && t->media == MGMediaAudio && l >= 16) {
                    int format = Short(b);
                    t->channels = Short(b + 2);
                    t->rate = Little(b + 4);
                    t->bits = Short(b + 14);
                    if (format == 0xFFFE && l >= 40) format = Short(b + 24);
                    t->codec = format == 1 ? @"A_PCM/INT/LIT" : format == 3 ? @"A_PCM/FLOAT/IEEE" : format == 0x55 ? @"A_MPEG/L3" : format == 0x50 ? @"A_MPEG/L2" : format == 0x2000 ? @"A_AC3"
                        : format == 0xFF ? @"A_AAC" : format == 0x2001 ? @"A_DTS" : [NSString stringWithFormat:@"A_%04X", format];
                    if (format == 0xFF && l > 18) t->setup = [NSData dataWithBytes:b + 18 length:(NSUInteger)l - 18];
                } else if ([what isEqualToString:@"INDX"] && t && l >= 24 && Short(b) == 4 && !b[3]) supers[@(t->number)] = [NSData dataWithBytes:b length:(NSUInteger)l];
                k += 8 + l + (l & 1);
            }
        } else if ([name isEqualToString:@"LIST"] && !memcmp(p + 8, "movi", 4)) { movi = at + 8; moviEnd = MIN(size, at + 8 + length); if (supers.count) break; }
        else if ([name isEqualToString:@"IDX1"]) index = Bytes(&r, at + 8, MIN(length, size - at - 8));
        at += 8 + length + (length & 1);
    }
    if (!tracks.count || !movi) return nil;
    int64_t moments[100] = { 0 }, *moment = moments;   // how much of each track has come: pieces, or units of sound
    void (^add)(int, int64_t, uint32_t, bool) = ^(int number, int64_t offset, uint32_t length, bool key) {
        if (number < 0 || number >= (int)tracks.count || offset + length > size) return;
        MGTrack *t = tracks[number];
        if (!(fabs(moment[number] * scales[number]) < Longest)) return;
        int64_t time = (int64_t)(moment[number] * scales[number]);
        moment[number] += sampled[number] ? length / sampled[number] : 1;
        if (length) Push(&t->samples, (Sample){ offset, time, length, 0, key });
    };
    if (supers.count) {
        for (NSNumber *number in supers) {
            const uint8_t *b = supers[number].bytes;
            uint32_t used = MIN(Little(b + 4), (uint32_t)(supers[number].length - 24) / 16);
            for (uint32_t i = 0; i < used; i++) {
                if (cancelled && cancelled()) return nil;
                const uint8_t *e = b + 24 + i * 16;
                int64_t at = (int64_t)(Little(e) | (uint64_t)Little(e + 4) << 32);
                NSData *part = Bytes(&r, at + 8, (int64_t)Little(e + 8) - 8);
                const uint8_t *q = part.bytes;
                if (part.length < 24 || q[3] != 1) continue;
                int64_t base = (int64_t)(Little(q + 12) | (uint64_t)Little(q + 16) << 32);
                int step = Short(q) * 4;
                uint32_t count = Little(q + 4);
                for (uint32_t k = 0; k < count && 24 + (k + 1) * step <= part.length; k++) {
                    const uint8_t *x = q + 24 + k * step;
                    add(number.intValue, base + Little(x), Little(x + 4) & 0x7FFFFFFF, !(Little(x + 4) >> 31));
                }
            }
        }
    } else if (index.length >= 16) {
        const uint8_t *b = index.bytes;
        int64_t base = movi;   // most count from the list, some from the start of the file
        const uint8_t *there = Peek(&r, movi + Little(b + 8), 4);
        if (!there || memcmp(there, b, 4)) base = 0;
        for (size_t i = 0; i + 16 <= index.length; i += 16) {
            const uint8_t *e = b + i;
            if (!isdigit(e[0]) || !isdigit(e[1])) continue;
            add((e[0] - '0') * 10 + e[1] - '0', base + Little(e + 8) + 8, Little(e + 12), Little(e + 4) & 0x10);
        }
    } else {   // no index, as after a recording that broke off
        for (int64_t at = movi + 4; at + 8 <= moviEnd; ) {
            const uint8_t *p = Peek(&r, at, 8);
            if (!p || (cancelled && cancelled())) break;
            if (!memcmp(p, "LIST", 4)) { at += 12; continue; }
            int64_t length = Little(p + 4);
            if (isdigit(p[0]) && isdigit(p[1]) && at + 8 + length <= size) add((p[0] - '0') * 10 + p[1] - '0', at + 8, (uint32_t)length, true);
            at += 8 + length + (length & 1);
            if (progress) progress((double)(at - movi) / (moviEnd - movi));
        }
    }
    for (MGTrack *t in tracks) if ([t->codec isEqualToString:@"V_MPEG4/ISO/ASP"]) { ReadVops(t, fd); if (t->unreadable) return tracks; }
    for (MGTrack *t in tracks) {
        if ([t->codec isEqualToString:@"A_AC3"] || [t->codec hasPrefix:@"A_MPEG/L"]) CutSound(t, fd);
        if (t->media == MGMediaAudio && !t->own) for (size_t i = 1; i < t->samples.count; i++) t->samples.all[i].time = INT64_MIN;
    }
    return tracks;
}

#pragma mark Sound

/// How many sound samples one piece holds, from its first bytes. 0 when unknown.
static int SoundFrames(MGTrack *t, const uint8_t *p, size_t length) {
    NSString *c = t->codec;
    if ([c hasPrefix:@"A_AAC"]) return 1024;
    if ([c isEqualToString:@"A_AC3"]) return 1536;
    if ([c isEqualToString:@"A_EAC3"]) return length > 4 ? (p[4] >> 6 == 3 ? 6 : (const int[]){ 1, 2, 3, 6 }[p[4] >> 4 & 3]) * 256 : 0;
    if ([c hasPrefix:@"A_MPEG/L"]) return length > 1 ? ((p[1] >> 1 & 3) == 3 ? 384 : (p[1] >> 1 & 3) == 1 && !(p[1] & 8) ? 576 : 1152) : 0;
    if ([c isEqualToString:@"A_OPUS"] && length) {
        int config = p[0] >> 3, kind = p[0] & 3;
        int one = config < 12 ? (const int[]){ 480, 960, 1920, 2880 }[config & 3] : config < 16 ? (config & 1 ? 960 : 480) : 120 << (config & 3);
        return one * (kind == 0 ? 1 : kind < 3 ? 2 : length > 1 ? p[1] & 63 : 0);
    }
    if ([c isEqualToString:@"A_FLAC"] && t->setup.length >= 12) { const uint8_t *s = t->setup.bytes; return s[10] << 8 | s[11]; }
    return 0;
}

#pragma mark Writing

static void B8(NSMutableData *d, int v) { uint8_t b = (uint8_t)v; [d appendBytes:&b length:1]; }
static void B16(NSMutableData *d, int v) { uint16_t b = CFSwapInt16HostToBig((uint16_t)v); [d appendBytes:&b length:2]; }
static void B32(NSMutableData *d, int64_t v) { uint32_t b = CFSwapInt32HostToBig((uint32_t)v); [d appendBytes:&b length:4]; }
static void B64(NSMutableData *d, int64_t v) { uint64_t b = CFSwapInt64HostToBig((uint64_t)v); [d appendBytes:&b length:8]; }
static void Zeros(NSMutableData *d, NSUInteger count) { [d increaseLengthBy:count]; }
/// An atom: its length, its name and what `fill` puts into it.
static void Atom(NSMutableData *d, const char *name, void (^fill)(void)) {
    NSUInteger at = d.length;
    B32(d, 0);
    [d appendBytes:name length:4];
    if (fill) fill();
    uint32_t length = CFSwapInt32HostToBig((uint32_t)(d.length - at));
    [d replaceBytesInRange:NSMakeRange(at, 4) withBytes:&length];
}

static void Descriptor(NSMutableData *d, int object, int stream, NSData *setup) {
    Atom(d, "esds", ^{
        B32(d, 0);
        int inner = (int)setup.length;
        void (^tag)(int, int) = ^(int kind, int length) { B8(d, kind); for (int s = 21; s > 0; s -= 7) B8(d, 0x80 | (length >> s & 0x7F)); B8(d, length & 0x7F); };
        tag(3, 3 + 5 + 13 + (inner ? 5 + inner : 0) + 5 + 1);
        B16(d, 0); B8(d, 0);
        tag(4, 13 + (inner ? 5 + inner : 0));
        B8(d, object); B8(d, stream << 2 | 1); Zeros(d, 3); B32(d, 0); B32(d, 0);
        if (inner) { tag(5, inner); [d appendData:setup]; }
        tag(6, 1); B8(d, 2);
    });
}

/// The description of a video track. NO when macOS has no decoder for it.
static BOOL DescribeVideo(NSMutableData *d, MGTrack *t, NSData *first) {
    const uint8_t *p = first.bytes;
    NSData *setup = t->setup;
    const char *name = NULL;
    void (^more)(void) = nil;
    NSString *c = t->codec;
    if ([c isEqualToString:@"V_MPEG4/ISO/AVC"] && setup.length > 6) { name = "avc1"; more = ^{ Atom(d, "avcC", ^{ [d appendData:setup]; }); }; }
    else if ([c isEqualToString:@"V_MPEGH/ISO/HEVC"] && setup.length > 22) { name = "hvc1"; more = ^{ Atom(d, "hvcC", ^{ [d appendData:setup]; }); }; }
    else if ([c isEqualToString:@"V_AV1"] && setup.length >= 4) { name = "av01"; more = ^{ Atom(d, "av1C", ^{ [d appendData:setup]; }); }; }
    else if ([c isEqualToString:@"V_VP9"] && first.length > 5) {
        int profile = Bits(p, 2, 1) | Bits(p, 3, 1) << 1, at = profile == 3 ? 5 : 4;
        int bits = profile >= 2 ? (Bits(p, at + 4 + 24, 1) ? 12 : 10) : 8;   // after the marks of a complete picture and the sync code
        name = "vp09";
        more = ^{ Atom(d, "vpcC", ^{ B32(d, 1 << 24); B8(d, profile); B8(d, 51); B8(d, bits << 4 | (profile & 1 ? 3 : 1) << 1 | (t->range == 2)); B8(d, t->primaries); B8(d, t->transfer); B8(d, t->matrix); B16(d, 0); }); };
    } else if ([c hasPrefix:@"V_MPEG4/ISO/"] && setup.length) { name = "mp4v"; more = ^{ Descriptor(d, 0x20, 4, setup); }; }
    else if ([c isEqualToString:@"V_MPEG2"]) { name = "mp2v"; more = ^{ Descriptor(d, 0x61, 4, setup); }; }
    else if ([c isEqualToString:@"V_MPEG1"]) { name = "mp1v"; more = ^{ Descriptor(d, 0x6A, 4, setup); }; }
    else if ([c isEqualToString:@"V_MJPEG"]) name = "jpeg";
    if (!name) return NO;
    Atom(d, name, ^{
        Zeros(d, 6); B16(d, 1); Zeros(d, 16);
        B16(d, t->width); B16(d, t->height);
        B32(d, 72 << 16); B32(d, 72 << 16); B32(d, 0); B16(d, 1); Zeros(d, 32); B16(d, 24); B16(d, -1);
        if (more) more();
        if (t->primaries != 2 || t->transfer != 2 || t->matrix != 2)
            Atom(d, "colr", ^{ [d appendBytes:"nclx" length:4]; B16(d, t->primaries); B16(d, t->transfer); B16(d, t->matrix); B8(d, t->range == 2 ? 0x80 : 0); });
        if (t->shownWidth && t->shownHeight && t->shownWidth * t->height != t->shownHeight * t->width)
            Atom(d, "pasp", ^{ B32(d, (int64_t)t->shownWidth * t->height); B32(d, (int64_t)t->shownHeight * t->width); });
    });
    return YES;
}

static BOOL DescribeSound(NSMutableData *d, MGTrack *t, NSData *first) {
    const uint8_t *p = first.bytes;
    NSData *setup = t->setup;
    const uint8_t *s = setup.bytes;
    const char *name = NULL;
    void (^more)(void) = nil;
    NSString *c = t->codec;
    if ([c hasPrefix:@"A_AAC"] && setup.length >= 2) { name = "mp4a"; more = ^{ Descriptor(d, 0x40, 5, setup); }; }
    else if ([c isEqualToString:@"A_MPEG/L3"]) { name = ".mp3"; more = ^{}; }
    else if ([c isEqualToString:@"A_MPEG/L2"]) { name = ".mp2"; more = ^{}; }
    else if ([c isEqualToString:@"A_PCM/INT/LIT"] && t->bits == 16) { name = "sowt"; more = ^{}; }
    else if ([c isEqualToString:@"A_AC3"] && first.length > 8 && p[0] == 0x0B) {
        int mode = Bits(p, 48, 3), at = 51 + ((mode & 1) && mode != 1 ? 2 : 0) + (mode & 4 ? 2 : 0) + (mode == 2 ? 2 : 0);
        int value = Bits(p, 32, 2) << 22 | Bits(p, 40, 5) << 17 | Bits(p, 45, 3) << 14 | mode << 11 | Bits(p, at, 1) << 10 | (Bits(p, 34, 6) >> 1) << 5;
        name = "ac-3"; more = ^{ Atom(d, "dac3", ^{ B8(d, value >> 16); B16(d, value); }); };
    } else if ([c isEqualToString:@"A_EAC3"] && first.length > 8 && p[0] == 0x0B) {
        int rate = Bits(p, 32, 2), bytes = (Bits(p, 21, 11) + 1) * 2, frames = SoundFrames(t, p, first.length);
        int kilobits = frames ? (int)(bytes * 8 * t->rate / frames / 1000) : 640;
        int value = rate << 22 | Bits(p, 40, 5) << 17 | Bits(p, 36, 3) << 9 | Bits(p, 39, 1) << 8;
        name = "ec-3"; more = ^{ Atom(d, "dec3", ^{ B16(d, kilobits << 3); B8(d, value >> 16); B16(d, value); }); };
    } else if ([c isEqualToString:@"A_OPUS"] && setup.length >= 19) {
        name = "Opus";
        more = ^{ Atom(d, "dOps", ^{
            B8(d, 0); B8(d, s[9]); B16(d, s[10] | s[11] << 8); B32(d, s[12] | s[13] << 8 | s[14] << 16 | (int64_t)s[15] << 24); B16(d, s[16] | s[17] << 8);
            [d appendData:[setup subdataWithRange:NSMakeRange(18, setup.length - 18)]];
        }); };
    } else if ([c isEqualToString:@"A_FLAC"] && setup.length >= 42) { name = "fLaC"; more = ^{ Atom(d, "dfLa", ^{ B32(d, 0); [d appendData:[setup subdataWithRange:NSMakeRange(4, setup.length - 4)]]; }); }; }
    if (!name) return NO;
    Atom(d, name, ^{ Zeros(d, 6); B16(d, 1); Zeros(d, 8); B16(d, t->channels); B16(d, 16); Zeros(d, 4); B32(d, t->rate < 65536 ? (int64_t)t->rate << 16 : 0); more(); });
    return YES;
}

/// Counted runs of equal values, as the tables of times want them.
static void Runs(NSMutableData *d, const int32_t *values, size_t count) {
    NSUInteger at = d.length;
    uint32_t runs = 0;
    B32(d, 0);
    for (size_t i = 0; i < count; runs++) {
        size_t j = i;
        while (j < count && values[j] == values[i]) j++;
        B32(d, (int64_t)(j - i));
        B32(d, values[i]);
        i = j;
    }
    uint32_t big = CFSwapInt32HostToBig(runs);
    [d replaceBytesInRange:NSMakeRange(at, 4) withBytes:&big];
}

static int Earlier(const void *a, const void *b) { int64_t x = *(const int64_t *)a, y = *(const int64_t *)b; return x < y ? -1 : x > y; }

enum { MovieScale = 1000, VideoScale = 1000000 };

/// One track. `base` is where the samples of `own` begin in the new file. Returns its length in milliseconds, 0 when it cannot be played.
static int64_t WriteTrack(NSMutableData *d, MGTrack *t, int fd, NSString *film, int ident, int64_t base) {
    size_t count = t->samples.count;
    Sample *samples = t->samples.all;
    if (!count) return 0;
    NSData *first;
    if (t->own) first = [t->own subdataWithRange:NSMakeRange((NSUInteger)samples[0].offset, MIN(samples[0].size, 64))];
    else {
        NSMutableData *m = [NSMutableData dataWithLength:MIN(samples[0].size, 64)];
        pread(fd, m.mutableBytes, m.length, samples[0].offset);
        first = m;
    }
    BOOL video = t->media == MGMediaVideo;
    if (!video && !(t->rate >= 1000 && t->rate <= 1e6 && t->channels > 0 && t->channels < 256)) return 0;
    if (llabs(t->frame) > 1000000000000 || llabs(t->delay) > 1000000000000) t->frame = t->delay = 0;
    if ([t->codec hasPrefix:@"A_PCM"]) t->block = t->channels * t->bits / 8;
    NSMutableData *description = [NSMutableData data];
    if (!(video ? DescribeVideo(description, t, first) : DescribeSound(description, t, first))) return 0;

    // The file has the time at which each sample is shown. The tables want the order of decoding with a length for each, and
    // how much later it is shown. The times sorted are those of decoding, moved ahead far enough that nothing is shown too early.
    int scale = video ? VideoScale : (int)t->rate;
    int32_t *lengths = calloc(count, 4), *later = calloc(count, 4);
    int64_t start = 0, media = 0, skip = 0;
    BOOL reordered = NO;
    if (video) {
        int64_t *shown = malloc(count * 8), *sorted = malloc(count * 8);
        for (size_t i = 0; i < count; i++) sorted[i] = shown[i] = samples[i].time == INT64_MIN ? (i ? shown[i - 1] + t->frame : 0) : samples[i].time;
        qsort(sorted, count, 8, Earlier);
        start = sorted[0];
        // Times are rounded to milliseconds in most files. With an even rate the true ones are known, and motion is smooth.
        BOOL even = t->frame > 1000000;
        for (size_t i = 0; even && i < count; i++) {
            int64_t off = (shown[i] - start) % t->frame;
            even = MIN(off, t->frame - off) <= 1100000;
        }
        for (size_t i = 0; i < count; i++) {
            int64_t *both[] = { &shown[i], &sorted[i] };
            for (int k = 0; k < 2; k++) {
                int64_t from = *both[k] - start;
                *both[k] = even ? (int64_t)llround((double)from / t->frame) * t->frame / 1000 : from / 1000;
            }
            skip = MAX(skip, sorted[i] - shown[i]);
        }
        if (skip > INT32_MAX / 2) skip = 0;
        for (size_t i = 0; i < count; i++) {
            lengths[i] = i + 1 < count ? (int32_t)MIN(INT32_MAX, sorted[i + 1] - sorted[i]) : (int32_t)(t->frame ? t->frame / 1000 : count > 1 ? lengths[i - 1] : 40000);
            later[i] = (int32_t)MIN(INT32_MAX, MAX(0, shown[i] - sorted[i] + skip));
            reordered |= later[i] != 0;
            media += lengths[i];
        }
        free(shown); free(sorted);
    } else {
        // Sound runs without gaps by its own clock. Only where the file jumps by more than a moment, a piece lasts longer.
        Reader *r = calloc(1, sizeof(Reader));
        r->fd = fd; r->size = INT64_MAX;
        BOOL same = [t->codec hasPrefix:@"A_AAC"] || [t->codec isEqualToString:@"A_AC3"] || [t->codec isEqualToString:@"A_FLAC"] || [t->codec hasPrefix:@"A_MPEG/L"] || [t->codec isEqualToString:@"A_EAC3"];
        int usual = SoundFrames(t, first.bytes, first.length);
        start = samples[0].time == INT64_MIN ? 0 : samples[0].time;
        for (size_t i = 0; i < count; i++) {
            int frames = usual;
            if (!same) {
                const uint8_t *p = t->own ? (const uint8_t *)t->own.bytes + samples[i].offset : Peek(r, samples[i].offset, MIN(2, samples[i].size));
                frames = p ? SoundFrames(t, p, samples[i].size) : usual;
            }
            if (i && samples[i].time != INT64_MIN) {
                int64_t gap = (int64_t)((samples[i].time - start) / 1e9 * scale) - media;
                if (gap > scale / 8) { lengths[i - 1] += (int32_t)MIN(gap, INT32_MAX / 2); media += gap; }
            }
            lengths[i] = frames;
            media += frames;
        }
        free(r);
        skip = t->delay * scale / 1000000000;
        if (!usual) media = 0;
        if (t->block) { media = 0; for (size_t i = 0; i < count; i++) media += samples[i].size / t->block; }
    }
    int64_t milliseconds = MAX(0, video ? media : media - skip) * MovieScale / scale, wait = MAX(0, start / 1000000);
    if (milliseconds) Atom(d, "trak", ^{
        Atom(d, "tkhd", ^{
            B32(d, 1 << 24 | (video ? 7 : 6)); B64(d, 0); B64(d, 0); B32(d, ident); B32(d, 0); B64(d, wait + milliseconds); Zeros(d, 8);
            B16(d, 0); B16(d, video ? 0 : 1); B16(d, video ? 0 : 0x100); B16(d, 0);   // sounds are alternatives to each other
            const int32_t matrix[] = { 0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000 };
            for (int i = 0; i < 9; i++) B32(d, matrix[i]);
            int64_t width = t->shownWidth && t->shownHeight ? (int64_t)t->height * t->shownWidth / t->shownHeight : t->width;
            B32(d, video ? width << 16 : 0); B32(d, video ? (int64_t)t->height << 16 : 0);
        });
        Atom(d, "edts", ^{ Atom(d, "elst", ^{
            B32(d, 1 << 24); B32(d, wait ? 2 : 1);
            if (wait) { B64(d, wait); B64(d, -1); B32(d, 1 << 16); }
            B64(d, milliseconds); B64(d, skip); B32(d, 1 << 16);
        }); });
        Atom(d, "mdia", ^{
            Atom(d, "mdhd", ^{
                B32(d, 1 << 24); B64(d, 0); B64(d, 0); B32(d, scale); B64(d, media);
                const char *l = t->language.length == 3 ? t->language.UTF8String : "und";
                B16(d, (l[0] & 31) << 10 | (l[1] & 31) << 5 | (l[2] & 31)); B16(d, 0);
            });
            Atom(d, "hdlr", ^{ B32(d, 0); B32(d, 0); [d appendBytes:video ? "vide" : "soun" length:4]; Zeros(d, 13); });
            Atom(d, "minf", ^{
                if (video) Atom(d, "vmhd", ^{ B32(d, 1); Zeros(d, 8); }); else Atom(d, "smhd", ^{ Zeros(d, 8); });
                Atom(d, "dinf", ^{ Atom(d, "dref", ^{ B32(d, 0); B32(d, 1); Atom(d, "url ", ^{
                    if (t->own) { B32(d, 1); return; }   // in this file
                    B32(d, 0);
                    const char *url = [NSURL fileURLWithPath:film].absoluteString.UTF8String;
                    [d appendBytes:url length:strlen(url) + 1];
                }); }); });
                Atom(d, "stbl", ^{
                    Atom(d, "stsd", ^{ B32(d, 0); B32(d, 1); [d appendData:description]; });
                    Atom(d, "stts", ^{ B32(d, 0); if (t->block) { B32(d, 1); B32(d, media); B32(d, 1); } else Runs(d, lengths, count); });
                    if (reordered) Atom(d, "ctts", ^{ B32(d, 0); Runs(d, later, count); });
                    if (video) Atom(d, "stss", ^{
                        B32(d, 0);
                        uint32_t keys = 0;
                        for (size_t i = 0; i < count; i++) keys += samples[i].key;
                        B32(d, keys);
                        for (size_t i = 0; i < count; i++) if (samples[i].key) B32(d, (int64_t)i + 1);
                    });
                    // Says that sound needs one piece ahead to begin, so that nothing else is cut off at the start by guess.
                    if ([t->codec hasPrefix:@"A_AAC"]) {
                        Atom(d, "sgpd", ^{ B32(d, 1 << 24); [d appendBytes:"roll" length:4]; B32(d, 2); B32(d, 1); B16(d, -1); });
                        Atom(d, "sbgp", ^{ B32(d, 0); [d appendBytes:"roll" length:4]; B32(d, 1); B32(d, (int64_t)count); B32(d, 1); });
                    }
                    Atom(d, "stsc", ^{
                        B32(d, 0);
                        if (!t->block) { B32(d, 1); B32(d, 1); B32(d, 1); B32(d, 1); return; }
                        B32(d, (int64_t)count);
                        for (size_t i = 0; i < count; i++) { B32(d, (int64_t)i + 1); B32(d, samples[i].size / t->block); B32(d, 1); }
                    });
                    Atom(d, "stsz", ^{ B32(d, 0); if (t->block) { B32(d, t->block); B32(d, media); return; } B32(d, 0); B32(d, (int64_t)count); for (size_t i = 0; i < count; i++) B32(d, samples[i].size); });
                    Atom(d, "co64", ^{ B32(d, 0); B32(d, (int64_t)count); for (size_t i = 0; i < count; i++) B64(d, samples[i].offset + (t->own ? base : 0)); });
                });
            });
        });
        if (t->name.length) Atom(d, "udta", ^{ Atom(d, "name", ^{ [d appendData:[t->name dataUsingEncoding:NSUTF8StringEncoding]]; }); });
    });
    free(lengths); free(later);
    return milliseconds ? wait + milliseconds : 0;
}

#pragma mark Subtitles inside

static NSData *Inflate(NSData *d) {   // zlib: two bytes ahead of the raw stream
    if (d.length < 3) return d;
    NSMutableData *out = [NSMutableData dataWithLength:MAX(65536, d.length * 20)];
    size_t n = compression_decode_buffer(out.mutableBytes, out.length, (const uint8_t *)d.bytes + 2, d.length - 2, NULL, COMPRESSION_ZLIB);
    out.length = n;
    return out;
}

static MGTextTrack *ReadTexts(MGTrack *t, int fd) {
    BOOL rich = [t->codec isEqualToString:@"S_TEXT/ASS"] || [t->codec isEqualToString:@"S_TEXT/SSA"] || [t->codec isEqualToString:@"S_ASS"];
    if (!rich && ![t->codec isEqualToString:@"S_TEXT/UTF8"] && ![t->codec isEqualToString:@"S_TEXT/WEBVTT"] && ![t->codec isEqualToString:@"S_TEXT/ASCII"]) return nil;
    NSMutableArray<MGCue *> *cues = [NSMutableArray array];
    for (size_t i = 0; i < t->samples.count; i++) {
        Sample s = t->samples.all[i];
        if (s.size > 1 << 20 || s.time == INT64_MIN) continue;
        NSMutableData *d = [NSMutableData dataWithLength:s.size];
        if (pread(fd, d.mutableBytes, s.size, s.offset) != (ssize_t)s.size) continue;
        if (t->stripped) [d replaceBytesInRange:NSMakeRange(0, 0) withBytes:t->stripped.bytes length:t->stripped.length];
        NSString *text = [[NSString alloc] initWithData:t->deflated ? Inflate(d) : d encoding:NSUTF8StringEncoding];
        if (rich) {   // order, layer, style, name, three margins, effect, text
            NSArray *parts = [text componentsSeparatedByString:@","];
            text = parts.count < 9 ? nil : [[parts subarrayWithRange:NSMakeRange(8, parts.count - 8)] componentsJoinedByString:@","];
        }
        MGCue *cue = [MGSubtitles cue:text from:s.time / 1e9 to:(s.time / 1e6 + (s.length ? s.length / 1e3 : 4000)) / 1e3];
        if (cue) [cues addObject:cue];
    }
    if (!cues.count) return nil;
    MGTextTrack *track = [MGTextTrack new];
    NSString *language = [[NSLocale localeWithLocaleIdentifier:MGLanguage.current] localizedStringForLanguageCode:t->language];
    track.language = [NSLocale canonicalLanguageIdentifierFromString:t->language ?: @""];
    track.name = t->name.length && language ? [NSString stringWithFormat:@"%@ (%@)", language, t->name] : language ?: t->name ?: @"";
    track.cues = [cues sortedArrayWithOptions:NSSortStable usingComparator:^(MGCue *a, MGCue *b) { return a->from < b->from ? NSOrderedAscending : a->from > b->from ? NSOrderedDescending : NSOrderedSame; }];
    return track;
}

#pragma mark Films

@implementation MGMovie

- (void)dealloc { if (_url) unlink(_url.fileSystemRepresentation); }

+ (BOOL)reads:(NSString *)path { return [@[@"mkv", @"webm", @"mka", @"avi"] containsObject:path.pathExtension.lowercaseString]; }

/// Puts the samples of a track together that are not in one piece in the file.
static void Collect(MGTrack *t, int fd) {
    NSMutableData *all = [NSMutableData data];
    for (size_t i = 0; i < t->samples.count; i++) {
        Sample *s = &t->samples.all[i];
        int64_t at = (int64_t)all.length;
        [all appendData:t->stripped];
        [all increaseLengthBy:s->size];
        if (pread(fd, (uint8_t *)all.mutableBytes + all.length - s->size, s->size, s->offset) != (ssize_t)s->size) { t->samples.count = i; break; }
        s->offset = at;
        s->size += (uint32_t)t->stripped.length;
    }
    t->own = all;
}

+ (instancetype)open:(NSString *)path progress:(void (^)(double))progress cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st)) { if (error) *error = MGPosixError(errno, path); if (fd >= 0) close(fd); return nil; }
    uint8_t start[12] = { 0 };
    pread(fd, start, sizeof start, 0);
    NSArray<MGTrack *> *tracks = !memcmp(start, "RIFF", 4) ? ReadAvi(fd, st.st_size, progress, cancelled) : ReadMatroska(fd, st.st_size, progress, cancelled);
    MGMovie *movie = nil;
    NSString *problem = nil;
    if (cancelled && cancelled()) problem = @"";
    else {
        movie = [MGMovie new];
        problem = [movie build:tracks from:path fd:fd];
    }
    close(fd);
    if (!problem) return movie;
    if (error) *error = problem.length ? MGError(problem) : [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
    return nil;
}

/// nil when it went well, otherwise what is wrong.
- (NSString *)build:(NSArray<MGTrack *> *)tracks from:(NSString *)path fd:(int)fd {
    NSMutableData *atoms = [NSMutableData data], *own = [NSMutableData data];
    NSMutableArray *texts = [NSMutableArray array];
    enum { Head = 36 };   // ftyp and the start of mdat
    __block int64_t longest = 0;
    int ident = 0, pictures = 0, sounds = 0;
    NSString *missing = nil;
    NSUInteger sound = 0;
    BOOL preferred = NO;
    for (MGTrack *t in tracks) {
        if (t->unreadable) { missing = missing ?: t->codec; continue; }
        if (t->media == MGMediaText) { MGTextTrack *text = ReadTexts(t, fd); if (text) [texts addObject:text]; continue; }
        if (t->media != MGMediaVideo && t->media != MGMediaAudio) continue;
        BOOL video = t->media == MGMediaVideo;
        if (video && pictures) continue;
        if (t->deflated || (video && t->stripped)) { missing = missing ?: t->codec; continue; }
        if (t->stripped) Collect(t, fd);
        NSUInteger at = atoms.length;
        int64_t length = WriteTrack(atoms, t, fd, path, ident + 1, Head + (int64_t)own.length);
        if (!length) { missing = missing ?: t->codec; continue; }
        if (!video && (!sounds || (t->preferred && !preferred))) { sound = at; preferred = t->preferred; _soundLanguage = [NSLocale canonicalLanguageIdentifierFromString:t->language ?: @""]; }
        if (t->own) [own appendData:t->own];
        longest = MAX(longest, length);
        ident++;
        if (video) pictures++; else sounds++;
    }
    // One sound is switched on: the one the film prefers, otherwise the first that can be played.
    enum { Flags = 8 + 8 + 3 };
    if (sounds) [atoms replaceBytesInRange:NSMakeRange(sound + Flags, 1) withBytes:"\7"];
    BOOL hasPictures = NO, hasSounds = NO;
    for (MGTrack *t in tracks) { hasPictures |= t->media == MGMediaVideo; hasSounds |= t->media == MGMediaAudio && t->samples.count; }
    if (!ident || (hasPictures && !pictures) || (hasSounds && !sounds)) {
        NSString *codec = [missing hasPrefix:@"V_MPEG4/ISO/A"] ? @"MPEG-4 ASP (Xvid, DivX)" : missing.length > 2 ? [missing substringFromIndex:2] : nil;
        return codec.length ? [NSString stringWithFormat:L(@"This video contains %@, which macOS cannot play."), codec] : L(@"This video is damaged or not complete.");
    }
    NSMutableData *file = [NSMutableData data];
    Atom(file, "ftyp", ^{ [file appendBytes:"mp42\0\0\0\0mp42" length:12]; });
    B32(file, 1); [file appendBytes:"mdat" length:4]; B64(file, 16 + (int64_t)own.length);
    [file appendData:own];
    Atom(file, "moov", ^{
        Atom(file, "mvhd", ^{
            B32(file, 1 << 24); B64(file, 0); B64(file, 0); B32(file, MovieScale); B64(file, longest); B32(file, 1 << 16); B16(file, 0x100); Zeros(file, 10);
            const int32_t matrix[] = { 0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000 };
            for (int i = 0; i < 9; i++) B32(file, matrix[i]);
            Zeros(file, 24); B32(file, ident + 1);
        });
        [file appendData:atoms];
    });
    NSString *target = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"MarGibFiles-%@.mp4", NSUUID.UUID.UUIDString]];
    NSError *error;
    if (![file writeToFile:target options:0 error:&error]) return error.localizedDescription;
    _url = [NSURL fileURLWithPath:target];
    _texts = texts;
    return nil;
}

@end
