// smersh-cli: file transcription and status commands for scripts and agents.
// Lives in Smersh.app/Contents/Helpers; finds whisper-cli and the model
// relative to its own path. No GUI, no microphone, no TCC prompts.

#define _DARWIN_C_SOURCE
#include <errno.h>
#include <libgen.h>
#include <limits.h>
#include <signal.h>
#include <mach-o/dyld.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#include "vocab.h"

#define SMERSH_CLI_VERSION "1.0"

static char g_exe_dir[PATH_MAX];
static volatile sig_atomic_t g_stopped = 0;

static void on_stop(int signal_number) {
    (void)signal_number;
    g_stopped = 1;
}

static void die(const char *message) {
    fprintf(stderr, "smersh-cli: %s\n", message);
    exit(2);
}

static void usage(FILE *out) {
    fprintf(out,
        "smersh-cli " SMERSH_CLI_VERSION "\n"
        "\n"
        "Usage:\n"
        "  smersh-cli transcribe FILE... [--lang CODE] [--format txt|srt|both]\n"
        "                                  [--out DIR] [--prompt TEXT]\n"
        "  smersh-cli status\n"
        "  smersh-cli mode [clipboard|auto]\n"
        "  smersh-cli version\n"
        "\n"
        "Transcribes audio (wav, mp3, flac, ogg, m4a) and video (mp4, mov)\n"
        "files locally with whisper.cpp. Video audio is extracted with the\n"
        "system afconvert tool. Output defaults to txt and srt next to each\n"
        "input file.\n"
        "\n"
        "Options:\n"
        "  --lang CODE    Language code (ru, en, ...) or auto. Default: ru\n"
        "  --format FMT   txt, srt or both. Default: both\n"
        "  --out DIR      Output directory. Default: next to the input file\n"
        "  --prompt TEXT  Initial whisper prompt; overrides vocab.txt.\n"
        "                 An empty string disables the prompt.\n"
        "\n"
        "Replacements from ~/.config/smersh/replacements are applied to the\n"
        "transcript unless the file is missing or empty.\n"
        "\n"
        "Environment:\n"
        "  SMERSH_WHISPER  Path to whisper-cli (default: next to this binary)\n"
        "  SMERSH_MODEL    Path to a ggml model (default: app Resources)\n"
        "\n"
        "Exit codes: 0 success, 1 transcription failed, 2 usage error.\n");
}

static bool file_exists(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 && S_ISREG(st.st_mode);
}

static bool is_executable(const char *path) {
    return access(path, X_OK) == 0;
}

static void init_exe_dir(void) {
    char raw[PATH_MAX];
    uint32_t size = sizeof(raw);
    if (_NSGetExecutablePath(raw, &size) != 0) {
        die("could not resolve executable path");
    }
    char resolved[PATH_MAX];
    if (realpath(raw, resolved) == NULL) {
        snprintf(resolved, sizeof(resolved), "%s", raw);
    }
    char copy[PATH_MAX];
    snprintf(copy, sizeof(copy), "%s", resolved);
    snprintf(g_exe_dir, sizeof(g_exe_dir), "%s", dirname(copy));

    // ggml loads backend plugins from this executable's directory,
    // which is why libggml-*.so live next to whisper-cli.
}

static const char *whisper_path(void) {
    static char path[PATH_MAX];
    const char *override = getenv("SMERSH_WHISPER");
    if (override != NULL && override[0] != '\0') {
        return override;
    }
    snprintf(path, sizeof(path), "%s/whisper-cli", g_exe_dir);
    if (is_executable(path)) {
        return path;
    }
    snprintf(path, sizeof(path), "/opt/homebrew/bin/whisper-cli");
    if (is_executable(path)) {
        return path;
    }
    snprintf(path, sizeof(path), "/usr/local/bin/whisper-cli");
    if (is_executable(path)) {
        return path;
    }
    return NULL;
}

static const char *model_path(void) {
    static char path[PATH_MAX];
    const char *override = getenv("SMERSH_MODEL");
    if (override != NULL && override[0] != '\0') {
        return override;
    }
    snprintf(path, sizeof(path),
             "%s/../Resources/models/ggml-large-v3-turbo-q5_0.bin", g_exe_dir);
    if (file_exists(path)) {
        return path;
    }
    snprintf(path, sizeof(path),
             "/opt/homebrew/share/whisper-cpp/models/ggml-large-v3-turbo-q5_0.bin");
    if (file_exists(path)) {
        return path;
    }
    return NULL;
}

static const char *extension(const char *path) {
    const char *dot = strrchr(path, '.');
    return dot == NULL ? "" : dot + 1;
}

static bool is_audio(const char *ext) {
    return strcasecmp(ext, "wav") == 0 || strcasecmp(ext, "mp3") == 0 ||
           strcasecmp(ext, "flac") == 0 || strcasecmp(ext, "ogg") == 0;
}

static bool is_video(const char *ext) {
    return strcasecmp(ext, "mp4") == 0 || strcasecmp(ext, "mov") == 0 ||
           strcasecmp(ext, "m4a") == 0 || strcasecmp(ext, "m4v") == 0;
}

static int run_wait(char *const argv[], bool quiet_stdout) {
    pid_t pid = fork();
    if (pid < 0) {
        return -1;
    }
    if (pid == 0) {
        if (quiet_stdout) {
            FILE *null = freopen("/dev/null", "w", stdout);
            (void)null;
        }
        execv(argv[0], argv);
        fprintf(stderr, "smersh-cli: could not run %s: %s\n", argv[0], strerror(errno));
        _exit(127);
    }

    int status = 0;
    for (;;) {
        pid_t result = waitpid(pid, &status, WNOHANG);
        if (result == pid) {
            break;
        }
        if (result < 0 && errno != EINTR) {
            return -1;
        }
        if (g_stopped) {
            // Forward the cancellation to afconvert or whisper-cli.
            kill(pid, SIGTERM);
            kill(pid, SIGINT);
            waitpid(pid, &status, 0);
            return 130;
        }
        usleep(50 * 1000);
    }
    if (WIFEXITED(status)) {
        return WEXITSTATUS(status);
    }
    return 128 + (WIFSIGNALED(status) ? WTERMSIG(status) : 0);
}

static bool ensure_dir(const char *path) {
    struct stat st;
    if (stat(path, &st) == 0) {
        return S_ISDIR(st.st_mode);
    }
    char copy[PATH_MAX];
    snprintf(copy, sizeof(copy), "%s", path);
    char *slash = strrchr(copy, '/');
    if (slash != NULL && slash != copy) {
        *slash = '\0';
        if (!ensure_dir(copy)) {
            return false;
        }
    }
    return mkdir(path, 0755) == 0 || errno == EEXIST;
}

static bool rewrite_output(const char *path, const SmershReplacements *replacements,
                           int kind) {
    if (replacements == NULL || replacements->count == 0) {
        return true;
    }
    size_t length = 0;
    char *data = vocab_read_file(path, &length);
    if (data == NULL) {
        return false;
    }
    char *out = NULL;
    if (kind == 0) {
        out = replacements_apply(replacements, data);
    } else if (kind == 1) {
        out = replacements_apply_subtitles(replacements, data, false);
    } else if (kind == 2) {
        out = replacements_apply_subtitles(replacements, data, true);
    } else {
        out = replacements_apply_json(replacements, data);
    }
    bool ok = true;
    if (out != NULL) {
        if (strcmp(out, data) != 0) {
            ok = vocab_write_file(path, out, strlen(out));
        }
        free(out);
    }
    free(data);
    return ok;
}

static int transcribe_one(const char *input, const char *lang,
                          const char *format, const char *out_dir,
                          const char *prompt, const SmershReplacements *replacements) {
    if (!file_exists(input)) {
        fprintf(stderr, "smersh-cli: no such file: %s\n", input);
        return 2;
    }

    const char *ext = extension(input);
    char source[PATH_MAX];
    snprintf(source, sizeof(source), "%s", input);
    char temp_wav[PATH_MAX] = "";
    bool has_temp = false;

    if (is_video(ext)) {
        char template[PATH_MAX];
        snprintf(template, sizeof(template), "%s/smersh-cli-XXXXXX.wav",
                 getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
        int fd = mkstemps(template, 4);
        if (fd < 0) {
            fprintf(stderr, "smersh-cli: could not create temporary file\n");
            return 1;
        }
        close(fd);
        snprintf(temp_wav, sizeof(temp_wav), "%s", template);

        char *af_argv[] = {
            "/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
            (char *)input, temp_wav, NULL
        };
        if (run_wait(af_argv, true) != 0 || !file_exists(temp_wav)) {
            fprintf(stderr, "smersh-cli: could not extract audio from %s\n", input);
            unlink(temp_wav);
            return 1;
        }
        snprintf(source, sizeof(source), "%s", temp_wav);
        has_temp = true;
    } else if (!is_audio(ext)) {
        fprintf(stderr, "smersh-cli: unsupported format: %s\n", ext);
        return 2;
    }

    const char *whisper = whisper_path();
    if (whisper == NULL) {
        fprintf(stderr, "smersh-cli: whisper-cli not found\n");
        if (has_temp) unlink(temp_wav);
        return 1;
    }
    const char *model = model_path();
    if (model == NULL) {
        fprintf(stderr, "smersh-cli: whisper model not found\n");
        if (has_temp) unlink(temp_wav);
        return 1;
    }

    char base[PATH_MAX];
    char base_copy[PATH_MAX];
    snprintf(base_copy, sizeof(base_copy), "%s", input);
    snprintf(base, sizeof(base), "%s", basename(base_copy));
    char *dot = strrchr(base, '.');
    if (dot != NULL) {
        *dot = '\0';
    }

    char directory[PATH_MAX];
    if (out_dir != NULL && out_dir[0] != '\0') {
        snprintf(directory, sizeof(directory), "%s", out_dir);
        if (!ensure_dir(directory)) {
            fprintf(stderr, "smersh-cli: could not create output directory: %s\n", directory);
            if (has_temp) unlink(temp_wav);
            return 1;
        }
    } else {
        char input_copy[PATH_MAX];
        snprintf(input_copy, sizeof(input_copy), "%s", input);
        snprintf(directory, sizeof(directory), "%s", dirname(input_copy));
    }

    char prefix[PATH_MAX];
    snprintf(prefix, sizeof(prefix), "%s/%s", directory, base);

    bool want_txt = strcmp(format, "srt") != 0;
    bool want_srt = strcmp(format, "txt") != 0;

    char *whisper_argv[20];
    int argc = 0;
    whisper_argv[argc++] = (char *)whisper;
    whisper_argv[argc++] = "-m";
    whisper_argv[argc++] = (char *)model;
    whisper_argv[argc++] = "-f";
    whisper_argv[argc++] = source;
    whisper_argv[argc++] = "-l";
    whisper_argv[argc++] = (char *)lang;
    whisper_argv[argc++] = "-of";
    whisper_argv[argc++] = prefix;
    whisper_argv[argc++] = "-nt";
    if (want_txt) whisper_argv[argc++] = "-otxt";
    if (want_srt) whisper_argv[argc++] = "-osrt";
    if (prompt != NULL && prompt[0] != '\0') {
        whisper_argv[argc++] = "--prompt";
        whisper_argv[argc++] = (char *)prompt;
    }
    whisper_argv[argc] = NULL;

    int rc = run_wait(whisper_argv, true);
    if (has_temp) {
        unlink(temp_wav);
    }
    if (rc != 0) {
        fprintf(stderr, "smersh-cli: transcription failed for %s\n", input);
        return 1;
    }

    if (want_txt) {
        char txt[PATH_MAX];
        snprintf(txt, sizeof(txt), "%s.txt", prefix);
        if (file_exists(txt)) {
            rewrite_output(txt, replacements, 0);
            printf("%s\n", txt);
        }
    }
    if (want_srt) {
        char srt[PATH_MAX];
        snprintf(srt, sizeof(srt), "%s.srt", prefix);
        if (file_exists(srt)) {
            rewrite_output(srt, replacements, 1);
            printf("%s\n", srt);
        }
    }
    return 0;
}

static const char *config_path(void) {
    static char path[PATH_MAX];
    const char *home = getenv("HOME");
    if (home == NULL) {
        home = "/tmp";
    }
    snprintf(path, sizeof(path), "%s/.config/smersh/config", home);
    return path;
}

static char *read_file(const char *path) {
    FILE *file = fopen(path, "rb");
    if (file == NULL) {
        return NULL;
    }
    fseek(file, 0, SEEK_END);
    long size = ftell(file);
    fseek(file, 0, SEEK_SET);
    if (size < 0) {
        fclose(file);
        return NULL;
    }
    char *buffer = malloc((size_t)size + 1);
    if (buffer == NULL) {
        fclose(file);
        return NULL;
    }
    size_t read = fread(buffer, 1, (size_t)size, file);
    buffer[read] = '\0';
    fclose(file);
    return buffer;
}

static int command_status(void) {
    const char *home = getenv("HOME");
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/.local/state/smersh/status.json", home ? home : "/tmp");
    char *text = read_file(path);
    if (text == NULL) {
        printf("state=stopped\n");
        return 0;
    }
    const char *state = strstr(text, "\"state\"");
    char value[32] = "unknown";
    if (state != NULL) {
        const char *colon = strchr(state, ':');
        const char *quote = colon ? strchr(colon, '"') : NULL;
        if (quote != NULL) {
            const char *end = strchr(quote + 1, '"');
            if (end != NULL) {
                size_t length = (size_t)(end - quote - 1);
                if (length >= sizeof(value)) length = sizeof(value) - 1;
                memcpy(value, quote + 1, length);
                value[length] = '\0';
            }
        }
    }
    printf("state=%s\n", value);
    free(text);
    return 0;
}

static int command_mode(const char *wanted) {
    const char *path = config_path();
    char *text = read_file(path);
    if (text == NULL) {
        text = strdup("# Smersh config\n");
        if (text == NULL) {
            return 1;
        }
    }

    if (wanted == NULL) {
        int paste = 1;
        char *line = text;
        while (line != NULL && *line != '\0') {
            char *next = strchr(line, '\n');
            if (next != NULL) *next = '\0';
            if (strncmp(line, "paste=", 6) == 0) {
                paste = atoi(line + 6);
            }
            line = next ? next + 1 : NULL;
        }
        printf("mode=%s\n", paste != 0 ? "auto" : "clipboard");
        free(text);
        return 0;
    }

    int paste;
    if (strcmp(wanted, "clipboard") == 0) {
        paste = 0;
    } else if (strcmp(wanted, "auto") == 0) {
        paste = 1;
    } else {
        fprintf(stderr, "smersh-cli: mode must be clipboard or auto\n");
        free(text);
        return 2;
    }

    size_t capacity = strlen(text) + 64;
    char *out = malloc(capacity);
    if (out == NULL) {
        free(text);
        return 1;
    }
    out[0] = '\0';
    bool replaced = false;
    char *line = text;
    while (line != NULL && *line != '\0') {
        char *next = strchr(line, '\n');
        if (next != NULL) *next = '\0';
        if (strncmp(line, "paste=", 6) == 0) {
            char buffer[32];
            snprintf(buffer, sizeof(buffer), "paste=%d", paste);
            strncat(out, buffer, capacity - strlen(out) - 1);
            replaced = true;
        } else {
            strncat(out, line, capacity - strlen(out) - 1);
        }
        strncat(out, "\n", capacity - strlen(out) - 1);
        line = next ? next + 1 : NULL;
    }
    if (!replaced) {
        char buffer[32];
        snprintf(buffer, sizeof(buffer), "paste=%d\n", paste);
        strncat(out, buffer, capacity - strlen(out) - 1);
    }

    char directory[PATH_MAX];
    snprintf(directory, sizeof(directory), "%s", path);
    char *slash = strrchr(directory, '/');
    if (slash != NULL) {
        *slash = '\0';
        ensure_dir(directory);
    }

    FILE *file = fopen(path, "w");
    if (file == NULL) {
        fprintf(stderr, "smersh-cli: could not write %s\n", path);
        free(out);
        free(text);
        return 1;
    }
    fputs(out, file);
    fclose(file);
    free(out);
    free(text);

    // Wake the daemon so it reloads the config immediately.
    char status_path[PATH_MAX];
    const char *home = getenv("HOME");
    snprintf(status_path, sizeof(status_path), "%s/.local/state/smersh/status.json",
             home ? home : "/tmp");
    char *status_text = read_file(status_path);
    if (status_text != NULL) {
        const char *pid_key = strstr(status_text, "\"pid\"");
        if (pid_key != NULL) {
            const char *colon = strchr(pid_key, ':');
            if (colon != NULL) {
                pid_t pid = (pid_t)atoi(colon + 1);
                if (pid > 0) {
                    kill(pid, SIGHUP);
                }
            }
        }
        free(status_text);
    }

    printf("mode=%s\n", paste != 0 ? "auto" : "clipboard");
    return 0;
}

int main(int argc, char **argv) {
    signal(SIGINT, on_stop);
    signal(SIGTERM, on_stop);
    init_exe_dir();

    if (argc < 2) {
        usage(stderr);
        return 2;
    }

    const char *command = argv[1];
    if (strcmp(command, "version") == 0 || strcmp(command, "--version") == 0) {
        printf("smersh-cli %s\n", SMERSH_CLI_VERSION);
        return 0;
    }
    if (strcmp(command, "help") == 0 || strcmp(command, "--help") == 0 ||
        strcmp(command, "-h") == 0) {
        usage(stdout);
        return 0;
    }
    if (strcmp(command, "status") == 0) {
        return command_status();
    }
    if (strcmp(command, "mode") == 0) {
        return command_mode(argc >= 3 ? argv[2] : NULL);
    }
    if (strcmp(command, "transcribe") != 0) {
        fprintf(stderr, "smersh-cli: unknown command: %s\n", command);
        usage(stderr);
        return 2;
    }

    const char *lang = "ru";
    const char *format = "both";
    const char *out_dir = NULL;
    const char *prompt_override = NULL;
    bool custom_prompt = false;
    const char **files = calloc((size_t)argc, sizeof(char *));
    int file_count = 0;
    if (files == NULL) {
        return 1;
    }

    for (int index = 2; index < argc; index++) {
        const char *arg = argv[index];
        if (strcmp(arg, "--lang") == 0 && index + 1 < argc) {
            lang = argv[++index];
        } else if (strcmp(arg, "--format") == 0 && index + 1 < argc) {
            format = argv[++index];
        } else if (strcmp(arg, "--out") == 0 && index + 1 < argc) {
            out_dir = argv[++index];
        } else if (strcmp(arg, "--prompt") == 0 && index + 1 < argc) {
            prompt_override = argv[++index];
            custom_prompt = true;
        } else if (arg[0] == '-') {
            fprintf(stderr, "smersh-cli: unknown option: %s\n", arg);
            free(files);
            return 2;
        } else {
            files[file_count++] = arg;
        }
    }

    if (file_count == 0) {
        fprintf(stderr, "smersh-cli: no input files\n");
        free(files);
        return 2;
    }
    if (strcmp(format, "txt") != 0 && strcmp(format, "srt") != 0 &&
        strcmp(format, "both") != 0) {
        fprintf(stderr, "smersh-cli: format must be txt, srt or both\n");
        free(files);
        return 2;
    }

    char *prompt = NULL;
    if (custom_prompt) {
        if (prompt_override != NULL && prompt_override[0] != '\0') {
            prompt = strdup(prompt_override);
        }
    } else {
        prompt = vocab_read_prompt();
    }
    SmershReplacements replacements;
    if (!replacements_load(&replacements)) {
        replacements.items = NULL;
        replacements.count = 0;
    }

    int result = 0;
    for (int index = 0; index < file_count; index++) {
        int rc = transcribe_one(files[index], lang, format, out_dir, prompt, &replacements);
        if (rc != 0 && result == 0) {
            result = rc;
        }
    }
    replacements_free(&replacements);
    free(prompt);
    free(files);
    return result;
}
