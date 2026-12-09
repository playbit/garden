// dump: the reference for the WGSL engine. Runs a prompt through llama.cpp one token per ubatch
// (-ub 1, the decode kernels), then greedy-decodes -n tokens, and writes into DIR:
//   tokens.txt          the prompt tokens, then the generated ones, one per line
//   logits.f32          n_vocab floats per evaluated token from DUMP_FROM (default 0), in from.txt
//   t/<name>.f32        every named intermediate tensor of the chosen layers, as f32, one record per token
//   t/<name>.shape      its ne[0..3]
// Layers: DUMP_LAYERS="0,1,3,39" (default), plus layer-less tensors (-1) and "l_last" of every layer.
// Usage: dump -m model.gguf -p "<prompt>" -n 16 -ub 1 -b 1 [usual llama args]   with DUMP_DIR set.
#include "arg.h"
#include "common.h"
#include "log.h"
#include "llama.h"
#include "ggml.h"
#include "ggml-backend.h"

#include <clocale>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <set>
#include <string>
#include <vector>
#include <sys/stat.h>

struct dump_state {
    std::string dir;
    int pos = 0, from = 0;  // the position being evaluated; nothing is saved before from
    std::set<int> layers;
    std::map<std::string, FILE *> files;
    std::vector<uint8_t> raw;
    std::vector<float> out;
};

static bool wanted(const dump_state & st, const char * name) {
    if (name[0] == 0 || name[0] == '_' || strncmp(name, "cache_", 6) == 0 || strchr(name, '(')) return false;
    const char * dash = strrchr(name, '-');
    if (!dash || dash == name) {
        return !strcmp(name, "result_output") || !strcmp(name, "result_norm") || !strcmp(name, "ple_embd") ||
               !strcmp(name, "model.input_embed") || !strcmp(name, "hc_init");
    }
    char * end = nullptr;
    long il = strtol(dash + 1, &end, 10);
    if (*end != 0) return true;
    if (strncmp(name, "l_last", 6) == 0) return true;
    return st.layers.count((int) il) > 0;
}

static float elem(const ggml_tensor * t, const uint8_t * base, size_t off) {
    switch (t->type) {
        case GGML_TYPE_F32: { float f; memcpy(&f, base + off, 4); return f; }
        case GGML_TYPE_F16: { ggml_fp16_t h; memcpy(&h, base + off, 2); return ggml_fp16_to_fp32(h); }
        case GGML_TYPE_BF16: { ggml_bf16_t h; memcpy(&h, base + off, 2); return ggml_bf16_to_fp32(h); }
        case GGML_TYPE_I32: { int32_t i; memcpy(&i, base + off, 4); return (float) i; }
        case GGML_TYPE_I64: { int64_t i; memcpy(&i, base + off, 8); return (float) i; }
        default: return NAN;
    }
}

static bool cb(ggml_tensor * t, bool ask, void * ud) {
    auto * st = (dump_state *) ud;
    if (ask) return st->pos >= st->from && wanted(*st, t->name);
    if (st->pos < st->from || !wanted(*st, t->name)) return true;
    if (!t->buffer || !t->data) return true;
    if (t->type != GGML_TYPE_F32 && t->type != GGML_TYPE_F16 && t->type != GGML_TYPE_BF16 &&
        t->type != GGML_TYPE_I32 && t->type != GGML_TYPE_I64) return true;
    // the span the view covers, read in one piece, then walked by its strides
    size_t span = ggml_type_size(t->type);
    for (int i = 0; i < 4; i++) span += (size_t) (t->ne[i] - 1) * t->nb[i];
    st->raw.resize(span);
    ggml_backend_tensor_get(t, st->raw.data(), 0, span);
    const int64_t n = ggml_nelements(t);
    st->out.resize(n);
    int64_t k = 0;
    for (int64_t i3 = 0; i3 < t->ne[3]; i3++)
    for (int64_t i2 = 0; i2 < t->ne[2]; i2++)
    for (int64_t i1 = 0; i1 < t->ne[1]; i1++)
    for (int64_t i0 = 0; i0 < t->ne[0]; i0++)
        st->out[k++] = elem(t, st->raw.data(), i0*t->nb[0] + i1*t->nb[1] + i2*t->nb[2] + i3*t->nb[3]);
    std::string name = t->name;
    for (auto & c : name) if (c == '/' || c == ' ') c = '_';
    FILE *& f = st->files[name];
    if (!f) {
        f = fopen((st->dir + "/t/" + name + ".f32").c_str(), "wb");
        FILE * s = fopen((st->dir + "/t/" + name + ".shape").c_str(), "w");
        if (!f || !s) { fprintf(stderr, "dump: cannot open files for %s (raise ulimit -n)\n", name.c_str()); exit(1); }
        fprintf(s, "%lld %lld %lld %lld %s\n", (long long) t->ne[0], (long long) t->ne[1], (long long) t->ne[2],
                (long long) t->ne[3], ggml_op_desc(t));
        fclose(s);
    }
    fwrite(st->out.data(), 4, n, f);
    return true;
}

int main(int argc, char ** argv) {
    std::setlocale(LC_NUMERIC, "C");
    dump_state st;
    const char * dir = getenv("DUMP_DIR");
    if (!dir) { fprintf(stderr, "set DUMP_DIR\n"); return 1; }
    st.dir = dir;
    mkdir(dir, 0755);
    mkdir((st.dir + "/t").c_str(), 0755);
    if (getenv("DUMP_FROM")) st.from = atoi(getenv("DUMP_FROM"));
    const char * ls = getenv("DUMP_LAYERS");
    std::string layers = ls ? ls : "0,1,3,39";
    for (size_t p = 0; p < layers.size();) {
        size_t q = layers.find(',', p);
        if (q == std::string::npos) q = layers.size();
        if (q > p) st.layers.insert(atoi(layers.substr(p, q - p).c_str()));
        p = q + 1;
    }

    common_params params;
    common_init();
    if (!common_params_parse(argc, argv, params, LLAMA_EXAMPLE_COMMON)) return 1;
    llama_backend_init();
    params.cb_eval = cb;
    params.cb_eval_user_data = &st;
    params.warmup = false;

    auto init = common_init_from_params(params);
    auto * model = init->model();
    auto * ctx = init->context();
    if (!model || !ctx) { fprintf(stderr, "init failed\n"); return 1; }
    const llama_vocab * vocab = llama_model_get_vocab(model);
    const int n_vocab = llama_vocab_n_tokens(vocab);

    std::vector<llama_token> toks = common_tokenize(ctx, params.prompt, false, true);
    if (st.from < 0) st.from += (int) toks.size();  // the last -DUMP_FROM positions of the prompt
    FILE * ft = fopen((st.dir + "/tokens.txt").c_str(), "w");
    FILE * fl = fopen((st.dir + "/logits.f32").c_str(), "wb");
    FILE * ff = fopen((st.dir + "/from.txt").c_str(), "w");
    fprintf(ff, "%d\n", st.from);
    fclose(ff);
    for (auto t : toks) fprintf(ft, "%d\n", t);
    fprintf(stderr, "prompt: %zu tokens\n", toks.size());

    // the prompt one token at a time, then greedy decoding
    const int n_gen = params.n_predict > 0 ? params.n_predict : 16;
    std::vector<llama_token> seq = toks;
    for (size_t i = 0; i < seq.size() && (int) i < (int) toks.size() + n_gen; i++) {
        st.pos = (int) i;
        common_batch b = common_batch_get_one(ctx, &seq[i], 1);
        if (llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, b.get())) { fprintf(stderr, "eval failed at %zu\n", i); return 1; }
        const float * lg = llama_get_logits_ith(ctx, -1);
        if ((int) i >= st.from) fwrite(lg, 4, n_vocab, fl);
        if (i + 1 == seq.size() && (int) seq.size() < (int) toks.size() + n_gen) {
            int best = 0;
            for (int v = 1; v < n_vocab; v++) if (lg[v] > lg[best]) best = v;
            seq.push_back(best);
            fprintf(ft, "%d\n", best);
            std::string piece = common_token_to_piece(ctx, best);
            fprintf(stderr, "%s", piece.c_str());
        }
    }
    fprintf(stderr, "\n");
    fclose(ft);
    fclose(fl);
    for (auto & kv : st.files) fclose(kv.second);
    llama_backend_free();
    return 0;
}
