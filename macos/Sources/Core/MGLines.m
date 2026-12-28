#import "MGLines.h"

@implementation MGLines {
    NSUInteger *_starts, _count, _room, _length;
    uint32_t *_states;          // at the start of each line, right up to and including line _known
    NSUInteger _known;
    NSUInteger _oldFrom, _oldTo;   // states from before a change: right again as soon as one of them comes out the same. Empty when _oldTo is 0
    unichar *_buffer;
    NSUInteger _bufferRoom;
}

- (instancetype)initWithText:(NSString *)text {
    if (!(self = [super init])) return nil;
    _room = 1024;
    _starts = malloc(_room * sizeof *_starts);
    _states = malloc(_room * sizeof *_states);
    _starts[0] = 0; _states[0] = 0;
    _count = 1;
    _length = text.length;
    NSUInteger found;
    NSUInteger *more = [self breaksIn:text range:NSMakeRange(0, _length) count:&found];
    [self make:found + 1];
    memcpy(_starts + 1, more, found * sizeof *more);
    _count = found + 1;
    free(more);
    return self;
}
- (void)dealloc { free(_starts); free(_states); free(_buffer); }

- (void)make:(NSUInteger)room {
    if (room <= _room) return;
    _room = room + room / 4;
    _starts = realloc(_starts, _room * sizeof *_starts);
    _states = realloc(_states, _room * sizeof *_states);
}

/// The starts of the lines that begin after a \n inside `range`.
- (NSUInteger *)breaksIn:(NSString *)text range:(NSRange)range count:(NSUInteger *)count {
    enum { Part = 1 << 14 };
    unichar part[Part];
    NSUInteger *list = NULL, n = 0, room = 0;
    for (NSUInteger at = range.location, end = NSMaxRange(range); at < end; at += Part) {
        NSUInteger some = MIN((NSUInteger)Part, end - at);
        [text getCharacters:part range:NSMakeRange(at, some)];
        for (NSUInteger i = 0; i < some; i++) if (part[i] == '\n') {
            if (n == room) list = realloc(list, (room = MAX(256u, room * 2)) * sizeof *list);
            list[n++] = at + i + 1;
        }
    }
    *count = n;
    return list;
}

- (NSUInteger)count { return _count; }
- (NSUInteger)startOf:(NSUInteger)line { return line < _count ? _starts[line] : _length; }
- (NSRange)rangeOf:(NSUInteger)line {
    NSUInteger from = [self startOf:line], to = line + 1 < _count ? _starts[line + 1] - 1 : _length;
    return NSMakeRange(from, to - from);
}
- (NSUInteger)lineAt:(NSUInteger)location {
    NSUInteger low = 0, high = _count;
    while (low + 1 < high) { NSUInteger middle = (low + high) / 2; if (_starts[middle] <= location) low = middle; else high = middle; }
    return low;
}
- (NSRange)wholeLines:(NSRange)range {
    NSUInteger first = [self lineAt:range.location], last = [self lineAt:NSMaxRange(range)];
    if (last > first && _starts[last] == NSMaxRange(range)) last--;
    NSUInteger from = _starts[first];
    return NSMakeRange(from, NSMaxRange([self rangeOf:last]) - from);
}

- (void)changed:(NSString *)text at:(NSUInteger)location length:(NSUInteger)length to:(NSUInteger)newLength {
    NSUInteger first = [self lineAt:location], last = [self lineAt:location + length];   // the lines first + 1 ... last are gone
    NSUInteger found;
    NSUInteger *more = [self breaksIn:text range:NSMakeRange(location, newLength) count:&found];
    NSInteger lines = (NSInteger)found - (NSInteger)(last - first), shift = (NSInteger)newLength - (NSInteger)length;
    [self make:(NSUInteger)((NSInteger)_count + lines)];
    memmove(_starts + first + 1 + found, _starts + last + 1, (_count - last - 1) * sizeof *_starts);
    memmove(_states + first + 1 + found, _states + last + 1, (_count - last - 1) * sizeof *_states);
    memcpy(_starts + first + 1, more, found * sizeof *more);
    free(more);
    _count = (NSUInteger)((NSInteger)_count + lines);
    if (shift) for (NSUInteger i = first + 1 + found; i < _count; i++) _starts[i] = (NSUInteger)((NSInteger)_starts[i] + shift);
    _length = (NSUInteger)((NSInteger)_length + shift);

    if (_oldTo) {
        if (_oldTo <= last) _oldTo = _oldTo > first ? 0 : _oldTo;
        else {
            _oldTo = (NSUInteger)((NSInteger)_oldTo + lines);
            _oldFrom = _oldFrom > last ? (NSUInteger)((NSInteger)_oldFrom + lines) : _oldFrom > first ? first + found + 1 : MAX(_oldFrom, first + found + 1);
        }
    } else if (_known > last) { _oldFrom = first + found + 1; _oldTo = (NSUInteger)((NSInteger)_known + lines); }
    _known = MIN(_known, first);
}

- (void)setSyntax:(MGSyntax *)syntax { _syntax = syntax; _known = _oldTo = 0; }

- (NSUInteger)load:(NSUInteger)line of:(NSString *)text {
    NSRange r = [self rangeOf:line];
    if (r.length > _bufferRoom) { free(_buffer); _buffer = malloc((_bufferRoom = r.length + 256) * sizeof(unichar)); }
    [text getCharacters:_buffer range:r];
    return r.length;
}

- (void)pieces:(MGPieces *)pieces ofLine:(NSUInteger)line in:(NSString *)text {
    pieces->count = 0;
    if (!_syntax || line >= _count) return;
    while (_known < line) @autoreleasepool {
        NSUInteger n = [self load:_known of:text];
        uint32_t next = [_syntax scan:_buffer length:n state:_states[_known] pieces:NULL];
        _known++;
        if (_oldTo && _known >= _oldFrom && _known <= _oldTo && _states[_known] == next) { _known = _oldTo; _oldTo = 0; }
        else _states[_known] = next;
        if (_oldTo && _known >= _oldTo) _oldTo = 0;
    }
    NSUInteger n = [self load:line of:text];
    [_syntax scan:_buffer length:n state:_states[line] pieces:pieces];
}
@end
