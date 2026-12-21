/*
 * Smersh optional post-processing helper.
 *
 * Usage:
 *   smersh-llm --provider <rules|llama|ollama> --model <light|smart>
 *              --lang <lang> --input <file> --output <file>
 *
 * Reads UTF-8 text from --input, runs the selected provider (llama/ollama
 * fall back to the rule-based cleaner in M1), and writes UTF-8 text to
 * --output. Never prints transcript text; errors are metadata-only.
 *
 * Exit codes: 0 ok, 2 bad arguments, 3 input read failure,
 *             4 post-processing failure, 5 output write failure.
 */
#include "postprocess.h"

#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define SMERSH_LLM_MAX_INPUT_BYTES (32u * 1024u * 1024u)

static char *read_input_file(const char *path) {
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 ||
        (unsigned long long)st.st_size > SMERSH_LLM_MAX_INPUT_BYTES) {
        return NULL;
    }
    FILE *f = fopen(path, "rb");
    if (f == NULL) {
        return NULL;
    }
    size_t len = (size_t)st.st_size;
    char *buf = malloc(len + 1);
    if (buf == NULL) {
        fclose(f);
        return NULL;
    }
    size_t got = fread(buf, 1, len, f);
    bool ok = !ferror(f) && got == len;
    if (fclose(f) != 0) {
        ok = false;
    }
    if (!ok || memchr(buf, '\0', len) != NULL) {
        free(buf);
        return NULL;
    }
    buf[len] = '\0';
    return buf;
}

static bool write_output_file(const char *path, const char *data, size_t len) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    if (fd < 0) {
        return false;
    }
    if (fchmod(fd, 0600) != 0) {
        close(fd);
        return false;
    }
    FILE *f = fdopen(fd, "wb");
    if (f == NULL) {
        close(fd);
        return false;
    }
    bool ok = (len == 0) || (fwrite(data, 1, len, f) == len);
    if (fclose(f) != 0) {
        ok = false;
    }
    return ok;
}

int main(int argc, char **argv) {
    const char *provider_arg = NULL;
    const char *model_arg = NULL;
    const char *lang_arg = NULL;
    const char *input_path = NULL;
    const char *output_path = NULL;

    for (int i = 1; i < argc; i++) {
        const char *arg = argv[i];
        if (strcmp(arg, "--provider") == 0 && i + 1 < argc) {
            provider_arg = argv[++i];
        } else if (strcmp(arg, "--model") == 0 && i + 1 < argc) {
            model_arg = argv[++i];
        } else if (strcmp(arg, "--lang") == 0 && i + 1 < argc) {
            lang_arg = argv[++i];
        } else if (strcmp(arg, "--input") == 0 && i + 1 < argc) {
            input_path = argv[++i];
        } else if (strcmp(arg, "--output") == 0 && i + 1 < argc) {
            output_path = argv[++i];
        } else {
            fprintf(stderr, "smersh-llm: invalid arguments\n");
            return 2;
        }
    }

    if (provider_arg == NULL || model_arg == NULL || lang_arg == NULL ||
        input_path == NULL || output_path == NULL || lang_arg[0] == '\0') {
        fprintf(stderr, "smersh-llm: missing required arguments\n");
        return 2;
    }
    if (!post_provider_is_valid(provider_arg)) {
        fprintf(stderr, "smersh-llm: invalid provider\n");
        return 2;
    }
    if (!post_model_is_valid(model_arg)) {
        fprintf(stderr, "smersh-llm: invalid model preset\n");
        return 2;
    }

    char *input = read_input_file(input_path);
    if (input == NULL) {
        fprintf(stderr, "smersh-llm: cannot read input\n");
        return 3;
    }

    char *output = NULL;
    PostProvider provider = post_provider_parse(provider_arg);
    PostModel model = post_model_parse(model_arg);
    if (!postprocess_run(provider, model, lang_arg, input, &output) || output == NULL) {
        fprintf(stderr, "smersh-llm: post-processing failed\n");
        free(input);
        return 4;
    }
    free(input);

    if (!write_output_file(output_path, output, strlen(output))) {
        fprintf(stderr, "smersh-llm: cannot write output\n");
        free(output);
        return 5;
    }
    free(output);
    return 0;
}
