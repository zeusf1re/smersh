/*
 * Local post-processing seam for the smersh-llm helper.
 *
 * M1 ships the provider dispatch table and the conservative rule-based
 * cleaner. LLM providers (llama.cpp, Ollama) are added in later milestones;
 * when unavailable they fall back to the rule-based cleaner.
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
 * Runs the selected provider on `input`. If the provider is unavailable
 * (llama/ollama in M1), falls back to the rule-based cleaner. On success
 * returns true and stores a malloc'd string in `*out`.
 */
bool postprocess_run(PostProvider provider, PostModel model, const char *lang,
                     const char *input, char **out);

#endif
