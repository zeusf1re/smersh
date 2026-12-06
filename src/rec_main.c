/*
 * Smersh recording helper.
 *
 * Runs as a separate process so AudioToolbox/CoreAudio allocations do not
 * inflate the resident process. Controlled by the parent with SIGUSR1:
 * stop, finalize the WAV and exit. Also stops by itself at max_seconds.
 *
 * Usage: smersh-rec <wav-path> <max-seconds>
 * Exit:  0 ok, 2 bad arguments, 3 capture failed.
 */
#include "audio.h"
#include "common.h"

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static volatile sig_atomic_t g_stop = 0;

static void on_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: smersh-rec <wav-path> <max-seconds>\n");
        return 2;
    }
    const char *path = argv[1];
    int max_seconds = atoi(argv[2]);
    if (max_seconds < 1) {
        max_seconds = 120;
    }

    paths_init();
    log_init();

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGUSR1, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    if (!audio_start(path, max_seconds)) {
        log_error("rec: capture failed");
        return 3;
    }

    while (!g_stop && !audio_limit_reached()) {
        usleep(50 * 1000);
    }

    double seconds = audio_stop();
    printf("%.3f\n", seconds);
    fflush(stdout);
    return 0;
}
