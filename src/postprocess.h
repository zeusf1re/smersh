/*
 * Local post-processing seam for the smersh-llm helper.
 *
 * The helper owns the provider dispatch table, the conservative rule-based
 * cleaner, the llama.cpp provider and the optional loopback-only Ollama
 * provider. Unavailable providers fall back to the rule-based cleaner.
 */
#ifndef SMERSH_POSTPROCESS_H
#define SMERSH_POSTPROCESS_H

#include <stdbool.h>
#include <stddef.h>

typedef enum {
    POST_PROVIDER_RULES = 0,
    POST_PROVIDER_LLAMA,
    POST_PROVIDER_OLLAMA,
} PostProvider;

typedef enum {
    POST_MODEL_LIGHT = 0,
    POST_MODEL_SMART,
} PostModel;

/* Outcome metadata reported by postprocess_run(): which provider actually
   produced the returned text and, when the rule-based cleaner was used as a
   fallback, a fixed diagnostic reason token (never transcript text). */
typedef struct {
    PostProvider provider;
    const char *fallback_reason;
} PostRunInfo;

const char *post_provider_name(PostProvider provider);
const char *post_model_name(PostModel model);
bool post_provider_is_valid(const char *name);
bool post_model_is_valid(const char *name);
PostProvider post_provider_parse(const char *name);
PostModel post_model_parse(const char *name);

/*
 * Conservative rule-based RU/EN cleaner.
 *
 * Removes only unambiguous standalone fillers and normalizes basic spacing
 * and duplicated commas. Returns a malloc'd copy of `input` when nothing
 * changes, when the input is empty/whitespace, or when cleanup would produce
 * an empty result (for example, input that was only fillers). Returns NULL
 * only on allocation failure.
 */
char *postprocess_rules_clean(const char *input);

/*
 * Runs the selected provider on `input`. If the provider is unavailable or
 * returns invalid output, falls back to the rule-based cleaner. `timeout` is
 * in seconds (used by LLM providers; at least 1); `output_path` is the
 * helper's --output path and is used for private `.prompt`/`.llama-out` or
 * `.ollama-req`/`.ollama-resp` scratch files beside it. `ollama_model` is
 * the optional `--ollama-model` value (used only by the Ollama provider).
 * On success returns true and stores a malloc'd string in `*out`. When
 * `info` is non-NULL it receives the provider that produced the returned
 * text and, for a non-rules provider fallback, a fixed `fallback_reason`
 * token.
 */
bool postprocess_run(PostProvider provider, PostModel model, const char *lang,
                     const char *input, int timeout_seconds, const char *output_path,
                     const char *ollama_model, PostRunInfo *info, char **out);

#endif
