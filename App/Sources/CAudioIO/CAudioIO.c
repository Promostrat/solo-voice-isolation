#include "CAudioIO.h"

#include <math.h>
#include <stdio.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#ifdef __APPLE__
#include <dispatch/dispatch.h>
#endif

static void raise_peak(float *p, float v);
static float block_peak(const float *x, size_t n);

// ---------------------------------------------------------------------------
// Ring buffer

struct vi_ring {
    float *data;
    size_t capacity; // power of two
    size_t mask;
    _Atomic size_t write_pos; // total samples ever written
    _Atomic size_t read_pos;  // total samples ever read
};

static size_t next_pow2(size_t v)
{
    size_t p = 1;
    while (p < v) {
        p <<= 1;
    }
    return p;
}

vi_ring *vi_ring_create(size_t min_capacity)
{
    vi_ring *r = calloc(1, sizeof(vi_ring));
    if (!r) {
        return NULL;
    }
    r->capacity = next_pow2(min_capacity < 2 ? 2 : min_capacity);
    r->mask = r->capacity - 1;
    r->data = calloc(r->capacity, sizeof(float));
    if (!r->data) {
        free(r);
        return NULL;
    }
    atomic_init(&r->write_pos, 0);
    atomic_init(&r->read_pos, 0);
    return r;
}

void vi_ring_destroy(vi_ring *r)
{
    if (r) {
        free(r->data);
        free(r);
    }
}

size_t vi_ring_capacity(const vi_ring *r)
{
    return r->capacity;
}

size_t vi_ring_available(const vi_ring *r)
{
    size_t w = atomic_load_explicit(&((vi_ring *)r)->write_pos, memory_order_acquire);
    size_t rd = atomic_load_explicit(&((vi_ring *)r)->read_pos, memory_order_acquire);
    return w - rd;
}

size_t vi_ring_write(vi_ring *r, const float *src, size_t n)
{
    size_t w = atomic_load_explicit(&r->write_pos, memory_order_relaxed);
    size_t rd = atomic_load_explicit(&r->read_pos, memory_order_acquire);
    size_t space = r->capacity - (w - rd);
    if (n > space) {
        n = space;
    }
    size_t start = w & r->mask;
    size_t first = r->capacity - start;
    if (first > n) {
        first = n;
    }
    memcpy(r->data + start, src, first * sizeof(float));
    if (n > first) {
        memcpy(r->data, src + first, (n - first) * sizeof(float));
    }
    atomic_store_explicit(&r->write_pos, w + n, memory_order_release);
    return n;
}

size_t vi_ring_read(vi_ring *r, float *dst, size_t n)
{
    size_t rd = atomic_load_explicit(&r->read_pos, memory_order_relaxed);
    size_t w = atomic_load_explicit(&r->write_pos, memory_order_acquire);
    size_t avail = w - rd;
    if (n > avail) {
        n = avail;
    }
    size_t start = rd & r->mask;
    size_t first = r->capacity - start;
    if (first > n) {
        first = n;
    }
    memcpy(dst, r->data + start, first * sizeof(float));
    if (n > first) {
        memcpy(dst + first, r->data, (n - first) * sizeof(float));
    }
    atomic_store_explicit(&r->read_pos, rd + n, memory_order_release);
    return n;
}

size_t vi_ring_discard(vi_ring *r, size_t n)
{
    size_t rd = atomic_load_explicit(&r->read_pos, memory_order_relaxed);
    size_t w = atomic_load_explicit(&r->write_pos, memory_order_acquire);
    size_t avail = w - rd;
    if (n > avail) {
        n = avail;
    }
    atomic_store_explicit(&r->read_pos, rd + n, memory_order_release);
    return n;
}

void vi_ring_clear(vi_ring *r)
{
    size_t w = atomic_load_explicit(&r->write_pos, memory_order_acquire);
    atomic_store_explicit(&r->read_pos, w, memory_order_release);
}

// ---------------------------------------------------------------------------
// Output timeline (Promostrat fork, 1.3.2): see the picture in CAudioIO.h.
//
// Two layers over one absolute sample position: processed (written by the processing
// thread) and raw (written by the feeder, `raw_lead` samples ahead of its input position).
// Each layer is valid on [from, end). A writer that skips ahead stores `from` before `end`;
// the reader loads `end` before `from`, so it never trusts stale samples. Writers never write
// at or beyond read_pos + capacity, so they never touch what the reader may still read.

#define VI_FADE 240                       // 5 ms crossfade between the layers
#define VI_MODEL_RING (1u << 18)          // 5.4 s of 48 kHz audio queued for processing
#define VI_FAIL_OPEN_MARGIN 5760u         // 120 ms of processing time covered by the cushion
#define VI_LEGACY_MARGIN 2400u            // 1.3.1's 50 ms

struct vi_timeline {
    float *proc;
    float *raw;
    size_t cap;  // power of two
    size_t mask;
    _Atomic uint64_t proc_from, proc_end;
    _Atomic uint64_t raw_from, raw_end;
    _Atomic uint64_t head;      // mic samples fed so far
    _Atomic uint64_t read_pos;  // next position the reader plays
    // Set by the processing thread, read by the feeder.
    _Atomic uint32_t raw_lead;
    _Atomic float raw_gain;
    // Switch-over window [switch_from, switch_until) (1.6.1): set by the processing thread,
    // read by the reader. switch_closing, switch_cap: processing thread only.
    _Atomic uint64_t switch_from, switch_until;
    bool switch_closing;        // a switch began and its new stage's output isn't back yet
    uint64_t switch_cap;        // the open switch's latest end (VI_SWITCH_MAX_SAMPLES)
    // Reader-only state.
    int on_raw;                 // playing the raw layer
    int in_late;                // playing raw because processing is late (a busy stretch)
    int fade_left;              // samples left of the current crossfade
    float fade_from;            // raw gain at the start of a fade into raw
    float ep, er;               // smoothed power of processed and raw (gain estimate)
};

static vi_timeline *timeline_create(size_t min_capacity)
{
    vi_timeline *t = calloc(1, sizeof(vi_timeline));
    if (!t) {
        return NULL;
    }
    t->cap = next_pow2(min_capacity < 2 ? 2 : min_capacity);
    t->mask = t->cap - 1;
    t->proc = calloc(t->cap, sizeof(float));
    t->raw = calloc(t->cap, sizeof(float));
    if (!t->proc || !t->raw) {
        free(t->proc);
        free(t->raw);
        free(t);
        return NULL;
    }
    atomic_init(&t->raw_gain, 1.f);
    return t;
}

static void timeline_destroy(vi_timeline *t)
{
    if (t) {
        free(t->proc);
        free(t->raw);
        free(t);
    }
}

static void timeline_reset(vi_timeline *t)
{
    atomic_store(&t->proc_from, 0);
    atomic_store(&t->proc_end, 0);
    atomic_store(&t->raw_from, 0);
    atomic_store(&t->raw_end, 0);
    atomic_store(&t->head, 0);
    atomic_store(&t->read_pos, 0);
    atomic_store(&t->switch_from, 0);
    atomic_store(&t->switch_until, 0);
    t->switch_closing = false;
    t->switch_cap = 0;
    t->on_raw = 0;
    t->in_late = 0;
    t->fade_left = 0;
    t->fade_from = 1.f;
    t->ep = 0;
    t->er = 0;
}

/// Copies n samples to positions pos.. of one layer (wrapping).
static void layer_copy(vi_timeline *t, float *layer, uint64_t pos, const float *x, size_t n, float gain)
{
    for (size_t i = 0; i < n; i++) {
        float v = x[i] * gain;
        if (gain != 1.f) {
            v = v > 1.f ? 1.f : (v < -1.f ? -1.f : v);
        }
        layer[(pos + i) & t->mask] = v;
    }
}

/// Stores x at positions pos.. of one layer whose valid range is [from, end). Returns how many
/// were stored. Positions before `end` or already read are dropped; a start past `end` moves
/// `from` (a gap); writes stop at read_pos + capacity.
static size_t layer_write(vi_timeline *t, float *layer, _Atomic uint64_t *from, _Atomic uint64_t *end,
                          uint64_t pos, const float *x, size_t n, float gain, uint64_t *stored_at)
{
    uint64_t e = atomic_load_explicit(end, memory_order_relaxed);
    uint64_t r = atomic_load_explicit(&t->read_pos, memory_order_acquire);
    uint64_t lo = pos;
    if (lo < e) lo = e;
    if (lo < r) lo = r;
    uint64_t hi = pos + n;
    if (hi > r + t->cap) hi = r + t->cap;
    if (hi <= lo) {
        return 0;
    }
    if (lo > e) {
        // A gap: what lies between is not this layer's.
        atomic_store_explicit(from, lo, memory_order_release);
        atomic_store_explicit(end, lo, memory_order_release);
    }
    layer_copy(t, layer, lo, x + (lo - pos), (size_t)(hi - lo), gain);
    atomic_store_explicit(end, hi, memory_order_release);
    if (stored_at) {
        *stored_at = lo;
    }
    return (size_t)(hi - lo);
}

// ---------------------------------------------------------------------------
// Shared IO state

vi_io *vi_io_create(size_t in_capacity, size_t out_capacity, uint32_t max_frames_per_callback)
{
    vi_io *io = calloc(1, sizeof(vi_io));
    if (!io) {
        return NULL;
    }
    io->in_ring = vi_ring_create(in_capacity);
    io->model_ring = vi_ring_create(VI_MODEL_RING);
    io->tl = timeline_create(out_capacity);
    io->scratch_frames = max_frames_per_callback;
    io->scratch = calloc(max_frames_per_callback, sizeof(float));
    if (!io->in_ring || !io->model_ring || !io->tl || !io->scratch) {
        vi_io_destroy(io);
        return NULL;
    }
#ifdef __APPLE__
    io->wakeup = (void *)dispatch_semaphore_create(0);
    io->model_wakeup = (void *)dispatch_semaphore_create(0);
#endif
    vi_io_set_pacing(io, 48000 / 25, true);
    return io;
}

void vi_io_destroy(vi_io *io)
{
    if (!io) {
        return;
    }
    vi_ring_destroy(io->in_ring);
    vi_ring_destroy(io->model_ring);
    timeline_destroy(io->tl);
    free(io->scratch);
#ifdef __APPLE__
    if (io->wakeup) {
        dispatch_release((dispatch_semaphore_t)io->wakeup);
    }
    if (io->model_wakeup) {
        dispatch_release((dispatch_semaphore_t)io->model_wakeup);
    }
#endif
    free(io);
}

static bool wait_on(void *sem, uint32_t timeout_ms)
{
#ifdef __APPLE__
    if (sem) {
        dispatch_time_t t = dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeout_ms * 1000000LL);
        return dispatch_semaphore_wait((dispatch_semaphore_t)sem, t) == 0;
    }
#endif
    (void)sem;
    (void)timeout_ms;
    return false;
}

bool vi_io_wait(vi_io *io, uint32_t timeout_ms)
{
    return wait_on(io->wakeup, timeout_ms);
}

bool vi_io_wait_model(vi_io *io, uint32_t timeout_ms)
{
    return wait_on(io->model_wakeup, timeout_ms);
}

void vi_io_reset(vi_io *io)
{
    vi_ring_clear(io->in_ring);
    vi_ring_clear(io->model_ring);
    timeline_reset(io->tl);
    io->input_peak = 0;
    io->output_peak = 0;
    io->underruns = 0;
    io->overflows = 0;
    io->underrun_frames = 0;
    io->fallback_frames = 0;
    io->fallback_events = 0;
    io->model_lost = 0;
    io->startup_frames = 0;
    io->switch_frames = 0;
    io->primed = false;
    io->mic_base = atomic_load_explicit(&io->in_ring->write_pos, memory_order_acquire);
}

void vi_io_set_pacing(vi_io *io, uint32_t chunk, bool fail_open)
{
    const uint32_t ten_ms = 480;
    uint32_t prime, target;
    if (fail_open) {
        prime = chunk + VI_FAIL_OPEN_MARGIN;
        target = prime + 2 * ten_ms;
    } else {
        prime = chunk + VI_LEGACY_MARGIN;
        target = chunk * 2 + VI_LEGACY_MARGIN;
    }
    __atomic_store_n(&io->prime_samples, prime, __ATOMIC_RELAXED);
    __atomic_store_n(&io->target_samples, target, __ATOMIC_RELAXED);
    __atomic_store_n(&io->max_samples, target + 11 * ten_ms, __ATOMIC_RELAXED);
    __atomic_store_n(&io->fail_open, fail_open, __ATOMIC_RELEASE);
}

void vi_io_set_raw_lead(vi_io *io, uint32_t lead, float gain)
{
    atomic_store_explicit(&io->tl->raw_lead, lead, memory_order_relaxed);
    atomic_store_explicit(&io->tl->raw_gain, gain, memory_order_relaxed);
}

uint64_t vi_io_head(vi_io *io)
{
    return atomic_load_explicit(&io->tl->head, memory_order_acquire);
}

uint64_t vi_io_read_pos(vi_io *io)
{
    return atomic_load_explicit(&io->tl->read_pos, memory_order_acquire);
}

uint64_t vi_io_mic_captured(vi_io *io)
{
    return (uint64_t)atomic_load_explicit(&io->in_ring->write_pos, memory_order_acquire) - io->mic_base;
}

uint32_t vi_io_raw_lead(vi_io *io)
{
    return atomic_load_explicit(&io->tl->raw_lead, memory_order_relaxed);
}

bool vi_io_fails_open(vi_io *io)
{
    return __atomic_load_n(&io->fail_open, __ATOMIC_ACQUIRE);
}

void vi_io_feed(vi_io *io, const float *x, size_t n)
{
    __atomic_add_fetch(&io->feed_seq, 1, __ATOMIC_ACQ_REL); // odd: feeding
    vi_timeline *t = io->tl;
    uint64_t h = atomic_load_explicit(&t->head, memory_order_relaxed);
    uint32_t lead = atomic_load_explicit(&t->raw_lead, memory_order_relaxed);
    float gain = atomic_load_explicit(&t->raw_gain, memory_order_relaxed);
    if (h == 0 && lead > 0 && atomic_load_explicit(&t->raw_end, memory_order_relaxed) == 0) {
        // Before the first mic sample there was silence: the raw layer starts at position 0,
        // so a slow first chunk isn't a dropout.
        for (uint64_t p = 0; p < lead && p < t->cap; p++) {
            t->raw[p & t->mask] = 0.f;
        }
        atomic_store_explicit(&t->raw_end, lead < t->cap ? lead : t->cap, memory_order_release);
    }
    layer_write(t, t->raw, &t->raw_from, &t->raw_end, h + lead, x, n, gain, NULL);
    size_t queued = vi_ring_write(io->model_ring, x, n);
    if (queued < n) {
        __atomic_add_fetch(&io->model_lost, (uint64_t)(n - queued), __ATOMIC_RELEASE);
    }
    atomic_store_explicit(&t->head, h + n, memory_order_release);
    __atomic_add_fetch(&io->feed_seq, 1, __ATOMIC_ACQ_REL); // even: done
#ifdef __APPLE__
    if (io->model_wakeup) {
        dispatch_semaphore_signal((dispatch_semaphore_t)io->model_wakeup);
    }
#endif
}

uint64_t vi_io_model_resync(vi_io *io)
{
    for (;;) {
        uint32_t s1 = __atomic_load_n(&io->feed_seq, __ATOMIC_ACQUIRE);
        if (s1 & 1) {
            continue; // a feed is half done (a few microseconds)
        }
        vi_ring_clear(io->model_ring);
        uint64_t h = atomic_load_explicit(&io->tl->head, memory_order_acquire);
        if (__atomic_load_n(&io->feed_seq, __ATOMIC_ACQUIRE) == s1) {
            // No feed ran in between: the queue is empty and the next sample in it is h.
            return h;
        }
    }
}

size_t vi_io_write_processed(vi_io *io, uint64_t pos, const float *x, size_t n)
{
    vi_timeline *t = io->tl;
    uint64_t at = 0;
    size_t stored = layer_write(t, t->proc, &t->proc_from, &t->proc_end, pos, x, n, 1.f, &at);
    if (stored > 0 && t->switch_closing) {
        // The new stage's output is back: the switch-over ends where it starts.
        t->switch_closing = false;
        if (at < atomic_load_explicit(&t->switch_until, memory_order_relaxed)) {
            atomic_store_explicit(&t->switch_until, at, memory_order_release);
        }
    }
    return stored;
}

// Switch-over window (1.6.1). From the reader's position at the start of the rebuild: a gap
// in the processed layer (gate to Off) also drops the processed audio not yet played, so the
// raw mic stands in from there. Only the processing thread writes these. A switch that begins
// while the last one's output isn't back yet (switch_closing) carries on that window, start
// and cap included: repeated toggles or a stuck rebuild never stretch it past the cap.
void vi_io_switch_begin(vi_io *io)
{
    vi_timeline *t = io->tl;
    if (!t->switch_closing) {
        const uint64_t r = atomic_load_explicit(&t->read_pos, memory_order_acquire);
        const uint64_t h = atomic_load_explicit(&t->head, memory_order_acquire);
        t->switch_cap = h + atomic_load_explicit(&t->raw_lead, memory_order_relaxed) + VI_SWITCH_MAX_SAMPLES;
        atomic_store_explicit(&t->switch_from, r, memory_order_relaxed);
    }
    atomic_store_explicit(&t->switch_until, t->switch_cap, memory_order_release);
    t->switch_closing = true;
}

void vi_io_switch_ready(vi_io *io, uint32_t grace)
{
    vi_timeline *t = io->tl;
    const uint64_t h = atomic_load_explicit(&t->head, memory_order_acquire);
    const uint64_t cap = h + atomic_load_explicit(&t->raw_lead, memory_order_relaxed) + grace;
    if (cap < atomic_load_explicit(&t->switch_until, memory_order_relaxed)) {
        atomic_store_explicit(&t->switch_until, cap, memory_order_release);
    }
}

bool vi_io_switch_settled(vi_io *io)
{
    vi_timeline *t = io->tl;
    const uint64_t until = atomic_load_explicit(&t->switch_until, memory_order_acquire);
    return until != UINT64_MAX && atomic_load_explicit(&t->read_pos, memory_order_acquire) >= until;
}

static bool layer_has(uint64_t p, uint64_t from, uint64_t end)
{
    return p >= from && p < end;
}

void vi_output_pull(vi_io *io, float *out, uint32_t frames)
{
    vi_timeline *t = io->tl;
    const bool fail_open = __atomic_load_n(&io->fail_open, __ATOMIC_ACQUIRE);
    const uint64_t prime = __atomic_load_n(&io->prime_samples, __ATOMIC_RELAXED);
    const uint64_t target = __atomic_load_n(&io->target_samples, __ATOMIC_RELAXED);
    const uint64_t max = __atomic_load_n(&io->max_samples, __ATOMIC_RELAXED);
    uint64_t r = atomic_load_explicit(&t->read_pos, memory_order_relaxed);
    const uint64_t pe = atomic_load_explicit(&t->proc_end, memory_order_acquire);
    const uint64_t pf = atomic_load_explicit(&t->proc_from, memory_order_acquire);
    // Switch-over window: until before from, so a new window's start is seen with its end.
    const uint64_t su = atomic_load_explicit(&t->switch_until, memory_order_acquire);
    const uint64_t sf = atomic_load_explicit(&t->switch_from, memory_order_relaxed);
    uint64_t re = 0, rf = 0;
    if (fail_open) {
        re = atomic_load_explicit(&t->raw_end, memory_order_acquire);
        rf = atomic_load_explicit(&t->raw_from, memory_order_acquire);
    }
    // Where "now" is: the mic's arrival with fail-open (smooth), else the processed stream.
    const uint64_t h = fail_open ? atomic_load_explicit(&t->head, memory_order_acquire) : pe;

    // Keep latency bounded when the mic clock runs a bit faster than ours.
    if (h > r + max) {
        r = h - target;
    }
    if (!io->primed && h >= r + prime) {
        io->primed = true;
    }

    uint32_t i = 0;
    if (io->primed) {
        // Mic clock a little slower than ours: while the processed audio is exact silence
        // (the gate is shut), stretch it by a few samples rather than run dry later.
        // Not while the raw mic plays or a fade runs: cutting that to silence would click.
        if (fail_open && !t->on_raw && t->fade_left == 0 && h < r + prime - VI_FADE
            && layer_has(r, pf, pe) && layer_has(r + frames - 1, pf, pe)) {
            uint64_t want = (r + prime) - h;
            bool silent = true;
            for (uint32_t k = 0; k < frames && silent; k++) {
                silent = t->proc[(r + k) & t->mask] == 0.f;
            }
            if (silent) {
                uint32_t hold = want < frames ? (uint32_t)want : frames;
                memset(out, 0, hold * sizeof(float));
                i = hold;
            }
        }
        for (; i < frames; i++) {
            const uint64_t p = r;
            const bool hp = layer_has(p, pf, pe);
            const bool hr = fail_open && layer_has(p, rf, re);
            float v;
            if (hp) {
                v = t->proc[p & t->mask];
                const float raw = hr ? t->raw[p & t->mask] : 0.f;
                t->in_late = 0;
                if (t->on_raw) {
                    // Back to processed audio: fade the raw mic out over 5 ms.
                    t->on_raw = 0;
                    t->fade_left = VI_FADE;
                }
                if (t->fade_left > 0 && hr) {
                    const float w = 1.f - (float)t->fade_left / VI_FADE;
                    v = w * v + (1.f - w) * raw;
                    t->fade_left--;
                } else {
                    t->fade_left = 0;
                }
                if (hr) {
                    // How loud the processed audio is next to the raw mic (the gate's gain),
                    // smoothed over ~5 ms: a fade into raw starts from there.
                    const float a = 1.f - 1.f / VI_FADE;
                    t->ep = t->ep * a + v * v;
                    t->er = t->er * a + raw * raw;
                }
            } else if (hr) {
                const float raw = t->raw[p & t->mask];
                if (!t->on_raw) {
                    // Processing is late: the raw mic stands in, faded in from the level the
                    // processed audio had, so a shut gate doesn't click open.
                    t->on_raw = 1;
                    t->fade_left = VI_FADE;
                    t->fade_from = t->er > 1e-9f ? fminf(1.f, sqrtf(t->ep / t->er)) : 1.f;
                }
                float g = 1.f;
                if (t->fade_left > 0) {
                    g = t->fade_from + (1.f - t->fade_from) * (1.f - (float)t->fade_left / VI_FADE);
                    t->fade_left--;
                }
                v = raw * g;
                // Before any processed audio exists the models are still loading, and during a
                // planned switch-over the stage is being rebuilt: both counted apart, so they
                // aren't reported as the Mac being too busy.
                if (pe == 0) {
                    t->in_late = 0;
                    __atomic_add_fetch(&io->startup_frames, 1, __ATOMIC_RELAXED);
                } else if (p >= sf && p < su) {
                    t->in_late = 0;
                    __atomic_add_fetch(&io->switch_frames, 1, __ATOMIC_RELAXED);
                } else {
                    if (!t->in_late) {
                        t->in_late = 1;
                        __atomic_add_fetch(&io->fallback_events, 1, __ATOMIC_RELAXED);
                    }
                    __atomic_add_fetch(&io->fallback_frames, 1, __ATOMIC_RELAXED);
                }
            } else {
                // Nothing to play: a real dropout. Wait for a fresh cushion.
                io->primed = false;
                __atomic_add_fetch(&io->underruns, 1, __ATOMIC_RELAXED);
                __atomic_add_fetch(&io->underrun_frames, (uint64_t)(frames - i), __ATOMIC_RELAXED);
                break;
            }
            out[i] = v;
            r++;
        }
    }
    if (i < frames) {
        memset(out + i, 0, (frames - i) * sizeof(float));
    }
    atomic_store_explicit(&t->read_pos, r, memory_order_release);
    raise_peak(&io->output_peak, block_peak(out, frames));
}

static float take_peak(float *p)
{
    uint32_t zero = 0;
    uint32_t bits = __atomic_exchange_n((uint32_t *)p, zero, __ATOMIC_RELAXED);
    float v;
    memcpy(&v, &bits, sizeof(v));
    return v;
}

static void raise_peak(float *p, float v)
{
    float cur;
    uint32_t bits = __atomic_load_n((uint32_t *)p, __ATOMIC_RELAXED);
    memcpy(&cur, &bits, sizeof(cur));
    if (v > cur) {
        memcpy(&bits, &v, sizeof(v));
        __atomic_store_n((uint32_t *)p, bits, __ATOMIC_RELAXED);
    }
}

float vi_io_take_input_peak(vi_io *io)
{
    return take_peak(&io->input_peak);
}

float vi_io_take_output_peak(vi_io *io)
{
    return take_peak(&io->output_peak);
}

static float block_peak(const float *x, size_t n)
{
    float m = 0;
    for (size_t i = 0; i < n; i++) {
        float a = fabsf(x[i]);
        if (a > m) {
            m = a;
        }
    }
    return m;
}

#ifdef __APPLE__

static OSStatus vi_input_render(void *inRefCon,
                         AudioUnitRenderActionFlags *ioActionFlags,
                         const AudioTimeStamp *inTimeStamp,
                         UInt32 inBusNumber,
                         UInt32 inNumberFrames,
                         AudioBufferList *ioData)
{
    vi_io *io = (vi_io *)inRefCon;
    if (!io || !io->input_unit || inNumberFrames > io->scratch_frames) {
        return noErr;
    }

    AudioBufferList abl;
    abl.mNumberBuffers = 1;
    abl.mBuffers[0].mNumberChannels = 1;
    abl.mBuffers[0].mDataByteSize = inNumberFrames * sizeof(float);
    abl.mBuffers[0].mData = io->scratch;

    OSStatus err = AudioUnitRender((AudioUnit)io->input_unit, ioActionFlags, inTimeStamp,
                                   inBusNumber, inNumberFrames, &abl);
    if (err != noErr) {
        return err;
    }

    raise_peak(&io->input_peak, block_peak(io->scratch, inNumberFrames));

    size_t written = vi_ring_write(io->in_ring, io->scratch, inNumberFrames);
    if (written < inNumberFrames) {
        __atomic_add_fetch(&io->overflows, 1, __ATOMIC_RELAXED);
    }

    if (io->wakeup) {
        dispatch_semaphore_signal((dispatch_semaphore_t)io->wakeup);
    }
    return noErr;
}

static OSStatus vi_output_render(void *inRefCon,
                          AudioUnitRenderActionFlags *ioActionFlags,
                          const AudioTimeStamp *inTimeStamp,
                          UInt32 inBusNumber,
                          UInt32 inNumberFrames,
                          AudioBufferList *ioData)
{
    (void)ioActionFlags;
    (void)inTimeStamp;
    (void)inBusNumber;
    vi_io *io = (vi_io *)inRefCon;
    if (!ioData || ioData->mNumberBuffers == 0) {
        return noErr;
    }
    float *first = (float *)ioData->mBuffers[0].mData;
    vi_output_pull(io, first, inNumberFrames);
    for (UInt32 b = 1; b < ioData->mNumberBuffers; b++) {
        memcpy(ioData->mBuffers[b].mData, first, inNumberFrames * sizeof(float));
    }
    return noErr;
}

#include <mach/mach.h>

/// Calls fn for each thread of this task that GCD doesn't manage.
static void for_each_plain_thread(void (*fn)(thread_act_t, uint64_t, void *), void *ctx)
{
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t n = 0;
    if (task_threads(mach_task_self(), &threads, &n) != KERN_SUCCESS) {
        return;
    }
    for (mach_msg_type_number_t i = 0; i < n; i++) {
        thread_identifier_info_data_t info;
        mach_msg_type_number_t count = THREAD_IDENTIFIER_INFO_COUNT;
        if (thread_info(threads[i], THREAD_IDENTIFIER_INFO, (thread_info_t)&info, &count) == KERN_SUCCESS
            && info.dispatch_qaddr == 0) {
            fn(threads[i], info.thread_id, ctx);
        }
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threads, n * sizeof(thread_act_t));
}

struct snapshot_ctx { uint64_t *ids; size_t max, count; };

static void snapshot_one(thread_act_t t, uint64_t id, void *p)
{
    (void)t;
    struct snapshot_ctx *c = p;
    if (c->count < c->max) {
        c->ids[c->count++] = id;
    }
}

size_t vi_threads_snapshot(uint64_t *ids, size_t max_ids)
{
    struct snapshot_ctx c = {ids, max_ids, 0};
    for_each_plain_thread(snapshot_one, &c);
    return c.count;
}

struct boost_ctx { const uint64_t *before; size_t count; int importance; int boosted; };

static void boost_one(thread_act_t t, uint64_t id, void *p)
{
    struct boost_ctx *c = p;
    for (size_t i = 0; i < c->count; i++) {
        if (c->before[i] == id) {
            return;
        }
    }
    // Leave realtime and already-raised threads (audio I/O, UI) alone.
    thread_extended_info_data_t ext;
    mach_msg_type_number_t count = THREAD_EXTENDED_INFO_COUNT;
    if (thread_info(t, THREAD_EXTENDED_INFO, (thread_info_t)&ext, &count) != KERN_SUCCESS
        || ext.pth_priority > 37) {
        return;
    }
    thread_precedence_policy_data_t policy = {.importance = c->importance};
    if (thread_policy_set(t, THREAD_PRECEDENCE_POLICY, (thread_policy_t)&policy,
                          THREAD_PRECEDENCE_POLICY_COUNT) == KERN_SUCCESS) {
        c->boosted++;
    }
}

int vi_threads_boost_new(const uint64_t *before, size_t count, int importance)
{
    struct boost_ctx c = {before, count, importance, 0};
    for_each_plain_thread(boost_one, &c);
    return c.boosted;
}

struct describe_ctx { int counts[128]; };

static void describe_one(thread_act_t t, uint64_t id, void *p)
{
    (void)id;
    struct describe_ctx *c = p;
    thread_extended_info_data_t ext;
    mach_msg_type_number_t count = THREAD_EXTENDED_INFO_COUNT;
    if (thread_info(t, THREAD_EXTENDED_INFO, (thread_info_t)&ext, &count) == KERN_SUCCESS
        && ext.pth_priority >= 0 && ext.pth_priority < 128) {
        c->counts[ext.pth_priority]++;
    }
}

void vi_threads_describe(char *buf, size_t len)
{
    struct describe_ctx c = {{0}};
    for_each_plain_thread(describe_one, &c);
    size_t used = 0;
    buf[0] = 0;
    for (int pri = 0; pri < 128 && used + 1 < len; pri++) {
        if (c.counts[pri]) {
            int n = snprintf(buf + used, len - used, "%s%d x%d", used ? ", " : "", pri, c.counts[pri]);
            if (n < 0) break;
            used += (size_t)n;
        }
    }
}

#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <pthread.h>
#include <pthread/qos.h>

static double abs_per_ns(void)
{
    static mach_timebase_info_data_t tb;
    if (tb.denom == 0) {
        mach_timebase_info(&tb);
    }
    return (double)tb.denom / (double)tb.numer;
}

int vi_thread_set_realtime(uint64_t period_ns, uint64_t computation_ns, uint64_t constraint_ns)
{
    const double k = abs_per_ns();
    thread_time_constraint_policy_data_t p = {
        .period = (uint32_t)(period_ns * k),
        .computation = (uint32_t)(computation_ns * k),
        .constraint = (uint32_t)(constraint_ns * k),
        .preemptible = 1,
    };
    mach_port_t self = mach_thread_self();
    kern_return_t kr = thread_policy_set(self, THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&p,
                                         THREAD_TIME_CONSTRAINT_POLICY_COUNT);
    mach_port_deallocate(mach_task_self(), self);
    return kr;
}

int vi_thread_set_standard(void)
{
    mach_port_t self = mach_thread_self();
    thread_time_constraint_policy_data_t tc;
    mach_msg_type_number_t n = THREAD_TIME_CONSTRAINT_POLICY_COUNT;
    boolean_t get_default = FALSE;
    kern_return_t kr = thread_policy_get(self, THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&tc, &n, &get_default);
    if (kr != KERN_SUCCESS || get_default) {
        // Not real-time: leave the thread's QoS class alone (an explicit Mach policy would
        // opt it out of QoS for good).
        mach_port_deallocate(mach_task_self(), self);
        return KERN_SUCCESS;
    }
    thread_standard_policy_data_t p = {0};
    kr = thread_policy_set(self, THREAD_STANDARD_POLICY, (thread_policy_t)&p, THREAD_STANDARD_POLICY_COUNT);
    if (kr == KERN_SUCCESS) {
        // After a Mach policy, QoS can't be set again; precedence gives the same band as
        // user-interactive (31 + 15 = 46), as 1.3.1 ran this thread.
        thread_precedence_policy_data_t pp = {.importance = 15};
        kr = thread_policy_set(self, THREAD_PRECEDENCE_POLICY, (thread_policy_t)&pp, THREAD_PRECEDENCE_POLICY_COUNT);
    }
    mach_port_deallocate(mach_task_self(), self);
    return kr;
}

void vi_thread_describe_self(char *buf, size_t len)
{
    mach_port_t self = mach_thread_self();
    thread_extended_info_data_t ext;
    mach_msg_type_number_t count = THREAD_EXTENDED_INFO_COUNT;
    int pri = -1, policy = -1;
    if (thread_info(self, THREAD_EXTENDED_INFO, (thread_info_t)&ext, &count) == KERN_SUCCESS) {
        pri = ext.pth_priority;
        policy = ext.pth_policy;
    }
    thread_time_constraint_policy_data_t tc;
    mach_msg_type_number_t n = THREAD_TIME_CONSTRAINT_POLICY_COUNT;
    boolean_t get_default = FALSE;
    kern_return_t kr = thread_policy_get(self, THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&tc, &n, &get_default);
    mach_port_deallocate(mach_task_self(), self);
    if (kr == KERN_SUCCESS && !get_default && tc.period + tc.constraint > 0) {
        const double ms = 1.0 / abs_per_ns() / 1e6;
        // The kernel keeps the requested policy but demotes a real-time thread that runs ~1 s
        // without blocking (fail-safe): judge by what it is running at now.
        const bool running_rt = policy == POLICY_RR && pri >= 96;
        snprintf(buf, len, "%s (period %.1f ms, computation %.1f ms, constraint %.1f ms), priority %d, policy %d",
                 running_rt ? "real-time" : "real-time requested but DEMOTED by the kernel",
                 tc.period * ms, tc.computation * ms, tc.constraint * ms, pri, policy);
    } else {
        qos_class_t qos = QOS_CLASS_UNSPECIFIED;
        int rel = 0;
        pthread_get_qos_class_np(pthread_self(), &qos, &rel);
        const char *name = qos == QOS_CLASS_USER_INTERACTIVE ? "user-interactive"
            : qos == QOS_CLASS_USER_INITIATED ? "user-initiated"
            : qos == QOS_CLASS_DEFAULT ? "default"
            : qos == QOS_CLASS_UTILITY ? "utility"
            : qos == QOS_CLASS_BACKGROUND ? "background" : "unspecified";
        snprintf(buf, len, "standard, QoS %s, priority %d, policy %d", name, pri, policy);
    }
}

OSStatus vi_attach_input(vi_io *io, AudioUnit unit)
{
    io->input_unit = (void *)unit;
    AURenderCallbackStruct cb = {.inputProc = vi_input_render, .inputProcRefCon = io};
    return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback,
                                kAudioUnitScope_Global, 0, &cb, sizeof(cb));
}

OSStatus vi_attach_output(vi_io *io, AudioUnit unit)
{
    AURenderCallbackStruct cb = {.inputProc = vi_output_render, .inputProcRefCon = io};
    return AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback,
                                kAudioUnitScope_Input, 0, &cb, sizeof(cb));
}

#else

int vi_thread_set_realtime(uint64_t period_ns, uint64_t computation_ns, uint64_t constraint_ns)
{
    (void)period_ns;
    (void)computation_ns;
    (void)constraint_ns;
    return -1;
}

int vi_thread_set_standard(void)
{
    return -1;
}

void vi_thread_describe_self(char *buf, size_t len)
{
    snprintf(buf, len, "unknown");
}

#endif
