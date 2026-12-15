// Unit test for the virtual mic's output timeline (fail-open under load, pacing, crossfades).
// Pure C, single-threaded, simulated time; no audio devices:
//   cc -std=c11 -I App/Sources/CAudioIO/include Tests/output_timeline_test.c App/Sources/CAudioIO/CAudioIO.c \
//     -framework AudioToolbox -lm -o /tmp/output_timeline_test && /tmp/output_timeline_test
//
// Simulation: a mic delivers 512-sample blocks (feeder: vi_io_feed); a "processing thread"
// takes 80 ms chunks and writes them back (vi_io_write_processed) after a chosen delay; the
// virtual mic reader pulls 512-sample blocks (vi_output_pull), a little out of phase.
#include "CAudioIO.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { failures++; printf("FAIL line %d: ", __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

#define RATE 48000
#define BLOCK 512
#define CHUNK 3840          // 80 ms, the owner's latency setting
#define LEAD 14400          // the voice gate's 300 ms look-ahead
#define SECONDS 12
#define TOTAL (RATE * SECONDS)

static float src[TOTAL + RATE];
static float out[TOTAL + RATE];

// 437 Hz: not a whole number of cycles in 300 ms, so raw audio placed without the gate's
// look-ahead (or anywhere else wrong) shows up as a jump in the output (1.3.2 review I1).
static float tone(long i) { return i < 0 ? 0.f : 0.5f * sinf(2.f * 3.14159265f * 437.f * (float)i / RATE); }

typedef struct {
    int fail_open;
    long lead;              // raw lead (gate look-ahead), 0 for plain pass-through
    // Processing delay for chunk k, in samples after the chunk fully arrived.
    long (*delay)(long k);
    // Gate gain for output position p (1 open, 0 closed); the processed stream is
    // tone(p - lead) * gain(p).
    float (*gain)(long p);
    // Samples of mic time between reader pulls (0 = BLOCK, same clock as the mic).
    long reader_period;
    // Output gain (0 = 1): applied by the processing to its output and by the timeline to
    // the raw layer.
    float out_gain;
} scenario;

static float gain_open(long p) { (void)p; return 1.f; }
// Shut through the stall (about 4.0 to 4.4 s), then opening with a 5 ms ramp at 6 s.
static float gain_closed_then_open(long p) { float g = (float)(p - RATE * 6) / 240.f; return g < 0 ? 0.f : (g > 1 ? 1.f : g); }
static float gain_alternating(long p) { return (p / RATE) % 2 ? 1.f : 0.f; }
static long delay_fast(long k) { (void)k; return 480; }                    // 10 ms
// Speaker embedding every third chunk: 90 ms (the live log's worst chunks were 108 ms).
static long delay_embed(long k) { return k % 3 == 0 ? 4320 : 480; }
// The processing thread is held up for 400 ms once chunk 50 has arrived (heavy load): chunks
// 50 to 55 all finish then.
static long delay_stall(long k) { return (k >= 50 && k <= 55) ? 51L * CHUNK + 19200 - (k + 1) * CHUNK : 480; }
// Session start with the models still loading: the first chunks finish 250 ms late.
static long delay_cold(long k) { return k < 3 ? 4L * CHUNK + 12000 - (k + 1) * CHUNK : 480; }

typedef struct { uint32_t underruns; uint64_t underrun_frames, fallback_frames, startup_frames; uint32_t fallback_events; long first_out; } result;

static result run(const scenario *s)
{
    vi_io *io = vi_io_create(65536, 65536, 8192);
    vi_io_set_pacing(io, CHUNK, s->fail_open);
    const float og = s->out_gain > 0 ? s->out_gain : 1.f;
    vi_io_set_raw_lead(io, (uint32_t)s->lead, og);
    for (long i = 0; i < TOTAL + RATE; i++) src[i] = tone(i);
    memset(out, 0, sizeof out);

    long chunks = TOTAL / CHUNK;
    long *ready = calloc((size_t)chunks, sizeof(long));
    for (long k = 0; k < chunks; k++) ready[k] = (k + 1) * CHUNK + s->delay(k);
    // Processing is sequential: a chunk can't finish before the one before it.
    for (long k = 1; k < chunks; k++) if (ready[k] < ready[k - 1]) ready[k] = ready[k - 1];

    long next_chunk = 0, fed = 0, pulled = 0;
    const long phase = 149; // reader out of phase with the mic
    float chunk_out[CHUNK];
    for (long t = 0; t <= TOTAL; t++) {
        if (t > 0 && t % BLOCK == 0 && fed + BLOCK <= TOTAL) {
            vi_io_feed(io, src + fed, BLOCK);
            fed += BLOCK;
        }
        while (next_chunk < chunks && ready[next_chunk] <= t && (next_chunk + 1) * CHUNK <= fed) {
            // Drain the model ring the way the processing thread does.
            float in[CHUNK];
            size_t got = vi_ring_read(io->model_ring, in, CHUNK);
            CHECK(got == CHUNK, "model ring had %zu of a chunk", got);
            long pos = next_chunk * CHUNK;
            for (long i = 0; i < CHUNK; i++) chunk_out[i] = tone(pos + i - s->lead) * s->gain(pos + i) * og;
            vi_io_write_processed(io, (uint64_t)pos, chunk_out, CHUNK);
            next_chunk++;
        }
        const long period = s->reader_period ? s->reader_period : BLOCK;
        if (t > phase && (t - phase) % period == 0 && pulled + BLOCK <= TOTAL) {
            vi_output_pull(io, out + pulled, BLOCK);
            pulled += BLOCK;
        }
    }
    result r = {io->underruns, io->underrun_frames, io->fallback_frames, io->startup_frames, io->fallback_events, -1};
    for (long i = 0; i < pulled; i++) if (out[i] != 0.f) { r.first_out = i; break; }
    free(ready);
    vi_io_destroy(io);
    return r;
}

/// Largest jump between neighbouring output samples after `from` (a click shows as a jump).
static float max_step(long from, long to)
{
    float m = 0;
    for (long i = from + 1; i < to; i++) { float d = fabsf(out[i] - out[i - 1]); if (d > m) m = d; }
    return m;
}

/// A layer that skips ahead must not play what its ring held before at the skipped positions.
/// Pass-through without fail-open: positions 0..70000 hold 1.0 (the ring wraps), then the
/// processing jumps 3000 samples ahead with 2.0. The jump is a dropout, never old 1.0 audio.
static void gap_is_not_stale(void)
{
    vi_io *io = vi_io_create(65536, 65536, 8192);
    vi_io_set_pacing(io, CHUNK, false);
    float ones[BLOCK], twos[BLOCK], o[BLOCK];
    for (int i = 0; i < BLOCK; i++) { ones[i] = 1.f; twos[i] = 2.f; }
    uint64_t pos = 0;
    for (; pos < 70000; pos += BLOCK) {
        vi_io_write_processed(io, pos, ones, BLOCK);
        vi_output_pull(io, o, BLOCK);
    }
    // Read up to the end of what was written.
    for (int k = 0; k < 40; k++) vi_output_pull(io, o, BLOCK);
    uint32_t before = io->underruns;
    pos += 3000;
    int stale = 0;
    for (int k = 0; k < 40; k++, pos += BLOCK) {
        vi_io_write_processed(io, pos, twos, BLOCK);
        vi_output_pull(io, o, BLOCK);
        for (int i = 0; i < BLOCK; i++) if (o[i] == 1.f) stale++;
    }
    CHECK(stale == 0, "gap: %d samples of old audio played where nothing was written", stale);
    CHECK(io->underruns > before, "gap: expected a dropout at the gap");
    vi_io_destroy(io);
}

int main(void)
{
    // The tone's own largest sample-to-sample step is 0.5 * 2*pi*437/48000 = 0.029.
    const float smooth = 0.04f;

    // 1. The cause of the steady "dropouts +1": 90 ms speaker-embedding chunks against the
    //    old 50 ms cushion. Gate modes now keep a cushion that covers them: no underruns,
    //    and the processed audio arrives in time (no unfiltered stretches either).
    scenario embed = {.fail_open = 1, .lead = LEAD, .delay = delay_embed, .gain = gain_open};
    result r = run(&embed);
    CHECK(r.underruns == 0, "embedding spikes: %u underruns (dropouts)", r.underruns);
    CHECK(r.fallback_frames == 0, "embedding spikes: %llu frames went unfiltered", (unsigned long long)r.fallback_frames);
    CHECK(max_step(RATE, TOTAL - RATE) < smooth, "embedding spikes: click %.3f", max_step(RATE, TOTAL - RATE));

    // 2. Fail open: a 400 ms stall of the processing thread is covered by the raw mic,
    //    aligned with the look-ahead (the output stays one continuous tone), counted, and the
    //    output returns to processed audio afterwards.
    scenario stall = {.fail_open = 1, .lead = LEAD, .delay = delay_stall, .gain = gain_open};
    r = run(&stall);
    CHECK(r.underruns == 0, "stall: %u underruns, %llu silent frames", r.underruns, (unsigned long long)r.underrun_frames);
    CHECK(r.fallback_frames > 4800 && r.fallback_frames < 28800, "stall: %llu frames unfiltered (expected 0.1-0.6 s)", (unsigned long long)r.fallback_frames);
    CHECK(r.fallback_events == 1, "stall: %u fallback stretches", r.fallback_events);
    CHECK(max_step(RATE, TOTAL - RATE) < smooth, "stall: click or jump %.3f (raw not aligned?)", max_step(RATE, TOTAL - RATE));

    // 3. Gate closed when processing stalls: the raw mic fades in (no click), and when the
    //    processed (silent) audio is back it fades out again.
    scenario closed = {.fail_open = 1, .lead = LEAD, .delay = delay_stall, .gain = gain_closed_then_open};
    r = run(&closed);
    CHECK(r.underruns == 0, "closed stall: %u underruns", r.underruns);
    CHECK(r.fallback_events == 1, "closed stall: %u fallback stretches", r.fallback_events);
    CHECK(max_step(RATE, TOTAL - RATE) < smooth, "closed stall: click %.3f at a switch", max_step(RATE, TOTAL - RATE));

    // 4. Without fail-open (voice filter modes, noise filter on) a stall is a dropout, as before.
    scenario legacy = {.fail_open = 0, .lead = 0, .delay = delay_stall, .gain = gain_open};
    r = run(&legacy);
    CHECK(r.underruns >= 1, "legacy stall: expected a dropout, got none");
    CHECK(r.fallback_frames == 0, "legacy stall: raw audio used (%llu frames) where fail-open is off", (unsigned long long)r.fallback_frames);

    // 5. Plain pass-through (lead 0, fast): nothing unfiltered, no dropouts, audio starts.
    scenario plain = {.fail_open = 1, .lead = 0, .delay = delay_fast, .gain = gain_open};
    r = run(&plain);
    CHECK(r.underruns == 0 && r.fallback_frames == 0, "plain: %u underruns, %llu fallback", r.underruns, (unsigned long long)r.fallback_frames);
    CHECK(r.first_out >= 0 && r.first_out < RATE / 2, "plain: first audio at %ld", r.first_out);

    // 7. The virtual mic's clock runs 2.4% faster than the mic's (an extreme drift): while the
    //    gate is shut the reader waits in the silence, so it never runs dry while he talks.
    scenario drift = {.fail_open = 1, .lead = LEAD, .delay = delay_fast, .gain = gain_alternating, .reader_period = 500};
    r = run(&drift);
    CHECK(r.underruns == 0, "drift: %u dropouts", r.underruns);
    CHECK(r.fallback_frames == 0, "drift: %llu frames unfiltered", (unsigned long long)r.fallback_frames);

    // 6. The cause, reproduced with 1.3.1's pacing (no fail-open, 50 ms cushion): the same
    //    embedding spikes as in 1 run the virtual mic dry, as in the live log.
    scenario old_cause = {.fail_open = 0, .lead = 0, .delay = delay_embed, .gain = gain_open};
    r = run(&old_cause);
    CHECK(r.underruns >= 1, "1.3.1 pacing with embedding spikes: expected dropouts, got none");
    printf("1.3.1 pacing with 90 ms embedding chunks: %u dropouts in %d s\n", r.underruns, SECONDS);

    // 8. Output gain 0.5 (a lowered "Output gain"): the raw mic standing in gets the same gain,
    //    so the level doesn't jump when it takes over.
    scenario quiet = {.fail_open = 1, .lead = LEAD, .delay = delay_stall, .gain = gain_open, .out_gain = 0.5f};
    r = run(&quiet);
    CHECK(r.fallback_events == 1 && r.underruns == 0, "gain 0.5 stall: %u stretches, %u dropouts", r.fallback_events, r.underruns);
    CHECK(max_step(RATE, TOTAL - RATE) < smooth / 2, "gain 0.5 stall: level jump %.3f (raw gain not applied?)", max_step(RATE, TOTAL - RATE));

    // 9. Session start with slow models: the 300 ms before the first mic sample is silence on
    //    the raw layer, then the raw mic plays until the first processed chunk; no dropout,
    //    and it is counted as model loading, not as the Mac being too busy.
    scenario cold = {.fail_open = 1, .lead = LEAD, .delay = delay_cold, .gain = gain_open};
    r = run(&cold);
    CHECK(r.underruns == 0, "cold start: %u dropouts", r.underruns);
    CHECK(r.startup_frames > 0 && r.fallback_frames == 0 && r.fallback_events == 0,
          "cold start: %llu loading frames, %llu 'busy' frames, %u stretches", (unsigned long long)r.startup_frames,
          (unsigned long long)r.fallback_frames, r.fallback_events);
    CHECK(max_step(0, TOTAL - RATE) < smooth, "cold start: click %.3f", max_step(0, TOTAL - RATE));

    gap_is_not_stale();

    if (failures) { printf("output_timeline_test: %d failure(s)\n", failures); return 1; }
    printf("output_timeline_test: all passed\n");
    return 0;
}
