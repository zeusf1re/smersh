/*
 * Smersh — AudioQueue capture to WAV.
 */
#include "audio.h"
#include "common.h"

#include <AudioToolbox/AudioToolbox.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define BUFFER_SECONDS 0.1
#define BUFFER_BYTES ((UInt32)(SMERSH_SAMPLE_RATE * BUFFER_SECONDS * (SMERSH_BITS / 8)))
#define BUFFER_COUNT 5

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static AudioQueueRef g_queue = NULL;
static FILE *g_file = NULL;
static uint64_t g_bytes = 0;
static uint64_t g_max_bytes = 0;
static bool g_stopping = false;
static bool g_limit = false;

static void put_u16le(FILE *f, uint16_t v) {
    fputc(v & 0xff, f);
    fputc((v >> 8) & 0xff, f);
}

static void put_u32le(FILE *f, uint32_t v) {
    fputc(v & 0xff, f);
    fputc((v >> 8) & 0xff, f);
    fputc((v >> 16) & 0xff, f);
    fputc((v >> 24) & 0xff, f);
}

static void write_wav_header(FILE *f, uint32_t data_bytes) {
    uint32_t byte_rate = SMERSH_SAMPLE_RATE * SMERSH_CHANNELS * (SMERSH_BITS / 8);
    uint16_t block_align = SMERSH_CHANNELS * (SMERSH_BITS / 8);

    fwrite("RIFF", 1, 4, f);
    put_u32le(f, 36u + data_bytes);
    fwrite("WAVE", 1, 4, f);
    fwrite("fmt ", 1, 4, f);
    put_u32le(f, 16);
    put_u16le(f, 1); /* PCM */
    put_u16le(f, SMERSH_CHANNELS);
    put_u32le(f, SMERSH_SAMPLE_RATE);
    put_u32le(f, byte_rate);
    put_u16le(f, block_align);
    put_u16le(f, SMERSH_BITS);
    fwrite("data", 1, 4, f);
    put_u32le(f, data_bytes);
}

static void finalize_file_locked(void) {
    if (g_file == NULL) {
        return;
    }
    fflush(g_file);
    if (fseek(g_file, 0, SEEK_SET) == 0) {
        write_wav_header(g_file, (uint32_t)g_bytes);
        fflush(g_file);
    }
    fclose(g_file);
    g_file = NULL;
}

static void callback(void *user_data, AudioQueueRef queue, AudioQueueBufferRef buffer,
                     const AudioTimeStamp *start_time, UInt32 num_packets,
                     const AudioStreamPacketDescription *packets) {
    (void)user_data;
    (void)start_time;
    (void)num_packets;
    (void)packets;

    bool enqueue = false;
    pthread_mutex_lock(&g_lock);
    if (!g_stopping && g_file != NULL && buffer->mAudioDataByteSize > 0) {
        uint64_t remaining = (g_max_bytes > g_bytes) ? (g_max_bytes - g_bytes) : 0;
        uint64_t n = buffer->mAudioDataByteSize;
        if (n > remaining) {
            n = remaining;
        }
        if (n > 0) {
            if (fwrite(buffer->mAudioData, 1, (size_t)n, g_file) != (size_t)n) {
                log_error("audio: write failed: %s", strerror(errno));
                g_stopping = true;
            } else {
                g_bytes += n;
            }
        }
        if (g_bytes >= g_max_bytes) {
            g_limit = true;
            enqueue = false;
        } else {
            enqueue = true;
        }
    }
    pthread_mutex_unlock(&g_lock);

    if (enqueue) {
        AudioQueueEnqueueBuffer(queue, buffer, 0, NULL);
    }
}

bool audio_start(const char *path, int max_seconds) {
    pthread_mutex_lock(&g_lock);
    bool busy = (g_queue != NULL);
    pthread_mutex_unlock(&g_lock);
    if (busy) {
        return false;
    }

    FILE *f = fopen(path, "wb");
    if (f == NULL) {
        log_error("audio: cannot open %s: %s", path, strerror(errno));
        return false;
    }
    write_wav_header(f, 0);

    AudioStreamBasicDescription fmt;
    memset(&fmt, 0, sizeof(fmt));
    fmt.mSampleRate = SMERSH_SAMPLE_RATE;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    fmt.mFramesPerPacket = 1;
    fmt.mChannelsPerFrame = SMERSH_CHANNELS;
    fmt.mBitsPerChannel = SMERSH_BITS;
    fmt.mBytesPerFrame = SMERSH_CHANNELS * (SMERSH_BITS / 8);
    fmt.mBytesPerPacket = fmt.mBytesPerFrame;

    AudioQueueRef queue = NULL;
    OSStatus st = AudioQueueNewInput(&fmt, callback, NULL, NULL, NULL, 0, &queue);
    if (st != noErr) {
        log_error("AudioQueueNewInput failed: %d", (int)st);
        fclose(f);
        unlink(path);
        return false;
    }

    for (int i = 0; i < BUFFER_COUNT; i++) {
        AudioQueueBufferRef buffer = NULL;
        st = AudioQueueAllocateBuffer(queue, BUFFER_BYTES, &buffer);
        if (st != noErr) {
            log_error("AudioQueueAllocateBuffer failed: %d", (int)st);
            AudioQueueDispose(queue, true);
            fclose(f);
            unlink(path);
            return false;
        }
        st = AudioQueueEnqueueBuffer(queue, buffer, 0, NULL);
        if (st != noErr) {
            log_error("AudioQueueEnqueueBuffer failed: %d", (int)st);
            AudioQueueDispose(queue, true);
            fclose(f);
            unlink(path);
            return false;
        }
    }

    pthread_mutex_lock(&g_lock);
    g_file = f;
    g_bytes = 0;
    g_max_bytes = (uint64_t)max_seconds * SMERSH_SAMPLE_RATE * SMERSH_CHANNELS * (SMERSH_BITS / 8);
    g_stopping = false;
    g_limit = false;
    g_queue = queue;
    pthread_mutex_unlock(&g_lock);

    st = AudioQueueStart(queue, NULL);
    if (st != noErr) {
        log_error("AudioQueueStart failed: %d (microphone permission?)", (int)st);
        pthread_mutex_lock(&g_lock);
        g_queue = NULL;
        g_stopping = true;
        finalize_file_locked();
        pthread_mutex_unlock(&g_lock);
        AudioQueueDispose(queue, true);
        unlink(path);
        return false;
    }

    log_info("audio: recording -> %s (max %d s)", path, max_seconds);
    return true;
}

double audio_stop(void) {
    pthread_mutex_lock(&g_lock);
    AudioQueueRef queue = g_queue;
    if (queue == NULL) {
        pthread_mutex_unlock(&g_lock);
        return 0.0;
    }
    g_stopping = true;
    pthread_mutex_unlock(&g_lock);

    AudioQueueStop(queue, true);
    AudioQueueDispose(queue, true);

    pthread_mutex_lock(&g_lock);
    g_queue = NULL;
    double seconds = (double)g_bytes / (SMERSH_SAMPLE_RATE * SMERSH_CHANNELS * (SMERSH_BITS / 8));
    finalize_file_locked();
    g_bytes = 0;
    g_limit = false;
    pthread_mutex_unlock(&g_lock);

    log_info("audio: stopped, %.2f s", seconds);
    return seconds;
}

double audio_duration(void) {
    pthread_mutex_lock(&g_lock);
    double seconds = (double)g_bytes / (SMERSH_SAMPLE_RATE * SMERSH_CHANNELS * (SMERSH_BITS / 8));
    pthread_mutex_unlock(&g_lock);
    return seconds;
}

bool audio_limit_reached(void) {
    pthread_mutex_lock(&g_lock);
    bool limit = g_limit;
    pthread_mutex_unlock(&g_lock);
    return limit;
}
