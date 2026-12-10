// tok.h: the Qwen4 tokenizer, byte-level BPE as llama.cpp runs it for tokenizer.ggml.pre "qwen4".
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// The vocabulary as the GGUF holds it. Strings are GGUF strings (a u64 length, then the bytes) and
// stay owned by the caller for as long as the tokenizer is used.
typedef struct {
    const uint8_t* const* tokens; // tokenizer.ggml.tokens
    const uint8_t* types; // tokenizer.ggml.token_type, n little-endian i32 (may be unaligned)
    uint32_t       n;
    const uint8_t* const* merges; // tokenizer.ggml.merges, "left right" by rank
    uint32_t              nmerges;
    const char*           pre; // tokenizer.ggml.pre
    uint32_t              eos; // tokenizer.ggml.eos_token_id
} TokVocab;

// tok_init builds the tables. It returns 0, or why it refuses this vocabulary.
const char* tok_init(const TokVocab* v);
// tok_encode writes the tokens of len bytes of UTF-8 to out and returns how many there are; with
// special, control tokens written as text (<|im_start|>) become those tokens. A result above cap
// means out was too small and holds the first cap.
int tok_encode(const char* text, size_t len, bool special, int32_t* out, int cap);
// tok_piece writes a token's bytes (none for a control token) and returns how many there are.
size_t tok_piece(int32_t id, char* out, size_t cap);
// tok_eog says whether a token ends generation.
bool tok_eog(int32_t id);
