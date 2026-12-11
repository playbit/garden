// q4: runs the llm cell's shaders (src/sys/llm/qwen4.wgsl), the forward pass of Qwen4-35B-A3B + G
//
//   q4 info                         the adapter's limits, features and subgroup matrix configs
//   q4 check MODEL.gguf DUMPDIR     feed DUMPDIR/tokens.txt one token at a time and compare the
//   logits
//                                   and each layer's residual with llama.cpp's (made by dump.cpp)
//   q4 gen MODEL.gguf N PROMPT      greedy-decode N tokens after the prompt's text, with timing
//   q4 serve MODEL.gguf             prompts on stdin, answers on stdout, for serve.py
//   q4 tok MODEL.gguf < TEXT        the text's tokens (tok.c), as llama-tokenize --ids prints them
//   q4 bwtest|mvtest|disptest MODEL.gguf   bandwidth, matrix-vector and dispatch measurements
//
// The GGUF stays mapped: the weights are packed into one GPU buffer per layer (and one for the
// embedding and head), and the n-gram table is read from the mapping, row by row, per token.
// Q4_UNSAFE=1 turns on Dawn's allow_unsafe_apis, which the prefill kernels on subgroup matrices
// (qwen4-sm.wgsl) need.
#include <dawn/webgpu.h>
#include <fcntl.h>
#include <math.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "tok.h"

static void die(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "q4: ");
    vfprintf(stderr, fmt, ap);
    fprintf(stderr, "\n");
    va_end(ap);
    exit(1);
}

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

// ---- the model's shape: checked against the file's metadata at load

enum {
    N_EMBD = 2048,
    HC = 4,
    HC_DIM = 8192,
    HC_LR = 256,
    N_LAYER = 40,
    N_VOCAB = 248320,
    SSM_K = 16,
    SSM_V = 32,
    SSM_D = 128,
    SSM_CONV = 8192,
    SSM_QKVZ = 12288,
    N_HEAD = 16,
    N_HEAD_KV = 2,
    HEAD_DIM = 256,
    N_EXPERT = 256,
    N_USED = 8,
    FF = 512,
    PLE_LAYER = 1,
    PLE_HEADS = 16,
    PLE_DIM = 128,
    PLE_NGRAM = 3,
};
static const float RMS_EPS = 1e-6f;
static const float ROPE_BASE = 1e7f;

// ggml types
enum {
    GT_F32 = 0,
    GT_F16 = 1,
    GT_Q5_0 = 6,
    GT_Q4_K = 12,
    GT_Q6_K = 14,
    GT_IQ4_NL = 20,
    GT_BF16 = 30
};
// the shader's weight types
enum { T_F32 = 0, T_F16 = 1, T_BF16 = 2, T_Q4K = 3, T_Q6K = 4 };

// ---- GGUF

typedef struct {
    char     name[96];
    uint32_t nd, type;
    uint64_t ne[4];
    uint64_t off; // from the start of the data
} Tensor;

typedef struct {
    const uint8_t* base;
    size_t         size;
    uint64_t       data;
    uint32_t       nt;
    Tensor*        t;
    // the metadata we read
    uint64_t        ple_mult[3], ple_off[PLE_HEADS], ple_vocab[PLE_HEADS];
    uint32_t        ple_eos;
    const uint8_t** vocab; // tokenizer.ggml.tokens: each a u64 length then bytes
    uint32_t        nvocab;
    const uint8_t*  ttypes; // tokenizer.ggml.token_type: nvocab i32
    const uint8_t** merges; // tokenizer.ggml.merges, as vocab
    uint32_t        nmerges;
    char            pre[32]; // tokenizer.ggml.pre
    uint32_t        u32s[64];
    char            u32names[64][64];
    int             nu32;
} Gguf;

typedef struct {
    const uint8_t *p, *end;
} Rd;
static uint64_t rd_u64(Rd* r) {
    uint64_t v;
    if (r->p + 8 > r->end)
        die("gguf: truncated");
    memcpy(&v, r->p, 8);
    r->p += 8;
    return v;
}
static uint32_t rd_u32(Rd* r) {
    uint32_t v;
    if (r->p + 4 > r->end)
        die("gguf: truncated");
    memcpy(&v, r->p, 4);
    r->p += 4;
    return v;
}
static void rd_str(Rd* r, char* out, size_t cap) {
    uint64_t n = rd_u64(r);
    if (r->p + n > r->end)
        die("gguf: truncated string");
    if (out) {
        size_t m = n < cap - 1 ? n : cap - 1;
        memcpy(out, r->p, m);
        out[m] = 0;
    }
    r->p += n;
}
static size_t gguf_scalar_size(uint32_t ty) {
    switch (ty) {
        case 0:
        case 1:
        case 7:  return 1;
        case 2:
        case 3:  return 2;
        case 4:
        case 5:
        case 6:  return 4;
        case 10:
        case 11:
        case 12: return 8;
        default: return 0;
    }
}

static uint64_t rd_scalar_u64(Rd* r, uint32_t ty) {
    size_t   n = gguf_scalar_size(ty);
    uint64_t v = 0;
    if (n == 0 || r->p + n > r->end)
        die("gguf: bad scalar type %u", ty);
    memcpy(&v, r->p, n);
    r->p += n;
    return v;
}

static void gguf_open(Gguf* g, const char* path) {
    memset(g, 0, sizeof *g);
    int fd = open(path, O_RDONLY);
    if (fd < 0)
        die("open %s", path);
    struct stat st;
    fstat(fd, &st);
    g->size = st.st_size;
    g->base = mmap(0, g->size, PROT_READ, MAP_SHARED, fd, 0);
    if (g->base == MAP_FAILED)
        die("mmap %s", path);
    close(fd);
    Rd r = { g->base, g->base + g->size };
    if (rd_u32(&r) != 0x46554747)
        die("%s: not a GGUF", path);
    if (rd_u32(&r) != 3)
        die("%s: GGUF version is not 3", path);
    g->nt = (uint32_t)rd_u64(&r);
    uint64_t nkv = rd_u64(&r);
    uint32_t align = 32;
    for (uint64_t i = 0; i < nkv; i++) {
        char key[128];
        rd_str(&r, key, sizeof key);
        uint32_t ty = rd_u32(&r);
        if (ty == 8) {
            rd_str(&r, !strcmp(key, "tokenizer.ggml.pre") ? g->pre : 0, sizeof g->pre);
            continue;
        }
        if (ty == 9) {
            uint32_t  et = rd_u32(&r);
            uint64_t  n = rd_u64(&r);
            uint64_t* dst = 0;
            size_t    cap = 0;
            if (!strcmp(key, "qwen4exp.ple.layer_multipliers")) {
                dst = g->ple_mult;
                cap = 3;
            }
            if (!strcmp(key, "qwen4exp.ple.head_offsets")) {
                dst = g->ple_off;
                cap = PLE_HEADS;
            }
            if (!strcmp(key, "qwen4exp.ple.head_vocab_sizes")) {
                dst = g->ple_vocab;
                cap = PLE_HEADS;
            }
            if (dst && n != cap)
                die("%s has %llu entries, want %zu", key, (unsigned long long)n, cap);
            const uint8_t** strs = 0;
            if (!strcmp(key, "tokenizer.ggml.tokens") && et == 8) {
                g->nvocab = (uint32_t)n;
                strs = g->vocab = malloc(n * sizeof *strs);
            }
            if (!strcmp(key, "tokenizer.ggml.merges") && et == 8) {
                g->nmerges = (uint32_t)n;
                strs = g->merges = malloc(n * sizeof *strs);
            }
            if (!strcmp(key, "tokenizer.ggml.token_type") && et == 5)
                g->ttypes = r.p;
            for (uint64_t j = 0; j < n; j++) {
                if (et == 8) {
                    if (strs)
                        strs[j] = r.p;
                    rd_str(&r, 0, 0);
                    continue;
                }
                if (et == 9)
                    die("gguf: nested array");
                uint64_t v = rd_scalar_u64(&r, et);
                if (dst)
                    dst[j] = v;
            }
            continue;
        }
        uint64_t v = rd_scalar_u64(&r, ty);
        if (!strcmp(key, "general.alignment"))
            align = (uint32_t)v;
        if (!strcmp(key, "qwen4exp.ple.eos_token_id"))
            g->ple_eos = (uint32_t)v;
        if ((ty == 4 || ty == 5) && g->nu32 < 64) {
            snprintf(g->u32names[g->nu32], 64, "%s", key);
            g->u32s[g->nu32++] = (uint32_t)v;
        }
    }
    g->t = calloc(g->nt, sizeof(Tensor));
    for (uint32_t i = 0; i < g->nt; i++) {
        Tensor* t = &g->t[i];
        rd_str(&r, t->name, sizeof t->name);
        t->nd = rd_u32(&r);
        if (t->nd > 4)
            die("tensor %s has %u dims", t->name, t->nd);
        for (int d = 0; d < 4; d++)
            t->ne[d] = 1;
        for (uint32_t d = 0; d < t->nd; d++)
            t->ne[d] = rd_u64(&r);
        t->type = rd_u32(&r);
        t->off = rd_u64(&r);
    }
    uint64_t pos = (uint64_t)(r.p - g->base);
    g->data = (pos + align - 1) / align * align;
}

static uint32_t gguf_u32(Gguf* g, const char* key) {
    for (int i = 0; i < g->nu32; i++)
        if (!strcmp(g->u32names[i], key))
            return g->u32s[i];
    die("metadata %s missing", key);
    return 0;
}

static Tensor* gguf_find(Gguf* g, const char* name) {
    for (uint32_t i = 0; i < g->nt; i++)
        if (!strcmp(g->t[i].name, name))
            return &g->t[i];
    return 0;
}

static uint64_t nelem(const Tensor* t) {
    return t->ne[0] * t->ne[1] * t->ne[2] * t->ne[3];
}

static uint64_t gg_bytes(const Tensor* t) {
    uint64_t n = nelem(t);
    switch (t->type) {
        case GT_F32:    return n * 4;
        case GT_F16:
        case GT_BF16:   return n * 2;
        case GT_Q4_K:   return n / 256 * 144;
        case GT_Q6_K:   return n / 256 * 210;
        case GT_Q5_0:   return n / 32 * 22;
        case GT_IQ4_NL: return n / 32 * 18;
        default: die("tensor %s: ggml type %u is not one this engine reads", t->name, t->type);
    }
    return 0;
}

// the bytes a tensor takes in a GPU buffer, and its shader type
static uint64_t gpu_bytes(const Tensor* t) {
    if (t->type == GT_Q6_K)
        return nelem(t) / 256 * 208 + ((nelem(t) / 256 * 2 + 3) & ~3ull);
    return (gg_bytes(t) + 3) & ~3ull;
}

static uint32_t shader_type(const Tensor* t) {
    switch (t->type) {
        case GT_F32:  return T_F32;
        case GT_F16:  return T_F16;
        case GT_BF16: return T_BF16;
        case GT_Q4_K: return T_Q4K;
        case GT_Q6_K: return T_Q6K;
        default:      die("tensor %s: type %u has no shader type", t->name, t->type);
    }
    return 0;
}

static void pack_tensor(Gguf* g, const Tensor* t, uint8_t* dst) {
    const uint8_t* src = g->base + g->data + t->off;
    if (g->data + t->off + gg_bytes(t) > g->size)
        die("tensor %s runs past the file", t->name);
    if (t->type == GT_Q6_K) {
        // ql, qh and scales as 208-byte blocks, then each block's f16 d in block order
        uint64_t nb = nelem(t) / 256;
        for (uint64_t b = 0; b < nb; b++) {
            memcpy(dst + b * 208, src + b * 210, 208);
            memcpy(dst + nb * 208 + b * 2, src + b * 210 + 208, 2);
        }
        return;
    }
    memcpy(dst, src, gg_bytes(t));
}

// ---- WebGPU

static WGPUInstance inst;
static WGPUAdapter  adapter;
static WGPUDevice   dev;
static WGPUQueue    queue;

static WGPUStringView sv(const char* s) {
    return (WGPUStringView){ s, s ? strlen(s) : 0 };
}

static void on_adapter(
    WGPURequestAdapterStatus st, WGPUAdapter a, WGPUStringView msg, void* u1, void* u2) {
    (void)u2;
    if (st != WGPURequestAdapterStatus_Success)
        die("adapter: %.*s", (int)msg.length, msg.data);
    *(WGPUAdapter*)u1 = a;
}

static void on_device(
    WGPURequestDeviceStatus st, WGPUDevice d, WGPUStringView msg, void* u1, void* u2) {
    (void)u2;
    if (st != WGPURequestDeviceStatus_Success)
        die("device: %.*s", (int)msg.length, msg.data);
    *(WGPUDevice*)u1 = d;
}

static void on_error(
    WGPUDevice const* d, WGPUErrorType ty, WGPUStringView msg, void* u1, void* u2) {
    (void)d;
    (void)u1;
    (void)u2;
    die("WebGPU error %d: %.*s", (int)ty, (int)msg.length, msg.data);
}

static void on_lost(
    WGPUDevice const* d, WGPUDeviceLostReason r, WGPUStringView msg, void* u1, void* u2) {
    (void)d;
    (void)u1;
    (void)u2;
    if (r != WGPUDeviceLostReason_Destroyed && r != WGPUDeviceLostReason_CallbackCancelled)
        die("device lost %d: %.*s", (int)r, (int)msg.length, msg.data);
}

static void gwait(WGPUFuture f) {
    WGPUFutureWaitInfo w = { f, 0 };
    WGPUWaitStatus     s = wgpuInstanceWaitAny(inst, 1, &w, UINT64_MAX);
    if (s != WGPUWaitStatus_Success)
        die("wait: %d", (int)s);
}

static WGPULimits alimits;
static bool       use_sm; // the device has subgroup matrices and q4 uses them

static const char* argv1;

static void gpu_init(bool print) {
    WGPUInstanceFeatureName ifeat = WGPUInstanceFeatureName_TimedWaitAny;
    WGPUInstanceDescriptor  id = { .requiredFeatureCount = 1, .requiredFeatures = &ifeat };
    // Q4_UNSAFE=1: Dawn's allow_unsafe_apis, which experimental features need
    const char*               unsafe_tog[] = { "allow_unsafe_apis" };
    WGPUDawnTogglesDescriptor togs = {
        .chain = { .sType = WGPUSType_DawnTogglesDescriptor },
        .enabledToggleCount = 1,
        .enabledToggles = unsafe_tog
    };
    if (getenv("Q4_UNSAFE"))
        id.nextInChain = &togs.chain;
    inst = wgpuCreateInstance(&id);
    WGPURequestAdapterOptions ao = {
        .featureLevel = WGPUFeatureLevel_Core,
        .powerPreference = WGPUPowerPreference_HighPerformance,
        .backendType = WGPUBackendType_Metal
    };
    if (getenv("Q4_UNSAFE"))
        ao.nextInChain = &togs.chain;
    gwait(wgpuInstanceRequestAdapter(
        inst,
        &ao,
        (WGPURequestAdapterCallbackInfo){
            .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_adapter, .userdata1 = &adapter }));
    wgpuAdapterGetLimits(adapter, &alimits);
    WGPUAdapterPropertiesSubgroupMatrixConfigs smc = {
        .chain = { .sType = WGPUSType_AdapterPropertiesSubgroupMatrixConfigs }
    };
    WGPUAdapterInfo info = { 0 };
    if (wgpuAdapterHasFeature(adapter, WGPUFeatureName_ChromiumExperimentalSubgroupMatrix))
        info.nextInChain = &smc.chain;
    wgpuAdapterGetInfo(adapter, &info);
    if (print) {
        for (size_t i = 0; i < smc.configCount; i++)
            printf(
                "subgroup matrix: component %u result %u, %ux%ux%u\n",
                (unsigned)smc.configs[i].componentType,
                (unsigned)smc.configs[i].resultComponentType,
                smc.configs[i].M,
                smc.configs[i].N,
                smc.configs[i].K);
        printf(
            "adapter: %.*s / %.*s, subgroups %u..%u\n",
            (int)info.device.length,
            info.device.data,
            (int)info.description.length,
            info.description.data,
            info.subgroupMinSize,
            info.subgroupMaxSize);
        printf(
            "maxBufferSize %llu, maxStorageBufferBindingSize %llu, maxStorageBuffersPerShaderStage "
            "%u\n",
            (unsigned long long)alimits.maxBufferSize,
            (unsigned long long)alimits.maxStorageBufferBindingSize,
            alimits.maxStorageBuffersPerShaderStage);
        printf(
            "maxComputeWorkgroupStorageSize %u, maxComputeInvocationsPerWorkgroup %u, "
            "maxComputeWorkgroupsPerDimension %u, maxImmediateSize %u\n",
            alimits.maxComputeWorkgroupStorageSize,
            alimits.maxComputeInvocationsPerWorkgroup,
            alimits.maxComputeWorkgroupsPerDimension,
            alimits.maxImmediateSize);
        WGPUSupportedFeatures f = { 0 };
        wgpuAdapterGetFeatures(adapter, &f);
        printf("features:");
        for (size_t i = 0; i < f.featureCount; i++)
            printf(" %#x", (unsigned)f.features[i]);
        printf("\n");
        wgpuSupportedFeaturesFreeMembers(f);
    }
    if (info.nextInChain)
        wgpuAdapterPropertiesSubgroupMatrixConfigsFreeMembers(smc);
    wgpuAdapterInfoFreeMembers(info);
    WGPULimits lim = alimits;
    lim.nextInChain = 0;
    WGPUFeatureName feats[3];
    size_t          nfeat = 0;
    feats[nfeat++] = WGPUFeatureName_Subgroups;
    // subgroup matrices (only with Q4_UNSAFE, the toggle Dawn wants for them) unless Q4_SM=0
    use_sm = wgpuAdapterHasFeature(adapter, WGPUFeatureName_ChromiumExperimentalSubgroupMatrix)
          && !(getenv("Q4_SM") && !strcmp(getenv("Q4_SM"), "0"));
    if (use_sm)
        feats[nfeat++] = WGPUFeatureName_ChromiumExperimentalSubgroupMatrix;
    if (getenv("Q4_PROF")
        || (argv1
            && (!strcmp(argv1, "bwtest") || !strcmp(argv1, "mvtest")
                || !strcmp(argv1, "disptest"))))
        feats[nfeat++] = WGPUFeatureName_TimestampQuery;
    WGPUDeviceDescriptor dd = {
        .requiredFeatureCount = nfeat,
        .requiredFeatures = feats,
        .requiredLimits = &lim,
        .deviceLostCallbackInfo = { .mode = WGPUCallbackMode_AllowSpontaneous,
                                    .callback = on_lost },
        .uncapturedErrorCallbackInfo = { .callback = on_error },
    };
    gwait(wgpuAdapterRequestDevice(
        adapter,
        &dd,
        (WGPURequestDeviceCallbackInfo){
            .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_device, .userdata1 = &dev }));
    queue = wgpuDeviceGetQueue(dev);
}

static WGPUBuffer buffer(const char* label, uint64_t size, WGPUBufferUsage usage, bool mapped) {
    WGPUBufferDescriptor d = {
        .label = sv(label), .usage = usage, .size = (size + 3) & ~3ull, .mappedAtCreation = mapped
    };
    WGPUBuffer b = wgpuDeviceCreateBuffer(dev, &d);
    if (!b)
        die("buffer %s of %llu bytes", label, (unsigned long long)size);
    return b;
}

static void on_map(WGPUMapAsyncStatus st, WGPUStringView msg, void* u1, void* u2) {
    (void)u1;
    (void)u2;
    if (st != WGPUMapAsyncStatus_Success)
        die("map: %.*s", (int)msg.length, msg.data);
}

static void on_done(WGPUQueueWorkDoneStatus st, WGPUStringView msg, void* u1, void* u2) {
    (void)msg;
    (void)u1;
    (void)u2;
    if (st != WGPUQueueWorkDoneStatus_Success)
        die("queue work done: %d", (int)st);
}

static void queue_wait(void) {
    gwait(wgpuQueueOnSubmittedWorkDone(
        queue,
        (WGPUQueueWorkDoneCallbackInfo){
            .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_done }));
}

// ---- the engine

// activation offsets in A, in floats
enum {
    MAX_CTX = 8192,
    A_RES = 0,
    A_XN = A_RES + HC_DIM,
    A_LOI = A_XN + HC_DIM,
    A_HP = A_LOI + 264, // hcdown's partial sums, 4 x 264
    A_HG = A_HP + 4 * 264,
    A_MIX = A_HG + HC_DIM,
    A_BLK = A_MIX + N_EMBD,
    A_QKVZ = A_BLK + N_EMBD,
    A_BA = A_QKVZ + SSM_QKVZ,
    A_CONV = A_BA + 64,
    A_BG = A_CONV + SSM_CONV,
    A_O = A_BG + 64,
    A_QF = A_O + 4096,
    A_KC = A_QF + 8192,
    A_VC = A_KC + 512,
    A_QR = A_VC + 512,
    A_IK = A_QR + 4096,
    A_IQ = A_IK + 128,
    A_RL = A_IQ + 512,
    A_EW = A_RL + N_EXPERT,
    A_GATE = A_EW + 8,
    A_UP = A_GATE + 4608,
    A_H = A_UP + 4608,
    A_EY = A_H + 4608,
    A_SY = A_EY + N_USED * N_EMBD,
    A_SGATE = A_SY + N_EMBD,
    A_PEMB = A_SGATE + 4,
    A_PKEY = A_PEMB + N_EMBD,
    A_PVAL = A_PKEY + HC_DIM,
    A_PQ = A_PVAL + N_EMBD,
    A_PGATED = A_PQ + HC_DIM,
    A_PN = A_PGATED + HC_DIM,
    A_LOGITS = A_PN + HC_DIM,
    A_ARGP = A_LOGITS + N_VOCAB, // argmax: the best (value, index) of 256 slices of the logits
    A_SC = A_ARGP + 512,
    A_ATTP = A_SC + N_HEAD * MAX_CTX, // decode attention's slices: 16 heads x 32 x 260
    A_SNAP = A_ATTP + N_HEAD * 32 * 260,
    // prefill: a chunk of up to TC tokens, [token][dim]
    TC = 1024,
    T_RES = A_SNAP + (N_LAYER + 1) * HC_DIM,
    T_XN = T_RES + TC * HC_DIM,
    T_LOI = T_XN + TC * HC_DIM,
    T_HG = T_LOI + TC * 260,
    T_MIX = T_HG + TC * HC_DIM,
    T_QKVZ = T_MIX + TC * N_EMBD,
    T_BA = T_QKVZ + TC * SSM_QKVZ,
    T_CONV = T_BA + TC * 64,
    T_BG = T_CONV + TC * SSM_CONV,
    T_O = T_BG + TC * 64,
    T_QF = T_O + TC * 4096,
    T_KC = T_QF + TC * 8192,
    T_VC = T_KC + TC * 512,
    T_IK = T_VC + TC * 512,
    T_IQ = T_IK + TC * 128,
    T_QR = T_IQ + TC * 512,
    T_RL = T_QR + TC * 4096,
    T_SG = T_RL + TC * N_EXPERT,
    T_EW = T_SG + TC,
    T_H = T_EW + TC * 8, // entries: 8t + slot, and TC * 8 + t for the shared expert
    T_Y = T_H + (TC * 8 + TC) * FF,
    T_SHGU = T_Y + (TC * 8 + TC) * N_EMBD, // the shared expert's gate and up, TC x FF each
    T_PEMB = T_SHGU + 2 * TC * FF,
    T_PKEY = T_PEMB + TC * N_EMBD,
    T_PVAL = T_PKEY + TC * HC_DIM,
    T_PQ = T_PVAL + TC * N_EMBD,
    T_PGATED = T_PQ + TC * HC_DIM,
    T_PN = T_PGATED + TC * HC_DIM,
    T_HP = T_PN + TC * HC_DIM, // the hc down gemm's partials: 16 of TC x 260
    T_S = T_HP
        + 16 * TC * 260, // dense attention on subgroup matrices: S and P, NS cells a (token, head)
    NS = 2112,
    A_SIZE = T_S + TC * N_HEAD * NS,
};
// the readback of A: everything before the chunk's activations
#define READ_A ((uint64_t)T_RES * 4)
// ints in I
// I: decode's words, then a prefill chunk's token ids at I_TOKS and its lists, as qwen4.wgsl lays
// them out: QSA's counts (TC) and picks (TC x 512), the experts (TC x 8), their offsets (512),
// their entries (TC x 8), the experts with entries (512)
enum {
    I_TOK = 0,
    I_POS = 1,
    I_NT = 2,
    I_EXP = 16,
    I_ARGMAX = 32,
    I_SELN = 40,
    I_SEL = 64,
    I_TOKS = 1024
};
// the token history, the id at each position, after the lists (qwen4.wgsl, I_HIST)
#define I_HIST (I_TOKS + TC + TC + TC * 512 + TC * 8 + 512 + TC * 8 + 512)
#define I_SIZE (I_HIST + MAX_CTX)
// states in S, in floats
enum {
    S_CONV = 0,                         // 30 layers x 2 copies x 8192 channels x 3
    S_DELTA = 0,                        // in its own buffer: 30 layers x 32 heads x 128 x 128
    S_PLE = S_CONV + 30 * SSM_CONV * 6, // 8192 channels x 9
    S_IDXRING = S_PLE + HC_DIM * 9,     // QSA: 10 layers x the last 4 raw indexer keys of 128
    S_POOL = S_IDXRING + 10 * 4 * 128,  // QSA: 10 layers x MAX_CTX/4 pooled keys of 128
    S_SIZE = S_POOL + 10 * (MAX_CTX / 4) * 128,
};

enum {
    OP_EMBED = 1,
    OP_MV,
    OP_MV_ID,
    OP_HCNORM,
    OP_HCMIX,
    OP_HCADD,
    OP_GDN_CONV,
    OP_GDN_NORM,
    OP_GDN_DELTA,
    OP_GDN_OUT,
    OP_ATT_PREP,
    OP_ATT,
    OP_TOPK,
    OP_SWIGLU,
    OP_MOE_SUM,
    OP_PLE_GATE,
    OP_PLE_CONV,
    OP_COPY,
    OP_ARGMAX,
    OP_IDX_KEY,
    OP_IDX_SEL,
};

typedef struct {
    uint32_t op, n, k, w, x, y, z, t, a, b, c, d;
    float    f0, f1;
    uint32_t e, g;
    uint32_t s[48]; // v2: up to 6 matrices, 8 words each
} Params;
_Static_assert(sizeof(Params) == 256, "a record is 256 bytes");

enum {
    PL_MAIN,
    PL_MVM,
    PL_HCDOWN,
    PL_HCUPMIX,
    PL_MVADD,
    PL_MOEGATE,
    PL_MOEDOWN,
    PL_GDN,
    PL_GEMM,
    PL_EMBED_T,
    PL_HCNORM_T,
    PL_HCMIX_T,
    PL_GDNCONV_T,
    PL_CONVSTATE_T,
    PL_GDNDELTA_T,
    PL_ATT_PREP_T,
    PL_IDX_KEY_T,
    PL_IDX_SEL_T,
    PL_ATT_T,
    PL_TOPK_T,
    PL_MOE_LIST,
    PL_MOE_SUM_T,
    PL_PLE_GATE_T,
    PL_PLE_CONV_T,
    PL_BW,
    PL_MOE_GATE_V,
    PL_MOE_DOWN_V,
    PL_PSUM_T,
    PL_ATT_S,
    PL_ATT_C,
    PL_MOE_GATE_N,
    PL_MOE_DOWN_N,
    PL_SWIGLU_T,
    PL_GEMV_T,
    PL_GEMM_SM,
    PL_MOE_GATE_SM,
    PL_MOE_DOWN_SM,
    PL_ATT_QK_SM,
    PL_ATT_SOFT_SM,
    PL_ATT_PV_SM,
    PL_ATT_GATE_SM,
    PL_PLE_T,
    PL_N
};
static const char* pl_names[PL_N] = {
    "main",        "mvm",         "hcdown",      "hcupmix",    "mvadd",       "moegate",
    "moedown",     "gdn",         "gemm",        "embed_t",    "hcnorm_t",    "hcmix_t",
    "gdnconv_t",   "convstate_t", "gdndelta_t",  "att_prep_t", "idx_key_t",   "idx_sel_t",
    "att_t",       "topk_t",      "moe_list",    "moe_sum_t",  "ple_gate_t",  "ple_conv_t",
    "bw",          "moe_gate_v",  "moe_down_v",  "psum_t",     "att_s",       "att_c",
    "moe_gate_n",  "moe_down_n",  "swiglu_t",    "gemv_t",     "gemm_sm",     "moe_gate_sm",
    "moe_down_sm", "att_qk_sm",   "att_soft_sm", "att_pv_sm",  "att_gate_sm", "ple_t"
};
// the entry points of qwen4-sm.wgsl, on subgroup matrices: built when the device has them
static bool pl_sm(int i) {
    return i >= PL_GEMM_SM && i <= PL_ATT_GATE_SM;
}
// a chunk op's grid: fixed, or the chunk's token count T, or its tiles of 64 or 8 tokens, or the
// tiles of 64 cells its last token attends to
enum { G_FIX, G_T, G_T64, G_T128, G_T8, G_C64 };
// a chunk op that runs only while attention is dense (every position at most 2050), or only after
enum { W_ALWAYS, W_DENSE, W_SPARSE };

typedef struct {
    Params   p;
    char     label[48];
    int      pl;       // the pipeline: the entry point
    int      gxm, gym; // prefill: how the grid follows the chunk's size
    uint32_t gz;       // the grid's z, 1 when 0
    int      wsel;     // the bind group: layer 0..39, or N_LAYER for the embedding and head
    uint32_t gx, gy;
    int  layer, snap; // snap: after this op, the residual of layer `layer` is copied out (debug)
    int  when;        // W_*
    bool big; // runs only for chunks of more than p.t tokens (no expert of a smaller one has more
              // entries)
} Op;

typedef struct {
    char     name[64];
    uint64_t off;  // bytes in the layer's buffer
    uint64_t doff; // Q6_K: the bytes of its d array
    uint32_t type;
} Packed;

typedef struct {
    Packed     p[64];
    int        n;
    uint64_t   size;
    WGPUBuffer buf;
} WBuf;

static Gguf G;
static WBuf wb[N_LAYER + 1];
// the n-gram table on the GPU: per_layer_token_embd's IQ4_NL rows of 128 in four buffers of four
// heads each, which the PLE ops bind as W (qwen4.wgsl, ple_t), in bind groups WSEL_PLE + group
enum { PLE_GROUPS = 4, WSEL_PLE = N_LAYER + 1, NBG = N_LAYER + 1 + PLE_GROUPS };
static WGPUBuffer ple_buf[PLE_GROUPS];
static uint64_t   ple_size[PLE_GROUPS];
static Op         ops[4096];
static int        nops;
static int        ndec; // the decode ops come first in ops; the prefill chunk's follow
static int        emb_argmax,
    dec_split; // the decode loop: its embedding op, and its first op after layer 0
static WGPUBuffer          bA, bI, bS, bKV, bP, bRead, bD;
static const uint64_t      D_BYTES = (uint64_t)30 * SSM_V * SSM_D * SSM_D * 4;
static WGPUBindGroup       bg[NBG];
static WGPUComputePipeline pipelines[PL_N];
static bool                recurrent[N_LAYER];
static int                 fa_index[N_LAYER];

static Packed* wfind(int l, const char* name) {
    for (int i = 0; i < wb[l].n; i++)
        if (!strcmp(wb[l].p[i].name, name))
            return &wb[l].p[i];
    die("layer %d has no %s", l, name);
    return 0;
}

// word offset and shader type of a packed tensor
static uint32_t W(int l, const char* name) {
    return (uint32_t)(wfind(l, name)->off / 4);
}
static uint32_t WT(int l, const char* name) {
    return wfind(l, name)->type;
}
static uint32_t WD(int l, const char* name) {
    return (uint32_t)(wfind(l, name)->doff / 4);
}

static void wadd(int l, const char* gname, const char* short_name) {
    Tensor* t = gguf_find(&G, gname);
    if (!t)
        die("the model has no %s", gname);
    WBuf* w = &wb[l];
    if (w->n == 64)
        die("too many tensors in layer %d", l);
    Packed* p = &w->p[w->n++];
    snprintf(p->name, sizeof p->name, "%s", short_name);
    p->off = w->size;
    p->doff = t->type == GT_Q6_K ? w->size + nelem(t) / 256 * 208 : 0;
    p->type = t->type;
    w->size += (gpu_bytes(t) + 255) & ~255ull;
}

static void wfill(int l) {
    WBuf* w = &wb[l];
    char  lab[32];
    snprintf(lab, sizeof lab, "weights %d", l);
    w->size = (w->size + 15) & ~15ull;
    w->buf = buffer(lab, w->size, WGPUBufferUsage_Storage, true);
    uint8_t* m = wgpuBufferGetMappedRange(w->buf, 0, w->size);
    if (!m)
        die("map of %s", lab);
    for (int i = 0; i < w->n; i++) {
        char gname[128];
        if (l == N_LAYER)
            snprintf(gname, sizeof gname, "%s", w->p[i].name);
        else
            snprintf(gname, sizeof gname, "blk.%d.%s", l, w->p[i].name);
        Tensor* t = gguf_find(&G, gname);
        pack_tensor(&G, t, m + w->p[i].off);
        w->p[i].type = shader_type(t);
    }
    wgpuBufferUnmap(w->buf);
}

static void layer_tensors(int l) {
    char g[128];
#define ADD(n)                                    \
    do {                                          \
        snprintf(g, sizeof g, "blk.%d.%s", l, n); \
        wadd(l, g, n);                            \
    } while (0)
    ADD("hc_attn_norm.weight");
    ADD("hc_attn_down_inject.weight");
    ADD("hc_attn_up.weight");
    ADD("hc_ffn_norm.weight");
    ADD("hc_ffn_down_inject.weight");
    ADD("hc_ffn_up.weight");
    if (recurrent[l]) {
        ADD("attn_qkv_gate.weight");
        ADD("ssm_beta_alpha.weight");
        ADD("ssm_conv1d.weight");
        ADD("ssm_dt.bias");
        ADD("ssm_a");
        ADD("ssm_norm.weight");
        ADD("ssm_out.weight");
    } else {
        ADD("attn_q.weight");
        ADD("attn_k.weight");
        ADD("attn_v.weight");
        ADD("attn_q_norm.weight");
        ADD("attn_k_norm.weight"); // after attn_q_norm, 256 floats on
        ADD("attn_output.weight");
        ADD("indexer.k_proj.weight");
        ADD("indexer.q_proj.weight");
        ADD("indexer.k_norm.weight");
        ADD("indexer.q_norm.weight");
    }
    if (l == PLE_LAYER) {
        ADD("ple_key.weight");
        ADD("ple_value.weight");
        ADD("ple_norm_key.weight");
        ADD("ple_norm_query.weight");
        ADD("ple_norm_conv.weight");
        ADD("ple_conv1d.weight");
    }
    ADD("ffn_gate_inp.weight");
    ADD("ffn_gate_exps.weight");
    ADD("ffn_up_exps.weight");
    ADD("ffn_down_exps.weight");
    ADD("ffn_gate_inp_shexp.weight");
    ADD("ffn_gate_shexp.weight");
    ADD("ffn_up_shexp.weight");
    ADD("ffn_down_shexp.weight");
#undef ADD
}

static void check_adjacent(int l, const char* a, const char* b, uint64_t bytes) {
    if (wfind(l, b)->off != wfind(l, a)->off + bytes)
        die("layer %d: %s does not follow %s", l, b, a);
}

static void load_model(const char* path) {
    gguf_open(&G, path);
    struct {
        const char* k;
        uint32_t    v;
    } want[] = {
        { "qwen4exp.embedding_length", N_EMBD },
        { "qwen4exp.block_count", N_LAYER + 1 },
        { "qwen4exp.hyper_connection.count", HC },
        { "qwen4exp.hyper_connection.low_rank", HC_LR },
        { "qwen4exp.attention.head_count", N_HEAD },
        { "qwen4exp.attention.head_count_kv", N_HEAD_KV },
        { "qwen4exp.attention.key_length", HEAD_DIM },
        { "qwen4exp.rope.dimension_count", 64 },
        { "qwen4exp.expert_count", N_EXPERT },
        { "qwen4exp.expert_used_count", N_USED },
        { "qwen4exp.expert_feed_forward_length", FF },
        { "qwen4exp.ssm.state_size", SSM_D },
        { "qwen4exp.ssm.group_count", SSM_K },
        { "qwen4exp.ssm.time_step_rank", SSM_V },
        { "qwen4exp.ssm.conv_kernel", 4 },
        { "qwen4exp.ple.conv_kernel", 4 },
        { "qwen4exp.ple.ngram_size", PLE_NGRAM },
        { "qwen4exp.ple.heads_per_ngram", 8 },
        { "qwen4exp.full_attention_interval", 4 },
    };
    for (size_t i = 0; i < sizeof want / sizeof want[0]; i++) {
        uint32_t v = gguf_u32(&G, want[i].k);
        if (v != want[i].v)
            die("%s is %u, this engine is for %u", want[i].k, v, want[i].v);
    }
    int nfa = 0;
    for (int l = 0; l < N_LAYER; l++) {
        recurrent[l] = (l + 1) % 4 != 0;
        fa_index[l] = recurrent[l] ? -1 : nfa++;
    }
    for (int l = 0; l < N_LAYER; l++) {
        layer_tensors(l);
        if (!recurrent[l])
            check_adjacent(l, "attn_q_norm.weight", "attn_k_norm.weight", 1024);
    }
    wadd(N_LAYER, "token_embd.weight", "token_embd.weight");
    wadd(N_LAYER, "output.weight", "output.weight");
    wadd(N_LAYER, "output_hc_norm.weight", "output_hc_norm.weight");
    wadd(N_LAYER, "output_hc_down.weight", "output_hc_down.weight");
    wadd(N_LAYER, "output_hc_up.weight", "output_hc_up.weight");
    Tensor* ple = gguf_find(&G, "per_layer_token_embd.weight");
    if (!ple || ple->type != GT_IQ4_NL || ple->ne[0] != PLE_DIM)
        die("per_layer_token_embd must be IQ4_NL rows of %d", PLE_DIM);
    // each head's rows after the one before's, the last's within the table (which has rows after
    // them), and fewer than 2^24 of them, the remainder ple_t takes a byte at a time
    for (int h = 0; h < PLE_HEADS; h++) {
        uint64_t end = G.ple_off[h] + G.ple_vocab[h];
        if (G.ple_vocab[h] >= 1u << 24
            || (h + 1 < PLE_HEADS ? end != G.ple_off[h + 1] : end > ple->ne[1]))
            die("PLE head %d's rows are not as ple_t reads them", h);
    }
    uint64_t total = 0, most = 0;
    for (int l = 0; l <= N_LAYER; l++) {
        total += wb[l].size;
        if (wb[l].size > most)
            most = wb[l].size;
    }
    fprintf(
        stderr,
        "weights on the GPU: %.2f GiB, the largest buffer %.1f MiB\n",
        total / 1073741824.0,
        most / 1048576.0);
    if (most > alimits.maxStorageBufferBindingSize)
        die("a layer needs %llu bytes bound, the adapter binds %llu",
            (unsigned long long)most,
            (unsigned long long)alimits.maxStorageBufferBindingSize);
    double t0 = now();
    for (int l = 0; l <= N_LAYER; l++) {
        wfill(l);
        if (l % 8 == 7)
            queue_wait();
    }
    // the n-gram table: heads 4g to 4g + 3, from the first's row
    const uint64_t rb = PLE_DIM / 32 * 18;
    for (int g = 0; g < PLE_GROUPS; g++) {
        uint64_t first = G.ple_off[4 * g], end = G.ple_off[4 * g + 3] + G.ple_vocab[4 * g + 3];
        ple_size[g] = ((end - first) * rb + 15) & ~15ull;
        if (ple_size[g] > alimits.maxStorageBufferBindingSize)
            die("PLE group %d needs %llu bytes bound", g, (unsigned long long)ple_size[g]);
        ple_buf[g] = buffer("ple", ple_size[g], WGPUBufferUsage_Storage, true);
        uint8_t* m = wgpuBufferGetMappedRange(ple_buf[g], 0, ple_size[g]);
        if (!m)
            die("map of the PLE table");
        memcpy(m, G.base + G.data + ple->off + first * rb, (end - first) * rb);
        wgpuBufferUnmap(ple_buf[g]);
        queue_wait();
    }
    queue_wait();
    fprintf(stderr, "uploaded in %.1f s\n", now() - t0);
}

static Op* op(int wsel, uint32_t code, uint32_t gx, uint32_t gy) {
    if (nops == (int)(sizeof ops / sizeof ops[0]))
        die("too many ops");
    Op* o = &ops[nops++];
    memset(o, 0, sizeof *o);
    o->p.op = code;
    o->wsel = wsel;
    o->gx = gx;
    o->gy = gy ? gy : 1;
    o->layer = -1;
    return o;
}

static void
mv(int         l,
   const char* wname,
   uint32_t    k,
   uint32_t    n,
   uint32_t    x,
   uint32_t    y,
   float       scale,
   uint32_t    silu_rows) {
    Op* o = op(l, OP_MV, (n + 7) / 8, 1);
    snprintf(o->label, sizeof o->label, "mv %s", wname);
    o->p.w = W(l, wname);
    o->p.t = WT(l, wname);
    o->p.d = WD(l, wname);
    o->p.n = n;
    o->p.k = k;
    o->p.x = x;
    o->p.y = y;
    o->p.f0 = scale;
    o->p.a = silu_rows;
}

static void mv_id(
    int l, const char* wname, uint32_t k, uint32_t n, uint32_t x, uint32_t y, bool per_expert_x) {
    Op* o = op(l, OP_MV_ID, (n + 7) / 8, N_USED);
    snprintf(o->label, sizeof o->label, "mv_id %s", wname);
    o->p.w = W(l, wname);
    o->p.t = WT(l, wname);
    o->p.d = WD(l, wname);
    o->p.n = n;
    o->p.k = k;
    o->p.x = x;
    o->p.y = y;
    o->p.f0 = 1;
    o->p.c = I_EXP;
    o->p.b = per_expert_x;
}

static void hcnorm(int l, const char* wname, uint32_t x, uint32_t y) {
    Op* o = op(l, OP_HCNORM, HC, 1);
    o->p.w = W(l, wname);
    o->p.n = N_EMBD;
    o->p.k = HC;
    o->p.x = x;
    o->p.y = y;
    o->p.f0 = RMS_EPS;
}

static void hcmix(int l) {
    Op* o = op(l, OP_HCMIX, N_EMBD / 256, 1);
    o->p.n = N_EMBD;
    o->p.k = HC;
    o->p.x = A_XN;
    o->p.z = A_HG;
    o->p.y = A_MIX;
    o->p.f0 = 1.0f / HC;
}

static void hcadd(int l) {
    Op* o = op(l, OP_HCADD, HC_DIM / 256, 1);
    o->p.n = N_EMBD;
    o->p.k = HC;
    o->p.x = A_BLK;
    o->p.z = A_LOI + HC_LR;
    o->p.y = A_RES;
}

// the greedy token: the argmax of the logits in two dispatches, 256 slices then their bests
static void argmax_ops(void) {
    Op* o = op(N_LAYER, OP_ARGMAX, 256, 1);
    o->p.n = N_VOCAB;
    o->p.x = A_LOGITS;
    o->p.k = (N_VOCAB + 255) / 256;
    o->p.a = A_ARGP;
    o->p.d = 1;
    o = op(N_LAYER, OP_ARGMAX, 1, 1);
    o->p.n = 256;
    o->p.x = A_ARGP;
    o->p.c = I_ARGMAX;
    o->p.d = 2;
}

// the n-gram rows of the step's token, or of the chunk's tokens, into y: a dispatch for each
// group of four heads, its table bound as W (qwen4.wgsl, ple_t)
static void ple_ops(bool chunk, uint32_t y) {
    for (int g = 0; g < PLE_GROUPS; g++) {
        Op* o = op(WSEL_PLE + g, 0, 1, 1);
        o->pl = PL_PLE_T;
        snprintf(o->label, sizeof o->label, "%s", chunk ? "ple_t" : "ple");
        o->gxm = chunk ? G_T : G_FIX;
        o->p.b = chunk ? 0 : 1;
        o->p.c = y;
        o->p.d = (uint32_t)g;
        o->p.e = G.ple_eos;
        o->p.g = I_ARGMAX;
        for (int j = 0; j < 3; j++) {
            o->p.s[2 * j] = (uint32_t)G.ple_mult[j];
            o->p.s[2 * j + 1] = (uint32_t)(G.ple_mult[j] >> 32);
        }
        for (int h = 0; h < PLE_HEADS; h++) {
            o->p.s[6 + h] = (uint32_t)G.ple_vocab[h];
            o->p.s[22 + h] = (uint32_t)G.ple_off[h];
        }
    }
}

static void build_ops(bool snaps) {
    nops = 0;
    Op* o = op(N_LAYER, OP_EMBED, N_EMBD / 256, 1);
    o->p.w = W(N_LAYER, "token_embd.weight");
    o->p.n = N_EMBD;
    o->p.y = A_RES;
    ple_ops(false, A_PEMB);
    int ri = 0;
    for (int l = 0; l < N_LAYER; l++) {
        if (l == PLE_LAYER) {
            mv(l, "ple_key.weight", N_EMBD, HC_DIM, A_PEMB, A_PKEY, 1, 0);
            mv(l, "ple_value.weight", N_EMBD, N_EMBD, A_PEMB, A_PVAL, 1, 0);
            hcnorm(l, "ple_norm_key.weight", A_PKEY, A_PKEY);
            hcnorm(l, "ple_norm_query.weight", A_RES, A_PQ);
            o = op(l, OP_PLE_GATE, HC, 1);
            o->p.n = N_EMBD;
            o->p.x = A_PKEY;
            o->p.z = A_PQ;
            o->p.a = A_PVAL;
            o->p.y = A_PGATED;
            hcnorm(l, "ple_norm_conv.weight", A_PGATED, A_PN);
            o = op(l, OP_PLE_CONV, HC_DIM / 256, 1);
            o->p.n = HC_DIM;
            o->p.x = A_PN;
            o->p.z = A_PGATED;
            o->p.y = A_RES;
            o->p.w = W(l, "ple_conv1d.weight");
            o->p.a = S_PLE;
        }
        hcnorm(l, "hc_attn_norm.weight", A_RES, A_XN);
        mv(l, "hc_attn_down_inject.weight", HC_DIM, HC_LR + HC, A_XN, A_LOI, 1.0f / HC, HC_LR);
        mv(l, "hc_attn_up.weight", HC_LR, HC_DIM, A_LOI, A_HG, 1, 0);
        hcmix(l);
        if (recurrent[l]) {
            mv(l, "attn_qkv_gate.weight", N_EMBD, SSM_QKVZ, A_MIX, A_QKVZ, 1, 0);
            mv(l, "ssm_beta_alpha.weight", N_EMBD, 2 * SSM_V, A_MIX, A_BA, 1, 0);
            o = op(l, OP_GDN_CONV, SSM_CONV / 256, 1);
            o->p.n = SSM_CONV;
            o->p.x = A_QKVZ;
            o->p.y = A_CONV;
            o->p.w = W(l, "ssm_conv1d.weight");
            o->p.a = S_CONV + ri * SSM_CONV * 6;
            o = op(l, OP_GDN_NORM, 33, 1);
            o->p.x = A_CONV;
            o->p.z = A_BA;
            o->p.y = A_BG;
            o->p.w = W(l, "ssm_dt.bias");
            o->p.b = W(l, "ssm_a");
            o->p.f0 = RMS_EPS;
            o = op(l, OP_GDN_DELTA, SSM_V, 1);
            o->p.x = A_CONV;
            o->p.z = A_BG;
            o->p.y = A_O;
            o->p.a = S_DELTA + ri * SSM_V * SSM_D * SSM_D;
            o->p.f0 = 1.0f / sqrtf(SSM_D);
            o = op(l, OP_GDN_OUT, SSM_V, 1);
            o->p.x = A_O;
            o->p.z = A_QKVZ + SSM_CONV;
            o->p.y = A_O;
            o->p.w = W(l, "ssm_norm.weight");
            o->p.f0 = RMS_EPS;
            mv(l, "ssm_out.weight", SSM_V * SSM_D, N_EMBD, A_O, A_BLK, 1, 0);
            ri++;
        } else {
            mv(l, "attn_q.weight", N_EMBD, 2 * N_HEAD * HEAD_DIM, A_MIX, A_QF, 1, 0);
            mv(l, "attn_k.weight", N_EMBD, N_HEAD_KV * HEAD_DIM, A_MIX, A_KC, 1, 0);
            mv(l, "attn_v.weight", N_EMBD, N_HEAD_KV * HEAD_DIM, A_MIX, A_VC, 1, 0);
            mv(l, "indexer.k_proj.weight", N_EMBD, 128, A_MIX, A_IK, 1, 0);
            mv(l, "indexer.q_proj.weight", N_EMBD, 512, A_MIX, A_IQ, 1, 0);
            o = op(l, OP_IDX_KEY, 1, 1);
            o->p.x = A_IK;
            o->p.w = W(l, "indexer.k_norm.weight");
            o->p.a = S_IDXRING + fa_index[l] * 512;
            o->p.b = S_POOL + fa_index[l] * (MAX_CTX / 4) * 128;
            o->p.f0 = RMS_EPS;
            o->p.f1 = ROPE_BASE;
            o = op(l, OP_IDX_SEL, 1, 1);
            o->p.x = A_IQ;
            o->p.w = W(l, "indexer.q_norm.weight");
            o->p.b = S_POOL + fa_index[l] * (MAX_CTX / 4) * 128;
            o->p.f0 = RMS_EPS;
            o->p.f1 = ROPE_BASE;
            o = op(l, OP_ATT_PREP, 20, 1);
            o->p.x = A_QF;
            o->p.z = A_KC;
            o->p.y = A_QR;
            o->p.w = W(l, "attn_q_norm.weight");
            o->p.a = fa_index[l];
            o->p.b = MAX_CTX;
            o->p.f0 = RMS_EPS;
            o->p.f1 = ROPE_BASE;
            o = op(l, OP_ATT, N_HEAD, 1);
            o->p.x = A_QF;
            o->p.z = A_QR;
            o->p.y = A_O;
            o->p.a = fa_index[l];
            o->p.b = MAX_CTX;
            o->p.c = A_SC;
            o->p.f0 = 1.0f / sqrtf(HEAD_DIM);
            mv(l, "attn_output.weight", N_HEAD * HEAD_DIM, N_EMBD, A_O, A_BLK, 1, 0);
        }
        hcadd(l);
        hcnorm(l, "hc_ffn_norm.weight", A_RES, A_XN);
        mv(l, "hc_ffn_down_inject.weight", HC_DIM, HC_LR + HC, A_XN, A_LOI, 1.0f / HC, HC_LR);
        mv(l, "hc_ffn_up.weight", HC_LR, HC_DIM, A_LOI, A_HG, 1, 0);
        hcmix(l);
        mv(l, "ffn_gate_inp.weight", N_EMBD, N_EXPERT, A_MIX, A_RL, 1, 0);
        o = op(l, OP_TOPK, 1, 1);
        o->p.n = N_EXPERT;
        o->p.k = N_USED;
        o->p.x = A_RL;
        o->p.y = A_EW;
        o->p.c = I_EXP;
        mv_id(l, "ffn_gate_exps.weight", N_EMBD, FF, A_MIX, A_GATE, false);
        mv_id(l, "ffn_up_exps.weight", N_EMBD, FF, A_MIX, A_UP, false);
        mv(l, "ffn_gate_shexp.weight", N_EMBD, FF, A_MIX, A_GATE + N_USED * FF, 1, 0);
        mv(l, "ffn_up_shexp.weight", N_EMBD, FF, A_MIX, A_UP + N_USED * FF, 1, 0);
        mv(l, "ffn_gate_inp_shexp.weight", N_EMBD, 1, A_MIX, A_SGATE, 1, 0);
        o = op(l, OP_SWIGLU, (N_USED + 1) * FF / 256, 1);
        o->p.n = (N_USED + 1) * FF;
        o->p.x = A_GATE;
        o->p.z = A_UP;
        o->p.y = A_H;
        mv_id(l, "ffn_down_exps.weight", FF, N_EMBD, A_H, A_EY, true);
        mv(l, "ffn_down_shexp.weight", FF, N_EMBD, A_H + N_USED * FF, A_SY, 1, 0);
        o = op(l, OP_MOE_SUM, N_EMBD / 256, 1);
        o->p.n = N_EMBD;
        o->p.k = N_USED;
        o->p.x = A_EY;
        o->p.a = A_EW;
        o->p.b = A_SGATE;
        o->p.z = A_SY;
        o->p.y = A_BLK;
        hcadd(l);
        if (snaps) {
            o = op(l, OP_COPY, HC_DIM / 256, 1);
            o->p.n = HC_DIM;
            o->p.x = A_RES;
            o->p.y = A_SNAP + l * HC_DIM;
        }
    }
    const int H = N_LAYER;
    hcnorm(H, "output_hc_norm.weight", A_RES, A_XN);
    mv(H, "output_hc_down.weight", HC_DIM, HC_LR, A_XN, A_LOI, 1.0f / HC, HC_LR);
    mv(H, "output_hc_up.weight", HC_LR, HC_DIM, A_LOI, A_HG, 1, 0);
    hcmix(H);
    if (snaps) {
        o = op(H, OP_COPY, N_EMBD / 256, 1);
        o->p.n = N_EMBD;
        o->p.x = A_MIX;
        o->p.y = A_SNAP + N_LAYER * HC_DIM;
    }
    mv(H, "output.weight", N_EMBD, N_VOCAB, A_MIX, A_LOGITS, 1, 0);
    argmax_ops();
}

// ---- v2 records: matrices as segments

static uint32_t lanes(uint32_t t, uint32_t k) {
    // lanes a 256-weight block: 4 for Q4_K and Q6_K (64 weights each)
    uint32_t L = (t == T_Q4K || t == T_Q6K) ? k / 256 * 4 : t == T_BF16 ? k / 8 : k / 4;
    return L > 32 ? 32 : L;
}

static uint32_t seg_wgs_nr(uint32_t rows, uint32_t L, uint32_t nr) {
    uint32_t rpw = 8 * (32 / L) * nr;
    return (rows + rpw - 1) / rpw;
}

static uint32_t seg_wgs(uint32_t rows, uint32_t L) {
    return seg_wgs_nr(rows, L, 1);
}

// the most workgroups an mvm dispatch has (Q4_WGS); each takes tiles in turn
static uint32_t mv_wgs(void) {
    return getenv("Q4_WGS") ? (uint32_t)atoi(getenv("Q4_WGS")) : 1u << 30;
}

// rows a subgroup does one after another in mvm and mvadd (Q4_NR, default 2)
static uint32_t mv_nr(void) {
    return getenv("Q4_NR") ? (uint32_t)atoi(getenv("Q4_NR")) : 2;
}

// matrix i of a v2 record: tensor `name` of layer l with `rows` rows of k columns, output y
static uint32_t seg(
    Op* o, int i, int l, const char* name, uint32_t rows, uint32_t k, uint32_t y, uint32_t wg0) {
    uint32_t* s = o->p.s + 8 * i;
    uint32_t  t = WT(l, name);
    s[0] = W(l, name);
    s[1] = t;
    s[2] = WD(l, name);
    s[3] = rows;
    s[4] = y;
    s[5] = wg0;
    s[6] = lanes(t, k);
    s[7] = 1;
    return seg_wgs(rows, s[6]);
}

// as seg, with nr rows a subgroup one after another
static uint32_t seg_nr(
    Op*         o,
    int         i,
    int         l,
    const char* name,
    uint32_t    rows,
    uint32_t    k,
    uint32_t    y,
    uint32_t    wg0,
    uint32_t    nr) {
    seg(o, i, l, name, rows, k, y, wg0);
    o->p.s[8 * i + 7] = nr;
    return seg_wgs_nr(rows, o->p.s[8 * i + 6], nr);
}

static Op* op2(int l, int pl, const char* label) {
    Op* o = op(l, 0, 0, 1);
    o->pl = pl;
    snprintf(o->label, sizeof o->label, "%s", label);
    return o;
}

static void mvm2(
    int             l,
    uint32_t        k,
    uint32_t        x,
    int             n,
    const char**    names,
    const uint32_t* rows,
    const uint32_t* ys,
    const char*     label) {
    Op* o = op2(l, PL_MVM, label);
    o->p.k = k;
    o->p.x = x;
    o->p.g = (uint32_t)n;
    uint32_t wg = 0;
    for (int i = 0; i < n; i++)
        wg += seg_nr(o, i, l, names[i], rows[i], k, ys[i], wg, mv_nr());
    o->p.n = wg;
    o->gx = wg < mv_wgs() ? wg : mv_wgs();
}

// the two halves of a hyper-connection mixer: residual -> XN and partial sums in HP, then LOI
// (lo, inject) and MIX
static void hcmix2(
    int l, const char* norm, const char* down, uint32_t rows, const char* up, const char* label) {
    char lab[48];
    snprintf(lab, sizeof lab, "hcdown %s", label);
    Op* o = op2(l, PL_HCDOWN, lab);
    seg(o, 0, l, down, rows, HC_DIM, 0, 0);
    if (o->p.s[6] != 32)
        die("hcdown wants 32 lanes a row");
    // rows a subgroup does in turn (Q4_HDR, default 4: 9 workgroups a stream)
    uint32_t hr = getenv("Q4_HDR") ? (uint32_t)atoi(getenv("Q4_HDR")) : 4;
    o->p.k = hr;
    o->gx = (rows + 8 * hr - 1) / (8 * hr);
    o->gy = HC;
    o->p.x = A_RES;
    o->p.z = W(l, norm);
    o->p.d = A_XN;
    o->p.c = A_HP;
    o->p.f0 = RMS_EPS;
    o->p.f1 = 1.0f / HC;
    snprintf(lab, sizeof lab, "hcupmix %s", label);
    o = op2(l, PL_HCUPMIX, lab);
    seg(o, 0, l, up, HC_DIM, HC_LR, 0, 0);
    uint32_t per = getenv("Q4_UPR") ? (uint32_t)atoi(getenv("Q4_UPR")) : 2;
    o->p.k = per;
    o->gx = N_EMBD / (16 * per);
    o->p.x = A_LOI;
    o->p.c = A_HP;
    o->p.a = HC_LR;
    o->p.b = rows;
    o->p.z = A_XN;
    o->p.y = A_MIX;
    o->p.f0 = 1.0f / HC;
}

static void mvadd2(int l, const char* name, uint32_t k, uint32_t x, const char* label) {
    Op* o = op2(l, PL_MVADD, label);
    o->gx = seg_nr(o, 0, l, name, N_EMBD, k, 0, 0, mv_nr());
    o->p.k = k;
    o->p.x = x;
    o->p.d = A_RES;
    o->p.z = A_LOI + HC_LR;
}

static void build_ops(bool snaps);

static void build_ops_v2(bool snaps) {
    nops = 0;
    Op* o = op(N_LAYER, OP_EMBED, N_EMBD / 256, 1);
    o->p.w = W(N_LAYER, "token_embd.weight");
    o->p.n = N_EMBD;
    o->p.y = A_RES;
    ple_ops(false, A_PEMB);
    int ri = 0;
    for (int l = 0; l < N_LAYER; l++) {
        if (l == PLE_LAYER) {
            const char* nm[] = { "ple_key.weight", "ple_value.weight" };
            uint32_t    rows[] = { HC_DIM, N_EMBD }, ys[] = { A_PKEY, A_PVAL };
            mvm2(l, N_EMBD, A_PEMB, 2, nm, rows, ys, "mvm ple");
            hcnorm(l, "ple_norm_key.weight", A_PKEY, A_PKEY);
            hcnorm(l, "ple_norm_query.weight", A_RES, A_PQ);
            o = op(l, OP_PLE_GATE, HC, 1);
            o->p.n = N_EMBD;
            o->p.x = A_PKEY;
            o->p.z = A_PQ;
            o->p.a = A_PVAL;
            o->p.y = A_PGATED;
            hcnorm(l, "ple_norm_conv.weight", A_PGATED, A_PN);
            o = op(l, OP_PLE_CONV, HC_DIM / 256, 1);
            o->p.n = HC_DIM;
            o->p.x = A_PN;
            o->p.z = A_PGATED;
            o->p.y = A_RES;
            o->p.w = W(l, "ple_conv1d.weight");
            o->p.a = S_PLE;
        }
        hcmix2(
            l,
            "hc_attn_norm.weight",
            "hc_attn_down_inject.weight",
            HC_LR + HC,
            "hc_attn_up.weight",
            "attn");
        if (recurrent[l]) {
            const char* nm[] = { "attn_qkv_gate.weight", "ssm_beta_alpha.weight" };
            uint32_t    rows[] = { SSM_QKVZ, 2 * SSM_V }, ys[] = { A_QKVZ, A_BA };
            mvm2(l, N_EMBD, A_MIX, 2, nm, rows, ys, "mvm gdn in");
            o = op2(l, PL_GDN, "gdn");
            o->gx = SSM_V;
            o->p.x = A_QKVZ;
            o->p.a = S_CONV + ri * SSM_CONV * 6;
            o->p.w = W(l, "ssm_conv1d.weight");
            o->p.z = A_BA;
            o->p.b = W(l, "ssm_dt.bias");
            o->p.d = W(l, "ssm_a");
            o->p.f0 = RMS_EPS;
            o->p.c = S_DELTA + ri * SSM_V * SSM_D * SSM_D;
            o->p.f1 = 1.0f / sqrtf(SSM_D);
            o->p.t = W(l, "ssm_norm.weight");
            o->p.y = A_O;
            mvadd2(l, "ssm_out.weight", SSM_V * SSM_D, A_O, "mvadd ssm_out");
            ri++;
        } else {
            const char* nm[] = {
                "attn_q.weight",
                "attn_k.weight",
                "attn_v.weight",
                "indexer.k_proj.weight",
                "indexer.q_proj.weight"
            };
            uint32_t rows[] = {
                2 * N_HEAD * HEAD_DIM, N_HEAD_KV * HEAD_DIM, N_HEAD_KV * HEAD_DIM, 128, 512
            };
            uint32_t ys[] = { A_QF, A_KC, A_VC, A_IK, A_IQ };
            mvm2(l, N_EMBD, A_MIX, 5, nm, rows, ys, "mvm attn in");
            o = op(l, OP_ATT_PREP, 20, 1);
            o->p.x = A_QF;
            o->p.z = A_KC;
            o->p.y = A_QR;
            o->p.w = W(l, "attn_q_norm.weight");
            o->p.a = fa_index[l];
            o->p.b = MAX_CTX;
            o->p.f0 = RMS_EPS;
            o->p.f1 = ROPE_BASE;
            o = op(l, OP_IDX_KEY, 1, 1);
            o->p.x = A_IK;
            o->p.w = W(l, "indexer.k_norm.weight");
            o->p.a = S_IDXRING + fa_index[l] * 512;
            o->p.b = S_POOL + fa_index[l] * (MAX_CTX / 4) * 128;
            o->p.f0 = RMS_EPS;
            o->p.f1 = ROPE_BASE;
            o = op(l, OP_IDX_SEL, 1, 1);
            o->p.x = A_IQ;
            o->p.w = W(l, "indexer.q_norm.weight");
            o->p.b = S_POOL + fa_index[l] * (MAX_CTX / 4) * 128;
            o->p.f0 = RMS_EPS;
            o->p.f1 = ROPE_BASE;
            if (getenv("Q4_ATT1")) {
                o = op(l, OP_ATT, N_HEAD, 1);
                o->p.x = A_QF;
                o->p.z = A_QR;
                o->p.y = A_O;
                o->p.a = fa_index[l];
                o->p.b = MAX_CTX;
                o->p.c = A_SC;
                o->p.f0 = 1.0f / sqrtf(HEAD_DIM);
            } else {
                o = op2(l, PL_ATT_S, "att_s");
                o->gx = N_HEAD;
                o->gy = MAX_CTX / 256;
                o->p.z = A_QR;
                o->p.a = fa_index[l];
                o->p.b = MAX_CTX;
                o->p.c = A_ATTP;
                o->p.f0 = 1.0f / sqrtf(HEAD_DIM);
                o = op2(l, PL_ATT_C, "att_c");
                o->gx = N_HEAD;
                o->p.x = A_QF;
                o->p.c = A_ATTP;
                o->p.y = A_O;
            }
            if (snaps && getenv("Q4_PROBE_L") && atoi(getenv("Q4_PROBE_L")) == l) {
                o = op(l, OP_COPY, 4096 / 256, 1);
                o->p.n = 4096;
                o->p.x = A_O;
                o->p.y = A_SNAP + N_LAYER * HC_DIM + 4096;
            }
            mvadd2(l, "attn_output.weight", N_HEAD * HEAD_DIM, A_O, "mvadd attn_output");
        }
        hcmix2(
            l,
            "hc_ffn_norm.weight",
            "hc_ffn_down_inject.weight",
            HC_LR + HC,
            "hc_ffn_up.weight",
            "ffn");
        {
            const char* nm[] = { "ffn_gate_inp.weight" };
            uint32_t    rows[] = { N_EXPERT }, ys[] = { A_RL };
            mvm2(l, N_EMBD, A_MIX, 1, nm, rows, ys, "mvm router");
        }
        bool sep_topk = getenv("Q4_TOPK") != 0;
        if (sep_topk) {
            o = op(l, OP_TOPK, 1, 1);
            o->p.n = N_EXPERT;
            o->p.k = N_USED;
            o->p.x = A_RL;
            o->p.y = A_EW;
            o->p.c = I_EXP;
        }
        o = op2(l, PL_MOEGATE, "moegate");
        o->p.g = sep_topk;
        seg(o, 0, l, "ffn_gate_exps.weight", FF, N_EMBD, 0, 0);
        seg(o, 1, l, "ffn_up_exps.weight", FF, N_EMBD, 0, 0);
        seg(o, 2, l, "ffn_gate_shexp.weight", FF, N_EMBD, 0, 0);
        seg(o, 3, l, "ffn_up_shexp.weight", FF, N_EMBD, 0, 0);
        seg(o, 4, l, "ffn_gate_inp_shexp.weight", 1, N_EMBD, 0, 0);
        // rows a subgroup does in turn (Q4_GNR, default 16: 4 workgroups an expert, each paying for
        // its top-k and staging once)
        uint32_t gnr = getenv("Q4_GNR") ? (uint32_t)atoi(getenv("Q4_GNR")) : 16;
        o->p.s[7] = gnr;
        o->gx = FF / (8 * gnr);
        o->gy = N_USED + 1;
        o->p.x = A_MIX;
        o->p.a = A_RL;
        o->p.c = I_EXP;
        o->p.d = A_EW;
        o->p.y = A_H;
        o->p.b = A_SGATE;
        o = op2(l, PL_MOEDOWN, "moedown");
        seg(o, 0, l, "ffn_down_exps.weight", N_EMBD, FF, 0, 0);
        seg(o, 1, l, "ffn_down_shexp.weight", N_EMBD, FF, 0, 0);
        if (o->p.s[6] != o->p.s[14])
            die("layer %d: the expert and shared down matrices want different lanes", l);
        o->gx = seg_wgs(N_EMBD, o->p.s[6]);
        o->p.x = A_H;
        o->p.c = I_EXP;
        o->p.a = A_EW;
        o->p.b = A_SGATE;
        o->p.d = A_RES;
        o->p.z = A_LOI + HC_LR;
        if (snaps) {
            o = op(l, OP_COPY, HC_DIM / 256, 1);
            o->p.n = HC_DIM;
            o->p.x = A_RES;
            o->p.y = A_SNAP + l * HC_DIM;
        }
    }
    const int H = N_LAYER;
    hcmix2(
        H, "output_hc_norm.weight", "output_hc_down.weight", HC_LR, "output_hc_up.weight", "head");
    if (snaps) {
        o = op(H, OP_COPY, N_EMBD / 256, 1);
        o->p.n = N_EMBD;
        o->p.x = A_MIX;
        o->p.y = A_SNAP + N_LAYER * HC_DIM;
    }
    {
        const char* nm[] = { "output.weight" };
        uint32_t    rows[] = { N_VOCAB }, ys[] = { A_LOGITS };
        mvm2(H, N_EMBD, A_MIX, 1, nm, rows, ys, "mvm output");
    }
    argmax_ops();
}

// ---- prefill: the op list of a chunk of up to TC tokens

// matrix i of a gemm record: like seg, in tiles of 64 rows
static uint32_t seg_gemm(
    Op* o, int i, int l, const char* name, uint32_t rows, uint32_t y, uint32_t wg0) {
    uint32_t* s = o->p.s + 8 * i;
    s[0] = W(l, name);
    s[1] = WT(l, name);
    s[2] = WD(l, name);
    s[3] = rows;
    s[4] = y;
    s[5] = wg0;
    s[6] = 0;
    s[7] = 0;
    return (rows + 63) / 64;
}

static Op* cop(int l, int pl, const char* label, uint32_t gx, int gxm, uint32_t gy, int gym) {
    Op* o = op2(l, pl, label);
    o->gx = gx;
    o->gxm = gxm;
    o->gy = gy;
    o->gym = gym;
    return o;
}

// y = x W^T for the chunk, up to 6 matrices of k columns reading x (row stride ldx)
static Op* gemm_op(
    int             l,
    uint32_t        k,
    uint32_t        x,
    uint32_t        ldx,
    int             n,
    const char**    names,
    const uint32_t* rows,
    const uint32_t* ys,
    const char*     label) {
    // gemm_sm in tiles of 128 tokens, which load the input as vectors
    Op* o = cop(l, use_sm ? PL_GEMM_SM : PL_GEMM, label, 0, G_FIX, 0, use_sm ? G_T128 : G_T64);
    if (use_sm && (x % 4 || ldx % 4))
        die("gemm %s: input at %u, %u a token, not in vectors", label, x, ldx);
    o->p.k = k;
    o->p.x = x;
    o->p.b = ldx;
    o->p.g = (uint32_t)n;
    o->p.f0 = 1;
    uint32_t wg = 0;
    for (int i = 0; i < n; i++)
        wg += seg_gemm(o, i, l, names[i], rows[i], ys[i], wg);
    o->gx = wg;
    return o;
}

static void hcnorm_t(int l, const char* wname, uint32_t x, uint32_t y) {
    Op* o = cop(l, PL_HCNORM_T, "hcnorm_t", HC, G_FIX, 0, G_T);
    o->p.w = W(l, wname);
    o->p.n = N_EMBD;
    o->p.x = x;
    o->p.y = y;
    o->p.b = HC_DIM;
    o->p.c = HC_DIM;
    o->p.f0 = RMS_EPS;
}

static void hcmix_t(int l, const char* norm, const char* down, uint32_t rows, const char* up) {
    hcnorm_t(l, norm, T_RES, T_XN);
    const char* nd[] = { down };
    uint32_t    rd[] = { rows }, yd[] = { T_HP };
    Op*         o = gemm_op(l, HC_DIM, T_XN, HC_DIM, 1, nd, rd, yd, "gemm hc down");
    o->p.f0 = 1.0f / HC;
    o->p.c = 2;
    o->p.d = TC * 260;
    o->gz = 16;
    o = cop(l, PL_PSUM_T, "psum_t", (rows + 255) / 256, G_FIX, 0, G_T);
    o->p.x = T_HP;
    o->p.k = 16;
    o->p.d = TC * 260;
    o->p.n = rows;
    o->p.a = HC_LR;
    o->p.y = T_LOI;
    const char* nu[] = { up };
    uint32_t    ru[] = { HC_DIM }, yu[] = { T_HG };
    gemm_op(l, HC_LR, T_LOI, 260, 1, nu, ru, yu, "gemm hc up");
    o = cop(l, PL_HCMIX_T, "hcmix_t", N_EMBD / 256, G_FIX, 0, G_T);
    o->p.x = T_XN;
    o->p.z = T_HG;
    o->p.y = T_MIX;
    o->p.f0 = 1.0f / HC;
}

static void gemm_add(Op* o) {
    o->p.c = 1;
    o->p.d = T_RES;
    o->p.z = T_LOI + HC_LR;
    o->p.e = 260;
}

static int copy_last; // the op that copies the chunk's last residual for the head

// the rows of workgroups of the experts' kernels, which take the experts with entries in turn
// (Q4_MOEY, default 64)
static uint32_t moe_rows(void) {
    return getenv("Q4_MOEY") ? (uint32_t)atoi(getenv("Q4_MOEY")) : 64;
}

static void build_chunk_ops(void) {
    ndec = nops;
    Op* o = cop(N_LAYER, PL_EMBED_T, "embed_t", N_EMBD / 256, G_FIX, 0, G_T);
    o->p.w = W(N_LAYER, "token_embd.weight");
    o->p.n = N_EMBD;
    o->p.y = T_RES;
    ple_ops(true, T_PEMB);
    int ri = 0;
    for (int l = 0; l < N_LAYER; l++) {
        if (l == PLE_LAYER) {
            const char* nm[] = { "ple_key.weight", "ple_value.weight" };
            uint32_t    rows[] = { HC_DIM, N_EMBD }, ys[] = { T_PKEY, T_PVAL };
            gemm_op(l, N_EMBD, T_PEMB, N_EMBD, 2, nm, rows, ys, "gemm ple");
            hcnorm_t(l, "ple_norm_key.weight", T_PKEY, T_PKEY);
            hcnorm_t(l, "ple_norm_query.weight", T_RES, T_PQ);
            o = cop(l, PL_PLE_GATE_T, "ple_gate_t", HC, G_FIX, 0, G_T);
            o->p.x = T_PKEY;
            o->p.z = T_PQ;
            o->p.a = T_PVAL;
            o->p.y = T_PGATED;
            hcnorm_t(l, "ple_norm_conv.weight", T_PGATED, T_PN);
            o = cop(l, PL_PLE_CONV_T, "ple_conv_t", HC_DIM / 256, G_FIX, 1, G_FIX);
            o->p.x = T_PN;
            o->p.z = T_PGATED;
            o->p.y = T_RES;
            o->p.w = W(l, "ple_conv1d.weight");
            o->p.a = S_PLE;
        }
        hcmix_t(
            l,
            "hc_attn_norm.weight",
            "hc_attn_down_inject.weight",
            HC_LR + HC,
            "hc_attn_up.weight");
        if (recurrent[l]) {
            const char* nm[] = { "attn_qkv_gate.weight", "ssm_beta_alpha.weight" };
            uint32_t    rows[] = { SSM_QKVZ, 2 * SSM_V }, ys[] = { T_QKVZ, T_BA };
            gemm_op(l, N_EMBD, T_MIX, N_EMBD, 2, nm, rows, ys, "gemm gdn in");
            uint32_t sconv = S_CONV + ri * SSM_CONV * 6;
            o = cop(l, PL_GDNCONV_T, "gdnconv_t", 65, G_FIX, 0, G_T);
            o->p.x = T_QKVZ;
            o->p.y = T_CONV;
            o->p.a = sconv;
            o->p.w = W(l, "ssm_conv1d.weight");
            o->p.z = T_BA;
            o->p.b = W(l, "ssm_dt.bias");
            o->p.d = W(l, "ssm_a");
            o->p.c = T_BG;
            o->p.f0 = RMS_EPS;
            o = cop(l, PL_CONVSTATE_T, "convstate_t", SSM_CONV / 256, G_FIX, 1, G_FIX);
            o->p.a = sconv;
            o->p.x = T_QKVZ;
            o = cop(l, PL_GDNDELTA_T, "gdndelta_t", SSM_V, G_FIX, 1, G_FIX);
            o->p.x = T_CONV;
            o->p.c = T_BG;
            o->p.a = S_DELTA + ri * SSM_V * SSM_D * SSM_D;
            o->p.f1 = 1.0f / sqrtf(SSM_D);
            o->p.w = W(l, "ssm_norm.weight");
            o->p.z = T_QKVZ + SSM_CONV;
            o->p.y = T_O;
            o->p.f0 = RMS_EPS;
            const char* no[] = { "ssm_out.weight" };
            uint32_t    ro[] = { N_EMBD }, yo[] = { 0 };
            gemm_add(gemm_op(l, SSM_V * SSM_D, T_O, 4096, 1, no, ro, yo, "gemm ssm_out"));
            ri++;
        } else {
            const char* nm[] = {
                "attn_q.weight",
                "attn_k.weight",
                "attn_v.weight",
                "indexer.k_proj.weight",
                "indexer.q_proj.weight"
            };
            uint32_t rows[] = {
                2 * N_HEAD * HEAD_DIM, N_HEAD_KV * HEAD_DIM, N_HEAD_KV * HEAD_DIM, 128, 512
            };
            uint32_t ys[] = { T_QF, T_KC, T_VC, T_IK, T_IQ };
            gemm_op(l, N_EMBD, T_MIX, N_EMBD, 5, nm, rows, ys, "gemm attn in");
            o = cop(l, PL_ATT_PREP_T, "att_prep_t", 20, G_FIX, 0, G_T);
            o->p.x = T_QF;
            o->p.z = T_KC;
            o->p.d = T_VC;
            o->p.y = T_QR;
            o->p.w = W(l, "attn_q_norm.weight");
            o->p.a = fa_index[l];
            o->p.b = MAX_CTX;
            o->p.f0 = RMS_EPS;
            o->p.f1 = ROPE_BASE;
            o = cop(l, PL_IDX_KEY_T, "idx_key_t", 1, G_FIX, 1, G_FIX);
            o->p.x = T_IK;
            o->p.w = W(l, "indexer.k_norm.weight");
            o->p.a = S_IDXRING + fa_index[l] * 512;
            o->p.b = S_POOL + fa_index[l] * (MAX_CTX / 4) * 128;
            o->p.f0 = RMS_EPS;
            o->p.f1 = ROPE_BASE;
            o = cop(l, PL_IDX_SEL_T, "idx_sel_t", 0, G_T, 1, G_FIX);
            o->p.x = T_IQ;
            o->p.w = W(l, "indexer.q_norm.weight");
            o->p.b = S_POOL + fa_index[l] * (MAX_CTX / 4) * 128;
            o->p.f0 = RMS_EPS;
            o->p.f1 = ROPE_BASE;
            o = cop(l, PL_ATT_T, "att_t", N_HEAD, G_FIX, 0, G_T);
            o->p.x = T_QF;
            o->p.z = T_QR;
            o->p.y = T_O;
            o->p.a = fa_index[l];
            o->p.b = MAX_CTX;
            o->p.f0 = 1.0f / sqrtf(HEAD_DIM);
            if (use_sm) {
                // while attention is dense, on subgroup matrices
                o->when = W_SPARSE;
                o = cop(l, PL_ATT_QK_SM, "att_qk_sm", 0, G_C64, 0, G_T8);
                o->gz = N_HEAD_KV;
                o->when = W_DENSE;
                o->p.z = T_QR;
                o->p.a = fa_index[l];
                o->p.b = MAX_CTX;
                o->p.d = T_S;
                o = cop(l, PL_ATT_SOFT_SM, "att_soft_sm", N_HEAD, G_FIX, 0, G_T);
                o->when = W_DENSE;
                o->p.d = T_S;
                o->p.f0 = 1.0f / sqrtf(HEAD_DIM);
                o = cop(l, PL_ATT_PV_SM, "att_pv_sm", HEAD_DIM / 128, G_FIX, 0, G_T8);
                o->gz = N_HEAD_KV;
                o->when = W_DENSE;
                o->p.a = fa_index[l];
                o->p.b = MAX_CTX;
                o->p.d = T_S;
                o->p.y = T_O;
                o = cop(l, PL_ATT_GATE_SM, "att_gate_sm", N_HEAD, G_FIX, 0, G_T);
                o->when = W_DENSE;
                o->p.x = T_QF;
                o->p.y = T_O;
            }
            const char* no[] = { "attn_output.weight" };
            uint32_t    ro[] = { N_EMBD }, yo[] = { 0 };
            gemm_add(gemm_op(l, N_HEAD * HEAD_DIM, T_O, 4096, 1, no, ro, yo, "gemm attn_output"));
        }
        hcmix_t(
            l, "hc_ffn_norm.weight", "hc_ffn_down_inject.weight", HC_LR + HC, "hc_ffn_up.weight");
        {
            const char* nm[] = { "ffn_gate_inp.weight", "ffn_gate_inp_shexp.weight" };
            uint32_t    rows[] = { N_EXPERT, 1 }, ys[] = { T_RL, T_SG };
            gemm_op(l, N_EMBD, T_MIX, N_EMBD, 2, nm, rows, ys, "gemm router");
        }
        o = cop(l, PL_TOPK_T, "topk_t", 0, G_T, 1, G_FIX);
        o->p.x = T_RL;
        o->p.y = T_EW;
        cop(l, PL_MOE_LIST, "moe_list", 1, G_FIX, 1, G_FIX);
        // the experts' kernels (Q4_MOE): M on subgroup matrices (the default when the device has
        // them), V matrix-vector products (the default otherwise); 256 + TC / 64 expert columns
        const char* mk = getenv("Q4_MOE") ? getenv("Q4_MOE") : use_sm ? "m" : "v";
        bool        mm = mk[0] == 'm';
        if (mm && !use_sm)
            die("Q4_MOE=m wants subgroup matrices (Q4_UNSAFE=1)");
        _Static_assert(TC % 64 == 0, "the shared expert's entries are columns of 64");
        // the experts with at most mn entries (Q4_MOEN, default 16) go to the _n kernels, which
        // fetch each weight once for 8 of them
        uint32_t mn = getenv("Q4_MOEN") ? (uint32_t)atoi(getenv("Q4_MOEN")) : 16;
        if (WT(l, "ffn_gate_exps.weight") != T_Q4K || WT(l, "ffn_up_exps.weight") != T_Q4K)
            die("layer %d: the experts' gate and up are not Q4_K", l);
        for (int k = 0; k < 2; k++) {
            o = k == 0 ? cop(l, PL_MOE_GATE_N, "moe_gate_n", FF / 64, G_FIX, moe_rows(), G_FIX)
              : mm     ? cop(l, PL_MOE_GATE_SM, "moe_gate_sm", FF / 64, G_FIX, moe_rows(), G_FIX)
                       : cop(l, PL_MOE_GATE_V, "moe_gate_v", FF / 32, G_FIX, moe_rows(), G_FIX);
            seg_gemm(o, 0, l, "ffn_gate_exps.weight", FF, 0, 0);
            seg_gemm(o, 1, l, "ffn_up_exps.weight", FF, 0, 0);
            o->p.x = T_MIX;
            o->p.y = T_H;
            o->p.t = mn;
            o->big = k == 1;
        }
        for (int k = 0; k < 2; k++) {
            o = k == 0 ? cop(l, PL_MOE_DOWN_N, "moe_down_n", N_EMBD / 64, G_FIX, moe_rows(), G_FIX)
              : mm ? cop(l, PL_MOE_DOWN_SM, "moe_down_sm", N_EMBD / 64, G_FIX, moe_rows(), G_FIX)
                   : cop(l, PL_MOE_DOWN_V, "moe_down_v", N_EMBD / 64, G_FIX, moe_rows(), G_FIX);
            seg_gemm(o, 0, l, "ffn_down_exps.weight", N_EMBD, 0, 0);
            o->p.x = T_H;
            o->p.y = T_Y;
            o->p.t = mn;
            o->big = k == 1;
        }
        // the shared expert, every token's: entries TC * 8 + t
        {
            const char* nm[] = { "ffn_gate_shexp.weight", "ffn_up_shexp.weight" };
            uint32_t    rows[] = { FF, FF }, ys[] = { T_SHGU, T_SHGU + TC * FF };
            gemm_op(l, N_EMBD, T_MIX, N_EMBD, 2, nm, rows, ys, "gemm shexp gate");
            o = cop(l, PL_SWIGLU_T, "swiglu_t", FF / 256, G_FIX, 0, G_T);
            o->p.x = T_SHGU;
            o->p.z = T_SHGU + TC * FF;
            o->p.y = T_H + TC * 8 * FF;
            const char* nd[] = { "ffn_down_shexp.weight" };
            uint32_t    rd[] = { N_EMBD }, yd[] = { T_Y + TC * 8 * N_EMBD };
            gemm_op(l, FF, T_H + TC * 8 * FF, FF, 1, nd, rd, yd, "gemm shexp down");
        }
        o = cop(l, PL_MOE_SUM_T, "moe_sum_t", N_EMBD / 256, G_FIX, 0, G_T);
        o->p.a = T_EW;
        o->p.x = T_Y;
        o->p.b = T_SG;
        o->p.d = T_RES;
        o->p.z = T_LOI;
    }
    // the head, for the chunk's last token
    copy_last = nops;
    o = op(N_LAYER, OP_COPY, HC_DIM / 256, 1);
    o->p.n = HC_DIM;
    o->p.y = A_RES;
    const int H = N_LAYER;
    hcmix2(
        H, "output_hc_norm.weight", "output_hc_down.weight", HC_LR, "output_hc_up.weight", "head");
    const char* nm[] = { "output.weight" };
    uint32_t    rows[] = { N_VOCAB }, ys[] = { A_LOGITS };
    mvm2(H, N_EMBD, A_MIX, 1, nm, rows, ys, "mvm output");
    argmax_ops();
}

static char* read_file(const char* path, size_t* len) {
    FILE* f = fopen(path, "rb");
    if (!f)
        return 0;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char* b = malloc(n + 1);
    if (fread(b, 1, n, f) != (size_t)n)
        die("read %s", path);
    b[n] = 0;
    fclose(f);
    if (len)
        *len = n;
    return b;
}

static void gpu_build(const char* wgsl_path) {
    char* src = read_file(wgsl_path, 0);
    if (!src)
        die("read %s", wgsl_path);
    if (use_sm) {
        // qwen4-sm.wgsl beside the module, its enable directive first
        char        smp[1024];
        const char* sl = strrchr(wgsl_path, '/');
        snprintf(
            smp, sizeof smp, "%.*sqwen4-sm.wgsl", sl ? (int)(sl - wgsl_path + 1) : 0, wgsl_path);
        char* sm = read_file(smp, 0);
        if (!sm)
            die("read %s", smp);
        // the subgroup index (lid / 32) is uniform in each subgroup, which the analysis does not
        // see
        const char* en =
            "enable chromium_experimental_subgroup_matrix;\ndiagnostic(off, "
            "chromium.subgroup_matrix_uniformity);\n";
        char* all = malloc(strlen(en) + strlen(src) + strlen(sm) + 2);
        sprintf(all, "%s%s\n%s", en, src, sm);
        free(src);
        free(sm);
        src = all;
    }
    WGPUShaderSourceWGSL ws = { .chain = { .sType = WGPUSType_ShaderSourceWGSL }, .code = sv(src) };
    WGPUShaderModuleDescriptor md = { .nextInChain = &ws.chain, .label = sv("qwen4") };
    WGPUShaderModule           mod = wgpuDeviceCreateShaderModule(dev, &md);
    enum { NB = 8 };
    WGPUBindGroupLayoutEntry e[NB] = { 0 };
    for (int i = 0; i < NB; i++) {
        e[i].binding = i;
        e[i].visibility = WGPUShaderStage_Compute;
    }
    e[0].buffer = (WGPUBufferBindingLayout){
        .type = WGPUBufferBindingType_Uniform,
        .hasDynamicOffset = 1,
        .minBindingSize = sizeof(Params)
    };
    e[1].buffer = (WGPUBufferBindingLayout){ .type = WGPUBufferBindingType_ReadOnlyStorage };
    e[6].buffer = (WGPUBufferBindingLayout){ .type = WGPUBufferBindingType_ReadOnlyStorage };
    for (int i = 2; i < NB; i++)
        if (i != 6)
            e[i].buffer = (WGPUBufferBindingLayout){ .type = WGPUBufferBindingType_Storage };
    WGPUBindGroupLayout bgl = wgpuDeviceCreateBindGroupLayout(
        dev, &(WGPUBindGroupLayoutDescriptor){ .entryCount = NB, .entries = e });
    WGPUPipelineLayout pl = wgpuDeviceCreatePipelineLayout(
        dev,
        &(WGPUPipelineLayoutDescriptor){ .bindGroupLayoutCount = 1, .bindGroupLayouts = &bgl });
    for (int i = 0; i < PL_N; i++)
        if (use_sm || !pl_sm(i))
            pipelines[i] = wgpuDeviceCreateComputePipeline(
                dev,
                &(WGPUComputePipelineDescriptor){
                    .layout = pl, .compute = { .module = mod, .entryPoint = sv(pl_names[i]) } });

    bA = buffer(
        "A",
        (uint64_t)A_SIZE * 4,
        WGPUBufferUsage_Storage | WGPUBufferUsage_CopySrc | WGPUBufferUsage_CopyDst,
        false);
    bI = buffer(
        "I",
        I_SIZE * 4,
        WGPUBufferUsage_Storage | WGPUBufferUsage_CopySrc | WGPUBufferUsage_CopyDst,
        false);
    bS = buffer(
        "S", (uint64_t)S_SIZE * 4, WGPUBufferUsage_Storage | WGPUBufferUsage_CopyDst, false);
    bKV = buffer(
        "KV",
        (uint64_t)10 * MAX_CTX * 512 * 4,
        WGPUBufferUsage_Storage | WGPUBufferUsage_CopyDst | WGPUBufferUsage_CopySrc,
        false);
    bD = buffer("D", D_BYTES, WGPUBufferUsage_Storage | WGPUBufferUsage_CopyDst, false);
    bRead = buffer("read", READ_A, WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst, false);
    // zeroed states: Dawn clears new buffers
    for (int l = 0; l <= N_LAYER; l++) {
        uint64_t           wsz = (wb[l].size + 15) & ~15ull;
        WGPUBindGroupEntry be[NB] = {
            { .binding = 0, .buffer = 0, .size = sizeof(Params) },
            { .binding = 1, .buffer = wb[l].buf, .size = wsz },
            { .binding = 2, .buffer = bA, .size = (uint64_t)A_SIZE * 4 },
            { .binding = 3, .buffer = bI, .size = I_SIZE * 4 },
            { .binding = 4, .buffer = bS, .size = (uint64_t)S_SIZE * 4 },
            { .binding = 5, .buffer = bKV, .size = (uint64_t)10 * MAX_CTX * 512 * 4 },
            { .binding = 6, .buffer = wb[l].buf, .size = wsz },
            { .binding = 7, .buffer = bD, .size = D_BYTES },
        };
        be[0].buffer = bP;
        bg[l] = wgpuDeviceCreateBindGroup(
            dev, &(WGPUBindGroupDescriptor){ .layout = bgl, .entryCount = NB, .entries = be });
    }
    for (int g = 0; g < PLE_GROUPS; g++) {
        WGPUBindGroupEntry be[NB] = {
            { .binding = 0, .buffer = bP, .size = sizeof(Params) },
            { .binding = 1, .buffer = ple_buf[g], .size = ple_size[g] },
            { .binding = 2, .buffer = bA, .size = (uint64_t)A_SIZE * 4 },
            { .binding = 3, .buffer = bI, .size = I_SIZE * 4 },
            { .binding = 4, .buffer = bS, .size = (uint64_t)S_SIZE * 4 },
            { .binding = 5, .buffer = bKV, .size = (uint64_t)10 * MAX_CTX * 512 * 4 },
            { .binding = 6, .buffer = ple_buf[g], .size = ple_size[g] },
            { .binding = 7, .buffer = bD, .size = D_BYTES },
        };
        bg[WSEL_PLE + g] = wgpuDeviceCreateBindGroup(
            dev, &(WGPUBindGroupDescriptor){ .layout = bgl, .entryCount = NB, .entries = be });
    }
}

static void upload_params(void) {
    bP = buffer(
        "P", (uint64_t)nops * 256, WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst, false);
    uint8_t* rec = calloc(nops, 256);
    for (int i = 0; i < nops; i++)
        memcpy(rec + i * 256, &ops[i].p, sizeof(Params));
    wgpuQueueWriteBuffer(queue, bP, 0, rec, (size_t)nops * 256);
    free(rec);
}

// ---- the n-gram table, on the CPU

static float f16f(uint16_t h) {
    uint32_t s = (h & 0x8000u) << 16, e = (h >> 10) & 0x1f, m = h & 0x3ff, f;
    if (e == 0) {
        if (m == 0)
            f = s;
        else {
            float v = ldexpf((float)m, -24);
            return s ? -v : v;
        }
    } else if (e == 31)
        f = s | 0x7f800000u | (m << 13);
    else
        f = s | ((e + 112) << 23) | (m << 13);
    float r;
    memcpy(&r, &f, 4);
    return r;
}

// ---- CPU checks of the shader's matrix-vector products, ggml's dequantization

static void deq_row(const Tensor* t, uint64_t row, float* y) {
    const uint64_t k = t->ne[0];
    const uint8_t* b = G.base + G.data + t->off;
    if (t->type == GT_Q4_K) {
        b += row * (k / 256 * 144);
        for (uint64_t i = 0; i < k / 256; i++, b += 144) {
            float d = f16f((uint16_t)(b[0] | b[1] << 8)), mn = f16f((uint16_t)(b[2] | b[3] << 8));
            const uint8_t *sc = b + 4, *q = b + 16;
            for (int j = 0; j < 4; j++) {
                uint8_t s[2], m[2];
                for (int h = 0; h < 2; h++) {
                    int jj = 2 * j + h;
                    if (jj < 4) {
                        s[h] = sc[jj] & 63;
                        m[h] = sc[jj + 4] & 63;
                    } else {
                        s[h] = (sc[jj + 4] & 0xF) | ((sc[jj - 4] >> 6) << 4);
                        m[h] = (sc[jj + 4] >> 4) | ((sc[jj] >> 6) << 4);
                    }
                }
                for (int l = 0; l < 32; l++)
                    *y++ = d * s[0] * (q[l] & 0xF) - mn * m[0];
                for (int l = 0; l < 32; l++)
                    *y++ = d * s[1] * (q[l] >> 4) - mn * m[1];
                q += 32;
            }
        }
    } else if (t->type == GT_Q6_K) {
        b += row * (k / 256 * 210);
        for (uint64_t i = 0; i < k / 256; i++, b += 210) {
            const uint8_t *ql = b, *qh = b + 128;
            const int8_t*  sc = (const int8_t*)(b + 192);
            float          d = f16f((uint16_t)(b[208] | b[209] << 8));
            for (int n = 0; n < 256; n += 128) {
                for (int l = 0; l < 32; l++) {
                    int is = l / 16;
                    int q1 = ((ql[l] & 0xF) | (((qh[l] >> 0) & 3) << 4)) - 32;
                    int q2 = ((ql[l + 32] & 0xF) | (((qh[l] >> 2) & 3) << 4)) - 32;
                    int q3 = ((ql[l] >> 4) | (((qh[l] >> 4) & 3) << 4)) - 32;
                    int q4 = ((ql[l + 32] >> 4) | (((qh[l] >> 6) & 3) << 4)) - 32;
                    y[l] = d * sc[is] * q1;
                    y[l + 32] = d * sc[is + 2] * q2;
                    y[l + 64] = d * sc[is + 4] * q3;
                    y[l + 96] = d * sc[is + 6] * q4;
                }
                y += 128;
                ql += 64;
                qh += 32;
                sc += 8;
            }
        }
    } else if (t->type == GT_F32) {
        memcpy(y, b + row * k * 4, k * 4);
    } else
        die("deq_row: type %u", t->type);
}

// rows of W . x on the CPU against the shader's y, every 97th row
static void cpu_mv_check(const char* name, const float* x, const float* y, float scale) {
    Tensor*  t = gguf_find(&G, name);
    uint64_t k = t->ne[0], n = t->ne[1];
    float*   row = malloc(k * 4);
    double   worst = 0;
    for (uint64_t r = 0; r < n; r += 97) {
        deq_row(t, r, row);
        double s = 0;
        for (uint64_t i = 0; i < k; i++)
            s += (double)row[i] * x[i];
        s *= scale;
        double e = fabs(s - y[r]) / (fabs(s) + 1e-3);
        if (e > worst)
            worst = e;
    }
    printf(
        "cpu check %s (type %u, %llux%llu): worst rel %.2e\n",
        name,
        t->type,
        (unsigned long long)n,
        (unsigned long long)k,
        worst);
    free(row);
}

// ---- running

static float* readback;

// ops [from, to) into a compute pass, the grids of chunk ops for nt tokens
// the position a decode step encodes for: QSA's selection is left out while attention is dense
// (fewer than 513 pools of 4), where it would only write I[I_SELN] = 0, which step writes instead
static int  enc_pos = -1;
static bool qsa_dense(int pos) {
    return (pos + 1) / 4 <= 512;
}

// a prefill chunk being encoded: its first position, and whether attention is dense for all of it
static int      enc_pos0;
static bool     enc_dense;
static uint32_t grid(int m, uint32_t g, uint32_t nt) {
    switch (m) {
        case G_T:    return nt;
        case G_T64:  return (nt + 63) / 64;
        case G_T128: return (nt + 127) / 128;
        case G_T8:   return (nt + 7) / 8;
        case G_C64:  return ((uint32_t)enc_pos0 + nt + 63) / 64;
        default:     return g;
    }
}

static void encode(WGPUComputePassEncoder pass, int from, int to, uint32_t nt) {
    int cur = -1;
    // Q4_SKIP=a,b: leave out the ops whose labels start with any of these (to time the rest)
    static char skip[8][48];
    static int  nskip = -1;
    if (nskip < 0) {
        nskip = 0;
        const char* sk = getenv("Q4_SKIP");
        while (sk && *sk && nskip < 8) {
            const char* c = strchr(sk, ',');
            size_t      n = c ? (size_t)(c - sk) : strlen(sk);
            snprintf(skip[nskip++], 48, "%.*s", (int)n, sk);
            sk = c ? c + 1 : 0;
        }
    }
    for (int k = from; k < to; k++) {
        const Op* o = &ops[k];
        bool      sk = false;
        for (int j = 0; j < nskip; j++)
            if (!strncmp(o->label, skip[j], strlen(skip[j])))
                sk = true;
        if (sk)
            continue;
        if (enc_pos >= 0 && o->pl == PL_MAIN && o->p.op == OP_IDX_SEL && qsa_dense(enc_pos))
            continue;
        // a chunk of at most 8 tokens runs gemm's records as matrix-vector products, one tile of
        // tokens
        int  pl = o->pl;
        bool gemv = (pl == PL_GEMM || pl == PL_GEMM_SM) && nt <= 8 && !getenv("Q4_NOGEMV");
        if (gemv)
            pl = PL_GEMV_T;
        if (pl != cur) {
            cur = pl;
            wgpuComputePassEncoderSetPipeline(pass, pipelines[cur]);
        }
        uint32_t off = (uint32_t)k * 256;
        if ((o->when == W_DENSE && !enc_dense) || (o->when == W_SPARSE && enc_dense))
            continue;
        if (o->big && nt <= o->p.t)
            continue;
        uint32_t gx = grid(o->gxm, o->gx, nt), gy = gemv ? 1 : grid(o->gym, o->gy, nt);
        wgpuComputePassEncoderSetBindGroup(pass, 0, bg[o->wsel], 1, &off);
        if (getenv("Q4_GRID1"))
            gx = gy = 1; // measurement: one workgroup an op, which shows the dispatches' own cost
        wgpuComputePassEncoderDispatchWorkgroups(pass, gx, gy, o->gz ? o->gz : 1);
    }
}

// the readback: A up to the chunk's activations, or the frame in I
enum { READ_I = 256 };

static double t_encode, t_wait; // CPU seconds encoding and submitting, and waiting for the GPU

// waits for the last submission and reads its I (or with read_all, A) into readback
static void read_result(bool read_all) {
    uint64_t n = read_all ? READ_A : READ_I;
    double   tw = now();
    gwait(wgpuBufferMapAsync(
        bRead,
        WGPUMapMode_Read,
        0,
        n,
        (WGPUBufferMapCallbackInfo){ .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_map }));
    t_wait += now() - tw;
    const void* m = wgpuBufferGetConstMappedRange(bRead, 0, n);
    memcpy(readback, m, n);
    wgpuBufferUnmap(bRead);
}

static void submit(WGPUCommandBuffer cb) {
    wgpuQueueSubmit(queue, 1, &cb);
    wgpuCommandBufferRelease(cb);
}

static void submit_and_read(WGPUCommandEncoder enc, bool read_all) {
    if (read_all)
        wgpuCommandEncoderCopyBufferToBuffer(enc, bA, 0, bRead, 0, READ_A);
    else
        wgpuCommandEncoderCopyBufferToBuffer(enc, bI, 0, bRead, 0, READ_I);
    WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
    wgpuCommandEncoderRelease(enc);
    submit(cb);
    read_result(read_all);
}

// the commands of a decode step at position i, reading back I (or with read_all, A)
static WGPUCommandBuffer enc_step(int i, bool read_all) {
    double                 te = now();
    WGPUCommandEncoder     enc = wgpuDeviceCreateCommandEncoder(dev, 0);
    WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(enc, 0);
    enc_pos = i;
    encode(pass, 0, ndec, 1);
    enc_pos = -1;
    wgpuComputePassEncoderEnd(pass);
    wgpuComputePassEncoderRelease(pass);
    if (read_all)
        wgpuCommandEncoderCopyBufferToBuffer(enc, bA, 0, bRead, 0, READ_A);
    else
        wgpuCommandEncoderCopyBufferToBuffer(enc, bI, 0, bRead, 0, READ_I);
    WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
    wgpuCommandEncoderRelease(enc);
    t_encode += now() - te;
    return cb;
}

// one token: tokens[0..i] known, token i at position i. While the GPU runs it, the commands of
// position i + 1 are encoded, for the step that most likely comes next.
static WGPUCommandBuffer next_cb;
static int               next_pos = -1;
static void              step(const int32_t* tokens, int i, bool read_all) {
    if (i >= MAX_CTX)
        die("position %d is past the context of %d", i, MAX_CTX);
    WGPUCommandBuffer cb = 0;
    if (next_cb && next_pos == i && !read_all)
        cb = next_cb;
    else if (next_cb)
        wgpuCommandBufferRelease(next_cb);
    next_cb = 0;
    if (!cb)
        cb = enc_step(i, read_all);
    uint32_t fr[2] = { (uint32_t)tokens[i], (uint32_t)i };
    wgpuQueueWriteBuffer(queue, bI, 0, fr, sizeof fr);
    if (qsa_dense(i)) {
        uint32_t z = 0;
        wgpuQueueWriteBuffer(queue, bI, I_SELN * 4, &z, 4);
    }
    // the n-gram gather (ple_t) reads the step's token where the decode loop has it
    wgpuQueueWriteBuffer(queue, bI, I_ARGMAX * 4, &tokens[i], 4);
    submit(cb);
    if (i + 1 < MAX_CTX && !getenv("Q4_NOAHEAD")) {
        next_cb = enc_step(i + 1, false);
        next_pos = i + 1;
    }
    read_result(read_all);
}

// tokens [i0, i0 + nt) at their positions in one chunk; the logits of the last
static void step_chunk(const int32_t* tokens, int i0, int nt, bool read_all) {
    if (nt < 1 || nt > TC)
        die("a chunk of %d tokens", nt);
    if (nops == ndec)
        die("no prefill ops: the v2 path has them");
    if (i0 + nt > MAX_CTX)
        die("position %d is past the context of %d", i0 + nt, MAX_CTX);
    uint32_t fr[3] = { 0, (uint32_t)i0, (uint32_t)nt };
    wgpuQueueWriteBuffer(queue, bI, 0, fr, sizeof fr);
    wgpuQueueWriteBuffer(queue, bI, I_TOKS * 4, tokens + i0, (size_t)nt * 4);
    wgpuQueueWriteBuffer(queue, bI, (uint64_t)(I_HIST + i0) * 4, tokens + i0, (size_t)nt * 4);
    Params cp = ops[copy_last].p;
    cp.x = T_RES + (uint32_t)(nt - 1) * HC_DIM;
    wgpuQueueWriteBuffer(queue, bP, (uint64_t)copy_last * 256, &cp, sizeof cp);
    WGPUCommandEncoder     enc = wgpuDeviceCreateCommandEncoder(dev, 0);
    WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(enc, 0);
    enc_pos0 = i0;
    enc_dense = use_sm && i0 + nt - 1 <= 2050; // QSA picks pools after (pos + 1) / 4 > 512
    _Static_assert(NS >= 2051, "S holds the cells of position 2050");
    encode(pass, ndec, nops, (uint32_t)nt);
    wgpuComputePassEncoderEnd(pass);
    wgpuComputePassEncoderRelease(pass);
    submit_and_read(enc, read_all);
}

static const char* op_names[] = {
    "",         "embed",     "mv",      "mv_id",    "hcnorm",  "hcmix",  "hcadd",  "gdn_conv",
    "gdn_norm", "gdn_delta", "gdn_out", "att_prep", "att",     "topk",   "swiglu", "moe_sum",
    "ple_gate", "ple_conv",  "copy",    "argmax",   "idx_key", "idx_sel"
};

// one token with a compute pass per op and GPU timestamps around each: the time per op, summed by
// label
static void profile_range(int from, int to, uint32_t nt);

// the GPU time of ops [from, to) in one pass, as a step runs them, the median of 9
static double pass_gpu_ms(int from, int to, uint32_t nt) {
    WGPUQuerySet qs = wgpuDeviceCreateQuerySet(
        dev, &(WGPUQuerySetDescriptor){ .type = WGPUQueryType_Timestamp, .count = 2 });
    WGPUBuffer qb = buffer("ts", 16, WGPUBufferUsage_QueryResolve | WGPUBufferUsage_CopySrc, false);
    WGPUBuffer qr = buffer("tsr", 16, WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst, false);
    double     ms[9];
    for (int r = 0; r < 9; r++) {
        WGPUCommandEncoder      enc = wgpuDeviceCreateCommandEncoder(dev, 0);
        WGPUPassTimestampWrites tw = {
            .querySet = qs, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1
        };
        WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(
            enc, &(WGPUComputePassDescriptor){ .timestampWrites = &tw });
        encode(pass, from, to, nt);
        wgpuComputePassEncoderEnd(pass);
        wgpuComputePassEncoderRelease(pass);
        wgpuCommandEncoderResolveQuerySet(enc, qs, 0, 2, qb, 0);
        wgpuCommandEncoderCopyBufferToBuffer(enc, qb, 0, qr, 0, 16);
        WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
        wgpuCommandEncoderRelease(enc);
        submit(cb);
        gwait(wgpuBufferMapAsync(
            qr,
            WGPUMapMode_Read,
            0,
            16,
            (WGPUBufferMapCallbackInfo){
                .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_map }));
        const uint64_t* ts = wgpuBufferGetConstMappedRange(qr, 0, 16);
        ms[r] = (double)(ts[1] - ts[0]) / 1e6;
        wgpuBufferUnmap(qr);
    }
    for (int a = 0; a < 9; a++)
        for (int b = a + 1; b < 9; b++)
            if (ms[b] < ms[a]) {
                double t = ms[a];
                ms[a] = ms[b];
                ms[b] = t;
            }
    return ms[4];
}

static void profile(const int32_t* tokens, int i) {
    uint32_t fr[2] = { (uint32_t)tokens[i], (uint32_t)i };
    wgpuQueueWriteBuffer(queue, bI, 0, fr, sizeof fr);
    enc_pos = i;
    printf("a whole step on the GPU: %.2f ms\n", pass_gpu_ms(0, ndec, 1));
    enc_pos = -1;
    profile_range(0, ndec, 1);
}

// ops [from, to) with nt tokens, a compute pass each with timestamps: the time per op, summed by
// label
static void profile_range(int from, int to, uint32_t nt) {
    int          nprof = to - from;
    WGPUQuerySet qs = wgpuDeviceCreateQuerySet(
        dev, &(WGPUQuerySetDescriptor){ .type = WGPUQueryType_Timestamp, .count = 2 * nprof });
    WGPUBuffer qb = buffer(
        "ts", 16 * nprof, WGPUBufferUsage_QueryResolve | WGPUBufferUsage_CopySrc, false);
    WGPUBuffer qr = buffer(
        "tsr", 16 * nprof, WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst, false);
    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(dev, 0);
    // Q4_PROFREP=R: each op R times in its pass, which averages over the timer's coarse ticks
    int reps = getenv("Q4_PROFREP") ? atoi(getenv("Q4_PROFREP")) : 1;
    for (int j = 0; j < nprof; j++) {
        WGPUPassTimestampWrites tw = {
            .querySet = qs, .beginningOfPassWriteIndex = 2 * j, .endOfPassWriteIndex = 2 * j + 1
        };
        WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(
            enc, &(WGPUComputePassDescriptor){ .timestampWrites = &tw });
        for (int r = 0; r < reps; r++)
            encode(pass, from + j, from + j + 1, nt);
        wgpuComputePassEncoderEnd(pass);
        wgpuComputePassEncoderRelease(pass);
    }
    wgpuCommandEncoderResolveQuerySet(enc, qs, 0, 2 * nprof, qb, 0);
    wgpuCommandEncoderCopyBufferToBuffer(enc, qb, 0, qr, 0, 16 * nprof);
    WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
    wgpuQueueSubmit(queue, 1, &cb);
    gwait(wgpuBufferMapAsync(
        qr,
        WGPUMapMode_Read,
        0,
        16 * nprof,
        (WGPUBufferMapCallbackInfo){ .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_map }));
    const uint64_t* ts = wgpuBufferGetConstMappedRange(qr, 0, 16 * nprof);
    // sums by label (mv by tensor kind, the rest by op)
    enum { NL = 256 };
    static char   lab[NL][64];
    static double tot[NL];
    static int    cnt[NL];
    int           nl = 0;
    double        all = 0;
    for (int j = 0; j < nprof; j++) {
        int    k = from + j;
        double us = (double)(ts[2 * j + 1] - ts[2 * j]) / 1000.0 / reps;
        all += us;
        char key[64];
        if (ops[k].label[0])
            snprintf(key, sizeof key, "%s", ops[k].label);
        else if (ops[k].pl != PL_MAIN)
            snprintf(key, sizeof key, "%s", pl_names[ops[k].pl]);
        else
            snprintf(key, sizeof key, "%s", op_names[ops[k].p.op]);
        int j = 0;
        while (j < nl && strcmp(lab[j], key))
            j++;
        if (j == nl && nl < NL) {
            snprintf(lab[nl], 64, "%s", key);
            tot[nl] = 0;
            cnt[nl] = 0;
            nl++;
        }
        tot[j] += us;
        cnt[j]++;
    }
    wgpuBufferUnmap(qr);
    for (int a = 0; a < nl; a++)
        for (int b = a + 1; b < nl; b++)
            if (tot[b] > tot[a]) {
                double t = tot[a];
                tot[a] = tot[b];
                tot[b] = t;
                int c = cnt[a];
                cnt[a] = cnt[b];
                cnt[b] = c;
                char l[64];
                memcpy(l, lab[a], 64);
                memcpy(lab[a], lab[b], 64);
                memcpy(lab[b], l, 64);
            }
    printf("GPU time of %u tokens: %.2f ms over %d ops\n", nt, all / 1000, nprof);
    for (int a = 0; a < nl; a++)
        printf("  %8.1f us  %5.1f%%  x%-4d %s\n", tot[a], 100 * tot[a] / all, cnt[a], lab[a]);
}

static int32_t* read_tokens(const char* path, int* n) {
    char* s = read_file(path, 0);
    if (!s)
        die("read %s", path);
    int      cap = 1024, k = 0;
    int32_t* t = malloc(cap * 4);
    for (char* p = s; *p;) {
        char* e;
        long  v = strtol(p, &e, 10);
        if (e == p) {
            p++;
            continue;
        }
        if (k == cap)
            t = realloc(t, (cap *= 2) * 4);
        t[k++] = (int32_t)v;
        p = e;
    }
    free(s);
    *n = k;
    return t;
}

static float* read_f32(const char* path, size_t* n) {
    size_t len;
    char*  b = read_file(path, &len);
    if (!b)
        return 0;
    *n = len / 4;
    return (float*)b;
}

// relative error |a-b| / |b| over n values
static double rel_err(const float* a, const float* b, int n) {
    double d = 0, r = 0;
    for (int i = 0; i < n; i++) {
        d += (double)(a[i] - b[i]) * (a[i] - b[i]);
        r += (double)b[i] * b[i];
    }
    return sqrt(d / (r + 1e-30));
}

static int argmax(const float* v, int n) {
    int b = 0;
    for (int i = 1; i < n; i++)
        if (v[i] > v[b])
            b = i;
    return b;
}

// layer l's attention for the token at position pos in double precision, from llama.cpp's q
// (Qcur), its gate (gate_sigmoid) and this engine's KV cache: against llama.cpp's attn_gated
// and this engine's (the probe copy)
static void attn_probe(const char* dir, int pos, int l) {
    char   path[1024];
    size_t nq, ng, no;
    snprintf(path, sizeof path, "%s/t/Qcur-%d.f32", dir, l);
    float* q = read_f32(path, &nq);
    snprintf(path, sizeof path, "%s/t/gate_sigmoid-%d.f32", dir, l);
    float* gs = read_f32(path, &ng);
    snprintf(path, sizeof path, "%s/t/attn_gated-%d.f32", dir, l);
    float* ro = read_f32(path, &no);
    if (!q || !gs || !ro) {
        printf("\n   probe: no Qcur/gate_sigmoid/attn_gated for layer %d", l);
        return;
    }
    int        la = fa_index[l];
    uint64_t   n = (uint64_t)(pos + 1) * 512 * 4;
    WGPUBuffer rb = buffer("kvread", n, WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst, false);
    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(dev, 0);
    wgpuCommandEncoderCopyBufferToBuffer(enc, bKV, (uint64_t)la * MAX_CTX * 512 * 4, rb, 0, n);
    WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
    wgpuQueueSubmit(queue, 1, &cb);
    gwait(wgpuBufferMapAsync(
        rb,
        WGPUMapMode_Read,
        0,
        n,
        (WGPUBufferMapCallbackInfo){ .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_map }));
    const uint16_t* kv = wgpuBufferGetConstMappedRange(rb, 0, n);
    const float*    mine = readback + A_SNAP + N_LAYER * HC_DIM + 4096;
    double          em = 0, er = 0, nn = 0;
    double*         sc = malloc((size_t)(pos + 1) * sizeof(double));
    for (int h = 0; h < N_HEAD; h++) {
        int    kh = h / 8;
        double mx = -1e300, tot = 0;
        for (int j = 0; j <= pos; j++) {
            double d = 0;
            for (int i = 0; i < 256; i++)
                d += (double)q[h * 256 + i] * f16f(kv[(size_t)j * 1024 + kh * 256 + i]);
            sc[j] = d / 16.0;
            if (sc[j] > mx)
                mx = sc[j];
        }
        for (int j = 0; j <= pos; j++) {
            sc[j] = exp(sc[j] - mx);
            tot += sc[j];
        }
        for (int i = 0; i < 256; i++) {
            double o = 0;
            for (int j = 0; j <= pos; j++)
                o += sc[j] * f16f(kv[(size_t)j * 1024 + 512 + kh * 256 + i]);
            o = o / tot * gs[h * 256 + i];
            em += (mine[h * 256 + i] - o) * (mine[h * 256 + i] - o);
            er += (ro[h * 256 + i] - o) * (ro[h * 256 + i] - o);
            nn += o * o;
        }
    }
    free(sc);
    wgpuBufferUnmap(rb);
    printf(
        "\n   probe layer %d attention vs f64: this engine rel %.2e, llama.cpp rel %.2e",
        l,
        sqrt(em / nn),
        sqrt(er / nn));
}

// bwtest: the bandwidth a shader reads weights at: layer 0's buffer, with run lengths and
// workgroup counts
static void bwtest(void) {
    WGPUQuerySet qs = wgpuDeviceCreateQuerySet(
        dev, &(WGPUQuerySetDescriptor){ .type = WGPUQueryType_Timestamp, .count = 2 });
    WGPUBuffer qb = buffer("ts", 16, WGPUBufferUsage_QueryResolve | WGPUBufferUsage_CopySrc, false);
    WGPUBuffer qr = buffer("tsr", 16, WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst, false);
    uint32_t   nvec = (uint32_t)(wb[0].size / 16);
    uint32_t   runs[] = { 256, 1024, 4096 };
    uint32_t   wgs[] = { 80, 320, 1280, 5120 };
    for (int a = 0; a < 3; a++)
        for (int b = 0; b < 4; b++) {
            Params pr = { 0 };
            pr.n = nvec;
            pr.k = runs[a];
            pr.w = 0;
            pr.y = A_SC;
            wgpuQueueWriteBuffer(queue, bP, 0, &pr, sizeof pr);
            double best = 1e9;
            for (int rep = 0; rep < 3; rep++) {
                WGPUCommandEncoder      enc = wgpuDeviceCreateCommandEncoder(dev, 0);
                WGPUPassTimestampWrites tw = {
                    .querySet = qs, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1
                };
                WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(
                    enc, &(WGPUComputePassDescriptor){ .timestampWrites = &tw });
                wgpuComputePassEncoderSetPipeline(pass, pipelines[PL_BW]);
                uint32_t off = 0;
                wgpuComputePassEncoderSetBindGroup(pass, 0, bg[0], 1, &off);
                wgpuComputePassEncoderDispatchWorkgroups(pass, wgs[b], 1, 1);
                wgpuComputePassEncoderEnd(pass);
                wgpuCommandEncoderResolveQuerySet(enc, qs, 0, 2, qb, 0);
                wgpuCommandEncoderCopyBufferToBuffer(enc, qb, 0, qr, 0, 16);
                WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
                wgpuQueueSubmit(queue, 1, &cb);
                gwait(wgpuBufferMapAsync(
                    qr,
                    WGPUMapMode_Read,
                    0,
                    16,
                    (WGPUBufferMapCallbackInfo){
                        .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_map }));
                const uint64_t* ts = wgpuBufferGetConstMappedRange(qr, 0, 16);
                double          sec = (double)(ts[1] - ts[0]) * 1e-9;
                wgpuBufferUnmap(qr);
                if (sec < best)
                    best = sec;
            }
            printf(
                "run %5u vectors, %5u workgroups: %.1f GB/s\n",
                runs[a],
                wgs[b],
                (double)nvec * 16 / best / 1e9);
        }
    // the cost of a dispatch: 500 in one pass that read little, of 1 and of 64 workgroups
    uint32_t ns[] = { 1, 64, 512 };
    for (int b = 0; b < 3; b++) {
        Params pr = { 0 };
        pr.n = 4096 * ns[b];
        pr.k = 4096;
        pr.w = 0;
        pr.y = A_SC;
        wgpuQueueWriteBuffer(queue, bP, 0, &pr, sizeof pr);
        double best = 1e9;
        for (int rep = 0; rep < 3; rep++) {
            WGPUCommandEncoder      enc = wgpuDeviceCreateCommandEncoder(dev, 0);
            WGPUPassTimestampWrites tw = {
                .querySet = qs, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1
            };
            WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(
                enc, &(WGPUComputePassDescriptor){ .timestampWrites = &tw });
            wgpuComputePassEncoderSetPipeline(pass, pipelines[PL_BW]);
            for (int k = 0; k < 500; k++) {
                uint32_t off = 0;
                wgpuComputePassEncoderSetBindGroup(pass, 0, bg[k % 40], 1, &off);
                wgpuComputePassEncoderDispatchWorkgroups(pass, ns[b], 1, 1);
            }
            wgpuComputePassEncoderEnd(pass);
            wgpuCommandEncoderResolveQuerySet(enc, qs, 0, 2, qb, 0);
            wgpuCommandEncoderCopyBufferToBuffer(enc, qb, 0, qr, 0, 16);
            WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
            wgpuQueueSubmit(queue, 1, &cb);
            gwait(wgpuBufferMapAsync(
                qr,
                WGPUMapMode_Read,
                0,
                16,
                (WGPUBufferMapCallbackInfo){
                    .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_map }));
            const uint64_t* ts = wgpuBufferGetConstMappedRange(qr, 0, 16);
            double          sec = (double)(ts[1] - ts[0]) * 1e-9;
            wgpuBufferUnmap(qr);
            if (sec < best)
                best = sec;
        }
        printf(
            "500 dispatches of %3u workgroups (each 64 KiB): %.2f ms, %.1f us each\n",
            ns[b],
            best * 1e3,
            best * 1e6 / 500);
    }
}

// mvtest: the bandwidth of the mvm entry point on whole tensors of layer 0 (Q4_K and Q6_K) and the
// output matrix, best of 5
// disptest: the GPU time of 480 tiny dispatches (one workgroup of the head's argmax-sized hcnorm,
// say) in one pass: the same pipeline and bind group, then switching pipelines, then switching
// bind groups, the costs a decode token's 481 dispatches carry besides their work
static void disptest(void) {
    WGPUQuerySet qs = wgpuDeviceCreateQuerySet(
        dev, &(WGPUQuerySetDescriptor){ .type = WGPUQueryType_Timestamp, .count = 2 });
    WGPUBuffer qb = buffer("ts", 16, WGPUBufferUsage_QueryResolve | WGPUBufferUsage_CopySrc, false);
    WGPUBuffer qr = buffer("tsr", 16, WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst, false);
    // two small ops of the decode list: the first PL_MAIN op (embed) and the first att_c
    int ka = 0, kb = -1;
    for (int k = 0; k < ndec; k++)
        if (ops[k].pl == PL_ATT_C) {
            kb = k;
            break;
        }
    if (kb < 0)
        die("disptest: no att_c op");
    const char* mode[] = { "same op", "two pipelines", "two bind groups" };
    for (int m = 0; m < 3; m++) {
        double best = 1e9;
        for (int rep = 0; rep < 5; rep++) {
            WGPUCommandEncoder      enc = wgpuDeviceCreateCommandEncoder(dev, 0);
            WGPUPassTimestampWrites tw = {
                .querySet = qs, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1
            };
            WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(
                enc, &(WGPUComputePassDescriptor){ .timestampWrites = &tw });
            for (int r = 0; r < 480; r++) {
                int      k = m == 1 && (r & 1) ? kb : ka;
                uint32_t off = (uint32_t)k * 256;
                wgpuComputePassEncoderSetPipeline(pass, pipelines[ops[k].pl]);
                wgpuComputePassEncoderSetBindGroup(
                    pass, 0, bg[m == 2 ? (r & 1 ? 5 : 6) : ops[k].wsel], 1, &off);
                wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
            }
            wgpuComputePassEncoderEnd(pass);
            wgpuComputePassEncoderRelease(pass);
            wgpuCommandEncoderResolveQuerySet(enc, qs, 0, 2, qb, 0);
            wgpuCommandEncoderCopyBufferToBuffer(enc, qb, 0, qr, 0, 16);
            WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
            wgpuCommandEncoderRelease(enc);
            submit(cb);
            gwait(wgpuBufferMapAsync(
                qr,
                WGPUMapMode_Read,
                0,
                16,
                (WGPUBufferMapCallbackInfo){
                    .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_map }));
            const uint64_t* ts = wgpuBufferGetConstMappedRange(qr, 0, 16);
            double          us = (double)(ts[1] - ts[0]) / 1000.0 / 480;
            wgpuBufferUnmap(qr);
            if (us < best)
                best = us;
        }
        printf("%-16s %.2f us a dispatch\n", mode[m], best);
    }
}

static void mvtest(void) {
    WGPUQuerySet qs = wgpuDeviceCreateQuerySet(
        dev, &(WGPUQuerySetDescriptor){ .type = WGPUQueryType_Timestamp, .count = 2 });
    WGPUBuffer qb = buffer("ts", 16, WGPUBufferUsage_QueryResolve | WGPUBufferUsage_CopySrc, false);
    WGPUBuffer qr = buffer("tsr", 16, WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst, false);
    struct {
        int         l;
        const char* name;
        uint32_t    k, rows;
    } tests[] = {
        { 0, "ffn_gate_exps.weight", 2048, 512 * 256 },
        { 0, "attn_qkv_gate.weight", 2048, 12288 },
        { 5, "attn_qkv_gate.weight", 2048, 12288 },
        { 0, "ffn_down_exps.weight", 512, 2048 * 256 },
        { 5, "ffn_down_exps.weight", 512, 2048 * 256 },
        { N_LAYER, "output.weight", 2048, N_VOCAB },
        { 0, "ssm_out.weight", 4096, 2048 },
        { 0, "ffn_gate_exps.weight", 2048, 512 * 9 },
        { 0, "ffn_down_exps.weight", 512, 2048 * 9 },
        { 3, "attn_q.weight", 2048, 8192 },
    };
    enum { MVREP = 20 };
    for (size_t ti = 0; ti < sizeof tests / sizeof tests[0]; ti++) {
        // as mvm2 builds it; K above 2048 runs in mvadd, which this does not time
        if (tests[ti].k > 2048)
            continue;
        Op o = { 0 };
        o.pl = PL_MVM;
        o.p.k = tests[ti].k;
        o.p.x = A_MIX;
        o.p.g = 1;
        uint32_t wg = 0;
        nops = 0;
        Op* op_ = op(tests[ti].l, 0, 0, 1);
        *op_ = o;
        op_->wsel = tests[ti].l;
        wg = seg_nr(
            op_, 0, tests[ti].l, tests[ti].name, tests[ti].rows, tests[ti].k, A_SC + 0, 0, mv_nr());
        op_->p.n = wg;
        if (wg > mv_wgs())
            wg = mv_wgs();
        wgpuQueueWriteBuffer(queue, bP, 0, &op_->p, sizeof op_->p);
        Packed* pk = wfind(tests[ti].l, tests[ti].name);
        Tensor* t = 0;
        char    gname[128];
        if (tests[ti].l == N_LAYER)
            snprintf(gname, sizeof gname, "%s", tests[ti].name);
        else
            snprintf(gname, sizeof gname, "blk.%d.%s", tests[ti].l, tests[ti].name);
        t = gguf_find(&G, gname);
        double bytes = (double)gg_bytes(t) * tests[ti].rows / t->ne[1] / (t->nd > 2 ? t->ne[2] : 1);
        double best = 1e9;
        for (int rep = 0; rep < 5; rep++) {
            WGPUCommandEncoder      enc = wgpuDeviceCreateCommandEncoder(dev, 0);
            WGPUPassTimestampWrites tw = {
                .querySet = qs, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1
            };
            WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(
                enc, &(WGPUComputePassDescriptor){ .timestampWrites = &tw });
            wgpuComputePassEncoderSetPipeline(pass, pipelines[PL_MVM]);
            uint32_t off = 0;
            wgpuComputePassEncoderSetBindGroup(pass, 0, bg[tests[ti].l], 1, &off);
            for (int r = 0; r < MVREP; r++)
                wgpuComputePassEncoderDispatchWorkgroups(pass, wg, 1, 1);
            wgpuComputePassEncoderEnd(pass);
            wgpuCommandEncoderResolveQuerySet(enc, qs, 0, 2, qb, 0);
            wgpuCommandEncoderCopyBufferToBuffer(enc, qb, 0, qr, 0, 16);
            WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
            wgpuQueueSubmit(queue, 1, &cb);
            gwait(wgpuBufferMapAsync(
                qr,
                WGPUMapMode_Read,
                0,
                16,
                (WGPUBufferMapCallbackInfo){
                    .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_map }));
            const uint64_t* ts = wgpuBufferGetConstMappedRange(qr, 0, 16);
            double          sec = (double)(ts[1] - ts[0]) * 1e-9 / MVREP;
            wgpuBufferUnmap(qr);
            if (sec < best)
                best = sec;
        }
        printf(
            "%-22s layer %2d type %u %6u x %4u: %7.1f us, %.1f GB/s\n",
            tests[ti].name,
            tests[ti].l,
            pk->type,
            tests[ti].rows,
            tests[ti].k,
            best * 1e6,
            bytes / best / 1e9);
    }
}

static void check(const char* dir) {
    char path[1024];
    snprintf(path, sizeof path, "%s/tokens.txt", dir);
    int      n;
    int32_t* tok = read_tokens(path, &n);
    int      from = 0;
    snprintf(path, sizeof path, "%s/from.txt", dir);
    char* fs = read_file(path, 0);
    if (fs) {
        from = atoi(fs);
        free(fs);
    }
    snprintf(path, sizeof path, "%s/logits.f32", dir);
    size_t nl;
    float* ref = read_f32(path, &nl);
    if (!ref || nl < (size_t)(n - from) * N_VOCAB)
        die("%s: want %d rows of logits", path, n - from);
    float* llast[N_LAYER] = { 0 };
    for (int l = 0; l < N_LAYER; l++) {
        size_t m;
        snprintf(path, sizeof path, "%s/t/l_last-%d.f32", dir, l);
        llast[l] = read_f32(path, &m);
        if (llast[l] && m != (size_t)(n - from) * HC_DIM) {
            fprintf(stderr, "%s: %zu floats, want %d\n", path, m, (n - from) * HC_DIM);
            llast[l] = 0;
        }
    }
    int    agree = 0, compared = 0;
    double worst = 0;
    // Q4_CHUNK=C: positions before n - 8 in chunks of C (compared at each chunk's last), then
    // one at a time
    int chunk = getenv("Q4_CHUNK") ? atoi(getenv("Q4_CHUNK")) : 0;
    int pre = chunk > 0 ? n - 8 : 0;
    for (int i = 0; i < n; i++) {
        if (i < pre) {
            int c = pre - i < chunk ? pre - i : chunk;
            step_chunk(tok, i, c, i + c - 1 >= from);
            i += c - 1;
        } else {
            step(tok, i, i >= from);
        }
        if (i < from)
            continue;
        compared++;
        const float* lg = readback + A_LOGITS;
        const float* rl = ref + (size_t)(i - from) * N_VOCAB;
        int          a = argmax(lg, N_VOCAB), b = argmax(rl, N_VOCAB);
        agree += a == b;
        double e = rel_err(lg, rl, N_VOCAB);
        if (e > worst)
            worst = e;
        double maxd = 0;
        for (int v = 0; v < N_VOCAB; v++)
            maxd = fmax(maxd, fabs(lg[v] - rl[v]));
        printf(
            "pos %3d tok %6d: top %6d ref %6d %s  logits rel %.2e max|d| %.3f",
            i,
            tok[i],
            a,
            b,
            a == b ? "same" : "DIFF",
            e,
            maxd);
        if (getenv("Q4_PROBE_L") && compared == 1)
            attn_probe(dir, i, atoi(getenv("Q4_PROBE_L")));
        if (pre == 0 && (i < from + 3 || e > 0.05)) {
            printf("\n   layers rel:");
            for (int l = 0; l < N_LAYER; l++)
                if (llast[l])
                    printf(
                        " %d:%.1e",
                        l,
                        rel_err(
                            readback + A_SNAP + l * HC_DIM,
                            llast[l] + (size_t)(i - from) * HC_DIM,
                            HC_DIM));
        }
        printf("\n");
    }
    printf("top-1 agrees at %d of %d positions; worst logits rel %.2e\n", agree, compared, worst);
}

// clears what a sequence carries from token to token: the DeltaNet and convolution states, the
// PLE history and QSA's keys. The KV cells and the pooled keys are written before they are read.
static void reset_state(void) {
    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(dev, 0);
    wgpuCommandEncoderClearBuffer(enc, bD, 0, D_BYTES);
    wgpuCommandEncoderClearBuffer(enc, bS, 0, (uint64_t)S_SIZE * 4);
    WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
    wgpuQueueSubmit(queue, 1, &cb);
    wgpuCommandBufferRelease(cb);
    wgpuCommandEncoderRelease(enc);
}

// a decode step at position p in two command buffers: a, the embedding of the token the step
// before chose (I_ARGMAX) and layer 0, which the GPU can run before the CPU has read that token;
// b, the rest, after the CPU has written the token's n-gram rows, reading back I
static WGPUCommandBuffer enc_dec(int p, bool first) {
    double                 te = now();
    WGPUCommandEncoder     enc = wgpuDeviceCreateCommandEncoder(dev, 0);
    WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(enc, 0);
    enc_pos = p;
    if (first) {
        encode(pass, emb_argmax, emb_argmax + 1, 1);
        encode(pass, 1, dec_split, 1);
    } else {
        encode(pass, dec_split, ndec, 1);
    }
    enc_pos = -1;
    wgpuComputePassEncoderEnd(pass);
    wgpuComputePassEncoderRelease(pass);
    if (!first)
        wgpuCommandEncoderCopyBufferToBuffer(enc, bI, 0, bRead, 0, READ_I);
    WGPUCommandBuffer cb = wgpuCommandEncoderFinish(enc, 0);
    wgpuCommandEncoderRelease(enc);
    t_encode += now() - te;
    return cb;
}

static void submit_a(int p) {
    uint32_t pos = (uint32_t)p;
    wgpuQueueWriteBuffer(queue, bI, I_POS * 4, &pos, 4);
    submit(enc_dec(p, true));
}

// greedy decoding after positions [0, total) are in the state and I_ARGMAX holds the next token:
// up to maxt tokens into seq[total..], to an end-of-generation token with stop; each also to emit.
// Returns the tokens made. The step after the last token's is started and left unused.
static int decode(
    int32_t* seq, int total, int maxt, bool stop, void (*emit)(int32_t, void*), void* u) {
    int32_t x = (int32_t)((uint32_t*)readback)[I_ARGMAX];
    int     p = total, n = 0;
    if (maxt <= 0)
        return 0;
    seq[p] = x;
    n = 1;
    if (emit)
        emit(x, u);
    if ((stop && tok_eog(x)) || n == maxt || p + 1 >= MAX_CTX)
        return n;
    submit_a(p);
    for (;;) {
        if (qsa_dense(p)) {
            uint32_t z = 0;
            wgpuQueueWriteBuffer(queue, bI, I_SELN * 4, &z, 4);
        }
        submit(enc_dec(p, false));
        double     tw = now();
        WGPUFuture f = wgpuBufferMapAsync(
            bRead,
            WGPUMapMode_Read,
            0,
            READ_I,
            (WGPUBufferMapCallbackInfo){
                .mode = WGPUCallbackMode_WaitAnyOnly, .callback = on_map });
        bool more = n + 1 < maxt && p + 2 < MAX_CTX;
        if (more)
            submit_a(p + 1);
        gwait(f);
        t_wait += now() - tw;
        memcpy(readback, wgpuBufferGetConstMappedRange(bRead, 0, READ_I), READ_I);
        wgpuBufferUnmap(bRead);
        x = (int32_t)((uint32_t*)readback)[I_ARGMAX];
        seq[++p] = x;
        n++;
        if (emit)
            emit(x, u);
        if ((stop && tok_eog(x)) || !more)
            return n;
    }
}

// Q4_IDS=1: each token's id and a space, as tests.llm_engine prints them, in place of its text
static void emit_stdout(int32_t t, void* u) {
    (void)u;
    char txt[256];
    if (getenv("Q4_IDS"))
        printf("%d ", t);
    else
        fwrite(txt, 1, tok_piece(t, txt, sizeof txt), stdout);
    fflush(stdout);
}

// Q4_OPS=FILE: the op list as sys.llm.ops.digest hashes it, each op's record and then its entry
// point, bind group, grid and chunk grid and whether it is big as u32s, for shasum -a 256
static void dump_ops(const char* path) {
    FILE* f = fopen(path, "wb");
    if (!f)
        die("open %s", path);
    for (int i = 0; i < nops; i++) {
        const Op* o = &ops[i];
        uint32_t  t[8] = { (uint32_t)o->pl,  (uint32_t)o->wsel, o->gx, o->gy, o->gz,
                           (uint32_t)o->gxm, (uint32_t)o->gym,  o->big };
        if (fwrite(&o->p, sizeof o->p, 1, f) != 1 || fwrite(t, sizeof t, 1, f) != 1)
            die("write %s", path);
    }
    fclose(f);
}

// greedy generation after the given tokens, with timing; Q4_CHUNK=C runs the prompt in chunks
static void gen(int32_t* tok, int n, int ngen) {
    int32_t* seq = malloc((n + ngen + 1) * 4);
    memcpy(seq, tok, n * 4);
    int chunk = getenv("Q4_CHUNK") ? atoi(getenv("Q4_CHUNK")) : 0;
    // Q4_REPEAT=R: the prompt R - 1 more times first, from a cleared state, each timed
    for (int r = 1; getenv("Q4_REPEAT") && r < atoi(getenv("Q4_REPEAT")); r++) {
        double tr = now();
        for (int i = 0; i < n;) {
            int c = n - i < chunk ? n - i : chunk;
            if (c > 1) {
                step_chunk(seq, i, c, false);
                i += c;
            } else {
                step(seq, i, false);
                i++;
            }
        }
        printf("prompt run %d: %.3f s\n", r, now() - tr);
        reset_state();
        if (getenv("Q4_SLEEP"))
            usleep((useconds_t)atoi(getenv("Q4_SLEEP")) * 1000); // ms idle before the next
    }
    double t0 = now();
    for (int i = 0; i < n;) {
        int c = n - i < chunk ? n - i : chunk;
        if (c > 1) {
            step_chunk(seq, i, c, false);
            i += c;
        } else {
            step(seq, i, false);
            i++;
        }
    }
    double t1 = now();
    int    total = n + decode(seq, n, ngen, false, emit_stdout, 0);
    double t2 = now();
    if (getenv("Q4_PROF")) {
        profile(seq, total - 1);
        if (chunk > 1 && nops > ndec) {
            printf(
                "a whole chunk of %d on the GPU: %.2f ms\n",
                chunk,
                pass_gpu_ms(ndec, nops, (uint32_t)chunk));
            profile_range(ndec, nops, (uint32_t)chunk);
        }
    }
    if (getenv("Q4_CPUCHECK")) {
        step(seq, total - 1, true);
        const float* a = readback;
        cpu_mv_check("output.weight", a + A_MIX, a + A_LOGITS, 1);
        cpu_mv_check("output_hc_up.weight", a + A_LOI, a + A_HG, 1);
    }
    printf(
        "\nprompt %d tokens in %.2f s (%.1f tok/s); %d generated in %.2f s: %.2f tok/s\n",
        n,
        t1 - t0,
        n / (t1 - t0 + 1e-9),
        ngen,
        t2 - t1,
        (ngen - 1) / (t2 - t1));
    printf(
        "CPU a token: %.2f ms encoding, %.2f ms waiting for the GPU\n",
        t_encode * 1e3 / (n + ngen),
        t_wait * 1e3 / (n + ngen));
}

static void tok_load(void) {
    const char* err = tok_init(&(TokVocab){
        (const uint8_t* const*)G.vocab,
        G.ttypes,
        G.nvocab,
        (const uint8_t* const*)G.merges,
        G.nmerges,
        G.pre,
        gguf_u32(&G, "tokenizer.ggml.eos_token_id") });
    if (err)
        die("tokenizer: %s", err);
}

// the tokens of a text, as llama-tokenize --ids prints them; with special, control tokens written
// as text are those tokens (llama-tokenize's default), without, their text is text like any other
static void tok_print(const char* text, size_t len, bool special, FILE* out) {
    int32_t* t = malloc((len + 1) * 4);
    int      n = tok_encode(text, len, special, t, (int)len + 1);
    fprintf(out, "[");
    for (int i = 0; i < n; i++)
        fprintf(out, i ? ", %d" : "%d", t[i]);
    fprintf(out, "]\n");
    free(t);
}

static char* read_all(FILE* f, size_t* len) {
    size_t cap = 1 << 16, n = 0;
    char*  b = malloc(cap);
    for (size_t k; (k = fread(b + n, 1, cap - n, f)) > 0;)
        if ((n += k) == cap)
            b = realloc(b, cap *= 2);
    *len = n;
    return b;
}

// serve: "ready", then requests on stdin and replies on stdout, one at a time, for serve.py.
//   gen MAX N\n + N bytes of prompt  ->  ok PROMPT GENERATED stop|length PREFILL_S DECODE_S N\n
//                                       + N bytes
//   tok N\n + N bytes                ->  the tokens, as tok_print
// A prompt that does not fit the context gets "err ...".
// a reply's text as it is made
typedef struct {
    char*  b;
    size_t cap, n;
} Out;
static void emit_out(int32_t t, void* u) {
    Out* o = u;
    if (tok_eog(t))
        return;
    if (o->n + 256 > o->cap)
        o->b = realloc(o->b, o->cap *= 2);
    o->n += tok_piece(t, o->b + o->n, 256);
}

static void serve(void) {
    int32_t* seq = malloc((MAX_CTX + 1) * 4);
    size_t   ocap = 1 << 16;
    char *   out = malloc(ocap), line[128];
    printf("ready\n");
    fflush(stdout);
    while (fgets(line, sizeof line, stdin)) {
        int    maxt = 0;
        size_t nb = 0;
        bool   isgen = sscanf(line, "gen %d %zu", &maxt, &nb) == 2;
        if (!isgen && sscanf(line, "tok %zu", &nb) != 1)
            die("serve: bad request %s", line);
        char* text = malloc(nb + 1);
        if (fread(text, 1, nb, stdin) != nb)
            die("serve: short request");
        if (!isgen) {
            tok_print(text, nb, true, stdout);
            fflush(stdout);
            free(text);
            continue;
        }
        int n = tok_encode(text, nb, true, seq, MAX_CTX);
        free(text);
        if (n >= MAX_CTX || n == 0) {
            printf("err the prompt has %d tokens; the context holds %d\n", n, MAX_CTX);
            fflush(stdout);
            continue;
        }
        reset_state();
        double t0 = now();
        for (int i = 0; i < n;) {
            int c = n - i < TC ? n - i : TC;
            step_chunk(seq, i, c, false);
            i += c;
        }
        double t1 = now();
        Out    o = { out, ocap, 0 };
        int    ngen = decode(seq, n, maxt < MAX_CTX - n ? maxt : MAX_CTX - n, true, emit_out, &o);
        out = o.b;
        ocap = o.cap;
        size_t      olen = o.n;
        const char* fin = tok_eog(seq[n + ngen - 1]) ? "stop" : "length";
        fprintf(stderr, "q4: prompt %d tokens in %.3f s\n", n, t1 - t0);
        printf("ok %d %d %s %.3f %.3f %zu\n", n, ngen, fin, t1 - t0, now() - t1, olen);
        fwrite(out, 1, olen, stdout);
        fflush(stdout);
    }
}

int main(int argc, char** argv) {
    if (argc < 2)
        die("usage: q4 info | check MODEL DUMPDIR | gen MODEL N PROMPT | serve MODEL | tok MODEL "
            "[-nospecial]");
    // the shaders are the llm cell's (src/sys/llm), found from where q4 is built (tools/qwen4)
    static char wgsl_default[1024];
    const char* slash = strrchr(argv[0], '/');
    snprintf(
        wgsl_default,
        sizeof wgsl_default,
        "%.*s../../src/sys/llm/qwen4.wgsl",
        slash ? (int)(slash - argv[0] + 1) : 0,
        argv[0]);
    const char* wgsl = getenv("Q4_WGSL") ? getenv("Q4_WGSL") : wgsl_default;
    argv1 = argv[1];
    if (!strcmp(argv[1], "info")) {
        gpu_init(true);
        return 0;
    }
    // gen MODEL N with Q4_TOKFILE set takes its prompt from that file
    if (!strcmp(argv[1], "compile")) {
        gpu_init(false);
        nops = 1;
        upload_params();
        for (int l = 0; l <= N_LAYER; l++) {
            wb[l].size = 256;
            wb[l].buf = buffer("w", 256, WGPUBufferUsage_Storage, false);
        }
        for (int g = 0; g < PLE_GROUPS; g++) {
            ple_size[g] = 256;
            ple_buf[g] = buffer("ple", 256, WGPUBufferUsage_Storage, false);
        }
        gpu_build(wgsl);
        queue_wait();
        printf("compiled %s\n", wgsl);
        return 0;
    }
    if (argc < 3)
        die("no model");
    // tok MODEL [-nospecial] < text: the tokens, without the GPU; -nospecial reads control tokens'
    // names as text, as chat does a message's (tools/qwen4/tokcheck.py)
    if (!strcmp(argv[1], "tok")) {
        gguf_open(&G, argv[2]);
        tok_load();
        size_t len;
        char*  text = read_all(stdin, &len);
        tok_print(text, len, !(argc > 3 && !strcmp(argv[3], "-nospecial")), stdout);
        return 0;
    }
    gpu_init(false);
    load_model(argv[2]);
    tok_load();
    readback = malloc(READ_A);
    bool snaps = !strcmp(argv[1], "check");
    int  ver = getenv("Q4_V") ? atoi(getenv("Q4_V")) : 2;
    if (ver == 1)
        build_ops(snaps);
    else
        build_ops_v2(snaps);
    ndec = nops;
    if (ver == 2)
        build_chunk_ops();
    // the decode loop's first op: the embedding of the token the step before chose, read on the GPU
    emb_argmax = nops;
    *op(N_LAYER, 0, 0, 1) = ops[0];
    ops[emb_argmax].p.c = I_ARGMAX;
    // where the steps that the decode loop submits before it has the token end: at layer 1, whose
    // n-gram rows the CPU gathers from the token
    for (dec_split = 1; dec_split < ndec && ops[dec_split].wsel != PLE_LAYER; dec_split++) {}
    if (ops[0].p.op != OP_EMBED || dec_split == ndec)
        die("the decode ops do not start with the embedding and layer 0");
    if (getenv("Q4_OPS"))
        dump_ops(getenv("Q4_OPS"));
    upload_params();
    gpu_build(wgsl);
    fprintf(
        stderr,
        "v%d: %d dispatches a token%s\n",
        ver,
        ndec,
        use_sm ? "; prefill on subgroup matrices" : "");
    if (!strcmp(argv[1], "bwtest")) {
        bwtest();
        return 0;
    }
    if (!strcmp(argv[1], "mvtest")) {
        mvtest();
        return 0;
    }
    if (!strcmp(argv[1], "disptest")) {
        disptest();
        return 0;
    }
    if (!strcmp(argv[1], "check")) {
        if (argc < 4)
            die("check MODEL DUMPDIR");
        check(argv[3]);
    } else if (!strcmp(argv[1], "serve")) {
        serve();
    } else if (!strcmp(argv[1], "gen")) {
        // gen MODEL N PROMPT: N tokens after the prompt's text; with Q4_TOKFILE, after its tokens
        if (argc < 5 && !getenv("Q4_TOKFILE"))
            die("gen MODEL N PROMPT");
        int      n = 0;
        int32_t* t;
        if (getenv("Q4_TOKFILE")) {
            t = read_tokens(getenv("Q4_TOKFILE"), &n);
            if (getenv("Q4_NPROMPT") && atoi(getenv("Q4_NPROMPT")) < n)
                n = atoi(getenv("Q4_NPROMPT"));
        } else {
            size_t len = strlen(argv[4]);
            t = malloc((len + 1) * 4);
            n = tok_encode(argv[4], len, true, t, (int)len + 1);
        }
        gen(t, n, atoi(argv[3]));
    } else
        die("unknown command %s", argv[1]);
    return 0;
}
