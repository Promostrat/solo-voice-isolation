// Realtime-safe audio plumbing for Voice Isolator.
//
// The CoreAudio callbacks run on high-priority realtime threads where Swift's
// reference counting and allocation are not safe, so they live here in plain C.
// They only move samples through lock-free single-producer/single-consumer rings:
//
//   mic AUHAL --(vi_input_render)--> in_ring --> [Swift processing thread]
//   [Swift processing thread] --> out_ring --(vi_output_render)--> virtual mic

#ifndef VI_CAUDIOIO_H
#define VI_CAUDIOIO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---------------------------------------------------------------------------
// Lock-free SPSC ring buffer of mono float samples.

typedef struct vi_ring vi_ring;

/// Creates a ring that holds at least `min_capacity` samples.
vi_ring *vi_ring_create(size_t min_capacity);
void vi_ring_destroy(vi_ring *ring);

/// Producer side. Writes up to `n` samples, returns how many were written.
size_t vi_ring_write(vi_ring *ring, const float *src, size_t n);

/// Consumer side. Reads up to `n` samples, returns how many were read.
size_t vi_ring_read(vi_ring *ring, float *dst, size_t n);

/// Consumer side. Drops up to `n` of the oldest samples.
size_t vi_ring_discard(vi_ring *ring, size_t n);

/// Number of samples ready to read.
size_t vi_ring_available(const vi_ring *ring);

size_t vi_ring_capacity(const vi_ring *ring);

/// Consumer side. Empties the ring.
void vi_ring_clear(vi_ring *ring);

// ---------------------------------------------------------------------------
// Shared state for the two CoreAudio callbacks.
//
// Since 1.3.2 the path is (Promostrat fork):
//
//   mic AUHAL --> in_ring --> [feeder thread: to 48 kHz, vi_io_feed] --+--> model_ring --> [processing thread]
//                                                                      |                         |
//                                                                      v                         v
//                                              raw layer of the output timeline    processed layer
//                                                                      \________________________/
//                                                                                   |
//                                                                   vi_output_pull --> virtual mic
//
// The output timeline is indexed by absolute sample position. The processing thread writes
// each processed chunk at the position of its first input sample; the feeder writes the raw
// mic at (input position + raw_lead), raw_lead being the processing's own delay (the voice
// gate's look-ahead), so a raw sample and the processed sample at one position are the
// same moment of sound. The reader plays the processed layer, and when the processing is late
// for a position (busy Mac) plays the raw layer there instead ("fail open"), with short
// fades both ways, and counts it. Only with neither layer present is it a dropout.

typedef struct vi_timeline vi_timeline; // opaque; see CAudioIO.c

typedef struct vi_io {
    vi_ring *in_ring;    // mic samples at the mic's sample rate (input callback -> feeder)
    vi_ring *model_ring; // 48 kHz mic samples (feeder -> processing thread)
    vi_timeline *tl;     // output timeline (feeder + processing thread -> output callback)

    void *input_unit;   // AudioUnit of the mic AUHAL
    float *scratch;     // render buffer for the mic callback
    uint32_t scratch_frames;

    void *wakeup;       // dispatch_semaphore_t signalled after each mic block (owned)
    void *model_wakeup; // dispatch_semaphore_t signalled after each vi_io_feed (owned)

    // Output pacing, in samples at 48 kHz (vi_io_set_pacing). Read by the output callback.
    uint32_t prime_samples;    // wait for this much audio before playing
    uint32_t max_samples;      // drop audio above this to cap latency
    uint32_t target_samples;   // trim down to this when above max
    bool fail_open;            // raw layer may stand in for late processed audio

    // Stats written by the callbacks and the feeder, read by the UI and the log (relaxed
    // atomics; values are only reported).
    float input_peak;
    float output_peak;
    uint32_t underruns;        // dropouts: the virtual mic got silence (no audio at all)
    uint32_t overflows;        // mic audio lost because the feeder fell behind
    uint64_t underrun_frames;  // silent frames because of dropouts
    uint64_t fallback_frames;  // frames played from the raw mic because processing was late
    uint32_t fallback_events;  // stretches of those
    uint64_t model_lost;       // 48 kHz samples the processing thread never got (its ring was full)
    uint64_t startup_frames;   // raw frames played before the first processed audio (models loading)
    uint64_t switch_frames;    // raw frames played while a planned reconfiguration ran (1.6.1)
    uint32_t feed_seq;         // odd while vi_io_feed runs (lets vi_io_model_resync read a consistent position)
    bool primed;
    uint64_t mic_base;         // in_ring's total written at the last reset (vi_io_mic_captured)
} vi_io;

vi_io *vi_io_create(size_t in_capacity, size_t out_capacity, uint32_t max_frames_per_callback);
void vi_io_destroy(vi_io *io);

/// Clears the rings, the timeline and the stats. Call only while both units and both
/// threads are stopped.
void vi_io_reset(vi_io *io);

/// Blocks the feeder until the mic delivered audio or the timeout passed. Returns true if
/// woken by audio.
bool vi_io_wait(vi_io *io, uint32_t timeout_ms);

/// Blocks the processing thread until the feeder delivered audio or the timeout passed.
bool vi_io_wait_model(vi_io *io, uint32_t timeout_ms);

/// Output pacing for one processing chunk. With fail-open the cushion covers a chunk plus
/// 120 ms of processing (a speaker-embedding chunk takes up to ~110 ms; the old 50 ms made the
/// steady dropouts), measured from the mic's own arrival, which is smooth. Without fail-open
/// the 1.3.1 values are kept (the processed stream arrives in whole chunks).
void vi_io_set_pacing(vi_io *io, uint32_t chunk_samples, bool fail_open);

/// Processing thread: how far ahead of its input position each raw sample goes on the
/// timeline (its own delay), and the output gain to apply to the raw layer.
void vi_io_set_raw_lead(vi_io *io, uint32_t lead_samples, float gain);

/// Feeder: n mic samples at 48 kHz. Writes the raw layer, queues them for the processing
/// thread (counting any it has no room for in model_lost) and wakes it.
void vi_io_feed(vi_io *io, const float *x, size_t n);

/// Mic samples fed so far (the position of the next one).
uint64_t vi_io_head(vi_io *io);

/// The next timeline position the virtual mic's reader plays: everything before it has been
/// handed to the virtual mic (processed or raw stand-in). Any thread (F18 tail-saver, 1.4.0).
uint64_t vi_io_read_pos(vi_io *io);

/// Mic frames captured since the last reset (at the mic's rate): everything the input callback
/// put into in_ring, whether still there, held by the feeder or fed. A press at this moment
/// comes after all of them. Any thread (F18 tail-saver, 1.4.0).
uint64_t vi_io_mic_captured(vi_io *io);

/// The current raw lead (how far ahead of its input position a mic sample sits on the
/// timeline) and whether the raw layer stands in (exact chains). Any thread.
uint32_t vi_io_raw_lead(vi_io *io);
bool vi_io_fails_open(vi_io *io);

/// Processing thread: empties its queue and returns the timeline position of the next sample
/// it will read, read consistently with the feeder (it never runs while a feed is half done).
/// Use after the queue overflowed (model_lost changed) or to skip a backlog: samples lost to a
/// full queue come after everything still in it, so counting can't place them.
uint64_t vi_io_model_resync(vi_io *io);

/// Processing thread: n processed samples for timeline positions pos, pos+1, ... Positions
/// the reader has already passed are dropped (too late); positions must not go backwards.
/// Skipping ahead leaves a gap the raw layer covers. Returns how many were stored.
size_t vi_io_write_processed(vi_io *io, uint64_t pos, const float *x, size_t n);

/// Planned reconfiguration (1.6.1): Solo, Only my voice, the mode, the noise filter or the
/// training changed, and the processing thread rebuilds its stage. Raw mic that stands in from
/// here until the new stage's output is back is counted in switch_frames, not fallback_frames:
/// it is the switch, not a busy Mac. Processing thread only, in this order:
///   vi_io_switch_begin  before the rebuild: the window opens at the reader's position and
///                       runs at most VI_SWITCH_MAX_SAMPLES past the raw position of the newest
///                       mic sample. A switch that begins before the last one's output is back
///                       keeps the last one's start and cap, so repeated switches or a stuck
///                       rebuild can't hide lateness for longer;
///   vi_io_switch_ready  once the new stage is ready: the window closes at the start of its
///                       first stored output, at the latest `grace` samples past the raw
///                       position of the newest mic sample (so lateness after it is reported);
///   vi_io_switch_settled whether the reader has played past the window (time to log it).
#define VI_SWITCH_MAX_SAMPLES (3 * 48000)
void vi_io_switch_begin(vi_io *io);
void vi_io_switch_ready(vi_io *io, uint32_t grace);
bool vi_io_switch_settled(vi_io *io);

/// Output side: the next `frames` samples for the virtual mic (realtime safe).
void vi_output_pull(vi_io *io, float *out, uint32_t frames);

/// Reads and clears a peak value (for level meters).
float vi_io_take_input_peak(vi_io *io);
float vi_io_take_output_peak(vi_io *io);

/// Time-constraint (real-time) scheduling for the calling thread: period, the computation it
/// may use per period and the deadline, in nanoseconds (the kernel caps computation at 50 ms
/// and raises it to at least half the constraint). Returns the Mach result.
int vi_thread_set_realtime(uint64_t period_ns, uint64_t computation_ns, uint64_t constraint_ns);

/// Leaves real-time scheduling for normal scheduling in the user-interactive band
/// (priority 46); a thread that isn't real-time keeps its QoS class untouched. Returns the
/// Mach result.
int vi_thread_set_standard(void);

/// What the calling thread's scheduling actually is now, read back from the kernel:
/// "real-time (period 80.0 ms, computation 50.0 ms, constraint 80.0 ms), priority 97" or
/// "standard, priority 46".
void vi_thread_describe_self(char *buf, size_t len);

#ifdef __APPLE__
#include <AudioToolbox/AudioToolbox.h>

// ---------------------------------------------------------------------------
// Inference thread priority (Promostrat fork).
//
// ONNX Runtime starts its own worker threads at normal priority, so on a busy
// Mac they queue behind other apps and the voice filter drops audio. Snapshot
// the app's plain (non-GCD) threads before a model loads, then raise the
// threads that appeared to the processing thread's priority band.

/// Writes the ids of the task's non-GCD threads into `ids`; returns the count.
size_t vi_threads_snapshot(uint64_t *ids, size_t max_ids);

/// Raises every non-GCD, normal-priority thread not in `before` by `importance`
/// priority levels. Returns how many threads were raised.
int vi_threads_boost_new(const uint64_t *before, size_t count, int importance);

/// Writes "priority x count, ..." for the task's non-GCD threads into `buf`.
void vi_threads_describe(char *buf, size_t len);

/// Installs vi_input_render as the input callback of a mic AUHAL and remembers
/// the unit so the callback can pull samples from it.
OSStatus vi_attach_input(vi_io *io, AudioUnit unit);

/// Installs vi_output_render as the render callback of the AUHAL that plays
/// into the virtual microphone. The unit's client format must be non-interleaved
/// float; the mono signal is copied to every channel.
OSStatus vi_attach_output(vi_io *io, AudioUnit unit);
#endif

#ifdef __cplusplus
}
#endif

#endif
