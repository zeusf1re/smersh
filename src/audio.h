/*
 * Smersh — AudioQueue capture to 16 kHz / mono / 16-bit WAV.
 * One recording at a time. No AVFoundation.
 */
#ifndef SMERSH_AUDIO_H
#define SMERSH_AUDIO_H

#include <stdbool.h>

/* Opens `path`, starts the queue. Returns false on failure (file removed). */
bool audio_start(const char *path, int max_seconds);

/* Stops capture, finalizes the WAV. Returns recorded seconds (0 if none). */
double audio_stop(void);

/* Seconds captured so far. Safe from other threads. */
double audio_duration(void);

/* True once the max_seconds limit has been hit inside the queue callback. */
bool audio_limit_reached(void);

#endif
