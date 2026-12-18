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
#include <time.h>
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
        "  smersh-cli history [-n N] [--query TEXT] [--json]\n"
        "  smersh-cli last [--json]\n"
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
        "  -n N           History entries to print (default 20, 0 = all).\n"
        "  --query TEXT   Filter history case-insensitively.\n"
        "  --json         Print machine-readable JSON.\n"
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


#define HISTORY_DEFAULT_LIMIT 20

typedef struct {
    long long ts;
    char *lang;
    double duration;
    char *text;
} CliHistoryEntry;

static void history_entry_free(CliHistoryEntry *entry) {
    free(entry->lang);
    free(entry->text);
    entry->lang = NULL;
    entry->text = NULL;
}

static void history_entries_free(CliHistoryEntry *entries, size_t count) {
    for (size_t i = 0; i < count; i++) {
        history_entry_free(&entries[i]);
    }
    free(entries);
}

static const char *history_file_path(void) {
    static char path[PATH_MAX];
    const char *home = getenv("HOME");
    if (home == NULL || home[0] == '\0') {
        home = "/tmp";
    }
    snprintf(path, sizeof(path), "%s/.local/share/smersh/history.jsonl", home);
    return path;
}

static int hex_digit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static size_t encode_utf8(char *out, unsigned codepoint) {
    if (codepoint < 0x80) {
        out[0] = (char)codepoint;
        return 1;
    }
    if (codepoint < 0x800) {
        out[0] = (char)(0xC0 | (codepoint >> 6));
        out[1] = (char)(0x80 | (codepoint & 0x3F));
        return 2;
    }
    if (codepoint < 0x10000) {
        out[0] = (char)(0xE0 | (codepoint >> 12));
        out[1] = (char)(0x80 | ((codepoint >> 6) & 0x3F));
        out[2] = (char)(0x80 | (codepoint & 0x3F));
        return 3;
    }
    out[0] = (char)(0xF0 | (codepoint >> 18));
    out[1] = (char)(0x80 | ((codepoint >> 12) & 0x3F));
    out[2] = (char)(0x80 | ((codepoint >> 6) & 0x3F));
    out[3] = (char)(0x80 | (codepoint & 0x3F));
    return 4;
}

static char *json_unescape_range(const char *start, size_t len) {
    char *out = malloc(len * 3 + 1);
    if (out == NULL) {
        return NULL;
    }
    size_t w = 0;
    size_t i = 0;
    while (i < len) {
        char c = start[i];
        if (c != '\\' || i + 1 >= len) {
            out[w++] = c;
            i++;
            continue;
        }
        char esc = start[i + 1];
        i += 2;
        switch (esc) {
        case 'n': out[w++] = '\n'; break;
        case 'r': out[w++] = '\r'; break;
        case 't': out[w++] = '\t'; break;
        case 'b': out[w++] = '\b'; break;
        case 'f': out[w++] = '\f'; break;
        case '"': out[w++] = '"'; break;
        case '\\': out[w++] = '\\'; break;
        case '/': out[w++] = '/'; break;
        case 'u':
            if (i + 4 <= len) {
                int d0 = hex_digit(start[i]);
                int d1 = hex_digit(start[i + 1]);
                int d2 = hex_digit(start[i + 2]);
                int d3 = hex_digit(start[i + 3]);
                if (d0 >= 0 && d1 >= 0 && d2 >= 0 && d3 >= 0) {
                    unsigned cp = (unsigned)((d0 << 12) | (d1 << 8) | (d2 << 4) | d3);
                    i += 4;
                    if (cp >= 0xD800 && cp <= 0xDBFF && i + 6 <= len &&
                        start[i] == '\\' && start[i + 1] == 'u') {
                        int e0 = hex_digit(start[i + 2]);
                        int e1 = hex_digit(start[i + 3]);
                        int e2 = hex_digit(start[i + 4]);
                        int e3 = hex_digit(start[i + 5]);
                        if (e0 >= 0 && e1 >= 0 && e2 >= 0 && e3 >= 0) {
                            unsigned low = (unsigned)((e0 << 12) | (e1 << 8) | (e2 << 4) | e3);
                            if (low >= 0xDC00 && low <= 0xDFFF) {
                                cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
                                i += 6;
                            }
                        }
                    }
                    w += encode_utf8(out + w, cp);
                    break;
                }
            }
            out[w++] = 'u';
            break;
        default:
            out[w++] = esc;
            break;
        }
    }
    out[w] = '\0';
    return out;
}

static const char *find_json_string_end(const char *start, size_t len, size_t from) {
    size_t i = from;
    while (i < len) {
        if (start[i] == '\\') {
            i += 2;
            continue;
        }
        if (start[i] == '"') {
            return start + i;
        }
        i++;
    }
    return NULL;
}

static bool parse_history_line(const char *line, CliHistoryEntry *entry) {
    memset(entry, 0, sizeof(*entry));
    const char *ts_key = strstr(line, "\"ts\":");
    if (ts_key == NULL) {
        return false;
    }
    entry->ts = strtoll(ts_key + 5, NULL, 10);

    const char *lang_key = strstr(line, "\"lang\":\"");
    if (lang_key != NULL) {
        const char *begin = lang_key + 8;
        const char *end = find_json_string_end(begin, strlen(begin), 0);
        if (end != NULL) {
            entry->lang = json_unescape_range(begin, (size_t)(end - begin));
        }
    }
    if (entry->lang == NULL) {
        entry->lang = strdup("");
    }

    const char *dur_key = strstr(line, "\"duration\":");
    if (dur_key != NULL) {
        entry->duration = strtod(dur_key + 11, NULL);
    }

    const char *text_key = strstr(line, "\"text\":\"");
    if (text_key == NULL) {
        history_entry_free(entry);
        return false;
    }
    const char *begin = text_key + 8;
    const char *end = find_json_string_end(begin, strlen(begin), 0);
    if (end == NULL) {
        history_entry_free(entry);
        return false;
    }
    entry->text = json_unescape_range(begin, (size_t)(end - begin));
    if (entry->text == NULL) {
        history_entry_free(entry);
        return false;
    }
    return true;
}

static CliHistoryEntry *load_history(size_t *out_count) {
    *out_count = 0;
    char *raw = read_file(history_file_path());
    if (raw == NULL) {
        return NULL;
    }
    CliHistoryEntry *entries = NULL;
    size_t count = 0;
    size_t capacity = 0;
    char *line = raw;
    while (line != NULL && *line != '\0') {
        char *next = strchr(line, '\n');
        if (next != NULL) {
            *next = '\0';
        }
        if (line[0] != '\0') {
            CliHistoryEntry parsed;
            if (parse_history_line(line, &parsed)) {
                if (count == capacity) {
                    capacity = capacity == 0 ? 32 : capacity * 2;
                    CliHistoryEntry *grown = realloc(entries, capacity * sizeof(*entries));
                    if (grown == NULL) {
                        history_entry_free(&parsed);
                        history_entries_free(entries, count);
                        free(raw);
                        return NULL;
                    }
                    entries = grown;
                }
                entries[count++] = parsed;
            }
        }
        line = next ? next + 1 : NULL;
    }
    free(raw);
    *out_count = count;
    return entries;
}

static size_t utf8_decode(const char *s, size_t len, size_t i, unsigned *out) {
    unsigned char c = (unsigned char)s[i];
    if (c < 0x80) {
        *out = c;
        return 1;
    }
    if ((c & 0xE0) == 0xC0 && i + 1 < len) {
        *out = ((unsigned)(c & 0x1F) << 6) | ((unsigned char)s[i + 1] & 0x3F);
        return 2;
    }
    if ((c & 0xF0) == 0xE0 && i + 2 < len) {
        *out = ((unsigned)(c & 0x0F) << 12) |
               (((unsigned char)s[i + 1] & 0x3F) << 6) |
               ((unsigned char)s[i + 2] & 0x3F);
        return 3;
    }
    if ((c & 0xF8) == 0xF0 && i + 3 < len) {
        *out = ((unsigned)(c & 0x07) << 18) |
               (((unsigned char)s[i + 1] & 0x3F) << 12) |
               (((unsigned char)s[i + 2] & 0x3F) << 6) |
               ((unsigned char)s[i + 3] & 0x3F);
        return 4;
    }
    *out = c;
    return 1;
}

static char *utf8_lower_dup(const char *text) {
    size_t len = strlen(text);
    char *out = malloc(len + 1);
    if (out == NULL) {
        return NULL;
    }
    size_t r = 0;
    size_t w = 0;
    while (r < len) {
        unsigned cp = 0;
        size_t n = utf8_decode(text, len, r, &cp);
        if (cp >= 'A' && cp <= 'Z') {
            cp += 32;
        } else if (cp >= 0x0410 && cp <= 0x042F) {
            cp += 0x20;
        } else if (cp == 0x0401) {
            cp = 0x0451;
        } else if (cp >= 0x0391 && cp <= 0x03A9 && cp != 0x03A2) {
            cp += 0x20;
        }
        w += encode_utf8(out + w, cp);
        r += n;
    }
    out[w] = '\0';
    return out;
}

static bool history_matches(const CliHistoryEntry *entry, const char *lower_query) {
    if (lower_query == NULL || lower_query[0] == '\0') {
        return true;
    }
    char *lower_text = utf8_lower_dup(entry->text != NULL ? entry->text : "");
    if (lower_text == NULL) {
        return false;
    }
    bool match = strstr(lower_text, lower_query) != NULL;
    free(lower_text);
    return match;
}

static void json_print_string(FILE *out, const char *text) {
    fputc('"', out);
    for (const unsigned char *p = (const unsigned char *)text; *p != '\0'; p++) {
        switch (*p) {
        case '"': fputs("\\\"", out); break;
        case '\\': fputs("\\\\", out); break;
        case '\n': fputs("\\n", out); break;
        case '\r': fputs("\\r", out); break;
        case '\t': fputs("\\t", out); break;
        default:
            if (*p < 0x20) {
                fprintf(out, "\\u%04x", *p);
            } else {
                fputc(*p, out);
            }
            break;
        }
    }
    fputc('"', out);
}

static void print_history_entry_json(const CliHistoryEntry *entry, bool *first) {
    if (!*first) {
        fputc(',', stdout);
    }
    *first = false;
    printf("{\"ts\":%lld,\"lang\":", entry->ts);
    json_print_string(stdout, entry->lang != NULL ? entry->lang : "");
    printf(",\"duration\":%.2f,\"text\":", entry->duration);
    json_print_string(stdout, entry->text != NULL ? entry->text : "");
    fputc('}', stdout);
}

static void print_history_entry_plain(const CliHistoryEntry *entry) {
    time_t raw = (time_t)entry->ts;
    struct tm tm_value;
    char stamp[64] = "";
    if (localtime_r(&raw, &tm_value) != NULL) {
        strftime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S", &tm_value);
    }
    printf("%s [%s] %s\n", stamp,
           (entry->lang != NULL && entry->lang[0] != '\0') ? entry->lang : "-",
           entry->text != NULL ? entry->text : "");
}

static int command_history(int argc, char **argv) {
    int limit = HISTORY_DEFAULT_LIMIT;
    const char *query = NULL;
    bool json_output = false;
    for (int i = 2; i < argc; i++) {
        const char *arg = argv[i];
        if ((strcmp(arg, "-n") == 0 || strcmp(arg, "--limit") == 0) && i + 1 < argc) {
            char *end = NULL;
            long value = strtol(argv[++i], &end, 10);
            if (end == NULL || *end != '\0' || value < 0) {
                fprintf(stderr, "smersh-cli: -n must be a non-negative integer\n");
                return 2;
            }
            limit = value > INT_MAX ? INT_MAX : (int)value;
        } else if (strcmp(arg, "--query") == 0 && i + 1 < argc) {
            query = argv[++i];
        } else if (strcmp(arg, "--json") == 0) {
            json_output = true;
        } else {
            fprintf(stderr, "smersh-cli: unknown option for history: %s\n", arg);
            return 2;
        }
    }

    char *lower_query = NULL;
    if (query != NULL && query[0] != '\0') {
        lower_query = utf8_lower_dup(query);
        if (lower_query == NULL) {
            return 1;
        }
    }

    size_t count = 0;
    CliHistoryEntry *entries = load_history(&count);
    if (json_output) {
        printf("{\"entries\":[");
    }
    bool first = true;
    int printed = 0;
    for (size_t n = count; n > 0; n--) {
        const CliHistoryEntry *entry = &entries[n - 1];
        if (!history_matches(entry, lower_query)) {
            continue;
        }
        if (limit > 0 && printed >= limit) {
            break;
        }
        if (json_output) {
            print_history_entry_json(entry, &first);
        } else {
            print_history_entry_plain(entry);
        }
        printed++;
    }
    if (json_output) {
        printf("]}\n");
    }
    history_entries_free(entries, count);
    free(lower_query);
    return 0;
}

static int command_last(int argc, char **argv) {
    bool json_output = false;
    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--json") == 0) {
            json_output = true;
        } else {
            fprintf(stderr, "smersh-cli: unknown option for last: %s\n", argv[i]);
            return 2;
        }
    }
    size_t count = 0;
    CliHistoryEntry *entries = load_history(&count);
    if (count == 0) {
        history_entries_free(entries, count);
        fprintf(stderr, "smersh-cli: no dictation history\n");
        return 1;
    }
    const CliHistoryEntry *entry = &entries[count - 1];
    if (json_output) {
        bool first = true;
        print_history_entry_json(entry, &first);
        fputc('\n', stdout);
    } else {
        printf("%s\n", entry->text != NULL ? entry->text : "");
    }
    history_entries_free(entries, count);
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
    if (strcmp(command, "history") == 0) {
        return command_history(argc, argv);
    }
    if (strcmp(command, "last") == 0) {
        return command_last(argc, argv);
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
