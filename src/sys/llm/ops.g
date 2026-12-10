-- sys.llm.ops: the model's shape and its op lists (docs/llm_plan.md 4,
-- step 11), as tools/qwen4/q4.c lays them out for src/sys/llm/qwen4.wgsl:
-- where each tensor lies in its layer's buffer on the GPU (place), the
-- activation, state and token layouts the shaders index (the A_, T_, I_
-- and S_ constants, in floats or words), and the parameter record of each
-- dispatch, a decode step's ops first and a prefill chunk's after them
-- (build). A dispatch runs an entry point of qwen4.wgsl with its 256-byte
-- record at a dynamic offset of one uniform buffer and the weights of one
-- selection bound as W and W4: a layer's, the embedding and head's
-- (N_LAYER), or a group of four heads of the n-gram table (WSEL_PLE + g).
-- No subgroup matrices: the device has none without Dawn's
-- allow_unsafe_apis. The tables are globals, filled once.

-- The model's shape, checked against the GGUF's metadata (shape).
const N_EMBD int = 2048

const HC int = 4
const HC_DIM int = 8192
const HC_LR int = 256
const N_LAYER int = 40
const N_VOCAB int = 248320
const SSM_V int = 32
const SSM_D int = 128
const SSM_CONV int = 8192
const SSM_QKVZ int = 12288
const N_HEAD int = 16
const N_HEAD_KV int = 2
const HEAD_DIM int = 256
const N_EXPERT int = 256
const N_USED int = 8
const FF int = 512
const PLE_LAYER int = 1
const PLE_HEADS int = 16
const PLE_DIM int = 128
const PLE_GROUPS int = 4
const RMS_EPS f32 = 0.000001
const ROPE_BASE f32 = 10000000.0

-- 1/sqrt(SSM_D) and 1/sqrt(HEAD_DIM) as q4 computes them in f32.
const SSM_SCALE f32 = 0.088388346

const HEAD_SCALE f32 = 0.0625

-- The context, and a prefill chunk's tokens at most.
const MAX_CTX int = 8192

const TC int = 1024

-- The activations in A, in floats (q4.c, A_ and T_). Each is the one
-- before it and its size; every 20th is written as that sum, so that no
-- constant's definition nests past the compiler's 64.
const A_RES int = 0

const A_XN int = A_RES + HC_DIM
const A_LOI int = A_XN + HC_DIM
const A_HP int = A_LOI + 264
const A_HG int = A_HP + 4 * 264
const A_MIX int = A_HG + HC_DIM
const A_BLK int = A_MIX + N_EMBD
const A_QKVZ int = A_BLK + N_EMBD
const A_BA int = A_QKVZ + SSM_QKVZ
const A_CONV int = A_BA + 64
const A_BG int = A_CONV + SSM_CONV
const A_O int = A_BG + 64
const A_QF int = A_O + 4096
const A_KC int = A_QF + 8192
const A_VC int = A_KC + 512
const A_QR int = A_VC + 512
const A_IK int = A_QR + 4096
const A_IQ int = A_IK + 128
const A_RL int = A_IQ + 512
const A_EW int = 68904
const A_GATE int = A_EW + 8
const A_UP int = A_GATE + 4608
const A_H int = A_UP + 4608
const A_EY int = A_H + 4608
const A_SY int = A_EY + N_USED * N_EMBD
const A_SGATE int = A_SY + N_EMBD
const A_PEMB int = A_SGATE + 4
const A_PKEY int = A_PEMB + N_EMBD
const A_PVAL int = A_PKEY + HC_DIM
const A_PQ int = A_PVAL + N_EMBD
const A_PGATED int = A_PQ + HC_DIM
const A_PN int = A_PGATED + HC_DIM
const A_LOGITS int = 138036
const A_ARGP int = A_LOGITS + N_VOCAB
const A_SC int = A_ARGP + 512
const A_ATTP int = A_SC + N_HEAD * MAX_CTX
const A_SNAP int = A_ATTP + N_HEAD * 32 * 260
const T_RES int = 986932
const T_XN int = T_RES + TC * HC_DIM
const T_LOI int = T_XN + TC * HC_DIM
const T_HG int = T_LOI + TC * 260
const T_MIX int = T_HG + TC * HC_DIM
const T_QKVZ int = T_MIX + TC * N_EMBD
const T_BA int = T_QKVZ + TC * SSM_QKVZ
const T_CONV int = T_BA + TC * 64
const T_BG int = T_CONV + TC * SSM_CONV
const T_O int = T_BG + TC * 64
const T_QF int = T_O + TC * 4096
const T_KC int = T_QF + TC * 8192
const T_VC int = T_KC + TC * 512
const T_IK int = T_VC + TC * 512
const T_IQ int = T_IK + TC * 128
const T_QR int = 63905588
const T_RL int = T_QR + TC * 4096
const T_SG int = T_RL + TC * N_EXPERT
const T_EW int = T_SG + TC
const T_H int = T_EW + TC * 8
const T_Y int = T_H + (TC * 8 + TC) * FF
const T_SHGU int = T_Y + (TC * 8 + TC) * N_EMBD
const T_PEMB int = 93012788
const T_PKEY int = T_PEMB + TC * N_EMBD
const T_PVAL int = T_PKEY + TC * HC_DIM
const T_PQ int = T_PVAL + TC * N_EMBD
const T_PGATED int = T_PQ + TC * HC_DIM
const T_PN int = T_PGATED + TC * HC_DIM
const T_HP int = T_PN + TC * HC_DIM
const T_S int = T_HP + 16 * TC * 260
const NS int = 2112
const A_SIZE int = T_S + TC * N_HEAD * NS

-- The words of I (q4.c, I_): a step's token, position and a chunk's
-- count, the experts, the argmax, QSA's picks, a chunk's tokens and lists
-- from I_TOKS, then the token history, the id at each position.
const I_TOK int = 0

const I_POS int = 1
const I_NT int = 2
const I_EXP int = 16
const I_ARGMAX int = 32
const I_SELN int = 40
const I_TOKS int = 1024
const I_HIST int = I_TOKS + TC + TC + TC * 512 + TC * 8 + 512 + TC * 8 + 512
const I_SIZE int = I_HIST + MAX_CTX

-- The states in S, in floats, and the DeltaNet's in a buffer of their own
-- (D_BYTES); the KV cells (KV_BYTES).
const S_CONV int = 0

const S_DELTA int = 0
const S_PLE int = S_CONV + 30 * SSM_CONV * 6
const S_IDXRING int = S_PLE + HC_DIM * 9
const S_POOL int = S_IDXRING + 10 * 4 * 128
const S_SIZE int = S_POOL + 10 * (MAX_CTX / 4) * 128
const D_BYTES int = 30 * SSM_V * SSM_D * SSM_D * 4
const KV_BYTES int = 10 * MAX_CTX * 512 * 4

-- The ops of main, qwen4.wgsl's v1 entry point, that the v2 lists use.
const OP_EMBED u32 = 1

const OP_HCNORM u32 = 4
const OP_ATT_PREP u32 = 11
const OP_PLE_GATE u32 = 16
const OP_PLE_CONV u32 = 17
const OP_COPY u32 = 18
const OP_ARGMAX u32 = 19
const OP_IDX_KEY u32 = 20
const OP_IDX_SEL u32 = 21

-- The entry points, by q4.c's numbers (PL_), which name the pipelines;
-- those of qwen4-sm.wgsl and the measurements' are not built.
const PL_MAIN int = 0

const PL_MVM int = 1
const PL_HCDOWN int = 2
const PL_HCUPMIX int = 3
const PL_MVADD int = 4
const PL_MOEGATE int = 5
const PL_MOEDOWN int = 6
const PL_GDN int = 7
const PL_GEMM int = 8
const PL_EMBED_T int = 9
const PL_HCNORM_T int = 10
const PL_HCMIX_T int = 11
const PL_GDNCONV_T int = 12
const PL_CONVSTATE_T int = 13
const PL_GDNDELTA_T int = 14
const PL_ATT_PREP_T int = 15
const PL_IDX_KEY_T int = 16
const PL_IDX_SEL_T int = 17
const PL_ATT_T int = 18
const PL_TOPK_T int = 19
const PL_MOE_LIST int = 20
const PL_MOE_SUM_T int = 21
const PL_PLE_GATE_T int = 22
const PL_PLE_CONV_T int = 23
const PL_MOE_GATE_V int = 25
const PL_MOE_DOWN_V int = 26
const PL_PSUM_T int = 27
const PL_ATT_S int = 28
const PL_ATT_C int = 29
const PL_MOE_GATE_N int = 30
const PL_MOE_DOWN_N int = 31
const PL_SWIGLU_T int = 32
const PL_GEMV_T int = 33
const PL_PLE_T int = 41
const PL_N int = 42

-- An entry point's name in qwen4.wgsl; empty for a number not built.
fn plname i int -> str = {
  if i == PL_MAIN then return "main"
  if i == PL_MVM then return "mvm"
  if i == PL_HCDOWN then return "hcdown"
  if i == PL_HCUPMIX then return "hcupmix"
  if i == PL_MVADD then return "mvadd"
  if i == PL_MOEGATE then return "moegate"
  if i == PL_MOEDOWN then return "moedown"
  if i == PL_GDN then return "gdn"
  if i == PL_GEMM then return "gemm"
  if i == PL_EMBED_T then return "embed_t"
  if i == PL_HCNORM_T then return "hcnorm_t"
  if i == PL_HCMIX_T then return "hcmix_t"
  if i == PL_GDNCONV_T then return "gdnconv_t"
  if i == PL_CONVSTATE_T then return "convstate_t"
  if i == PL_GDNDELTA_T then return "gdndelta_t"
  if i == PL_ATT_PREP_T then return "att_prep_t"
  if i == PL_IDX_KEY_T then return "idx_key_t"
  if i == PL_IDX_SEL_T then return "idx_sel_t"
  if i == PL_ATT_T then return "att_t"
  if i == PL_TOPK_T then return "topk_t"
  if i == PL_MOE_LIST then return "moe_list"
  if i == PL_MOE_SUM_T then return "moe_sum_t"
  if i == PL_PLE_GATE_T then return "ple_gate_t"
  if i == PL_PLE_CONV_T then return "ple_conv_t"
  if i == PL_MOE_GATE_V then return "moe_gate_v"
  if i == PL_MOE_DOWN_V then return "moe_down_v"
  if i == PL_PSUM_T then return "psum_t"
  if i == PL_ATT_S then return "att_s"
  if i == PL_ATT_C then return "att_c"
  if i == PL_MOE_GATE_N then return "moe_gate_n"
  if i == PL_MOE_DOWN_N then return "moe_down_n"
  if i == PL_SWIGLU_T then return "swiglu_t"
  if i == PL_GEMV_T then return "gemv_t"
  if i == PL_PLE_T then return "ple_t"
  ""
}

-- How a chunk op's grid follows the chunk's count of tokens: fixed, the
-- count, or its tiles of 64.
const G_FIX int = 0

const G_T int = 1
const G_T64 int = 2

-- The weights' types in the shaders.
const T_F32 u32 = 0

const T_F16 u32 = 1
const T_BF16 u32 = 2
const T_Q4K u32 = 3
const T_Q6K u32 = 4

-- The bind groups' weight selections: a layer's, the embedding and head's
-- (N_LAYER), and the n-gram table's four groups after them.
const WSEL_PLE int = 41

const NBG int = 45

-- qwen4.wgsl's struct P: the record a dispatch reads at its dynamic
-- offset. s: up to 6 matrices, 8 words each.
type Params = rec
  op u32,
  n u32,
  k u32,
  w u32,
  x u32,
  y u32,
  z u32,
  t u32,
  a u32,
  b u32,
  c u32,
  d u32,
  f0 f32,
  f1 f32,
  e u32,
  g u32,
  s arr 48 u32

-- A dispatch: its record, its entry point (pl), its bind group (wsel),
-- its grid (gx, gy, gz) and, for a chunk's op, how the grid follows the
-- chunk (gxm, gym), and whether it runs only for chunks of more than p.t
-- tokens (big).
type Op = rec
  p Params,
  pl int,
  wsel int,
  gx u32,
  gy u32,
  gz u32,
  gxm int,
  gym int,
  big bool

-- The op list: the decode step's first, ndec of them, then the prefill
-- chunk's; after them the decode loop's embedding, of the token the step
-- before chose (embargmax). copylast copies the chunk's last residual for
-- the head, at an offset each chunk sets.
const OPS_MAX int = 2048

global list arr OPS_MAX Op
global count int
global ndec int
global embargmax int
global copylast int

-- A tensor in its selection's buffer: its name (a layer's without the
-- blk.N. before it), its byte offset and, for Q6_K, that of its d array;
-- its shader type, and its index in sys.llm.gguf.tensors.
type Packed = rec
  name buffer 64 byte,
  off int,
  doff int,
  kind u32,
  tensor int

const PACKED_MAX int = 64

global packed arr 2624 Packed
global npacked arr 41 int
global sizes arr 41 int
global recurrent arr N_LAYER bool
global faindex arr N_LAYER int

-- The n-gram table's metadata: the layer multipliers, each head's first
-- row and its rows, the eos token, and the four groups' rows: the first
-- row of each and the bytes on the GPU.
global plemult arr 3 u64

global pleoff arr 16 u64
global plevocab arr 16 u64
global pleeos u32
global plefirst arr 4 int
global plebytes arr 4 int
global pletensor int

-- An IQ4_NL row of PLE_DIM: 4 blocks of 18 bytes.
const PLE_ROW int = 72

-- Checks the model's metadata against the shape, and lays out every
-- selection's tensors and the n-gram table's groups. A model of another
-- shape ends the cell with why.
fn place = {
  assert A_EW == A_RL + N_EXPERT && A_LOGITS == A_PN + HC_DIM && T_RES == A_SNAP + (N_LAYER + 1) * HC_DIM
  assert T_QR == T_IQ + TC * 512 && T_PEMB == T_SHGU + 2 * TC * FF
  want "qwen4exp.embedding_length" N_EMBD
  want "qwen4exp.block_count" (N_LAYER + 1)
  want "qwen4exp.hyper_connection.count" HC
  want "qwen4exp.hyper_connection.low_rank" HC_LR
  want "qwen4exp.attention.head_count" N_HEAD
  want "qwen4exp.attention.head_count_kv" N_HEAD_KV
  want "qwen4exp.attention.key_length" HEAD_DIM
  want "qwen4exp.rope.dimension_count" 64
  want "qwen4exp.expert_count" N_EXPERT
  want "qwen4exp.expert_used_count" N_USED
  want "qwen4exp.expert_feed_forward_length" FF
  want "qwen4exp.ssm.state_size" SSM_D
  want "qwen4exp.ssm.group_count" 16
  want "qwen4exp.ssm.time_step_rank" SSM_V
  want "qwen4exp.ssm.conv_kernel" 4
  want "qwen4exp.ple.conv_kernel" 4
  want "qwen4exp.ple.ngram_size" 3
  want "qwen4exp.ple.heads_per_ngram" 8
  want "qwen4exp.full_attention_interval" 4
  var nfa = 0
  for l in 0..N_LAYER {
    recurrent[l] = (l + 1) % 4 != 0
    faindex[l] = if recurrent[l] then -1 else nfa
    if !recurrent[l] then nfa = nfa + 1
  }
  for l in 0..N_LAYER {
    tensors l
    if !recurrent[l] && find l "attn_k_norm.weight" != find l "attn_q_norm.weight" + 1024 then fail "attn_k_norm.weight does not follow attn_q_norm.weight" l
  }
  add N_LAYER "token_embd.weight" ""
  add N_LAYER "output.weight" ""
  add N_LAYER "output_hc_norm.weight" ""
  add N_LAYER "output_hc_down.weight" ""
  add N_LAYER "output_hc_up.weight" ""
  for l in 0..N_LAYER + 1 { sizes[l] = (sizes[l] + 15) / 16 * 16 }
  numbers "qwen4exp.ple.layer_multipliers" 3 0
  numbers "qwen4exp.ple.head_offsets" PLE_HEADS 1
  numbers "qwen4exp.ple.head_vocab_sizes" PLE_HEADS 2
  pleeos = try gguf.u32value "qwen4exp.ple.eos_token_id"
  let t = if let x = gguf.tensor "per_layer_token_embd.weight" then x else return fail "the model has no per_layer_token_embd.weight" N_LAYER
  if t.kind != gguf.IQ4_NL || t.dims[0] != PLE_DIM then fail "per_layer_token_embd is not IQ4_NL rows of 128" N_LAYER
  for h in 0..PLE_HEADS {
    let end = pleoff[h] + plevocab[h]
    if plevocab[h] >= 16777216 then fail "a PLE head has rows ple_t cannot take" h
    if h + 1 < PLE_HEADS && end != pleoff[h + 1] then fail "a PLE head's rows do not follow the one before's" h
    if h + 1 == PLE_HEADS && end > u64 t.dims[1] then fail "a PLE head's rows past the table" h
  }
  for g in 0..PLE_GROUPS {
    plefirst[g] = int pleoff[4 * g]
    let end = int (pleoff[4 * g + 3] + plevocab[4 * g + 3])
    plebytes[g] = ((end - plefirst[g]) * PLE_ROW + 15) / 16 * 16
  }
  pletensor = index "per_layer_token_embd.weight"
}

-- A u32 of the metadata, which must be what the shape has.
fn want key str, v int = {
  let got = if let x = gguf.u32value key then x else return fail key 0
  if int got != v then fail key (int got)
}

-- An array of u64s of the metadata into plemult, pleoff or plevocab
-- (which), n of them.
fn numbers key str, n int, which int = {
  let a = if let x = gguf.array key then x else return fail key 0
  if a.elemkind != gguf.UINT64 || a.count != n then fail key a.count
  for j in 0..n {
    let v = load u64 MODEL (a.offset + 8 * j)
    if which == 0 then plemult[j] = v else if which == 1 then pleoff[j] = v else plevocab[j] = v
  }
}

-- Layer l's tensors, in q4's order.
fn tensors l int = {
  add l "hc_attn_norm.weight" "blk."
  add l "hc_attn_down_inject.weight" "blk."
  add l "hc_attn_up.weight" "blk."
  add l "hc_ffn_norm.weight" "blk."
  add l "hc_ffn_down_inject.weight" "blk."
  add l "hc_ffn_up.weight" "blk."
  if recurrent[l] then {
    add l "attn_qkv_gate.weight" "blk."
    add l "ssm_beta_alpha.weight" "blk."
    add l "ssm_conv1d.weight" "blk."
    add l "ssm_dt.bias" "blk."
    add l "ssm_a" "blk."
    add l "ssm_norm.weight" "blk."
    add l "ssm_out.weight" "blk."
  } else {
    add l "attn_q.weight" "blk."
    add l "attn_k.weight" "blk."
    add l "attn_v.weight" "blk."
    add l "attn_q_norm.weight" "blk."
    add l "attn_k_norm.weight" "blk."
    add l "attn_output.weight" "blk."
    add l "indexer.k_proj.weight" "blk."
    add l "indexer.q_proj.weight" "blk."
    add l "indexer.k_norm.weight" "blk."
    add l "indexer.q_norm.weight" "blk."
  }
  if l == PLE_LAYER then {
    add l "ple_key.weight" "blk."
    add l "ple_value.weight" "blk."
    add l "ple_norm_key.weight" "blk."
    add l "ple_norm_query.weight" "blk."
    add l "ple_norm_conv.weight" "blk."
    add l "ple_conv1d.weight" "blk."
  }
  add l "ffn_gate_inp.weight" "blk."
  add l "ffn_gate_exps.weight" "blk."
  add l "ffn_up_exps.weight" "blk."
  add l "ffn_down_exps.weight" "blk."
  add l "ffn_gate_inp_shexp.weight" "blk."
  add l "ffn_gate_shexp.weight" "blk."
  add l "ffn_up_shexp.weight" "blk."
  add l "ffn_down_shexp.weight" "blk."
}

-- The tensor name of selection l, after "blk.<l>." when prefix is
-- "blk.", next in its buffer at a multiple of 256 (q4.c, wadd).
fn add l int, name str, prefix str = {
  var full = buffer 96 byte
  for b in prefix { push full b }
  if prefix.len != 0 then {
    if l >= 10 then push full (digit (l / 10))
    push full (digit (l % 10))
    push full 46
  }
  for b in name { push full b }
  let i = index full[0..full.len]
  let t = ref gguf.tensors[i]
  if npacked[l] == PACKED_MAX then fail "more tensors than PACKED_MAX" l
  let k = l * PACKED_MAX + npacked[l]
  npacked[l] = npacked[l] + 1
  var p = Packed { off = sizes[l], tensor = i, kind = shadertype t.kind l }
  for b in name { push p.name b }
  let blocks = elements t / 256
  if t.kind == gguf.Q6_K then p.doff = sizes[l] + blocks * 208
  packed[k] = p
  sizes[l] = sizes[l] + (gpubytes t + 255) / 256 * 256
}

-- The index of the tensor of a name in sys.llm.gguf.tensors; the cell
-- ends when there is none.
fn index name str -> int = {
  for i in 0..gguf.header.tensors { if gguf.same gguf.tensors[i].name name then return i }
  fail "the model has no tensor it needs" 0
  0
}

fn elements t ref gguf.Tensor -> int = t.dims[0] * t.dims[1] * t.dims[2] * t.dims[3]

-- The bytes a tensor takes on the GPU: a Q6_K's 208-byte blocks, then
-- each block's f16 d, to a multiple of 4; another's own, to a multiple of
-- 4 (q4.c, gpu_bytes).
fn gpubytes t ref gguf.Tensor -> int = {
  if t.kind == gguf.Q6_K then return elements t / 256 * 208 + (elements t / 256 * 2 + 3) / 4 * 4
  (t.size + 3) / 4 * 4
}

-- A GGML type's type in the shaders.
fn shadertype kind u32, l int -> u32 = {
  if kind == gguf.F32 then return T_F32
  if kind == gguf.F16 then return T_F16
  if kind == gguf.BF16 then return T_BF16
  if kind == gguf.Q4_K then return T_Q4K
  if kind == gguf.Q6_K then return T_Q6K
  fail "a tensor of a type the shaders do not read" l
  0
}

-- The index in packed of selection l's tensor of a name.
fn find l int, name str -> int = {
  for j in 0..npacked[l] {
    let k = l * PACKED_MAX + j
    if gguf.same packed[k].name name then return packed[k].off
  }
  fail "a selection without a tensor it needs" l
  0
}

-- The word offset, shader type and Q6_K d array's word offset of a
-- tensor of selection l (q4.c, W, WT, WD).
fn w l int, name str -> u32 = u32 (find l name / 4)

fn wt l int, name str -> u32 = packed[l * PACKED_MAX + entry l name].kind
fn wd l int, name str -> u32 = u32 (packed[l * PACKED_MAX + entry l name].doff / 4)

fn entry l int, name str -> int = {
  for j in 0..npacked[l] { if gguf.same packed[l * PACKED_MAX + j].name name then return j }
  fail "a selection without a tensor it needs" l
  0
}

fn fail why str, n int = {
  print "sys.llm.ops: " why " (" n ")\n"
  panic why
}

-- The op lists: a decode step's (build_ops_v2), then the prefill
-- chunk's (build_chunk_ops), then the decode loop's embedding.
fn build = {
  count = 0
  stepops ()
  ndec = count
  chunkops ()
  if list[0].p.op != OP_EMBED then fail "the decode ops do not start with the embedding" 0
  if count == OPS_MAX then fail "more ops than OPS_MAX" count
  embargmax = count
  list[count] = list[0]
  list[count].p.c = u32 I_ARGMAX
  count = count + 1
}

-- A new op of the list: q4.c's op, with the v1 code, for selection wsel
-- on a grid of gx by gy.
fn op wsel int, code u32, gx int, gy int -> ref Op = {
  if count == OPS_MAX then fail "more ops than OPS_MAX" count
  list[count] = Op { p = Params { op = code }, wsel = wsel, gx = u32 gx, gy = (if gy == 0 then 1 else u32 gy) }
  count = count + 1
  ref list[count - 1]
}

-- An op of a v2 entry point (q4.c, op2).
fn op2 l int, pl int -> ref Op = {
  let o = op l 0 0 1
  o.pl = pl
  o
}

-- A chunk op (q4.c, cop).
fn cop l int, pl int, gx int, gxm int, gy int, gym int -> ref Op = {
  let o = op2 l pl
  o.gx = u32 gx
  o.gxm = gxm
  o.gy = u32 gy
  o.gym = gym
  o
}

-- Lanes a row of k columns of a type takes (q4.c, lanes).
fn lanes t u32, k int -> u32 = {
  let l = if t == T_Q4K || t == T_Q6K then k / 256 * 4 else if t == T_BF16 then k / 8 else k / 4
  if l > 32 then 32 else u32 l
}

fn segwgs rows int, l u32, nr int -> int = {
  let rpw = 8 * (32 / int l) * nr
  (rows + rpw - 1) / rpw
}

-- Matrix i of a v2 record: tensor name of selection l with rows rows of
-- k columns, output at y, first workgroup wg0, nr rows a subgroup one
-- after another: its workgroups (q4.c, seg and seg_nr).
fn seg o ref Op, i int, l int, name str, rows int, k int, y int, wg0 int, nr int -> int = {
  let t = wt l name
  o.p.s[8 * i] = w l name
  o.p.s[8 * i + 1] = t
  o.p.s[8 * i + 2] = wd l name
  o.p.s[8 * i + 3] = u32 rows
  o.p.s[8 * i + 4] = u32 y
  o.p.s[8 * i + 5] = u32 wg0
  o.p.s[8 * i + 6] = lanes t k
  o.p.s[8 * i + 7] = u32 nr
  segwgs rows o.p.s[8 * i + 6] nr
}

-- An mvm op of selection l over x of k columns, its matrices added after
-- it with mvmseg (q4.c, mvm2).
fn mvm l int, k int, x int = {
  let o = op2 l PL_MVM
  o.p.k = u32 k
  o.p.x = u32 x
}

-- Matrix i of the last op, an mvm: two rows a subgroup (Q4_NR).
fn mvmseg i int, l int, name str, rows int, y int = {
  let o = ref list[count - 1]
  let wg = seg o i l name rows (int o.p.k) y (int o.p.n) 2
  o.p.n = o.p.n + u32 wg
  o.p.g = u32 (i + 1)
  o.gx = o.p.n
}

-- A hyper-connection mixer's two halves: residual to XN and partial sums
-- in HP, then LOI and MIX (q4.c, hcmix2).
fn hcmix2 l int, norm str, down str, rows int, up str = {
  let o = op2 l PL_HCDOWN
  let _ = seg o 0 l down rows HC_DIM 0 0 1
  if o.p.s[6] != 32 then fail "hcdown wants 32 lanes a row" l
  o.p.k = 4
  o.gx = u32 ((rows + 31) / 32)
  o.gy = u32 HC
  o.p.x = u32 A_RES
  o.p.z = w l norm
  o.p.d = u32 A_XN
  o.p.c = u32 A_HP
  o.p.f0 = RMS_EPS
  o.p.f1 = 0.25
  let u = op2 l PL_HCUPMIX
  let _ = seg u 0 l up HC_DIM HC_LR 0 0 1
  u.p.k = 2
  u.gx = u32 (N_EMBD / 32)
  u.p.x = u32 A_LOI
  u.p.c = u32 A_HP
  u.p.a = u32 HC_LR
  u.p.b = u32 rows
  u.p.z = u32 A_XN
  u.p.y = u32 A_MIX
  u.p.f0 = 0.25
}

-- y = the matrix times x, added into the residual with the inject (q4.c,
-- mvadd2).
fn mvadd2 l int, name str, k int, x int = {
  let o = op2 l PL_MVADD
  o.gx = u32 (seg o 0 l name N_EMBD k 0 0 2)
  o.p.k = u32 k
  o.p.x = u32 x
  o.p.d = u32 A_RES
  o.p.z = u32 (A_LOI + HC_LR)
}

-- The grouped RMSNorm of the HC streams at x into y (q4.c, hcnorm).
fn hcnorm l int, name str, x int, y int = {
  let o = op l OP_HCNORM HC 1
  o.p.w = w l name
  o.p.n = u32 N_EMBD
  o.p.k = u32 HC
  o.p.x = u32 x
  o.p.y = u32 y
  o.p.f0 = RMS_EPS
}

-- The greedy token: the argmax of the logits in two dispatches, 256
-- slices then their bests (q4.c, argmax_ops).
fn argmax = {
  let o = op N_LAYER OP_ARGMAX 256 1
  o.p.n = u32 N_VOCAB
  o.p.x = u32 A_LOGITS
  o.p.k = u32 ((N_VOCAB + 255) / 256)
  o.p.a = u32 A_ARGP
  o.p.d = 1
  let b = op N_LAYER OP_ARGMAX 1 1
  b.p.n = 256
  b.p.x = u32 A_ARGP
  b.p.c = u32 I_ARGMAX
  b.p.d = 2
}

-- The n-gram rows of the step's token, or of the chunk's tokens, into y:
-- a dispatch for each group of four heads, its table bound as W (q4.c,
-- ple_ops).
fn pleops chunk bool, y int = {
  for g in 0..PLE_GROUPS {
    let o = op (WSEL_PLE + g) 0 1 1
    o.pl = PL_PLE_T
    o.gxm = if chunk then G_T else G_FIX
    o.p.b = if chunk then 0 else 1
    o.p.c = u32 y
    o.p.d = u32 g
    o.p.e = pleeos
    o.p.g = u32 I_ARGMAX
    for j in 0..3 {
      o.p.s[2 * j] = u32 (plemult[j] & 0xffffffff)
      o.p.s[2 * j + 1] = u32 (plemult[j] >> 32)
    }
    for h in 0..PLE_HEADS {
      o.p.s[6 + h] = u32 plevocab[h]
      o.p.s[22 + h] = u32 pleoff[h]
    }
  }
}

-- The ops of a decode step (q4.c, build_ops_v2).
fn stepops = {
  let e = op N_LAYER OP_EMBED (N_EMBD / 256) 1
  e.p.w = w N_LAYER "token_embd.weight"
  e.p.n = u32 N_EMBD
  e.p.y = u32 A_RES
  pleops false A_PEMB
  var ri = 0
  for l in 0..N_LAYER {
    if l == PLE_LAYER then {
      mvm l N_EMBD A_PEMB
      mvmseg 0 l "ple_key.weight" HC_DIM A_PKEY
      mvmseg 1 l "ple_value.weight" N_EMBD A_PVAL
      hcnorm l "ple_norm_key.weight" A_PKEY A_PKEY
      hcnorm l "ple_norm_query.weight" A_RES A_PQ
      let g = op l OP_PLE_GATE HC 1
      g.p.n = u32 N_EMBD
      g.p.x = u32 A_PKEY
      g.p.z = u32 A_PQ
      g.p.a = u32 A_PVAL
      g.p.y = u32 A_PGATED
      hcnorm l "ple_norm_conv.weight" A_PGATED A_PN
      let c = op l OP_PLE_CONV (HC_DIM / 256) 1
      c.p.n = u32 HC_DIM
      c.p.x = u32 A_PN
      c.p.z = u32 A_PGATED
      c.p.y = u32 A_RES
      c.p.w = w l "ple_conv1d.weight"
      c.p.a = u32 S_PLE
    }
    hcmix2 l "hc_attn_norm.weight" "hc_attn_down_inject.weight" (HC_LR + HC) "hc_attn_up.weight"
    if recurrent[l] then {
      mvm l N_EMBD A_MIX
      mvmseg 0 l "attn_qkv_gate.weight" SSM_QKVZ A_QKVZ
      mvmseg 1 l "ssm_beta_alpha.weight" (2 * SSM_V) A_BA
      let o = op2 l PL_GDN
      o.gx = u32 SSM_V
      o.p.x = u32 A_QKVZ
      o.p.a = u32 (S_CONV + ri * SSM_CONV * 6)
      o.p.w = w l "ssm_conv1d.weight"
      o.p.z = u32 A_BA
      o.p.b = w l "ssm_dt.bias"
      o.p.d = w l "ssm_a"
      o.p.f0 = RMS_EPS
      o.p.c = u32 (S_DELTA + ri * SSM_V * SSM_D * SSM_D)
      o.p.f1 = SSM_SCALE
      o.p.t = w l "ssm_norm.weight"
      o.p.y = u32 A_O
      mvadd2 l "ssm_out.weight" (SSM_V * SSM_D) A_O
      ri = ri + 1
    } else {
      mvm l N_EMBD A_MIX
      mvmseg 0 l "attn_q.weight" (2 * N_HEAD * HEAD_DIM) A_QF
      mvmseg 1 l "attn_k.weight" (N_HEAD_KV * HEAD_DIM) A_KC
      mvmseg 2 l "attn_v.weight" (N_HEAD_KV * HEAD_DIM) A_VC
      mvmseg 3 l "indexer.k_proj.weight" 128 A_IK
      mvmseg 4 l "indexer.q_proj.weight" 512 A_IQ
      let p = op l OP_ATT_PREP 20 1
      p.p.x = u32 A_QF
      p.p.z = u32 A_KC
      p.p.y = u32 A_QR
      p.p.w = w l "attn_q_norm.weight"
      p.p.a = u32 faindex[l]
      p.p.b = u32 MAX_CTX
      p.p.f0 = RMS_EPS
      p.p.f1 = ROPE_BASE
      let k = op l OP_IDX_KEY 1 1
      k.p.x = u32 A_IK
      k.p.w = w l "indexer.k_norm.weight"
      k.p.a = u32 (S_IDXRING + faindex[l] * 512)
      k.p.b = u32 (S_POOL + faindex[l] * (MAX_CTX / 4) * 128)
      k.p.f0 = RMS_EPS
      k.p.f1 = ROPE_BASE
      let s = op l OP_IDX_SEL 1 1
      s.p.x = u32 A_IQ
      s.p.w = w l "indexer.q_norm.weight"
      s.p.b = u32 (S_POOL + faindex[l] * (MAX_CTX / 4) * 128)
      s.p.f0 = RMS_EPS
      s.p.f1 = ROPE_BASE
      let a = op2 l PL_ATT_S
      a.gx = u32 N_HEAD
      a.gy = u32 (MAX_CTX / 256)
      a.p.z = u32 A_QR
      a.p.a = u32 faindex[l]
      a.p.b = u32 MAX_CTX
      a.p.c = u32 A_ATTP
      a.p.f0 = HEAD_SCALE
      let c = op2 l PL_ATT_C
      c.gx = u32 N_HEAD
      c.p.x = u32 A_QF
      c.p.c = u32 A_ATTP
      c.p.y = u32 A_O
      mvadd2 l "attn_output.weight" (N_HEAD * HEAD_DIM) A_O
    }
    hcmix2 l "hc_ffn_norm.weight" "hc_ffn_down_inject.weight" (HC_LR + HC) "hc_ffn_up.weight"
    mvm l N_EMBD A_MIX
    mvmseg 0 l "ffn_gate_inp.weight" N_EXPERT A_RL
    let g = op2 l PL_MOEGATE
    let _ = seg g 0 l "ffn_gate_exps.weight" FF N_EMBD 0 0 1
    let _ = seg g 1 l "ffn_up_exps.weight" FF N_EMBD 0 0 1
    let _ = seg g 2 l "ffn_gate_shexp.weight" FF N_EMBD 0 0 1
    let _ = seg g 3 l "ffn_up_shexp.weight" FF N_EMBD 0 0 1
    let _ = seg g 4 l "ffn_gate_inp_shexp.weight" 1 N_EMBD 0 0 1
    g.p.s[7] = 16
    g.gx = u32 (FF / (8 * 16))
    g.gy = u32 (N_USED + 1)
    g.p.x = u32 A_MIX
    g.p.a = u32 A_RL
    g.p.c = u32 I_EXP
    g.p.d = u32 A_EW
    g.p.y = u32 A_H
    g.p.b = u32 A_SGATE
    let d = op2 l PL_MOEDOWN
    let _ = seg d 0 l "ffn_down_exps.weight" N_EMBD FF 0 0 1
    let _ = seg d 1 l "ffn_down_shexp.weight" N_EMBD FF 0 0 1
    if d.p.s[6] != d.p.s[14] then fail "the expert and shared down matrices want different lanes" l
    d.gx = u32 (segwgs N_EMBD d.p.s[6] 1)
    d.p.x = u32 A_H
    d.p.c = u32 I_EXP
    d.p.a = u32 A_EW
    d.p.b = u32 A_SGATE
    d.p.d = u32 A_RES
    d.p.z = u32 (A_LOI + HC_LR)
  }
  hcmix2 N_LAYER "output_hc_norm.weight" "output_hc_down.weight" HC_LR "output_hc_up.weight"
  mvm N_LAYER N_EMBD A_MIX
  mvmseg 0 N_LAYER "output.weight" N_VOCAB A_LOGITS
  argmax ()
}

-- Matrix i of the last op, a gemm, in tiles of 64 rows (q4.c, seg_gemm).
fn gemmseg i int, l int, name str, rows int, y int = {
  let o = ref list[count - 1]
  o.p.s[8 * i] = w l name
  o.p.s[8 * i + 1] = wt l name
  o.p.s[8 * i + 2] = wd l name
  o.p.s[8 * i + 3] = u32 rows
  o.p.s[8 * i + 4] = u32 y
  o.p.s[8 * i + 5] = o.gx
  o.p.s[8 * i + 6] = 0
  o.p.s[8 * i + 7] = 0
  o.gx = o.gx + u32 ((rows + 63) / 64)
  o.p.g = u32 (i + 1)
}

-- Matrix i of an op that is not the last, in tiles of 64 rows, its first
-- workgroup 0: the experts' kernels.
fn expertseg o ref Op, i int, l int, name str, rows int = {
  o.p.s[8 * i] = w l name
  o.p.s[8 * i + 1] = wt l name
  o.p.s[8 * i + 2] = wd l name
  o.p.s[8 * i + 3] = u32 rows
}

-- y = x W^T for the chunk, of k columns reading x a row of ldx, its
-- matrices added after it with gemmseg (q4.c, gemm_op).
fn gemm l int, k int, x int, ldx int = {
  let o = cop l PL_GEMM 0 G_FIX 0 G_T64
  o.p.k = u32 k
  o.p.x = u32 x
  o.p.b = u32 ldx
  o.p.f0 = 1.0
}

-- The last op, a gemm, adds into the residual (q4.c, gemm_add).
fn gemmadd = {
  let o = ref list[count - 1]
  o.p.c = 1
  o.p.d = u32 T_RES
  o.p.z = u32 (T_LOI + HC_LR)
  o.p.e = 260
}

fn hcnormt l int, name str, x int, y int = {
  let o = cop l PL_HCNORM_T HC G_FIX 0 G_T
  o.p.w = w l name
  o.p.n = u32 N_EMBD
  o.p.x = u32 x
  o.p.y = u32 y
  o.p.b = u32 HC_DIM
  o.p.c = u32 HC_DIM
  o.p.f0 = RMS_EPS
}

fn hcmixt l int, norm str, down str, rows int, up str = {
  hcnormt l norm T_RES T_XN
  gemm l HC_DIM T_XN HC_DIM
  gemmseg 0 l down rows T_HP
  let d = ref list[count - 1]
  d.p.f0 = 0.25
  d.p.c = 2
  d.p.d = u32 (TC * 260)
  d.gz = 16
  let o = cop l PL_PSUM_T ((rows + 255) / 256) G_FIX 0 G_T
  o.p.x = u32 T_HP
  o.p.k = 16
  o.p.d = u32 (TC * 260)
  o.p.n = u32 rows
  o.p.a = u32 HC_LR
  o.p.y = u32 T_LOI
  gemm l HC_LR T_LOI 260
  gemmseg 0 l up HC_DIM T_HG
  let m = cop l PL_HCMIX_T (N_EMBD / 256) G_FIX 0 G_T
  m.p.x = u32 T_XN
  m.p.z = u32 T_HG
  m.p.y = u32 T_MIX
  m.p.f0 = 0.25
}

-- The ops of a prefill chunk of up to TC tokens (q4.c, build_chunk_ops),
-- without subgroup matrices.
fn chunkops = {
  let e = cop N_LAYER PL_EMBED_T (N_EMBD / 256) G_FIX 0 G_T
  e.p.w = w N_LAYER "token_embd.weight"
  e.p.n = u32 N_EMBD
  e.p.y = u32 T_RES
  pleops true T_PEMB
  var ri = 0
  for l in 0..N_LAYER {
    if l == PLE_LAYER then {
      gemm l N_EMBD T_PEMB N_EMBD
      gemmseg 0 l "ple_key.weight" HC_DIM T_PKEY
      gemmseg 1 l "ple_value.weight" N_EMBD T_PVAL
      hcnormt l "ple_norm_key.weight" T_PKEY T_PKEY
      hcnormt l "ple_norm_query.weight" T_RES T_PQ
      let g = cop l PL_PLE_GATE_T HC G_FIX 0 G_T
      g.p.x = u32 T_PKEY
      g.p.z = u32 T_PQ
      g.p.a = u32 T_PVAL
      g.p.y = u32 T_PGATED
      hcnormt l "ple_norm_conv.weight" T_PGATED T_PN
      let c = cop l PL_PLE_CONV_T (HC_DIM / 256) G_FIX 1 G_FIX
      c.p.x = u32 T_PN
      c.p.z = u32 T_PGATED
      c.p.y = u32 T_RES
      c.p.w = w l "ple_conv1d.weight"
      c.p.a = u32 S_PLE
    }
    hcmixt l "hc_attn_norm.weight" "hc_attn_down_inject.weight" (HC_LR + HC) "hc_attn_up.weight"
    if recurrent[l] then {
      gemm l N_EMBD T_MIX N_EMBD
      gemmseg 0 l "attn_qkv_gate.weight" SSM_QKVZ T_QKVZ
      gemmseg 1 l "ssm_beta_alpha.weight" (2 * SSM_V) T_BA
      let sconv = S_CONV + ri * SSM_CONV * 6
      let c = cop l PL_GDNCONV_T 65 G_FIX 0 G_T
      c.p.x = u32 T_QKVZ
      c.p.y = u32 T_CONV
      c.p.a = u32 sconv
      c.p.w = w l "ssm_conv1d.weight"
      c.p.z = u32 T_BA
      c.p.b = w l "ssm_dt.bias"
      c.p.d = w l "ssm_a"
      c.p.c = u32 T_BG
      c.p.f0 = RMS_EPS
      let s = cop l PL_CONVSTATE_T (SSM_CONV / 256) G_FIX 1 G_FIX
      s.p.a = u32 sconv
      s.p.x = u32 T_QKVZ
      let d = cop l PL_GDNDELTA_T SSM_V G_FIX 1 G_FIX
      d.p.x = u32 T_CONV
      d.p.c = u32 T_BG
      d.p.a = u32 (S_DELTA + ri * SSM_V * SSM_D * SSM_D)
      d.p.f1 = SSM_SCALE
      d.p.w = w l "ssm_norm.weight"
      d.p.z = u32 (T_QKVZ + SSM_CONV)
      d.p.y = u32 T_O
      d.p.f0 = RMS_EPS
      gemm l (SSM_V * SSM_D) T_O 4096
      gemmseg 0 l "ssm_out.weight" N_EMBD 0
      gemmadd ()
      ri = ri + 1
    } else {
      gemm l N_EMBD T_MIX N_EMBD
      gemmseg 0 l "attn_q.weight" (2 * N_HEAD * HEAD_DIM) T_QF
      gemmseg 1 l "attn_k.weight" (N_HEAD_KV * HEAD_DIM) T_KC
      gemmseg 2 l "attn_v.weight" (N_HEAD_KV * HEAD_DIM) T_VC
      gemmseg 3 l "indexer.k_proj.weight" 128 T_IK
      gemmseg 4 l "indexer.q_proj.weight" 512 T_IQ
      let p = cop l PL_ATT_PREP_T 20 G_FIX 0 G_T
      p.p.x = u32 T_QF
      p.p.z = u32 T_KC
      p.p.d = u32 T_VC
      p.p.y = u32 T_QR
      p.p.w = w l "attn_q_norm.weight"
      p.p.a = u32 faindex[l]
      p.p.b = u32 MAX_CTX
      p.p.f0 = RMS_EPS
      p.p.f1 = ROPE_BASE
      let k = cop l PL_IDX_KEY_T 1 G_FIX 1 G_FIX
      k.p.x = u32 T_IK
      k.p.w = w l "indexer.k_norm.weight"
      k.p.a = u32 (S_IDXRING + faindex[l] * 512)
      k.p.b = u32 (S_POOL + faindex[l] * (MAX_CTX / 4) * 128)
      k.p.f0 = RMS_EPS
      k.p.f1 = ROPE_BASE
      let s = cop l PL_IDX_SEL_T 0 G_T 1 G_FIX
      s.p.x = u32 T_IQ
      s.p.w = w l "indexer.q_norm.weight"
      s.p.b = u32 (S_POOL + faindex[l] * (MAX_CTX / 4) * 128)
      s.p.f0 = RMS_EPS
      s.p.f1 = ROPE_BASE
      let a = cop l PL_ATT_T N_HEAD G_FIX 0 G_T
      a.p.x = u32 T_QF
      a.p.z = u32 T_QR
      a.p.y = u32 T_O
      a.p.a = u32 faindex[l]
      a.p.b = u32 MAX_CTX
      a.p.f0 = HEAD_SCALE
      gemm l (N_HEAD * HEAD_DIM) T_O 4096
      gemmseg 0 l "attn_output.weight" N_EMBD 0
      gemmadd ()
    }
    hcmixt l "hc_ffn_norm.weight" "hc_ffn_down_inject.weight" (HC_LR + HC) "hc_ffn_up.weight"
    gemm l N_EMBD T_MIX N_EMBD
    gemmseg 0 l "ffn_gate_inp.weight" N_EXPERT T_RL
    gemmseg 1 l "ffn_gate_inp_shexp.weight" 1 T_SG
    let t = cop l PL_TOPK_T 0 G_T 1 G_FIX
    t.p.x = u32 T_RL
    t.p.y = u32 T_EW
    let _ = cop l PL_MOE_LIST 1 G_FIX 1 G_FIX
    if wt l "ffn_gate_exps.weight" != T_Q4K || wt l "ffn_up_exps.weight" != T_Q4K then fail "the experts' gate and up are not Q4_K" l
    for k in 0..2 {
      let o = if k == 0 then cop l PL_MOE_GATE_N (FF / 64) G_FIX 64 G_FIX else cop l PL_MOE_GATE_V (FF / 32) G_FIX 64 G_FIX
      expertseg o 0 l "ffn_gate_exps.weight" FF
      expertseg o 1 l "ffn_up_exps.weight" FF
      o.p.x = u32 T_MIX
      o.p.y = u32 T_H
      o.p.t = 16
      o.big = k == 1
    }
    for k in 0..2 {
      let o = if k == 0 then cop l PL_MOE_DOWN_N (N_EMBD / 64) G_FIX 64 G_FIX else cop l PL_MOE_DOWN_V (N_EMBD / 64) G_FIX 64 G_FIX
      expertseg o 0 l "ffn_down_exps.weight" N_EMBD
      o.p.x = u32 T_H
      o.p.y = u32 T_Y
      o.p.t = 16
      o.big = k == 1
    }
    gemm l N_EMBD T_MIX N_EMBD
    gemmseg 0 l "ffn_gate_shexp.weight" FF T_SHGU
    gemmseg 1 l "ffn_up_shexp.weight" FF (T_SHGU + TC * FF)
    let sw = cop l PL_SWIGLU_T (FF / 256) G_FIX 0 G_T
    sw.p.x = u32 T_SHGU
    sw.p.z = u32 (T_SHGU + TC * FF)
    sw.p.y = u32 (T_H + TC * 8 * FF)
    gemm l FF (T_H + TC * 8 * FF) FF
    gemmseg 0 l "ffn_down_shexp.weight" N_EMBD (T_Y + TC * 8 * N_EMBD)
    let m = cop l PL_MOE_SUM_T (N_EMBD / 256) G_FIX 0 G_T
    m.p.a = u32 T_EW
    m.p.x = u32 T_Y
    m.p.b = u32 T_SG
    m.p.d = u32 T_RES
    m.p.z = u32 T_LOI
  }
  copylast = count
  let c = op N_LAYER OP_COPY (HC_DIM / 256) 1
  c.p.n = u32 HC_DIM
  c.p.y = u32 A_RES
  hcmix2 N_LAYER "output_hc_norm.weight" "output_hc_down.weight" HC_LR "output_hc_up.weight"
  mvm N_LAYER N_EMBD A_MIX
  mvmseg 0 N_LAYER "output.weight" N_VOCAB A_LOGITS
  argmax ()
}

-- The SHA-256 of the op list as q4 Q4_OPS writes it: each op's record,
-- then its entry point, selection, grid and chunk grid as u32s, and
-- whether it is big, which with tools/qwen4/q4 shows the two lists the
-- same.
fn digest -> arr 32 byte = {
  var all = buffer byte
  for k in 0..count {
    let o = ref list[k]
    for b in encode o.p { push all b }
    let more = encode Tail { u32 o.pl, u32 o.wsel, o.gx, o.gy, o.gz, u32 o.gxm, u32 o.gym, (if o.big then 1 else 0) }
    for b in more { push all b }
  }
  sha256 all[0..all.len]
}

type Tail = rec
  pl u32,
  wsel u32,
  gx u32,
  gy u32,
  gz u32,
  gxm u32,
  gym u32,
  big u32
