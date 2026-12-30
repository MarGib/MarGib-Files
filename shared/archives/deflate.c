// Deflate on all processors: the data are cut into pieces, each is compressed knowing the 32 KB before it, and together
// they are one stream like any other.
#include "pack.h"
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
#ifdef _WIN32
#include <process.h>
#include <windows.h>
typedef SRWLOCK Lock;
typedef CONDITION_VARIABLE Signal;
#define lock AcquireSRWLockExclusive
#define unlock ReleaseSRWLockExclusive
#define wait_for(signal, with) SleepConditionVariableSRW(signal, with, INFINITE, 0)
#define wake WakeAllConditionVariable
#define LOCK SRWLOCK_INIT
#define SIGNAL CONDITION_VARIABLE_INIT
#define WORK unsigned __stdcall
static int start_thread(unsigned(__stdcall *work)(void *)) { return _beginthreadex(NULL, 0, work, NULL, 0, NULL) != 0; }
#else
#include <pthread.h>
typedef pthread_mutex_t Lock;
typedef pthread_cond_t Signal;
#define lock pthread_mutex_lock
#define unlock pthread_mutex_unlock
#define wait_for pthread_cond_wait
#define wake pthread_cond_broadcast
#define LOCK PTHREAD_MUTEX_INITIALIZER
#define SIGNAL PTHREAD_COND_INITIALIZER
#define WORK void *
static int start_thread(void *(*work)(void *)) {
    pthread_t thread;
    return !pthread_create(&thread, NULL, work, NULL) && !pthread_detach(thread);
}
#endif

enum { PIECE = 1 << 18, WINDOW = 1 << 15, ROOM = PIECE + (PIECE >> 8) + 64, MOST = 66 };

typedef struct {
    uint8_t *in, *out;  // what is before the piece takes the first 32 KB of `in`
    size_t window, size;
    Squeezed piece;
    int is_done;
} Job;

static struct {
    Job jobs[MOST];
    size_t count;                  // of jobs that go round
    size_t given, taken, written;  // numbers of jobs: filled, begun, given to `sink`
    int level;
    int (*sink)(const Squeezed *);
    uint64_t raw;  // of this stream
    uint32_t crc;
} deflater;
static Lock mutex = LOCK;
static Signal is_given = SIGNAL, is_ready = SIGNAL;

static void compress_job(Job *job, z_stream *z) {
    Squeezed *piece = &job->piece;
    const uint8_t *in = job->in + WINDOW;
    piece->crc = (uint32_t)crc32_z(0, in, job->size);
    piece->bytes = job->piece.is_stored ? in : job->out;
    piece->size = job->size;
    if (job->piece.is_stored) return;
    deflateReset(z);
    if (job->window) deflateSetDictionary(z, in - job->window, (uInt)job->window);
    z->next_in = (Bytef *)in;
    z->avail_in = (uInt)job->size;
    z->next_out = job->out;
    z->avail_out = ROOM;
    int result = deflate(z, piece->is_last ? Z_FINISH : Z_SYNC_FLUSH);
    if (result != (piece->is_last ? Z_STREAM_END : Z_OK) || !z->avail_out) die();
    piece->size = ROOM - z->avail_out;
}

static WORK work(void *nothing) {
    z_stream z = {0};
    (void)nothing;
    if (deflateInit2(&z, deflater.level, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK) die();
    for (;;) {
        lock(&mutex);
        while (deflater.taken == deflater.given) wait_for(&is_given, &mutex);
        Job *job = &deflater.jobs[deflater.taken++ % deflater.count];
        unlock(&mutex);
        compress_job(job, &z);
        lock(&mutex);
        job->is_done = 1;
        wake(&is_ready);
        unlock(&mutex);
    }
    return 0;
}

void deflate_start(int level, uint32_t threads, int (*sink)(const Squeezed *)) {
    if (threads > (MOST - 2) / 2) threads = (MOST - 2) / 2;
    deflater.level = level;
    deflater.sink = sink;
    deflater.count = threads * 2 + 2;
    for (size_t i = 0; i < deflater.count; i++) {
        Job *job = &deflater.jobs[i];
        job->in = malloc(WINDOW + PIECE);
        job->out = malloc(ROOM);
        if (!job->in || !job->out) die();
    }
    uint32_t started = 0;
    while (threads--) started += (uint32_t)start_thread(work);
    if (!started) die();
}

// Gives the oldest pieces on, and waits for them while more than `left` are under way
static int write_ready(size_t left) {
    while (deflater.written < deflater.given) {
        Job *job = &deflater.jobs[deflater.written % deflater.count];
        lock(&mutex);
        int must_wait = deflater.given - deflater.written > left, is_done;
        while (!job->is_done && must_wait) wait_for(&is_ready, &mutex);
        is_done = job->is_done;
        unlock(&mutex);
        if (!is_done) return 1;
        Squeezed *piece = &job->piece;
        deflater.crc = piece->is_first ? piece->crc : (uint32_t)crc32_combine(deflater.crc, piece->crc, (long)job->size);
        deflater.raw = (piece->is_first ? 0 : deflater.raw) + job->size;
        piece->crc = deflater.crc;
        piece->raw = deflater.raw;
        if (!deflater.sink(piece)) return 0;
        deflater.written++;
    }
    return 1;
}

static Job *current(void) { return &deflater.jobs[deflater.given % deflater.count]; }

static int give(int is_last) {
    current()->piece.is_last = is_last;
    current()->is_done = 0;
    lock(&mutex);
    deflater.given++;
    wake(&is_given);
    unlock(&mutex);
    // One stays free for the next piece
    return write_ready(deflater.count - 1);
}

void deflate_begin(void *owner, int is_stored) {
    Job *job = current();
    job->window = job->size = 0;
    job->piece = (Squeezed){.owner = owner, .is_first = 1, .is_stored = is_stored};
}

int deflate_data(const void *bytes, size_t size) {
    for (const uint8_t *p = bytes; size;) {
        Job *job = current();
        if (job->size == PIECE) {
            if (!give(0)) return 0;
            Job *next = current();
            next->window = WINDOW;
            next->size = 0;
            next->piece = (Squeezed){.owner = job->piece.owner, .is_stored = job->piece.is_stored};
            memcpy(next->in, job->in + PIECE, WINDOW);
            job = next;
        }
        size_t part = PIECE - job->size < size ? PIECE - job->size : size;
        memcpy(job->in + WINDOW + job->size, p, part);
        job->size += part;
        p += part;
        size -= part;
    }
    return 1;
}

int deflate_end(void) { return give(1); }

int deflate_finish(void) { return write_ready(0); }
