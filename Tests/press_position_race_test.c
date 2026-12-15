// Regression test for the F18 press position (1.4.0 review M1): with a mic thread writing
// 512-frame blocks and a feeder that takes blocks out of the mic ring and needs a moment to
// resample them before feeding, the press position must never count fewer mic samples than had
// been captured before the press. (Reading the fed head plus what waits in the ring missed a block
// held by the feeder in 2.9% of presses.) Real CAudioIO, three threads, no audio devices:
//   cc -std=c11 -I App/Sources/CAudioIO/include Tests/press_position_race_test.c App/Sources/CAudioIO/CAudioIO.c \
//     -framework AudioToolbox -lm -lpthread -o /tmp/press_position_race_test && /tmp/press_position_race_test
// Takes about 2 s.
#include "CAudioIO.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <unistd.h>

static vi_io *io;
static _Atomic uint64_t written;
static _Atomic int stop_;

static void *mic(void *a)
{
    float b[512] = {0};
    while (!stop_) {
        size_t n = vi_ring_write(io->in_ring, b, 512);
        atomic_fetch_add(&written, n);
        usleep(2000);
    }
    return a;
}

static void *feeder(void *a)
{
    float b[16384];
    while (!stop_) {
        size_t n = vi_ring_read(io->in_ring, b, 16384);
        if (!n) {
            usleep(100);
            continue;
        }
        usleep(300); // resampling time: the block is neither in the ring nor fed
        vi_io_feed(io, b, n);
    }
    return a;
}

int main(void)
{
    io = vi_io_create(65536, 65536, 8192);
    vi_io_set_pacing(io, 3840, true);
    vi_io_set_raw_lead(io, 0, 1);
    // A reset mid-life: captured counts from here.
    float junk[1000] = {0};
    vi_ring_write(io->in_ring, junk, 1000);
    vi_io_reset(io);
    int failures = 0;
    if (vi_io_mic_captured(io) != 0) {
        printf("FAIL: captured not 0 after reset (%llu)\n", (unsigned long long)vi_io_mic_captured(io));
        failures++;
    }
    pthread_t a, b;
    pthread_create(&a, 0, mic, 0);
    pthread_create(&b, 0, feeder, 0);
    long presses = 0, shortCount = 0;
    for (int i = 0; i < 40000; i++) {
        uint64_t before = atomic_load(&written);
        uint64_t press = vi_io_mic_captured(io);
        presses++;
        if (press < before) shortCount++;
        if ((i & 63) == 0) vi_io_model_resync(io); // keep the processing queue from filling
        usleep(20);
    }
    stop_ = 1;
    pthread_join(a, 0);
    pthread_join(b, 0);
    if (shortCount) {
        printf("FAIL: %ld of %ld presses counted short\n", shortCount, presses);
        failures++;
    }
    if (failures) {
        printf("press_position_race_test: %d failure(s)\n", failures);
        return 1;
    }
    printf("press_position_race_test: all passed (%ld presses)\n", presses);
    vi_io_destroy(io);
    return 0;
}
