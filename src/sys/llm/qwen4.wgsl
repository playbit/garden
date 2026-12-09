enable subgroups;
diagnostic(off, subgroup_uniformity);

// qwen4.wgsl: the forward pass of Qwen4-35B-A3B (llama.cpp's qwen4exp) with the G LoRA merged,
// one token at a time. One module and one entry point, main: every dispatch runs the op that its
// parameter record names, with the weights of one layer bound as W.
//
// The model: a residual of 4 hyper-connection streams of 2048, 40 layers, each a token mixer and
// a mixture of 256 experts (8 used, 512 wide) with a shared expert, each behind a hyper-connection
// mixer. Mixers: Gated DeltaNet in 30 layers, gated full attention (16 heads of 256, 2 KV heads,
// partial RoPE over 64 dims) in every 4th. Layer 1 adds the n-gram hash embeddings (PLE).
// Weights are GGUF blocks: Q4_K as stored; Q6_K as 208-byte blocks (ql, qh, scales) followed by
// the tensor's f16 scales d in block order; F32, BF16, F16.
//
// Two paths share the helpers. v1: the entry point main, one op a dispatch, simple loops and
// workgroup reductions. v2: the entry points after it, which fuse ops and reduce in subgroups
// of 32 (Apple GPUs); a v2 record names its matrices in s, two vec4 a matrix:
// (word offset, type, Q6_K d offset, rows) and (output, first workgroup, lanes a row, -).

struct P {
  op: u32, n: u32, k: u32, w: u32,   // op; rows; columns; weight word offset in W
  x: u32, y: u32, z: u32, t: u32,    // activation offsets (A); weight type
  a: u32, b: u32, c: u32, d: u32,    // op-specific
  f0: f32, f1: f32, e: u32, g: u32,
  s: array<vec4<u32>, 12>,
}

@group(0) @binding(0) var<uniform> p: P;
@group(0) @binding(1) var<storage, read> W: array<u32>;
@group(0) @binding(2) var<storage, read_write> A: array<f32>;  // activations
@group(0) @binding(3) var<storage, read_write> I: array<u32>;
@group(0) @binding(4) var<storage, read_write> S: array<f32>;  // states but the DeltaNet's
@group(0) @binding(5) var<storage, read_write> KV: array<u32>;
@group(0) @binding(6) var<storage, read> W4: array<vec4<u32>>;     // W as vectors
@group(0) @binding(7) var<storage, read_write> DS: array<vec4<f32>>; // the DeltaNet states

// I: the frame the host writes before each token
const I_TOK = 0u;
const I_POS = 1u;
const I_NT = 2u;     // prefill: the tokens of the chunk, whose first position is I[I_POS]
const I_TOKS = 1024u; // prefill: their ids
const I_SELN = 40u;  // QSA: the number of pools picked, 0 when attention is dense
const I_SEL = 64u;   // QSA: the picked pools, 512
const QSA_TOP = 512u;

// weight types
const T_F32 = 0u;
const T_F16 = 1u;
const T_BF16 = 2u;
const T_Q4K = 3u;
const T_Q6K = 4u;

const OP_EMBED = 1u;
const OP_MV = 2u;
const OP_MV_ID = 3u;
const OP_HCNORM = 4u;
const OP_HCMIX = 5u;
const OP_HCADD = 6u;
const OP_GDN_CONV = 7u;
const OP_GDN_NORM = 8u;
const OP_GDN_DELTA = 9u;
const OP_GDN_OUT = 10u;
const OP_ATT_PREP = 11u;
const OP_ATT = 12u;
const OP_TOPK = 13u;
const OP_SWIGLU = 14u;
const OP_MOE_SUM = 15u;
const OP_PLE_GATE = 16u;
const OP_PLE_CONV = 17u;
const OP_COPY = 18u;
const OP_ARGMAX = 19u;
const OP_IDX_KEY = 20u;
const OP_IDX_SEL = 21u;

const WG = 256u;

var<workgroup> red: array<f32, 256>;
var<workgroup> redi: array<u32, 256>;
var<workgroup> sh: array<f32, 512>;
var<workgroup> wu: u32;
var<workgroup> wn: u32;
var<workgroup> skey: array<f32, 2048>;
var<workgroup> sidx: array<u32, 2048>;

// the token's position as a value uniform across the workgroup, for control flow around barriers
fn upos(lid: u32) -> u32 {
  if (lid == 0u) { wu = I[I_POS]; }
  return workgroupUniformLoad(&wu);
}

// Activations and states are scalars, each written by one invocation. A store to a component of
// a vec4 in a storage buffer may rewrite the whole vector, so vectors are only loaded from them.
fn aget(i: u32) -> f32 { return A[i]; }
fn aset(i: u32, v: f32) { A[i] = v; }
fn a4(i: u32) -> vec4<f32> { return vec4<f32>(A[4u * i], A[4u * i + 1u], A[4u * i + 2u], A[4u * i + 3u]); }
fn sget(i: u32) -> f32 { return S[i]; }
fn sset(i: u32, v: f32) { S[i] = v; }

fn sigmoid(x: f32) -> f32 { return 1.0 / (1.0 + exp(-x)); }
fn silu(x: f32) -> f32 { return x / (1.0 + exp(-x)); }
fn wf32(i: u32) -> f32 { return bitcast<f32>(W[i]); }
fn wbyte(i: u32) -> u32 { return (W[i >> 2u] >> ((i & 3u) * 8u)) & 0xFFu; }

// the sum of red[0..256) into red[0]; every invocation calls it
fn reduce_sum(lid: u32) -> f32 {
  workgroupBarrier();
  for (var s = WG / 2u; s > 0u; s >>= 1u) {
    if (lid < s) { red[lid] += red[lid + s]; }
    workgroupBarrier();
  }
  let r = red[0];
  workgroupBarrier();
  return r;
}

fn reduce_max(lid: u32) -> f32 {
  workgroupBarrier();
  for (var s = WG / 2u; s > 0u; s >>= 1u) {
    if (lid < s) { red[lid] = max(red[lid], red[lid + s]); }
    workgroupBarrier();
  }
  let r = red[0];
  workgroupBarrier();
  return r;
}

// ---- weights: the words of a row, and the dot product of a part of a row with aget(x..)

fn row_words(t: u32, k: u32) -> u32 {
  switch t {
    case T_Q4K: { return k / 256u * 36u; }
    case T_Q6K: { return k / 256u * 52u; }
    case T_F32: { return k; }
    default: { return k / 2u; }
  }
}

// get_scale_min_k4 of ggml-quants.c: the 6-bit scale and min of sub-block j, scales at byte sb
fn q4k_scale_min(sb: u32, j: u32) -> vec2<u32> {
  if (j < 4u) {
    return vec2<u32>(wbyte(sb + j) & 63u, wbyte(sb + j + 4u) & 63u);
  }
  let sc = (wbyte(sb + j + 4u) & 0xFu) | ((wbyte(sb + j - 4u) >> 6u) << 4u);
  let mn = (wbyte(sb + j + 4u) >> 4u) | ((wbyte(sb + j) >> 6u) << 4u);
  return vec2<u32>(sc, mn);
}

// Q4_K: 64 elements of a block (u = 0..3), sub-blocks 2u (low nibbles) and 2u+1 (high nibbles)
fn q4k_dot64(bw: u32, u: u32, x: u32) -> f32 {
  let dm = unpack2x16float(W[bw]);
  let s0 = q4k_scale_min(bw * 4u + 4u, 2u * u);
  let s1 = q4k_scale_min(bw * 4u + 4u, 2u * u + 1u);
  var sq0 = 0.0; var sx0 = 0.0; var sq1 = 0.0; var sx1 = 0.0;
  let qw = bw + 4u + u * 8u;
  let xo = x + u * 64u;
  for (var i = 0u; i < 8u; i++) {
    let q = W[qw + i];
    for (var b = 0u; b < 4u; b++) {
      let xl = aget(xo + i * 4u + b);
      let xh = aget(xo + 32u + i * 4u + b);
      sq0 += f32((q >> (b * 8u)) & 0xFu) * xl;
      sq1 += f32((q >> (b * 8u + 4u)) & 0xFu) * xh;
      sx0 += xl;
      sx1 += xh;
    }
  }
  return dm.x * (f32(s0.x) * sq0 + f32(s1.x) * sq1) - dm.y * (f32(s0.y) * sx0 + f32(s1.y) * sx1);
}

fn s8(b: u32) -> f32 { return f32(bitcast<i32>(b << 24u) >> 24u); }

// the f16 scale d of global block gb of a Q6_K tensor whose d array starts at word db
fn q6k_d(db: u32, gb: u32) -> f32 {
  let v = unpack2x16float(W[db + gb / 2u]);
  return select(v.x, v.y, (gb & 1u) == 1u);
}

// Q6_K: 64 elements of a block at word bw with scale d: u = 2n + is covers l in [16is, 16is+16)
// of half n, at l, l+32, l+64, l+96.
fn q6k_dot64(bw: u32, d: f32, u: u32, x: u32) -> f32 {
  let n = u / 2u;
  let is = u % 2u;
  let qlb = bw * 4u + 64u * n;
  let qhb = bw * 4u + 128u + 32u * n;
  let scb = bw * 4u + 192u + 8u * n;
  var s1 = 0.0; var s2 = 0.0; var s3 = 0.0; var s4 = 0.0;
  let xo = x + 128u * n;
  for (var l = 16u * is; l < 16u * is + 16u; l++) {
    let a = wbyte(qlb + l);
    let b = wbyte(qlb + l + 32u);
    let h = wbyte(qhb + l);
    let q1 = f32(i32((a & 0xFu) | ((h & 3u) << 4u)) - 32);
    let q2 = f32(i32((b & 0xFu) | (((h >> 2u) & 3u) << 4u)) - 32);
    let q3 = f32(i32((a >> 4u) | (((h >> 4u) & 3u) << 4u)) - 32);
    let q4 = f32(i32((b >> 4u) | (((h >> 6u) & 3u) << 4u)) - 32);
    s1 += q1 * aget(xo + l);
    s2 += q2 * aget(xo + l + 32u);
    s3 += q3 * aget(xo + l + 64u);
    s4 += q4 * aget(xo + l + 96u);
  }
  return d * (s8(wbyte(scb + is)) * s1 + s8(wbyte(scb + is + 2u)) * s2 +
              s8(wbyte(scb + is + 4u)) * s3 + s8(wbyte(scb + is + 6u)) * s4);
}

// the dot product of 64 elements of a row from element e (a multiple of 64) with aget(x + e..);
// gb0: the global index of the row's first block, for a Q6_K scale
fn dot64(t: u32, rw: u32, e: u32, x: u32, gb0: u32) -> f32 {
  switch t {
    case T_Q4K: { return q4k_dot64(rw + e / 256u * 36u, (e % 256u) / 64u, x + e / 256u * 256u); }
    case T_Q6K: { return q6k_dot64(rw + e / 256u * 52u, q6k_d(p.d, gb0 + e / 256u), (e % 256u) / 64u, x + e / 256u * 256u); }
    case T_F32: {
      var s = 0.0;
      for (var i = 0u; i < 64u; i++) { s += wf32(rw + e + i) * aget(x + e + i); }
      return s;
    }
    case T_BF16: {
      var s = 0.0;
      for (var i = 0u; i < 32u; i++) {
        let v = W[rw + e / 2u + i];
        s += bitcast<f32>(v << 16u) * aget(x + e + 2u * i) + bitcast<f32>(v & 0xFFFF0000u) * aget(x + e + 2u * i + 1u);
      }
      return s;
    }
    default: {
      var s = 0.0;
      for (var i = 0u; i < 32u; i++) {
        let v = unpack2x16float(W[rw + e / 2u + i]);
        s += v.x * aget(x + e + 2u * i) + v.y * aget(x + e + 2u * i + 1u);
      }
      return s;
    }
  }
}

// ---- ops

// y[r] = f0 * W[r] . x for r < n, eight rows a workgroup, 32 invocations a row.
// The first a rows go through SiLU. MV_ID: workgroup row y is the y-th used expert, whose index
// is I[c + y]; its rows are the w-th tensor's from expert*n, its input x + y*k when b is 1.
fn op_mv(wid: vec3<u32>, lid: u32, by_id: bool) {
  let r = wid.x * 8u + lid / 32u;
  let lane = lid % 32u;
  var x = p.x;
  var y = p.y;
  var gr = r;  // the row in the whole tensor
  if (by_id) {
    gr += I[p.c + wid.y] * p.n;
    if (p.b == 1u) { x += wid.y * p.k; }
    y += wid.y * p.n;
  }
  var acc = 0.0;
  if (r < p.n) {
    let rw = p.w + gr * row_words(p.t, p.k);
    for (var e = lane * 64u; e < p.k; e += 32u * 64u) {
      acc += dot64(p.t, rw, e, x, gr * (p.k / 256u));
    }
  }
  red[lid] = acc;
  workgroupBarrier();
  for (var s = 16u; s > 0u; s >>= 1u) {
    if (lane < s) { red[lid] += red[lid + s]; }
    workgroupBarrier();
  }
  if (lane == 0u && r < p.n) {
    var v = red[lid] * p.f0;
    if (r < p.a) { v = silu(v); }
    aset(y + r, v);
  }
}

// the token's embedding, a Q4_K row of W at w, into the 4 streams at y
fn op_embed(wid: u32, lid: u32) {
  let e = wid * WG + lid;
  let tok = I[p.c];  // I_TOK, or I_ARGMAX: the token the step before chose
  let bw = p.w + tok * (p.n / 256u * 36u) + e / 256u * 36u;
  let u = (e % 256u) / 64u;
  let l = e % 64u;
  let dm = unpack2x16float(W[bw]);
  var sm: vec2<u32>;
  var q: u32;
  let qb = wbyte(bw * 4u + 16u + u * 32u + (l % 32u));
  if (l < 32u) {
    sm = q4k_scale_min(bw * 4u + 4u, 2u * u);
    q = qb & 0xFu;
  } else {
    sm = q4k_scale_min(bw * 4u + 4u, 2u * u + 1u);
    q = qb >> 4u;
  }
  let v = dm.x * f32(sm.x) * f32(q) - dm.y * f32(sm.y);
  for (var s = 0u; s < 4u; s++) { aset(p.y + s * p.n + e, v); }
}

// grouped RMSNorm: k groups of n at x, each scaled by 1/rms(group) and by the f32 weight at w
fn op_hcnorm(wid: u32, lid: u32) {
  let base = wid * p.n;
  var ss = 0.0;
  for (var i = lid; i < p.n; i += WG) { let v = aget(p.x + base + i); ss += v * v; }
  red[lid] = ss;
  let sum = reduce_sum(lid);
  let sc = 1.0 / sqrt(sum / f32(p.n) + p.f0);
  for (var i = lid; i < p.n; i += WG) {
    aset(p.y + base + i, aget(p.x + base + i) * sc * wf32(p.w + base + i));
  }
}

// the hyper-connection mix: y[i] = f0 * sum over the k streams of x[s][i] * sigmoid(z[s][i])
fn op_hcmix(wid: u32, lid: u32) {
  let i = wid * WG + lid;
  if (i >= p.n) { return; }
  var s = 0.0;
  for (var j = 0u; j < p.k; j++) { s += aget(p.x + j * p.n + i) * sigmoid(aget(p.z + j * p.n + i)); }
  aset(p.y + i, s * p.f0);
}

// the hyper-connection combine: y[s][i] += x[i] * 2 sigmoid(z[s])
fn op_hcadd(wid: u32, lid: u32) {
  let j = wid * WG + lid;
  if (j >= p.n * p.k) { return; }
  let s = j / p.n;
  aset(p.y + j, aget(p.y + j) + aget(p.x + j % p.n) * 2.0 * sigmoid(aget(p.z + s)));
}

// the DeltaNet's causal conv over n channels, kernel 4: history in S at a (3 a channel),
// weights f32 [channel][4] at w, input x, SiLU output y
// A DeltaNet layer's conv state, 8192 channels x the last 3 inputs, has two copies CONV_COPY
// apart: a token at position pos reads copy pos & 1 and writes copy (pos + 1) & 1.
const CONV_COPY = 24576u;

fn op_gdn_conv(wid: u32, lid: u32) {
  let c = wid * WG + lid;
  if (c >= p.n) { return; }
  let pos = I[I_POS];
  let h = p.a + (pos & 1u) * CONV_COPY + c * 3u;
  let o = p.a + ((pos + 1u) & 1u) * CONV_COPY + c * 3u;
  let x0 = sget(h); let x1 = sget(h + 1u); let x2 = sget(h + 2u); let x3 = aget(p.x + c);
  let wb = p.w + c * 4u;
  let v = wf32(wb) * x0 + wf32(wb + 1u) * x1 + wf32(wb + 2u) * x2 + wf32(wb + 3u) * x3;
  sset(o, x1); sset(o + 1u, x2); sset(o + 2u, x3);
  aset(p.y + c, silu(v));
}

// workgroups 0..31: L2-normalize the 16 q heads then the 16 k heads of 128 at x (eps f0);
// workgroup 32: beta = sigmoid(ba[h]) and g = softplus(ba[32+h] + dt[h]) * a[h] for 32 v heads,
// ba at z, dt at word w, a at word b, into y (beta) and y + 32 (g)
fn op_gdn_norm(wid: u32, lid: u32) {
  if (wid == 32u) {
    if (lid < 32u) {
      aset(p.y + lid, sigmoid(aget(p.z + lid)));
      let al = aget(p.z + 32u + lid) + wf32(p.w + lid);
      var sp = al;
      if (al <= 20.0) { sp = log(1.0 + exp(al)); }
      aset(p.y + 32u + lid, sp * wf32(p.b + lid));
    }
    return;
  }
  let o = p.x + wid * 128u;
  var v = 0.0;
  if (lid < 128u) { v = aget(o + lid); }
  red[lid] = v * v;
  let sum = reduce_sum(lid);
  if (lid < 128u) { aset(o + lid, v / sqrt(sum + p.f0)); }
}

// the gated delta rule for v head wid (of 32) with k head wid % 16: state rows j (v) of 128 (k)
// in S at a; q, k, v from x (q 0, k 2048, v 4096); beta and g at z; output y
fn op_gdn_delta(wid: u32, lid: u32) {
  let kh = wid % 16u;
  if (lid < 128u) {
    sh[lid] = aget(p.x + kh * 128u + lid);
    sh[128u + lid] = aget(p.x + 2048u + kh * 128u + lid);
  }
  workgroupBarrier();
  if (lid >= 128u) { return; }
  let j = lid;
  let beta = aget(p.z + wid);
  let decay = exp(aget(p.z + 32u + wid));
  let sb = (p.a + wid * 16384u + j * 128u) / 4u;
  var sk = 0.0;
  for (var i = 0u; i < 32u; i++) { sk += dot(DS[sb + i], vec4<f32>(sh[128u + 4u * i], sh[129u + 4u * i], sh[130u + 4u * i], sh[131u + 4u * i])); }
  sk *= decay;
  let delta = (aget(p.x + 4096u + wid * 128u + j) - sk) * beta;
  var o = 0.0;
  for (var i = 0u; i < 32u; i++) {
    let kv = vec4<f32>(sh[128u + 4u * i], sh[129u + 4u * i], sh[130u + 4u * i], sh[131u + 4u * i]);
    let qv = vec4<f32>(sh[4u * i], sh[4u * i + 1u], sh[4u * i + 2u], sh[4u * i + 3u]);
    let s = DS[sb + i] * decay + kv * delta;
    DS[sb + i] = s;
    o += dot(s, qv);
  }
  aset(p.y + wid * 128u + j, o * p.f0);
}

// gated RMSNorm per v head of 128: y = rmsnorm(x) * w * sigmoid(z), eps f0
fn op_gdn_out(wid: u32, lid: u32) {
  let o = wid * 128u;
  var v = 0.0;
  if (lid < 128u) { v = aget(p.x + o + lid); }
  red[lid] = v * v;
  let sum = reduce_sum(lid);
  if (lid < 128u) {
    let sc = 1.0 / sqrt(sum / 128.0 + p.f0);
    aset(p.y + o + lid, v * sc * wf32(p.w + lid) * sigmoid(aget(p.z + o + lid)));
  }
}

// RoPE NeoX over the first 64 dims of the head at sh[0..], theta = pos * base^(-2i/64)
fn rope256(lid: u32, pos: u32) { rope_at(0u, lid, pos); }

fn rope_at(b: u32, lid: u32, pos: u32) {
  if (lid < 32u) {
    let th = f32(pos) * pow(p.f1, -f32(2u * lid) / 64.0);
    // the angle reduced to [-pi, pi] before sin and cos
    let tp = 6.283185307179586;
    let r = th - tp * round(th / tp);
    let c = cos(r);
    let s = sin(r);
    let x0 = sh[b + lid];
    let x1 = sh[b + lid + 32u];
    sh[b + lid] = x0 * c - x1 * s;
    sh[b + lid + 32u] = x0 * s + x1 * c;
  }
}

// workgroups 0..15: q head h = RMSNorm(x[h*512..+256]) * qnorm, roped, into y[h*256..];
// 16..17: k head = RMSNorm(z[kh*256..]) * knorm, roped, into the KV cache at the token's position;
// 18..19: v head from z + 512 into the cache. qnorm at w, knorm at w + 256, eps f0.
// The cache: layer a, position j: K heads (2 * 128 words of f16 pairs), then V heads.
fn op_att_prep(wid: u32, lid: u32) {
  let pos = I[I_POS];
  var src: u32;
  var nw: u32;
  if (wid < 16u) { src = p.x + wid * 512u; nw = p.w; }
  else if (wid < 18u) { src = p.z + (wid - 16u) * 256u; nw = p.w + 256u; }
  else { src = p.z + 512u + (wid - 18u) * 256u; nw = 0u; }
  let v = aget(src + lid);
  if (wid < 18u) {
    red[lid] = v * v;
    let sum = reduce_sum(lid);
    sh[lid] = v / sqrt(sum / 256.0 + p.f0) * wf32(nw + lid);
    workgroupBarrier();
    rope256(lid, pos);
    workgroupBarrier();
  } else {
    sh[lid] = v;
    workgroupBarrier();
  }
  if (wid < 16u) {
    aset(p.y + wid * 256u + lid, sh[lid]);
    return;
  }
  if (lid < 128u) {
    var hd: u32;
    if (wid < 18u) { hd = wid - 16u; } else { hd = 2u + wid - 18u; }
    let cw = ((p.a * p.b + pos) * 4u + hd) * 128u + lid;
    KV[cw] = pack2x16float(vec2<f32>(sh[2u * lid], sh[2u * lid + 1u]));
  }
}

// the j-th cell a token attends to: all of 0..pos when I[I_SELN] is 0, else the 4 cells of each
// pool QSA picked, then the tail: the cells of the token's own unfinished pool, up to itself
fn att_cell(j: u32, nsel: u32, pos: u32) -> u32 {
  if (nsel == 0u) { return j; }
  if (j < 4u * nsel) { return 4u * I[I_SEL + j / 4u] + j % 4u; }
  return (pos + 1u) / 4u * 4u + (j - 4u * nsel);
}

// attention of q head wid over the cells of KV layer a (b positions a layer): scores into A at
// c (wid * b each), output gated by sigmoid of x's gate half, into y
fn op_att(wid: u32, lid: u32) {
  let pos = I[I_POS];
  let nsel = I[I_SELN];
  var n = pos + 1u;
  if (nsel != 0u) { n = 4u * nsel + (pos + 1u) % 4u; }
  let kh = wid / 8u;
  sh[lid] = aget(p.z + wid * 256u + lid);
  workgroupBarrier();
  let sc = p.c + wid * p.b;
  var mx = -3.4e38;
  for (var j = lid; j < n; j += WG) {
    let kw = ((p.a * p.b + att_cell(j, nsel, pos)) * 4u + kh) * 128u;
    var s = 0.0;
    for (var i = 0u; i < 128u; i++) {
      let k2 = unpack2x16float(KV[kw + i]);
      s += k2.x * sh[2u * i] + k2.y * sh[2u * i + 1u];
    }
    s *= p.f0;
    aset(sc + j, s);
    mx = max(mx, s);
  }
  red[lid] = mx;
  let m = reduce_max(lid);
  var sum = 0.0;
  for (var j = lid; j < n; j += WG) {
    let e = exp(aget(sc + j) - m);
    aset(sc + j, e);
    sum += e;
  }
  red[lid] = sum;
  let tot = reduce_sum(lid);
  storageBarrier();
  workgroupBarrier();
  // output dim lid: the weighted sum of V
  var o = 0.0;
  let hw = lid / 2u;
  let hi = lid % 2u;
  for (var j = 0u; j < n; j++) {
    let vw = ((p.a * p.b + att_cell(j, nsel, pos)) * 4u + 2u + kh) * 128u + hw;
    let v2 = unpack2x16float(KV[vw]);
    var v = v2.x;
    if (hi == 1u) { v = v2.y; }
    o += aget(sc + j) * v;
  }
  o /= tot;
  aset(p.y + wid * 256u + lid, o * sigmoid(aget(p.x + wid * 512u + 256u + lid)));
}

// QSA keys of a full-attention layer: the indexer's raw key (128 at x) into slot pos % 4 of the
// ring in S at a; when the token completes a pool of 4, their mean, RMSNorm'd (weight at w, eps
// f0) and roped at the pool's first position (base f1), into pool pos / 4 of S at b
fn op_idx_key(lid: u32) {
  let pos = upos(lid);
  if (lid < 128u) { sset(p.a + (pos % 4u) * 128u + lid, aget(p.x + lid)); }
  if ((pos + 1u) % 4u != 0u) { return; }
  storageBarrier();
  workgroupBarrier();
  var v = 0.0;
  if (lid < 128u) {
    v = (sget(p.a + lid) + sget(p.a + 128u + lid) + sget(p.a + 256u + lid) + sget(p.a + 384u + lid)) * 0.25;
  }
  red[lid] = v * v;
  let sum = reduce_sum(lid);
  if (lid < 128u) { sh[lid] = v / sqrt(sum / 128.0 + p.f0) * wf32(p.w + lid); }
  workgroupBarrier();
  rope_at(0u, lid, pos - 3u);
  workgroupBarrier();
  if (lid < 128u) { sset(p.b + (pos / 4u) * 128u + lid, sh[lid]); }
}

// QSA selection: with more than 512 visible pools, score each, sum over the 4 indexer heads of
// relu(q_h . pooled key) / sqrt(128), and pick the top 512 into I[I_SEL..]; q (4 x 128) at x,
// its norm weight at w, eps f0, rope base f1; pooled keys in S at b
fn op_idx_sel(lid: u32) {
  let pos = upos(lid);
  let nv = (pos + 1u) / 4u;
  if (nv <= QSA_TOP) {
    if (lid == 0u) { I[I_SELN] = 0u; }
    return;
  }
  // the 4 query heads: RMSNorm per head, rope at pos
  for (var h = 0u; h < 4u; h++) {
    var v = 0.0;
    if (lid < 128u) { v = aget(p.x + h * 128u + lid); }
    red[lid] = v * v;
    let sum = reduce_sum(lid);
    if (lid < 128u) { sh[h * 128u + lid] = v / sqrt(sum / 128.0 + p.f0) * wf32(p.w + lid); }
    workgroupBarrier();
    rope_at(h * 128u, lid, pos);
    workgroupBarrier();
  }
  for (var g = lid; g < 2048u; g += WG) {
    var sc = -3.4e38;
    if (g < nv) {
      sc = 0.0;
      for (var h = 0u; h < 4u; h++) {
        var d = 0.0;
        for (var i = 0u; i < 128u; i++) { d += sh[h * 128u + i] * sget(p.b + g * 128u + i); }
        sc += max(d, 0.0);
      }
      sc *= 0.08838834764831845;
    }
    skey[g] = sc;
    sidx[g] = g;
  }
  workgroupBarrier();
  // bitonic sort, descending by score, lowest index first on a tie
  for (var k = 2u; k <= 2048u; k <<= 1u) {
    for (var j = k >> 1u; j > 0u; j >>= 1u) {
      for (var t = lid; t < 1024u; t += WG) {
        let i = 2u * j * (t / j) + t % j;
        let l = i + j;
        let desc = (i & k) == 0u;
        let ki = skey[i]; let kl = skey[l];
        let ii = sidx[i]; let il = sidx[l];
        let l_first = kl > ki || (kl == ki && il < ii);
        if (l_first == desc) {
          skey[i] = kl; skey[l] = ki;
          sidx[i] = il; sidx[l] = ii;
        }
      }
      workgroupBarrier();
    }
  }
  for (var t = lid; t < QSA_TOP; t += WG) { I[I_SEL + t] = sidx[t]; }
  if (lid == 0u) { I[I_SELN] = QSA_TOP; }
}

// the router: softmax over the n logits at x, the top k (8) experts by probability into I at c,
// their probabilities normalized to sum 1 into y
fn op_topk(lid: u32) {
  let v = aget(p.x + lid);
  red[lid] = v;
  let m = reduce_max(lid);
  let e = exp(v - m);
  red[lid] = e;
  let tot = reduce_sum(lid);
  var pr = e / tot;
  sh[lid] = pr;
  var wsum = 0.0;
  for (var k = 0u; k < p.k; k++) {
    // the highest remaining probability, lowest index on a tie
    red[lid] = sh[lid];
    redi[lid] = lid;
    workgroupBarrier();
    for (var s = WG / 2u; s > 0u; s >>= 1u) {
      if (lid < s) {
        let o = lid + s;
        if (red[o] > red[lid] || (red[o] == red[lid] && redi[o] < redi[lid])) {
          red[lid] = red[o];
          redi[lid] = redi[o];
        }
      }
      workgroupBarrier();
    }
    let best = redi[0];
    let bp = red[0];
    workgroupBarrier();
    if (lid == 0u) {
      I[p.c + k] = best;
      aset(p.y + k, bp);
    }
    wsum += bp;
    if (lid == best) { sh[lid] = -1.0; }
    workgroupBarrier();
  }
  storageBarrier();
  workgroupBarrier();
  if (lid < p.k) { aset(p.y + lid, aget(p.y + lid) / max(wsum, 6.103515625e-5)); }
}

// y = silu(x) * z, n elements
fn op_swiglu(wid: u32, lid: u32) {
  let i = wid * WG + lid;
  if (i < p.n) { aset(p.y + i, silu(aget(p.x + i)) * aget(p.z + i)); }
}

// y[i] = sum over the k used experts of weight[e] (at a) * x[e][i] + sigmoid(aget(b)) * z[i]
fn op_moe_sum(wid: u32, lid: u32) {
  let i = wid * WG + lid;
  if (i >= p.n) { return; }
  var s = 0.0;
  for (var e = 0u; e < p.k; e++) { s += aget(p.a + e) * aget(p.x + e * p.n + i); }
  aset(p.y + i, s + sigmoid(aget(p.b)) * aget(p.z + i));
}

// PLE gate for stream wid: s = key[s] . query[s] / sqrt(n), gate = sigmoid(sign(s) sqrt(max(|s|, 1e-6))),
// y[s] = value * gate; key x, query z, value a
fn op_ple_gate(wid: u32, lid: u32) {
  var d = 0.0;
  for (var i = lid; i < p.n; i += WG) { d += aget(p.x + wid * p.n + i) * aget(p.z + wid * p.n + i); }
  red[lid] = d;
  let s = reduce_sum(lid) / sqrt(f32(p.n));
  let g = sigmoid(sign(s) * sqrt(max(abs(s), 1e-6)));
  for (var i = lid; i < p.n; i += WG) { aset(p.y + wid * p.n + i, aget(p.a + i) * g); }
}

// PLE's depthwise causal conv over n channels, kernel 4 dilated by 3: history of the 9 earlier
// normalized rows in S at a (9 a channel, oldest first), weights f16 [channel][4] at w; input x;
// y[c] += z[c] (the gated value) + silu(conv)
fn op_ple_conv(wid: u32, lid: u32) {
  let c = wid * WG + lid;
  if (c >= p.n) { return; }
  let h = p.a + c * 9u;
  let w01 = unpack2x16float(W[p.w + c * 2u]);
  let w23 = unpack2x16float(W[p.w + c * 2u + 1u]);
  let xt = aget(p.x + c);
  let v = w01.x * sget(h) + w01.y * sget(h + 3u) + w23.x * sget(h + 6u) + w23.y * xt;
  for (var i = 0u; i < 8u; i++) { sset(h + i, sget(h + i + 1u)); }
  sset(h + 8u, xt);
  aset(p.y + c, aget(p.y + c) + aget(p.z + c) + silu(v));
}

fn op_copy(wid: u32, lid: u32) {
  let i = wid * WG + lid;
  if (i < p.n) { aset(p.y + i, aget(p.x + i)); }
}

// the index of the largest of n values at x, into I at c: one workgroup
// the argmax of the logits in two dispatches, the lower index on a tie: with p.d 1, workgroup
// wid's best of its p.k of the p.n floats at p.x, as (value, index) at p.a + 2 wid; with p.d 2,
// the best of the p.n such pairs at p.x, its index into I[p.c]
fn op_argmax(wid: u32, lid: u32) {
  var bv = -3.4e38;
  var bi = 0u;
  if (p.d == 1u) {
    for (var i = wid * p.k + lid; i < min((wid + 1u) * p.k, p.n); i += WG) {
      let v = aget(p.x + i);
      if (v > bv) { bv = v; bi = i; }
    }
  } else {
    for (var i = lid; i < p.n; i += WG) {
      let v = aget(p.x + 2u * i);
      let vi = u32(aget(p.x + 2u * i + 1u));
      if (v > bv || (v == bv && vi < bi)) { bv = v; bi = vi; }
    }
  }
  red[lid] = bv;
  redi[lid] = bi;
  workgroupBarrier();
  for (var s = WG / 2u; s > 0u; s >>= 1u) {
    if (lid < s) {
      let o = lid + s;
      if (red[o] > red[lid] || (red[o] == red[lid] && redi[o] < redi[lid])) {
        red[lid] = red[o];
        redi[lid] = redi[o];
      }
    }
    workgroupBarrier();
  }
  if (lid == 0u) {
    if (p.d == 1u) { aset(p.a + 2u * wid, red[0]); aset(p.a + 2u * wid + 1u, f32(redi[0])); }
    else { I[p.c] = redi[0]; }
  }
}

@compute @workgroup_size(256)
fn main(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  switch p.op {
    case OP_EMBED: { op_embed(wid.x, lid); }
    case OP_MV: { op_mv(wid, lid, false); }
    case OP_MV_ID: { op_mv(wid, lid, true); }
    case OP_HCNORM: { op_hcnorm(wid.x, lid); }
    case OP_HCMIX: { op_hcmix(wid.x, lid); }
    case OP_HCADD: { op_hcadd(wid.x, lid); }
    case OP_GDN_CONV: { op_gdn_conv(wid.x, lid); }
    case OP_GDN_NORM: { op_gdn_norm(wid.x, lid); }
    case OP_GDN_DELTA: { op_gdn_delta(wid.x, lid); }
    case OP_GDN_OUT: { op_gdn_out(wid.x, lid); }
    case OP_ATT_PREP: { op_att_prep(wid.x, lid); }
    case OP_ATT: { op_att(wid.x, lid); }
    case OP_TOPK: { op_topk(lid); }
    case OP_SWIGLU: { op_swiglu(wid.x, lid); }
    case OP_MOE_SUM: { op_moe_sum(wid.x, lid); }
    case OP_PLE_GATE: { op_ple_gate(wid.x, lid); }
    case OP_PLE_CONV: { op_ple_conv(wid.x, lid); }
    case OP_COPY: { op_copy(wid.x, lid); }
    case OP_ARGMAX: { op_argmax(wid.x, lid); }
    case OP_IDX_KEY: { op_idx_key(lid); }
    case OP_IDX_SEL: { op_idx_sel(lid); }
    default: {}
  }
}

// ======== v2: fused ops, subgroup reductions, vector loads

var<workgroup> tk_id: array<u32, 8>;   // moegate: the used experts
var<workgroup> tk_w: array<f32, 8>;    // and their weights


const NIB_LO = vec4<u32>(0u, 8u, 16u, 24u);
const NIB_HI = vec4<u32>(4u, 12u, 20u, 28u);

var<workgroup> xs: array<vec4<f32>, 1152>;  // the input, staged: slices of 2048 floats, or moedown's 9 x 512

// 4 floats of the staged input from vector xb + i
fn xld(xb: u32, i: u32) -> vec4<f32> { return xs[xb + i]; }

// n floats of A from x (a multiple of 4) into xs, each vector by one invocation
fn stage(lid: u32, x: u32, n: u32) {
  for (var i = lid; i < n / 4u; i += WG) { xs[i] = a4(x / 4u + i); }
  workgroupBarrier();
  // Q6_K's offset wants the sums of 16 (Q4_K's minimums sum as they go, cheaper than this step)
  if (q6k_any()) { stage_sums(lid, n / 4u); }
}

// whether one of the record's matrices (p.g of mvm's, else the first two) is Q6_K
fn q6k_any() -> bool {
  var q = p.s[0].y == T_Q6K || p.s[2].y == T_Q6K;
  for (var i = 2u; i < p.g; i++) { q = q || p.s[2u * i].y == T_Q6K; }
  return q;
}

var<workgroup> xsum: array<f32, 288>;  // the sums of each 16 staged floats (4 vectors)

// the sums of the nv staged vectors, 4 at a time, which the K-quants' minimums and offsets want
fn stage_sums(lid: u32, nv: u32) {
  for (var i = lid; i < nv / 4u; i += WG) { xsum[i] = hsum(xs[4u * i]) + hsum(xs[4u * i + 1u]) + hsum(xs[4u * i + 2u]) + hsum(xs[4u * i + 3u]); }
  workgroupBarrier();
}



fn hbyte(h: vec4<u32>, k: u32) -> u32 { return (h[1u + (k >> 2u)] >> ((k & 3u) * 8u)) & 0xFFu; }

// the scale and min of Q4_K sub-block j from the block's first 16 bytes h: get_scale_min_k4 with
// byte j & 3 of the three scale words
fn q4k_sm(h: vec4<u32>, j: u32) -> vec2<f32> {
  let sh = (j & 3u) * 8u;
  let lo = (h.y >> sh) & 0xFFu;
  let mid = (h.z >> sh) & 0xFFu;
  let hi = (h.w >> sh) & 0xFFu;
  let a = vec2<u32>(lo & 63u, mid & 63u);
  let b = vec2<u32>((hi & 0xFu) | ((lo >> 6u) << 4u), (hi >> 4u) | ((mid >> 6u) << 4u));
  return vec2<f32>(select(a, b, j >= 4u));
}


fn sc4byte(v: vec4<u32>, k: u32) -> f32 { return f32(bitcast<i32>(((v[k >> 2u] >> ((k & 3u) * 8u)) & 0xFFu) << 24u) >> 24u); }

// the 4 int8 scales sc[8n + is + {0, 2, 4, 6}] of a Q6_K block from its scale vector v
fn q6k_sc(v: vec4<u32>, n: u32, is: u32) -> vec4<f32> {
  let w = select(v.xy, v.zw, n == 1u);
  let s0 = 8u * is;
  let s2 = 8u * is + 16u;
  let b = vec4<u32>(w.x >> s0, w.x >> s2, w.y >> s0, w.y >> s2) & vec4<u32>(0xFFu);
  return vec4<f32>((vec4<i32>(b << vec4<u32>(24u))) >> vec4<u32>(24u));
}


// lane l of the L lanes of row `row` (of the whole tensor) of a k-column matrix at word w of type t:
// its part of the row's dot product with the input at vector xb
fn mat_part(t: u32, w: u32, db: u32, k: u32, row: u32, l: u32, L: u32, xb: u32) -> f32 {
  return mat_part_r(t, w, db, k, row, l, L, xb, 0u, k / 256u);
}

// mat_part over the quantized blocks [ib0, ib1) of the row only, with block ib0's input at xb
fn mat_part_r(t: u32, w: u32, db: u32, k: u32, row: u32, l: u32, L: u32, xb: u32, ib0: u32, ib1: u32) -> f32 {
  var s = 0.0;
  switch t {
    case T_Q4K: {
      let nb = k / 256u;
      for (var ib = ib0 + l / 4u; ib < ib1; ib += L / 4u) { s += q4k_part_4((w + (row * nb + ib) * 36u) / 4u, l % 4u, xb, (ib - ib0) * 64u); }
    }
    case T_Q6K: {
      let nb = k / 256u;
      for (var ib = ib0 + l / 4u; ib < ib1; ib += L / 4u) {
        let gb = row * nb + ib;
        s += q6k_part_4((w + gb * 52u) / 4u, q6k_d(db, gb), l % 4u, xb, (ib - ib0) * 64u);
      }
    }
    case T_BF16: {
      for (var e = l * 8u; e < k; e += L * 8u) {
        let v = W4[(w + (row * k + e) / 2u) / 4u];
        let lo = vec4<f32>(bitcast<f32>(v.x << 16u), bitcast<f32>(v.x & 0xFFFF0000u), bitcast<f32>(v.y << 16u), bitcast<f32>(v.y & 0xFFFF0000u));
        let hi = vec4<f32>(bitcast<f32>(v.z << 16u), bitcast<f32>(v.z & 0xFFFF0000u), bitcast<f32>(v.w << 16u), bitcast<f32>(v.w & 0xFFFF0000u));
        s += dot(lo, xld(xb, e / 4u)) + dot(hi, xld(xb, e / 4u + 1u));
      }
    }
    case T_F32: {
      for (var e = l * 4u; e < k; e += L * 4u) { s += dot(bitcast<vec4<f32>>(W4[(w + row * k + e) / 4u]), xld(xb, e / 4u)); }
    }
    default: {}
  }
  return s;
}


// ---- two rows at once: the input loaded once for both, rows A and B at the same block of their
// matrices (of one type)


fn q6k_q(av: vec4<u32>, bv: vec4<u32>, hv: vec4<u32>) -> array<vec4<f32>, 4> {
  let m4 = vec4<u32>(15u);
  let m2 = vec4<u32>(3u);
  return array<vec4<f32>, 4>(
    vec4<f32>(vec4<i32>(((av >> NIB_LO) & m4) | (((hv >> NIB_LO) & m2) << vec4<u32>(4u)))) - 32.0,
    vec4<f32>(vec4<i32>(((bv >> NIB_LO) & m4) | (((hv >> (NIB_LO + vec4<u32>(2u))) & m2) << vec4<u32>(4u)))) - 32.0,
    vec4<f32>(vec4<i32>(((av >> NIB_HI) & m4) | (((hv >> (NIB_LO + vec4<u32>(4u))) & m2) << vec4<u32>(4u)))) - 32.0,
    vec4<f32>(vec4<i32>(((bv >> NIB_HI) & m4) | (((hv >> (NIB_LO + vec4<u32>(6u))) & m2) << vec4<u32>(4u)))) - 32.0);
}


// the parts of rows ra (of the matrix at word wa, d array da) and rb (wb, db) of type t, blocks
// [ib0, ib1), as mat_part_r; F32 and BF16 rows one after the other
fn mat_part2(t: u32, wa: u32, dba: u32, ra: u32, wb: u32, dbb: u32, rb: u32, k: u32, l: u32, L: u32, xb: u32, ib0: u32, ib1: u32) -> vec2<f32> {
  var s = vec2<f32>(0.0);
  switch t {
    case T_Q4K: {
      let nb = k / 256u;
      for (var ib = ib0 + l / 4u; ib < ib1; ib += L / 4u) {
        s += q4k_dot2_4((wa + (ra * nb + ib) * 36u) / 4u, (wb + (rb * nb + ib) * 36u) / 4u, l % 4u, xb, (ib - ib0) * 64u);
      }
    }
    case T_Q6K: {
      let nb = k / 256u;
      for (var ib = ib0 + l / 4u; ib < ib1; ib += L / 4u) {
        let ga = ra * nb + ib;
        let gb = rb * nb + ib;
        s += q6k_dot2_4((wa + ga * 52u) / 4u, q6k_d(dba, ga), (wb + gb * 52u) / 4u, q6k_d(dbb, gb), l % 4u, xb, (ib - ib0) * 64u);
      }
    }
    default: {
      s = vec2<f32>(mat_part(t, wa, dba, k, ra, l, L, xb), mat_part(t, wb, dbb, k, rb, l, L, xb));
    }
  }
  return s;
}

fn seg_sum2(v: vec2<f32>, L: u32) -> vec2<f32> {
  var s = v;
  for (var o = L / 2u; o > 0u; o >>= 1u) { s += subgroupShuffleXor(s, o); }
  return s;
}


// Q6_K with 4 lanes a block: lane l4 takes the 16 l values of is (l4 & 1) of half n (l4 >> 1), 64
// weights, its three 16-byte loads all used; rows A and B at once
// the 4 quants (0..63) of each of a Q6_K lane's 4 groups in one word: byte j of component g is
// the low nibble from word a (g 0 and 2: bits 0-3, 4-7) or b (g 1 and 3) and the high 2 bits
// from h (bits 2g, 2g + 1 of the byte), for unpack4x8unorm
fn q6k_bytes(a: u32, b: u32, h: u32) -> vec4<u32> {
  let m = 0x0F0F0F0Fu;
  let mh = 0x30303030u;
  return vec4<u32>((a & m) | ((h << 4u) & mh), (b & m) | ((h << 2u) & mh),
                   ((a >> 4u) & m) | (h & mh), ((b >> 4u) & m) | ((h >> 2u) & mh));
}

fn hsum(v: vec4<f32>) -> f32 { return v.x + v.y + v.z + v.w; }

fn q6k_dot2_4(ba: u32, da: f32, bb: u32, db: f32, l4: u32, xb: u32, xi: u32) -> vec2<f32> {
  let n = l4 >> 1u;
  let is = l4 & 1u;
  let qaa = W4[ba + 4u * n + is]; let qba = W4[ba + 4u * n + 2u + is]; let qha = W4[ba + 8u + 2u * n + is];
  let qab = W4[bb + 4u * n + is]; let qbb = W4[bb + 4u * n + 2u + is]; let qhb = W4[bb + 8u + 2u * n + is];
  let fa = q6k_sc(W4[ba + 12u], n, is);
  let fb = q6k_sc(W4[bb + 12u], n, is);
  let xo = xi + 32u * n + 4u * is;
  // sum (q - 32) x = 255 sum unorm(q) x - 32 sum x
  var sa = vec4<f32>(0.0);
  var sb = vec4<f32>(0.0);
  for (var w = 0u; w < 4u; w++) {
    let x1 = xld(xb, xo + w);
    let x2 = xld(xb, xo + 8u + w);
    let x3 = xld(xb, xo + 16u + w);
    let x4 = xld(xb, xo + 24u + w);
    let qa = q6k_bytes(qaa[w], qba[w], qha[w]);
    let qb = q6k_bytes(qab[w], qbb[w], qhb[w]);
    sa += vec4<f32>(dot(unpack4x8unorm(qa.x), x1), dot(unpack4x8unorm(qa.y), x2), dot(unpack4x8unorm(qa.z), x3), dot(unpack4x8unorm(qa.w), x4));
    sb += vec4<f32>(dot(unpack4x8unorm(qb.x), x1), dot(unpack4x8unorm(qb.y), x2), dot(unpack4x8unorm(qb.z), x3), dot(unpack4x8unorm(qb.w), x4));
  }
  let v = (xb + xo) / 4u;
  let tx = 32.0 * vec4<f32>(xsum[v], xsum[v + 2u], xsum[v + 4u], xsum[v + 6u]);
  return vec2<f32>(da * dot(fa, 255.0 * sa - tx), db * dot(fb, 255.0 * sb - tx));
}

fn q6k_part_4(b4: u32, d: f32, l4: u32, xb: u32, xi: u32) -> f32 {
  let n = l4 >> 1u;
  let is = l4 & 1u;
  let qa = W4[b4 + 4u * n + is]; let qb = W4[b4 + 4u * n + 2u + is]; let qh = W4[b4 + 8u + 2u * n + is];
  let f = q6k_sc(W4[b4 + 12u], n, is);
  let xo = xi + 32u * n + 4u * is;
  var sa = vec4<f32>(0.0);
  for (var w = 0u; w < 4u; w++) {
    let q = q6k_bytes(qa[w], qb[w], qh[w]);
    sa += vec4<f32>(dot(unpack4x8unorm(q.x), xld(xb, xo + w)), dot(unpack4x8unorm(q.y), xld(xb, xo + 8u + w)),
                    dot(unpack4x8unorm(q.z), xld(xb, xo + 16u + w)), dot(unpack4x8unorm(q.w), xld(xb, xo + 24u + w)));
  }
  let v = (xb + xo) / 4u;
  return d * dot(f, 255.0 * sa - 32.0 * vec4<f32>(xsum[v], xsum[v + 2u], xsum[v + 4u], xsum[v + 6u]));
}


// Q4_K with 4 lanes a block: lane u takes unit u, 64 weights (sub-blocks 2u, 2u+1), qs bytes
// 32u..32u+31 in two 16-byte loads; rows A and B at once
fn q4k_dot2_4(b4a: u32, b4b: u32, u: u32, xb: u32, xi: u32) -> vec2<f32> {
  let ha = W4[b4a]; let hb = W4[b4b];
  let qa0 = W4[b4a + 1u + 2u * u]; let qa1 = W4[b4a + 2u + 2u * u];
  let qb0 = W4[b4b + 1u + 2u * u]; let qb1 = W4[b4b + 2u + 2u * u];
  let dma = unpack2x16float(ha.x);
  let dmb = unpack2x16float(hb.x);
  let a0 = q4k_sm(ha, 2u * u); let a1 = q4k_sm(ha, 2u * u + 1u);
  let b0 = q4k_sm(hb, 2u * u); let b1 = q4k_sm(hb, 2u * u + 1u);
  let xo = xi + 16u * u;
  var dla = 0.0; var dha = 0.0; var dlb = 0.0; var dhb = 0.0;
  // a word's 8 nibbles, low and high, as unorm bytes: n / 255, the 255 put back with the scales
  var sl = vec4<f32>(0.0); var sx = vec4<f32>(0.0);
  for (var w = 0u; w < 8u; w++) {
    let xl = xld(xb, xo + w);
    let xh = xld(xb, xo + 8u + w);
    let wa = select(qa0[w & 3u], qa1[w & 3u], w >= 4u);
    let wb = select(qb0[w & 3u], qb1[w & 3u], w >= 4u);
    dla += dot(unpack4x8unorm(wa & 0x0F0F0F0Fu), xl);
    dha += dot(unpack4x8unorm((wa >> 4u) & 0x0F0F0F0Fu), xh);
    dlb += dot(unpack4x8unorm(wb & 0x0F0F0F0Fu), xl);
    dhb += dot(unpack4x8unorm((wb >> 4u) & 0x0F0F0F0Fu), xh);
    sl += xl;
    sx += xh;
  }
  let sx0 = hsum(sl);
  let sx1 = hsum(sx);
  return vec2<f32>(255.0 * dma.x * (a0.x * dla + a1.x * dha) - dma.y * (a0.y * sx0 + a1.y * sx1),
                   255.0 * dmb.x * (b0.x * dlb + b1.x * dhb) - dmb.y * (b0.y * sx0 + b1.y * sx1));
}

fn q4k_part_4(b4: u32, u: u32, xb: u32, xi: u32) -> f32 {
  let hd = W4[b4];
  let q0 = W4[b4 + 1u + 2u * u]; let q1 = W4[b4 + 2u + 2u * u];
  let dm = unpack2x16float(hd.x);
  let s0 = q4k_sm(hd, 2u * u); let s1 = q4k_sm(hd, 2u * u + 1u);
  let xo = xi + 16u * u;
  var dl = 0.0; var dh = 0.0;
  var sl = vec4<f32>(0.0); var sx = vec4<f32>(0.0);
  for (var w = 0u; w < 8u; w++) {
    let xl = xld(xb, xo + w);
    let xh = xld(xb, xo + 8u + w);
    let q = select(q0[w & 3u], q1[w & 3u], w >= 4u);
    dl += dot(unpack4x8unorm(q & 0x0F0F0F0Fu), xl);
    dh += dot(unpack4x8unorm((q >> 4u) & 0x0F0F0F0Fu), xh);
    sl += xl;
    sx += xh;
  }
  return 255.0 * dm.x * (s0.x * dl + s1.x * dh) - dm.y * (s0.y * hsum(sl) + s1.y * hsum(sx));
}

// the sum over the L lanes of a row (consecutive lanes, L a power of 2 up to 32)
fn seg_sum(v: f32, L: u32) -> f32 {
  var s = v;
  for (var o = L / 2u; o > 0u; o >>= 1u) { s += subgroupShuffleXor(s, o); }
  return s;
}

// the matrix of workgroup wid among the p.g of the record: its index
fn seg_of(w: u32) -> u32 {
  var si = 0u;
  for (var i = 1u; i < p.g; i++) { if (w >= p.s[2u * i + 1u].y) { si = i; } }
  return si;
}

// y = W x for up to 6 matrices of k (p.k) columns that read the same input x (p.x), staged in
// xs: tiles of 8 subgroups, 32/L rows a subgroup at once, NR (the matrix's 8th word) times;
// p.n tiles in all, the workgroups taking them in turn
@compute @workgroup_size(256)
fn mvm(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
       @builtin(subgroup_invocation_id) lane: u32, @builtin(num_workgroups) nwg: vec3<u32>) {
  stage(lid, p.x, p.k);
  let xb0 = 0u;
  for (var tile = wid.x; tile < p.n; tile += nwg.x) {
    let si = seg_of(tile);
    let sa = p.s[2u * si];
    let sb = p.s[2u * si + 1u];
    let L = sb.z;
    let rs = 32u / L;
    let nr = max(sb.w, 1u);
    // row passes two at a time: rows ra and ra + 8 rs
    for (var r = 0u; r < nr; r += 2u) {
      let ra = ((tile - sb.y) * nr + r) * (8u * rs) + (lid / 32u) * rs + lane / L;
      let rb = ra + 8u * rs;
      var acc = vec2<f32>(0.0);
      if (rb < sa.w) { acc = mat_part2(sa.y, sa.x, sa.z, ra, sa.x, sa.z, rb, p.k, lane % L, L, xb0, 0u, p.k / 256u); }
      else if (ra < sa.w) { acc.x = mat_part(sa.y, sa.x, sa.z, p.k, ra, lane % L, L, xb0); }
      acc = seg_sum2(acc, L);
      if (lane % L == 0u) {
        if (ra < sa.w) { aset(sb.x + ra, acc.x); }
        if (rb < sa.w) { aset(sb.x + rb, acc.y); }
      }
    }
  }
}

// a hyper-connection mixer's first half for stream wid.y and 8 p.k rows from 8 p.k wid.x: the
// stream's RMSNorm (weight at word p.z, eps f0) staged, written to p.d (the workgroups a share
// each), and its part of matrix 0's product (2048 of its 8192 columns), scaled by f1, into the
// partial sums at p.c + 264 * stream
@compute @workgroup_size(256)
fn hcdown(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
          @builtin(subgroup_invocation_id) lane: u32, @builtin(num_workgroups) nwg: vec3<u32>) {
  let st = wid.y;
  var ss = 0.0;
  for (var i = lid; i < 512u; i += WG) {
    let v = a4(p.x / 4u + st * 512u + i);
    xs[i] = v;
    ss += dot(v, v);
  }
  ss = subgroupAdd(ss);
  if (lane == 0u) { red[lid / 32u] = ss; }
  workgroupBarrier();
  let rs = 1.0 / sqrt((red[0] + red[1] + red[2] + red[3] + red[4] + red[5] + red[6] + red[7]) / 2048.0 + p.f0);
  for (var i = lid; i < 512u; i += WG) {
    let v = xs[i] * bitcast<vec4<f32>>(W4[p.z / 4u + st * 512u + i]) * rs;
    xs[i] = v;
    let e = (st * 512u + i) * 4u;
    // this workgroup's share of the stream's 512 vectors of xn
    if (i % nwg.x == wid.x) {
      aset(p.d + e, v.x); aset(p.d + e + 1u, v.y); aset(p.d + e + 2u, v.z); aset(p.d + e + 3u, v.w);
    }
  }
  workgroupBarrier();
  if (p.s[0].y == T_Q6K) { stage_sums(lid, 512u); }
  let sa = p.s[0];
  for (var r = 0u; r < p.k; r++) {
    let row = (wid.x * p.k + r) * 8u + lid / 32u;
    var acc = 0.0;
    if (row < sa.w) { acc = mat_part_r(sa.y, sa.x, sa.z, 8192u, row, lane, 32u, 0u, st * 8u, st * 8u + 8u); }
    acc = subgroupAdd(acc);
    if (lane == 0u && row < sa.w) { aset(p.c + st * 264u + row, acc * p.f1); }
  }
}

// a mixer's second half: lo = the sum of hcdown's 4 partials (at p.c, 264 apart), SiLU on the
// first p.a, staged, and with workgroup 0 written to p.x with the inject after them (p.b rows
// in all); gate = W_up lo (8192 rows of 256 columns: stream s, element i at row s*2048+i), y[i] =
// f0 * sum over s of xn[s][i] sigmoid(gate[s][i]), xn at p.z. A subgroup does 2 elements p.k
// times, 4 lanes a stream.
@compute @workgroup_size(256)
fn hcupmix(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
           @builtin(subgroup_invocation_id) lane: u32) {
  if (lid < 64u) {
    var v = vec4<f32>(0.0);
    for (var q = 0u; q < 4u; q++) { v += a4((p.c + q * 264u) / 4u + lid); }
    let e = lid * 4u;
    let lo = vec4<f32>(select(v.x, silu(v.x), e < p.a), select(v.y, silu(v.y), e + 1u < p.a),
                       select(v.z, silu(v.z), e + 2u < p.a), select(v.w, silu(v.w), e + 3u < p.a));
    xs[lid] = lo;
    if (wid.x == 0u) {
      aset(p.x + e, lo.x); aset(p.x + e + 1u, lo.y); aset(p.x + e + 2u, lo.z); aset(p.x + e + 3u, lo.w);
    }
  }
  if (wid.x == 0u && lid >= 64u && lid < 64u + p.b - 256u) {
    let j = 256u + lid - 64u;
    var v = 0.0;
    for (var q = 0u; q < 4u; q++) { v += aget(p.c + q * 264u + j); }
    aset(p.x + j, v);
  }
  workgroupBarrier();
  if (p.s[0].y == T_Q6K) { stage_sums(lid, 64u); }
  let sa = p.s[0];
  // two elements a subgroup, 16 lanes each: 4 a stream
  let st = (lane % 16u) / 4u;
  for (var r = 0u; r < p.k; r++) {
    let i = (wid.x * p.k + r) * 16u + (lid / 32u) * 2u + lane / 16u;
    let g = seg_sum(mat_part(sa.y, sa.x, sa.z, 256u, st * 2048u + i, lane % 4u, 4u, 0u), 4u);
    var v = 0.0;
    if (lane % 4u == 0u) { v = aget(p.z + st * 2048u + i) * sigmoid(g); }
    v = seg_sum(v, 16u);
    if (lane % 16u == 0u) { aset(p.y + i, v * p.f0); }
  }
}

// y = W x like mvm with one matrix, then the hyper-connection combine of row r into the
// residual at p.d: res[s][r] += y[r] * 2 sigmoid(inject[s]), inject at p.z
@compute @workgroup_size(256)
fn mvadd(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
         @builtin(subgroup_invocation_id) lane: u32) {
  let sa = p.s[0];
  let sb = p.s[1];
  let L = sb.z;
  let rs = 32u / L;
  let nr = max(sb.w, 1u);
  for (var r = 0u; r < nr; r += 2u) {
    let ra = (wid.x * nr + r) * (8u * rs) + (lid / 32u) * rs + lane / L;
    let rb = ra + 8u * rs;
    var acc = vec2<f32>(0.0);
    // the input in slices of 2048 (K-quants only)
    for (var k0 = 0u; k0 < p.k; k0 += 2048u) {
      stage(lid, p.x + k0, 2048u);
      if (rb < sa.w) { acc += mat_part2(sa.y, sa.x, sa.z, ra, sa.x, sa.z, rb, p.k, lane % L, L, 0u, k0 / 256u, k0 / 256u + 8u); }
      else if (ra < sa.w) { acc.x += mat_part_r(sa.y, sa.x, sa.z, p.k, ra, lane % L, L, 0u, k0 / 256u, k0 / 256u + 8u); }
      workgroupBarrier();
    }
    acc = seg_sum2(acc, L);
    if (lane % L == 0u) {
      for (var s = 0u; s < 4u; s++) {
        let f = 2.0 * sigmoid(aget(p.z + s));
        if (ra < sa.w) { aset(p.d + s * 2048u + ra, aget(p.d + s * 2048u + ra) + acc.x * f); }
        if (rb < sa.w) { aset(p.d + s * 2048u + rb, aget(p.d + s * 2048u + rb) + acc.y * f); }
      }
    }
  }
}

// the router's choice, in every workgroup that needs it: the 8 experts with the highest of the
// 256 logits at x (the lower index first on a tie) into tk_id, each by its rank, and their
// weights into tk_w: the softmax over all 256, normalized to sum 1 over the 8, which is the
// softmax over the 8 alone (llama.cpp's floor of 6.1e-5 on that sum cannot apply: 8 of 256
// hold at least 1/32 of it)
fn topk_wg(lid: u32, x: u32) {
  let v = aget(x + lid);
  sh[lid] = v;
  workgroupBarrier();
  var rank = 0u;
  for (var j = 0u; j < 256u; j++) {
    let u = sh[j];
    rank += select(0u, 1u, u > v || (u == v && j < lid));
  }
  if (rank < 8u) { tk_id[rank] = lid; tk_w[rank] = v; }
  workgroupBarrier();
  let m = tk_w[0];
  var tot = 0.0;
  for (var j = 0u; j < 8u; j++) { tot += exp(tk_w[j] - m); }
  workgroupBarrier();
  if (lid < 8u) { tk_w[lid] = exp(tk_w[lid] - m) / tot; }
  workgroupBarrier();
}

// the experts' first half: workgroup row wid.y is used expert wid.y (8: the shared expert);
// h = silu(gate x) * (up x) for 8 of its 512 rows a workgroup into p.y + 512 wid.y. Matrices:
// 0 gate_exps, 1 up_exps, 2 gate_shexp, 3 up_shexp, 4 the shared expert's gate vector (F32),
// whose sigmoid workgroup (0, 8) writes to p.b; router logits at p.a; the choice to I[p.c..] and
// its weights to aget(p.d..) by workgroup (0, 0).
@compute @workgroup_size(256)
fn moegate(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
           @builtin(subgroup_invocation_id) lane: u32) {
  if (p.g == 1u) {
    // the choice is made: an OP_TOPK dispatch wrote it
    if (lid < 8u) { tk_id[lid] = I[p.c + lid]; tk_w[lid] = aget(p.d + lid); }
    workgroupBarrier();
  } else {
    topk_wg(lid, p.a);
    if (wid.x == 0u && wid.y == 0u && lid < 8u) {
      I[p.c + lid] = tk_id[lid];
      aset(p.d + lid, tk_w[lid]);
    }
  }
  stage(lid, p.x, 2048u);
  let ex = wid.y;
  let nr = max(p.s[1].w, 1u);
  var mg = p.s[0];
  var mu = p.s[2];
  var lg = p.s[1].z;
  var lu = p.s[3].z;
  var rb = tk_id[min(ex, 7u)] * 512u;
  if (ex == 8u) {
    mg = p.s[4];
    mu = p.s[6];
    lg = p.s[5].z;
    lu = p.s[7].z;
    rb = 0u;
  }
  for (var r = 0u; r < nr; r++) {
    let row = (wid.x * nr + r) * 8u + lid / 32u;
    var gu: vec2<f32>;
    if (mg.y == mu.y) { gu = seg_sum2(mat_part2(mg.y, mg.x, mg.z, rb + row, mu.x, mu.z, rb + row, 2048u, lane, lg, 0u, 0u, 8u), 32u); }
    else {
      gu = vec2<f32>(seg_sum(mat_part(mg.y, mg.x, mg.z, 2048u, rb + row, lane, lg, 0u), 32u),
                     seg_sum(mat_part(mu.y, mu.x, mu.z, 2048u, rb + row, lane, lu, 0u), 32u));
    }
    if (lane == 0u) { aset(p.y + ex * 512u + row, silu(gu.x) * gu.y); }
  }
  if (wid.x == 0u && ex == 8u && lid < 32u) {
    let m = p.s[8];
    let sgv = seg_sum(mat_part(m.y, m.x, m.z, 2048u, 0u, lane, 32u, 0u), 32u);
    if (lane == 0u) { aset(p.b, sigmoid(sgv)); }
  }
}

// the experts' second half and the combine: for row r of 2048, the sum over the 8 used experts
// (I[p.c..], weights aget(p.a..)) of weight * down_e[r] . h_e plus aget(p.b) * down_shexp[r] . h_s,
// h at p.x (512 each); added into the residual at p.d with the inject at p.z.
// Matrices: 0 down_exps, 1 down_shexp; 512 columns, L lanes a row.
@compute @workgroup_size(256)
fn moedown(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
           @builtin(subgroup_invocation_id) lane: u32) {
  let L = p.s[1].z;
  let rs = 32u / L;
  let row = wid.x * (8u * rs) + (lid / 32u) * rs + lane / L;
  stage(lid, p.x, 9u * 512u);
  var tot = 0.0;
  for (var e = 0u; e < 9u; e++) {
    var m = p.s[0];
    var grow = 0u;
    var coef = 0.0;
    if (e < 8u) {
      grow = I[p.c + e] * 2048u + row;
      coef = aget(p.a + e);
    } else {
      m = p.s[2];
      grow = row;
      coef = aget(p.b);
    }
    tot += coef * mat_part(m.y, m.x, m.z, 512u, grow, lane % L, L, e * 128u);
  }
  tot = seg_sum(tot, L);
  if (lane % L == 0u) {
    for (var s = 0u; s < 4u; s++) { aset(p.d + s * 2048u + row, aget(p.d + s * 2048u + row) + tot * 2.0 * sigmoid(aget(p.z + s))); }
  }
}

var<workgroup> gv: array<f32, 128>;  // gdn: the v head after the conv

// one channel c of the DeltaNet's causal conv (kernel 4, weights at word p.w) on input p.x, SiLU;
// the state read at rd and, with write, shifted into wr
fn conv1(c: u32, rd: u32, wr: u32, write: bool) -> f32 {
  let h = c * 3u;
  let x0 = sget(rd + h); let x1 = sget(rd + h + 1u); let x2 = sget(rd + h + 2u); let x3 = aget(p.x + c);
  if (write) { sset(wr + h, x1); sset(wr + h + 1u, x2); sset(wr + h + 2u, x3); }
  return silu(dot(bitcast<vec4<f32>>(W4[(p.w + c * 4u) / 4u]), vec4<f32>(x0, x1, x2, x3)));
}

// a DeltaNet layer for v head wid of 32 and its k head wid % 16, one token: the conv of the
// head's q, k and v channels of p.x (state at p.a, written for q and k by the first 16 heads'
// workgroups only), the L2 norm of q and k (eps f0), beta = sigmoid(ba) and decay =
// exp(softplus(alpha + dt) * a) from ba at p.z (32 beta, 32 alpha), dt at word p.b and a at word
// p.d; then the gated delta rule on the state at p.c in DS (16 of its 128 rows a subgroup, a vec4
// of each row a lane), output scale f1, and y = rmsnorm(o) * norm weight (word p.t) * sigmoid(z),
// z at p.x + 8192, into p.y
@compute @workgroup_size(256)
fn gdn(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
       @builtin(subgroup_invocation_id) lane: u32) {
  let hd = wid.x;
  let kh = hd % 16u;
  let pos = upos(lid);
  let rd = p.a + (pos & 1u) * CONV_COPY;
  let wr = p.a + ((pos + 1u) & 1u) * CONV_COPY;
  let sg = lid / 32u;
  // q (invocations 0..127) and k (128..255) of k head kh, L2-normed
  var v = conv1(select(2048u, 0u, lid < 128u) + kh * 128u + lid % 128u, rd, wr, hd < 16u);
  let ss = subgroupAdd(v * v);
  if (lane == 0u) { red[sg] = ss; }
  if (lid < 128u) { gv[lid] = conv1(4096u + hd * 128u + lid, rd, wr, true); }
  workgroupBarrier();
  let nb = (lid / 128u) * 4u;
  sh[256u + lid] = v / sqrt(red[nb] + red[nb + 1u] + red[nb + 2u] + red[nb + 3u] + p.f0);
  workgroupBarrier();
  let q4 = vec4<f32>(sh[256u + 4u * lane], sh[257u + 4u * lane], sh[258u + 4u * lane], sh[259u + 4u * lane]);
  let k4 = vec4<f32>(sh[384u + 4u * lane], sh[385u + 4u * lane], sh[386u + 4u * lane], sh[387u + 4u * lane]);
  let beta = sigmoid(aget(p.z + hd));
  let al = aget(p.z + 32u + hd) + wf32(p.b + hd);
  var sp = al;
  if (al <= 20.0) { sp = log(1.0 + exp(al)); }
  let decay = exp(sp * wf32(p.d + hd));
  let sb = (p.c + hd * 16384u) / 4u;
  for (var r = 0u; r < 16u; r++) {
    let j = sg * 16u + r;
    var s = DS[sb + j * 32u + lane] * decay;
    let sk = subgroupAdd(dot(s, k4));
    let dl = (gv[j] - sk) * beta;
    s += k4 * dl;
    DS[sb + j * 32u + lane] = s;
    let o = subgroupAdd(dot(s, q4));
    if (lane == 0u) { sh[j] = o * p.f1; }
  }
  workgroupBarrier();
  var o = 0.0;
  if (lid < 128u) { o = sh[lid]; }
  let so = subgroupAdd(o * o);
  if (lane == 0u) { red[sg] = so; }
  workgroupBarrier();
  if (lid < 128u) {
    let rs = 1.0 / sqrt((red[0] + red[1] + red[2] + red[3]) / 128.0 + p.f0);
    aset(p.y + hd * 128u + lid, o * rs * wf32(p.t + lid) * sigmoid(aget(p.x + 8192u + hd * 128u + lid)));
  }
}

// ======== prefill: T tokens a dispatch (a chunk), activations [token][dim]

var<workgroup> gws: array<f32, 2048>;  // gemm: 32 k x 64 rows of dequantized weights
var<workgroup> gxs: array<f32, 2048>;  // gemm: 32 k x 64 tokens of input

// 8 consecutive weights of row `row` (of the whole tensor) from column k (a multiple of 8) of a
// matrix of kc columns, for the gemm tile loads: w8r fetches the words they are made from and w8d
// decodes them, apart, so that a loop can issue the next step's loads before this step's work.
// Q4_K: the block's first 16 bytes (d, dmin, scales) and two qs words. Q6_K: d's word, the scale
// word, d's index and the scale byte, then two ql and two qh words. BF16: 4 words. F32: 8 floats.
struct Wr { h: vec4<u32>, q: vec4<u32> }

fn w8r(t: u32, w: u32, db: u32, kc: u32, row: u32, k: u32) -> Wr {
  var r: Wr;
  switch t {
    case T_Q4K: {
      let bw = w + (row * (kc / 256u) + k / 256u) * 36u;
      let j = (k % 256u) / 32u;
      let qw = bw + 4u + (j / 2u) * 8u + (k % 32u) / 4u;  // qs bytes 32(j/2) + k % 32 ..
      r.h = W4[bw / 4u];
      r.q = vec4<u32>(W[qw], W[qw + 1u], 0u, 0u);
    }
    case T_Q6K: {
      let gb = row * (kc / 256u) + k / 256u;
      let bw = w + gb * 52u;
      let kk = k % 256u;
      let n = kk / 128u;
      let qq = (kk % 128u) / 32u;         // which of the 4 quarters of the half
      let l0 = kk % 32u;
      // ql bytes 64n + l (+ 32 in quarters 1 and 3), low nibbles in quarters 0 and 1; qh bytes
      // 128 + 32n + l, bits 2qq..; the scale byte 192 + 8n + l/16 + 2qq
      let qlw = bw + 16u * n + (l0 + select(0u, 32u, qq == 1u || qq == 3u)) / 4u;
      let qhw = bw + 32u + 8u * n + l0 / 4u;
      let sb = (bw + 48u) * 4u + 8u * n + l0 / 16u + 2u * qq;
      r.h = vec4<u32>(W[db + gb / 2u], W[sb / 4u], gb, sb);
      r.q = vec4<u32>(W[qlw], W[qlw + 1u], W[qhw], W[qhw + 1u]);
    }
    case T_BF16: {
      let b = w + (row * kc + k) / 2u;
      r.q = vec4<u32>(W[b], W[b + 1u], W[b + 2u], W[b + 3u]);
    }
    default: {
      let b = w + row * kc + k;
      r.h = vec4<u32>(W[b], W[b + 1u], W[b + 2u], W[b + 3u]);
      r.q = vec4<u32>(W[b + 4u], W[b + 5u], W[b + 6u], W[b + 7u]);
    }
  }
  return r;
}

fn w8d(t: u32, r: Wr, k: u32) -> array<f32, 8> {
  var lo: vec4<f32>;
  var hi: vec4<f32>;
  switch t {
    case T_Q4K: {
      let j = (k % 256u) / 32u;           // sub-block
      let dm = unpack2x16float(r.h.x);
      let sm = q4k_sm(r.h, j);
      let d = dm.x * sm.x;
      let m = dm.y * sm.y;
      let sh = (j % 2u) * 4u;
      // 4 nibbles a word as unorm bytes (n / 255)
      lo = unpack4x8unorm((r.q.x >> sh) & 0x0F0F0F0Fu) * (255.0 * d) - vec4<f32>(m);
      hi = unpack4x8unorm((r.q.y >> sh) & 0x0F0F0F0Fu) * (255.0 * d) - vec4<f32>(m);
    }
    case T_Q6K: {
      let qq = (k % 128u) / 32u;
      let dv = unpack2x16float(r.h.x);
      let dd = select(dv.x, dv.y, (r.h.z & 1u) == 1u) * s8((r.h.y >> ((r.h.w & 3u) * 8u)) & 0xFFu);
      let shl = select(0u, 4u, qq >= 2u);
      let q0 = ((r.q.x >> shl) & 0x0F0F0F0Fu) | (((r.q.z >> (2u * qq)) & 0x03030303u) << 4u);
      let q1 = ((r.q.y >> shl) & 0x0F0F0F0Fu) | (((r.q.w >> (2u * qq)) & 0x03030303u) << 4u);
      lo = unpack4x8unorm(q0) * (255.0 * dd) - vec4<f32>(32.0 * dd);
      hi = unpack4x8unorm(q1) * (255.0 * dd) - vec4<f32>(32.0 * dd);
    }
    case T_BF16: {
      lo = vec4<f32>(bitcast<f32>(r.q.x << 16u), bitcast<f32>(r.q.x & 0xFFFF0000u), bitcast<f32>(r.q.y << 16u), bitcast<f32>(r.q.y & 0xFFFF0000u));
      hi = vec4<f32>(bitcast<f32>(r.q.z << 16u), bitcast<f32>(r.q.z & 0xFFFF0000u), bitcast<f32>(r.q.w << 16u), bitcast<f32>(r.q.w & 0xFFFF0000u));
    }
    default: {
      lo = bitcast<vec4<f32>>(r.h);
      hi = bitcast<vec4<f32>>(r.q);
    }
  }
  return array<f32, 8>(lo.x, lo.y, lo.z, lo.w, hi.x, hi.y, hi.z, hi.w);
}

fn w8(t: u32, w: u32, db: u32, kc: u32, row: u32, k: u32) -> array<f32, 8> { return w8d(t, w8r(t, w, db, kc, row, k), k); }

// Y = X W^T for up to 6 matrices of p.k columns: X is T rows (I[I_NT]) of p.k at p.x (row
// stride p.b); workgroup (i, j) does 64 rows of a matrix and tokens 64j..64j+63. Matrix i writes
// row r of token t to its output + t * (its rows) + r, scaled by f0, SiLU on the first p.a rows;
// with p.c 1 instead adds it into the residual at p.d (T rows of 8192) as hcadd does, inject at
// p.z (T rows of p.e).
@compute @workgroup_size(256)
fn gemm(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
        @builtin(num_workgroups) nwg: vec3<u32>) {
  if (lid == 0u) { wu = I[I_NT]; }
  let nt = workgroupUniformLoad(&wu);
  let si = seg_of(wid.x);
  let sa = p.s[2u * si];
  let sb = p.s[2u * si + 1u];
  let r0 = (wid.x - sb.y) * 64u;
  let t0 = wid.y * 64u;
  if (t0 >= nt) { return; }
  let ty = lid / 16u;
  let tx = lid % 16u;
  var acc: array<vec4<f32>, 4>;
  // loaders: row/token lid / 4, 8 columns from 8 * (lid % 4)
  let lr = lid / 4u;
  let lk = (lid % 4u) * 8u;
  // with p.c == 2 the columns split over wid.z of nwg.z, partial sums nwg.z * p.d apart
  let kn = p.k / nwg.z;
  for (var k0 = wid.z * kn; k0 < (wid.z + 1u) * kn; k0 += 32u) {
    var wv: array<f32, 8>;
    if (r0 + lr < sa.w) { wv = w8(sa.y, sa.x, sa.z, p.k, r0 + lr, k0 + lk); }
    for (var i = 0u; i < 8u; i++) { gws[(lk + i) * 64u + lr] = wv[i]; }
    var xv = array<f32, 8>();
    if (t0 + lr < nt) {
      let xb = p.x + (t0 + lr) * p.b + k0 + lk;
      for (var i = 0u; i < 8u; i++) { xv[i] = aget(xb + i); }
    }
    for (var i = 0u; i < 8u; i++) { gxs[(lk + i) * 64u + lr] = xv[i]; }
    workgroupBarrier();
    for (var k = 0u; k < 32u; k++) {
      let ab = k * 64u + ty * 4u;
      let bb = k * 64u + tx * 4u;
      let a = vec4<f32>(gws[ab], gws[ab + 1u], gws[ab + 2u], gws[ab + 3u]);
      let b = vec4<f32>(gxs[bb], gxs[bb + 1u], gxs[bb + 2u], gxs[bb + 3u]);
      acc[0] += a * b.x;
      acc[1] += a * b.y;
      acc[2] += a * b.z;
      acc[3] += a * b.w;
    }
    workgroupBarrier();
  }
  for (var j = 0u; j < 4u; j++) {
    let t = t0 + tx * 4u + j;
    if (t >= nt) { continue; }
    for (var i = 0u; i < 4u; i++) {
      let r = r0 + ty * 4u + i;
      if (r >= sa.w) { continue; }
      var v = acc[j][i] * p.f0;
      if (p.c == 2u) {
        aset(sb.x + wid.z * p.d + t * sa.w + r, v);
      } else if (p.c == 1u) {
        for (var s = 0u; s < 4u; s++) {
          let ri = p.d + t * 8192u + s * 2048u + r;
          aset(ri, aget(ri) + v * 2.0 * sigmoid(aget(p.z + t * p.e + s)));
        }
      } else {
        if (r < p.a) { v = silu(v); }
        aset(sb.x + t * sa.w + r, v);
      }
    }
  }
}

// ---- prefill's small ops: token wid.y of the chunk, position I[I_POS] + wid.y

// prefill chunks of up to TC tokens (as q4.c's TC), their ids at I_TOKS
const TC = 1024u;
const SHB = TC * 8u;                // the experts' entries: 8t + slot, and SHB + t for the shared expert
const I_SELN_T = I_TOKS + TC;       // QSA: the number of pools each token picked
const I_SEL_T = I_SELN_T + TC;      // QSA: the picks of each token, 512 each
const I_EXP_T = I_SEL_T + TC * 512u; // the 8 experts of each token
const I_LOFF = I_EXP_T + TC * 8u;   // where each expert's entries start in I_LIST (257)
const I_LIST = I_LOFF + 512u;       // the entries t * 8 + slot, grouped by expert
const I_ACT = I_LIST + TC * 8u;     // the experts with entries: their number, then them

fn upos0(lid: u32) -> u32 { return upos(lid); }

fn unt(lid: u32) -> u32 {
  if (lid == 0u) { wu = I[I_NT]; }
  return workgroupUniformLoad(&wu);
}

// the token embeddings into the 4 streams of each token's residual (p.y, 8192 a token)
@compute @workgroup_size(256)
fn embed_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let e = wid.x * WG + lid;
  let tok = I[I_TOKS + wid.y];
  let bw = p.w + tok * (p.n / 256u * 36u) + e / 256u * 36u;
  let u = (e % 256u) / 64u;
  let l = e % 64u;
  let dm = unpack2x16float(W[bw]);
  let qb = wbyte(bw * 4u + 16u + u * 32u + (l % 32u));
  var sm: vec2<u32>;
  var q: u32;
  if (l < 32u) { sm = q4k_scale_min(bw * 4u + 4u, 2u * u); q = qb & 0xFu; }
  else { sm = q4k_scale_min(bw * 4u + 4u, 2u * u + 1u); q = qb >> 4u; }
  let v = dm.x * f32(sm.x) * f32(q) - dm.y * f32(sm.y);
  for (var s = 0u; s < 4u; s++) { aset(p.y + wid.y * 8192u + s * p.n + e, v); }
}

// grouped RMSNorm of stream wid.x (p.n wide) of token wid.y: x stride p.b, y stride p.c, weight
// at word p.w, eps f0
@compute @workgroup_size(256)
fn hcnorm_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let xb = p.x + wid.y * p.b + wid.x * p.n;
  let yb = p.y + wid.y * p.c + wid.x * p.n;
  var ss = 0.0;
  for (var i = lid; i < p.n; i += WG) { let v = aget(xb + i); ss += v * v; }
  red[lid] = ss;
  let sum = reduce_sum(lid);
  let sc = 1.0 / sqrt(sum / f32(p.n) + p.f0);
  for (var i = lid; i < p.n; i += WG) { aset(yb + i, aget(xb + i) * sc * wf32(p.w + wid.x * p.n + i)); }
}

// the mix of token wid.y: y[i] = f0 * sum over 4 streams of xn[s][i] sigmoid(gate[s][i]); xn at
// p.x and gate at p.z, 8192 a token; y 2048 a token
@compute @workgroup_size(256)
fn hcmix_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let i = wid.x * WG + lid;
  let t = wid.y;
  var s = 0.0;
  for (var j = 0u; j < 4u; j++) { s += aget(p.x + t * 8192u + j * 2048u + i) * sigmoid(aget(p.z + t * 8192u + j * 2048u + i)); }
  aset(p.y + t * 2048u + i, s * p.f0);
}

// the DeltaNet conv of token wid.y for head wid.x of 64 (as gdnconv), the earlier inputs from
// the chunk (p.x, 12288 a token) or the state in S at p.a; L2 norm of q and k heads; workgroup
// 64: beta and g of the token from p.z (64 a token) into p.c (64 a token)
@compute @workgroup_size(128)
fn gdnconv_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
             @builtin(subgroup_invocation_id) lane: u32) {
  let t = wid.y;
  let rd = p.a + (upos(lid) & 1u) * CONV_COPY;
  if (wid.x == 64u) {
    if (lid < 32u) {
      aset(p.c + t * 64u + lid, sigmoid(aget(p.z + t * 64u + lid)));
      let al = aget(p.z + t * 64u + 32u + lid) + wf32(p.b + lid);
      var sp = al;
      if (al <= 20.0) { sp = log(1.0 + exp(al)); }
      aset(p.c + t * 64u + 32u + lid, sp * wf32(p.d + lid));
    }
    return;
  }
  let c = wid.x * 128u + lid;
  var xs: array<f32, 4>;
  for (var k = 0u; k < 4u; k++) {
    // the input k - 3 tokens before t
    let j = i32(t) + i32(k) - 3;
    if (j >= 0) { xs[k] = aget(p.x + u32(j) * 12288u + c); }
    else { xs[k] = sget(rd + c * 3u + u32(3 + j)); }
  }
  let wv = bitcast<vec4<f32>>(W4[(p.w + c * 4u) / 4u]);
  var v = silu(dot(wv, vec4<f32>(xs[0], xs[1], xs[2], xs[3])));
  if (wid.x < 32u) {
    let ss = subgroupAdd(v * v);
    if (lane == 0u) { red[lid / 32u] = ss; }
    workgroupBarrier();
    v /= sqrt(red[0] + red[1] + red[2] + red[3] + p.f0);
  }
  aset(p.y + t * 8192u + c, v);
}

// the conv state after the chunk: the last 3 of [state | the chunk's inputs] for 8192 channels
@compute @workgroup_size(256)
fn convstate_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let c = wid.x * WG + lid;
  let nt = I[I_NT];
  let pos = I[I_POS];
  let rd = p.a + (pos & 1u) * CONV_COPY;
  let wr = p.a + ((pos + nt) & 1u) * CONV_COPY;
  var v: array<f32, 3>;
  for (var j = 0u; j < 3u; j++) {
    let i = nt + j;  // in the sequence state (3) then the chunk
    if (i < 3u) { v[j] = sget(rd + c * 3u + i); } else { v[j] = aget(p.x + (i - 3u) * 12288u + c); }
  }
  for (var j = 0u; j < 3u; j++) { sset(wr + c * 3u + j, v[j]); }
}

// the gated delta rule over the chunk's tokens in order for v head wid.x, the state in registers:
// as gdndelta with q k v at p.x (8192 a token), beta and g at p.c (64), z at p.z (12288), output
// p.y (4096 a token)
@compute @workgroup_size(256)
fn gdndelta_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
              @builtin(subgroup_invocation_id) lane: u32) {
  let nt = unt(lid);
  let hd = wid.x;
  let kh = hd % 16u;
  let sb = (p.a + hd * 16384u) / 4u;
  let sg = lid / 32u;
  var st: array<vec4<f32>, 16>;
  for (var r = 0u; r < 16u; r++) { st[r] = DS[sb + (sg * 16u + r) * 32u + lane]; }
  for (var t = 0u; t < nt; t++) {
    let xb = p.x + t * 8192u;
    let q4 = a4((xb + kh * 128u) / 4u + lane);
    let k4 = a4((xb + 2048u + kh * 128u) / 4u + lane);
    let beta = aget(p.c + t * 64u + hd);
    let decay = exp(aget(p.c + t * 64u + 32u + hd));
    for (var r = 0u; r < 16u; r++) {
      let j = sg * 16u + r;
      var s = st[r] * decay;
      let sk = subgroupAdd(dot(s, k4));
      let dl = (aget(xb + 4096u + hd * 128u + j) - sk) * beta;
      s += k4 * dl;
      st[r] = s;
      let o = subgroupAdd(dot(s, q4));
      if (lane == 0u) { sh[j] = o * p.f1; }
    }
    workgroupBarrier();
    var v = 0.0;
    if (lid < 128u) { v = sh[lid]; }
    let ss = subgroupAdd(v * v);
    if (lane == 0u) { red[sg] = ss; }
    workgroupBarrier();
    if (lid < 128u) {
      let rs = 1.0 / sqrt((red[0] + red[1] + red[2] + red[3]) / 128.0 + p.f0);
      aset(p.y + t * 4096u + hd * 128u + lid, v * rs * wf32(p.w + lid) * sigmoid(aget(p.z + t * 12288u + hd * 128u + lid)));
    }
    workgroupBarrier();
  }
  for (var r = 0u; r < 16u; r++) { DS[sb + (sg * 16u + r) * 32u + lane] = st[r]; }
}

// attention inputs of token wid.y: workgroups 0..15 the q heads (normed, roped) from p.x (8192 a
// token) into p.y (4096 a token); 16..17 the k heads from p.z (512 a token), 18..19 the v heads
// from p.d, into the cache of layer p.a (p.b positions); q and k norms at word p.w, eps f0, base f1
@compute @workgroup_size(256)
fn att_prep_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let t = wid.y;
  let pos = I[I_POS] + t;
  let h = wid.x;
  var src: u32;
  var nw: u32;
  if (h < 16u) { src = p.x + t * 8192u + h * 512u; nw = p.w; }
  else if (h < 18u) { src = p.z + t * 512u + (h - 16u) * 256u; nw = p.w + 256u; }
  else { src = p.d + t * 512u + (h - 18u) * 256u; nw = 0u; }
  let v = aget(src + lid);
  if (h < 18u) {
    red[lid] = v * v;
    let sum = reduce_sum(lid);
    sh[lid] = v / sqrt(sum / 256.0 + p.f0) * wf32(nw + lid);
    workgroupBarrier();
    rope256(lid, pos);
    workgroupBarrier();
  } else {
    sh[lid] = v;
    workgroupBarrier();
  }
  if (h < 16u) {
    aset(p.y + t * 4096u + h * 256u + lid, sh[lid]);
    return;
  }
  if (lid < 128u) {
    var hd: u32;
    if (h < 18u) { hd = h - 16u; } else { hd = 2u + h - 18u; }
    KV[((p.a * p.b + pos) * 4u + hd) * 128u + lid] = pack2x16float(vec2<f32>(sh[2u * lid], sh[2u * lid + 1u]));
  }
}

// QSA keys for the chunk's tokens in order, as op_idx_key: raw keys at p.x (128 a token)
@compute @workgroup_size(256)
fn idx_key_t(@builtin(local_invocation_index) lid: u32) {
  let nt = unt(lid);
  let pos0 = upos(lid);
  for (var t = 0u; t < nt; t++) {
    let pos = pos0 + t;
    if (lid < 128u) { sset(p.a + (pos % 4u) * 128u + lid, aget(p.x + t * 128u + lid)); }
    storageBarrier();
    workgroupBarrier();
    if ((pos + 1u) % 4u == 0u) {
      var v = 0.0;
      if (lid < 128u) {
        v = (sget(p.a + lid) + sget(p.a + 128u + lid) + sget(p.a + 256u + lid) + sget(p.a + 384u + lid)) * 0.25;
      }
      red[lid] = v * v;
      let sum = reduce_sum(lid);
      if (lid < 128u) { sh[lid] = v / sqrt(sum / 128.0 + p.f0) * wf32(p.w + lid); }
      workgroupBarrier();
      rope_at(0u, lid, pos - 3u);
      workgroupBarrier();
      if (lid < 128u) { sset(p.b + (pos / 4u) * 128u + lid, sh[lid]); }
      storageBarrier();
      workgroupBarrier();
    }
  }
}

// QSA selection of token wid.x of the chunk, as op_idx_sel: its q at p.x (512 a token); picks
// into I[I_SEL_T + 512 t ..], their count into I[I_SELN_T + t]
@compute @workgroup_size(256)
fn idx_sel_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let t = wid.x;
  let pos = upos(lid) + t;
  let nv = (pos + 1u) / 4u;
  if (nv <= QSA_TOP) {
    if (lid == 0u) { I[I_SELN_T + t] = 0u; }
    return;
  }
  for (var h = 0u; h < 4u; h++) {
    var v = 0.0;
    if (lid < 128u) { v = aget(p.x + t * 512u + h * 128u + lid); }
    red[lid] = v * v;
    let sum = reduce_sum(lid);
    if (lid < 128u) { sh[h * 128u + lid] = v / sqrt(sum / 128.0 + p.f0) * wf32(p.w + lid); }
    workgroupBarrier();
    rope_at(h * 128u, lid, pos);
    workgroupBarrier();
  }
  for (var g = lid; g < 2048u; g += WG) {
    var sc = -3.4e38;
    if (g < nv) {
      sc = 0.0;
      for (var h = 0u; h < 4u; h++) {
        var d = 0.0;
        for (var i = 0u; i < 128u; i++) { d += sh[h * 128u + i] * sget(p.b + g * 128u + i); }
        sc += max(d, 0.0);
      }
      sc *= 0.08838834764831845;
    }
    skey[g] = sc;
    sidx[g] = g;
  }
  workgroupBarrier();
  for (var k = 2u; k <= 2048u; k <<= 1u) {
    for (var j = k >> 1u; j > 0u; j >>= 1u) {
      for (var u = lid; u < 1024u; u += WG) {
        let i = 2u * j * (u / j) + u % j;
        let l = i + j;
        let desc = (i & k) == 0u;
        let ki = skey[i]; let kl = skey[l];
        let ii = sidx[i]; let il = sidx[l];
        let l_first = kl > ki || (kl == ki && il < ii);
        if (l_first == desc) {
          skey[i] = kl; skey[l] = ki;
          sidx[i] = il; sidx[l] = ii;
        }
      }
      workgroupBarrier();
    }
  }
  for (var u = lid; u < QSA_TOP; u += WG) { I[I_SEL_T + t * 512u + u] = sidx[u]; }
  if (lid == 0u) { I[I_SELN_T + t] = QSA_TOP; }
}

// attention of q head wid.x for token wid.y over its cells (as att_cell, with the token's own
// picks), an online softmax over tiles of 256 cells; q at p.z (4096 a token), gate in p.x (8192
// a token), output p.y (4096 a token); KV layer p.a of p.b positions
@compute @workgroup_size(256)
fn att_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let t = wid.y;
  let h = wid.x;
  let kh = h / 8u;
  if (lid == 0u) { wu = I[I_POS] + t; wn = I[I_SELN_T + t]; }
  let pos = workgroupUniformLoad(&wu);
  let nsel = workgroupUniformLoad(&wn);
  var n = pos + 1u;
  if (nsel != 0u) { n = 4u * nsel + (pos + 1u) % 4u; }
  sh[256u + lid] = aget(p.z + t * 4096u + h * 256u + lid);
  workgroupBarrier();
  var m = -3.4e38;
  var tot = 0.0;
  var o = 0.0;
  let hw = lid / 2u;
  let hi = lid % 2u;
  let ntile = (n + 255u) / 256u;
  for (var tile = 0u; tile < ntile; tile++) {
    let j = tile * 256u + lid;
    var s = -3.4e38;
    var cell = 0u;
    if (j < n) {
      if (nsel == 0u) { cell = j; }
      else if (j < 4u * nsel) { cell = 4u * I[I_SEL_T + t * 512u + j / 4u] + j % 4u; }
      else { cell = (pos + 1u) / 4u * 4u + (j - 4u * nsel); }
      let kw = ((p.a * p.b + cell) * 4u + kh) * 128u;
      s = 0.0;
      for (var i = 0u; i < 128u; i++) {
        let k2 = unpack2x16float(KV[kw + i]);
        s += k2.x * sh[256u + 2u * i] + k2.y * sh[256u + 2u * i + 1u];
      }
      s *= p.f0;
    }
    red[lid] = s;
    let tm = reduce_max(lid);
    let mn = max(m, tm);
    let pj = select(0.0, exp(s - mn), j < n);
    sh[lid] = pj;
    redi[lid] = cell;
    red[lid] = pj;
    let ts = reduce_sum(lid);
    let cf = exp(m - mn);
    tot = tot * cf + ts;
    o *= cf;
    m = mn;
    let cnt = min(256u, n - tile * 256u);
    for (var jj = 0u; jj < cnt; jj++) {
      let vw = ((p.a * p.b + redi[jj]) * 4u + 2u + kh) * 128u + hw;
      let v2 = unpack2x16float(KV[vw]);
      o += sh[jj] * select(v2.x, v2.y, hi == 1u);
    }
    workgroupBarrier();
  }
  o /= tot;
  aset(p.y + t * 4096u + h * 256u + lid, o * sigmoid(aget(p.x + t * 8192u + h * 512u + 256u + lid)));
}

// the router's choice for token wid.x from its logits at p.x (256 a token): the experts into
// I[I_EXP_T + 8 t ..], their weights into p.y (8 a token)
@compute @workgroup_size(256)
fn topk_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
          @builtin(subgroup_invocation_id) lane: u32) {
  let t = wid.x;
  topk_wg(lid, p.x + t * 256u);
  if (lid < 8u) {
    I[I_EXP_T + t * 8u + lid] = tk_id[lid];
    aset(p.y + t * 8u + lid, tk_w[lid]);
  }
}

var<workgroup> mcnt: array<atomic<u32>, 256>;  // moe_list: entries an expert, then its cursor
var<workgroup> mact: atomic<u32>;               // moe_list: experts with entries

// the entries t * 8 + slot of the chunk grouped by expert: I[I_LOFF + e] where expert e's start
// in I[I_LIST..], I[I_LOFF + 256] their number
@compute @workgroup_size(256)
fn moe_list(@builtin(local_invocation_index) lid: u32) {
  let n = I[I_NT] * 8u;
  atomicStore(&mcnt[lid], 0u);
  workgroupBarrier();
  for (var i = lid; i < n; i += WG) { atomicAdd(&mcnt[I[I_EXP_T + i]], 1u); }
  workgroupBarrier();
  let c = atomicLoad(&mcnt[lid]);
  redi[lid] = c;
  if (lid == 0u) { atomicStore(&mact, 0u); }
  workgroupBarrier();
  if (c > 0u) { I[I_ACT + 1u + atomicAdd(&mact, 1u)] = lid; }
  // exclusive prefix sum over the 256 counts
  for (var o = 1u; o < 256u; o <<= 1u) {
    var v = 0u;
    if (lid >= o) { v = redi[lid - o]; }
    workgroupBarrier();
    redi[lid] += v;
    workgroupBarrier();
  }
  let start = redi[lid] - c;
  I[I_LOFF + lid] = start;
  if (lid == 255u) { I[I_LOFF + 256u] = redi[255]; }
  // each entry to its expert's next place; the order within an expert does not matter, every
  // entry's products are its own
  atomicStore(&mcnt[lid], start);
  workgroupBarrier();
  for (var i = lid; i < n; i += WG) { I[I_LIST + atomicAdd(&mcnt[I[I_EXP_T + i]], 1u)] = i; }
  if (lid == 0u) { I[I_ACT] = atomicLoad(&mact); }
}

// token wid.y's expert sum and combine: blk[i] = sum over its 8 slots of weight (p.a, 8 a token)
// * y[8t + slot][i] + sigmoid(sg[t]) (p.b) * y[SHB + t][i], y at p.x (2048 an entry); then the
// residual (p.d, 8192 a token) += blk * 2 sigmoid(inject (p.z, 260 a token))
@compute @workgroup_size(256)
fn moe_sum_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let i = wid.x * WG + lid;
  let t = wid.y;
  var s = 0.0;
  for (var k = 0u; k < 8u; k++) { s += aget(p.a + t * 8u + k) * aget(p.x + (t * 8u + k) * 2048u + i); }
  s += sigmoid(aget(p.b + t)) * aget(p.x + (SHB + t) * 2048u + i);
  for (var st = 0u; st < 4u; st++) {
    let ri = p.d + t * 8192u + st * 2048u + i;
    aset(ri, aget(ri) + s * 2.0 * sigmoid(aget(p.z + t * 260u + 256u + st)));
  }
}

// PLE gate of stream wid.x of token wid.y (as op_ple_gate): key p.x, query p.z (8192 a token),
// value p.a (2048 a token), gated value p.y (8192 a token)
@compute @workgroup_size(256)
fn ple_gate_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let t = wid.y;
  let s = wid.x;
  var d = 0.0;
  for (var i = lid; i < 2048u; i += WG) { d += aget(p.x + t * 8192u + s * 2048u + i) * aget(p.z + t * 8192u + s * 2048u + i); }
  red[lid] = d;
  let sv = reduce_sum(lid) / sqrt(2048.0);
  let g = sigmoid(sign(sv) * sqrt(max(abs(sv), 1e-6)));
  for (var i = lid; i < 2048u; i += WG) { aset(p.y + t * 8192u + s * 2048u + i, aget(p.a + t * 2048u + i) * g); }
}

// PLE's conv over the chunk's tokens in order, channel by channel (as op_ple_conv): normalized
// p.x, gated p.z, residual p.y (8192 a token each), history in S at p.a, weights at word p.w
@compute @workgroup_size(256)
fn ple_conv_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let c = wid.x * WG + lid;
  let nt = I[I_NT];
  let h = p.a + c * 9u;
  let w01 = unpack2x16float(W[p.w + c * 2u]);
  let w23 = unpack2x16float(W[p.w + c * 2u + 1u]);
  var hist: array<f32, 9>;
  for (var i = 0u; i < 9u; i++) { hist[i] = sget(h + i); }
  for (var t = 0u; t < nt; t++) {
    let xt = aget(p.x + t * 8192u + c);
    let v = w01.x * hist[0] + w01.y * hist[3] + w23.x * hist[6] + w23.y * xt;
    for (var i = 0u; i < 8u; i++) { hist[i] = hist[i + 1u]; }
    hist[8] = xt;
    let ri = p.y + t * 8192u + c;
    aset(ri, aget(ri) + aget(p.z + t * 8192u + c) + silu(v));
  }
  for (var i = 0u; i < 9u; i++) { sset(h + i, hist[i]); }
}

// ---- a bandwidth probe: the sum of p.n vectors of W from vector p.w, each workgroup a run of
// p.k vectors at a time, into A at p.y + workgroup
@compute @workgroup_size(256)
fn bw(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
      @builtin(num_workgroups) nwg: vec3<u32>) {
  var s = vec4<u32>(0u);
  for (var b = wid.x * p.k; b < p.n; b += nwg.x * p.k) {
    for (var i = lid; i < p.k; i += WG) { s ^= W4[p.w + b + i]; }
  }
  red[lid] = f32(s.x ^ s.y ^ s.z ^ s.w);
  let t = reduce_sum(lid);
  if (lid == 0u) { aset(p.y + wid.x, t); }
}

// ---- prefill's experts as matrix-vector products over each expert's few tokens

var<workgroup> xe: array<vec4<f32>, 1024>;  // up to 4096 floats of expert inputs

// Q4_K, 32 weights of a block (lane l8 of 8) against two inputs in xe at vectors xa and xb
fn q4k_dotx2(hd: vec4<u32>, q: vec4<u32>, u: u32, xa: u32, xb: u32) -> vec2<f32> {
  let dm = unpack2x16float(hd.x);
  let s0 = q4k_sm(hd, 2u * u);
  let s1 = q4k_sm(hd, 2u * u + 1u);
  var la = 0.0; var ha = 0.0; var lb = 0.0; var hb = 0.0;
  var sa0 = vec4<f32>(0.0); var sa1 = vec4<f32>(0.0); var sb0 = vec4<f32>(0.0); var sb1 = vec4<f32>(0.0);
  for (var w = 0u; w < 4u; w++) {
    let qw = vec4<u32>(q[w]);
    let ql = vec4<f32>((qw >> NIB_LO) & vec4<u32>(15u));
    let qh = vec4<f32>((qw >> NIB_HI) & vec4<u32>(15u));
    let xla = xe[xa + w]; let xha = xe[xa + 8u + w];
    let xlb = xe[xb + w]; let xhb = xe[xb + 8u + w];
    la += dot(ql, xla); ha += dot(qh, xha); lb += dot(ql, xlb); hb += dot(qh, xhb);
    sa0 += xla; sa1 += xha; sb0 += xlb; sb1 += xhb;
  }
  let ma = s0.y * (sa0.x + sa0.y + sa0.z + sa0.w) + s1.y * (sa1.x + sa1.y + sa1.z + sa1.w);
  let mb = s0.y * (sb0.x + sb0.y + sb0.z + sb0.w) + s1.y * (sb1.x + sb1.y + sb1.z + sb1.w);
  return vec2<f32>(dm.x * (s0.x * la + s1.x * ha) - dm.y * ma, dm.x * (s0.x * lb + s1.x * hb) - dm.y * mb);
}

// Q6_K, 32 weights of a block (lane l8 of 8) against two inputs in xe at vectors xa and xb
fn q6k_dotx2(b4: u32, d: f32, l8: u32, xa: u32, xb: u32) -> vec2<f32> {
  let n = l8 >> 2u;
  let is = (l8 >> 1u) & 1u;
  let sub = l8 & 1u;
  let qa4 = W4[b4 + 4u * n + is];
  let qb4 = W4[b4 + 4u * n + 2u + is];
  let qh4 = W4[b4 + 8u + 2u * n + is];
  let sc = q6k_sc(W4[b4 + 12u], n, is);
  let xo = 32u * n + 4u * is + 2u * sub;
  var sa = vec4<f32>(0.0);
  var sb = vec4<f32>(0.0);
  for (var w = 0u; w < 2u; w++) {
    let j = 2u * sub + w;
    let q = q6k_q(vec4<u32>(qa4[j]), vec4<u32>(qb4[j]), vec4<u32>(qh4[j]));
    let o = xo + w;
    sa += vec4<f32>(dot(q[0], xe[xa + o]), dot(q[1], xe[xa + o + 8u]), dot(q[2], xe[xa + o + 16u]), dot(q[3], xe[xa + o + 24u]));
    sb += vec4<f32>(dot(q[0], xe[xb + o]), dot(q[1], xe[xb + o + 8u]), dot(q[2], xe[xb + o + 16u]), dot(q[3], xe[xb + o + 24u]));
  }
  return vec2<f32>(d * dot(sc, sa), d * dot(sc, sb));
}

// lane l of the L lanes of row `row` of a k-column K-quant matrix against two inputs in xe
// starting at vectors xa and xb
fn mat_part_x2(t: u32, w: u32, db: u32, k: u32, row: u32, l: u32, L: u32, xa: u32, xb: u32) -> vec2<f32> {
  var s = vec2<f32>(0.0);
  let nb = k / 256u;
  let l8 = l % 8u;
  if (t == T_Q4K) {
    let u = l8 >> 1u;
    let h = l8 & 1u;
    for (var ib = l / 8u; ib < nb; ib += L / 8u) {
      let b4 = (w + (row * nb + ib) * 36u) / 4u;
      let o = ib * 64u + 16u * u + 4u * h;
      s += q4k_dotx2(W4[b4], W4[b4 + 1u + 2u * u + h], u, xa + o, xb + o);
    }
  } else {
    for (var ib = l / 8u; ib < nb; ib += L / 8u) {
      let gb = row * nb + ib;
      s += q6k_dotx2((w + gb * 52u) / 4u, q6k_d(db, gb), l8, xa + ib * 64u, xb + ib * 64u);
    }
  }
  return s;
}

// The prefill experts' kernels run on a grid of the 256 routed experts; an entry is 8t + slot. The
// shared expert (entries SHB + t) is a dense layer: gemm, swiglu_t, gemm.

// the number of experts with entries (the expert kernels take them in turn, workgroup row y the
// y-th, y + rows-th, ..)
fn act_count(lid: u32) -> u32 {
  if (lid == 0u) { wn = I[I_ACT]; }
  return workgroupUniformLoad(&wn);
}

// the number of entries of expert e
fn expert_count(lid: u32, e: u32) -> u32 {
  if (lid == 0u) { wu = I[I_LOFF + e + 1u] - I[I_LOFF + e]; }
  return workgroupUniformLoad(&wu);
}

// the entry i of expert e
fn expert_entry(e: u32, i: u32) -> u32 { return I[I_LIST + I[I_LOFF + e] + i]; }

// the shared expert's h of token wid.y: silu(gate) * up from p.x and p.z (512 a token) to p.y
@compute @workgroup_size(256)
fn swiglu_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let i = wid.y * 512u + wid.x * WG + lid;
  aset(p.y + i, silu(aget(p.x + i)) * aget(p.z + i));
}

// ---- the experts with few entries (at most p.t): every weight fetched and unpacked once for 8 of
// their entries at a time, 4 lanes a row (a quarter of each 256-weight block), 8 rows a subgroup;
// the entries' inputs staged in slices of 512 columns with the sum of each 16 of them, which the
// K-quants' minimums and offsets want. The other kernels leave these experts to these.

var<workgroup> nx: array<vec4<f32>, 1024>;  // up to 8 entries x 512 columns
var<workgroup> nsum: array<f32, 256>;       // and their sums of 16

// entry j < ne's columns [k0, k0 + 512) of the row at x(j) into nx, then the sums
fn n_stage(lid: u32, ne: u32, xr: array<u32, 8>, k0: u32) {
  for (var i = lid; i < ne * 128u; i += WG) { nx[i] = a4(xr[i / 128u] + k0 / 4u + i % 128u); }
  workgroupBarrier();
  for (var i = lid; i < ne * 32u; i += WG) {
    let v = i / 32u * 128u + (i % 32u) * 4u;
    nsum[i] = hsum(nx[v]) + hsum(nx[v + 1u]) + hsum(nx[v + 2u]) + hsum(nx[v + 3u]);
  }
  workgroupBarrier();
}

// a Q4_K block quarter (64 weights: sub-blocks 2u and 2u + 1) of a row dotted with each staged
// entry j < ne: the block at word bw, its first vector xv in the slice, its sums of 16 at sv
fn n_q4k(bw: u32, u: u32, xv: u32, sv: u32, ne: u32, acc: ptr<function, array<f32, 8>>) {
  let hd = W4[bw / 4u];
  let q0 = W4[bw / 4u + 1u + 2u * u];
  let q1 = W4[bw / 4u + 2u + 2u * u];
  let dm = unpack2x16float(hd.x);
  let s0 = q4k_sm(hd, 2u * u);
  let s1 = q4k_sm(hd, 2u * u + 1u);
  var dl = array<f32, 8>();
  var dh = array<f32, 8>();
  for (var w = 0u; w < 8u; w++) {
    let q = select(q0[w & 3u], q1[w & 3u], w >= 4u);
    let lo = unpack4x8unorm(q & 0x0F0F0F0Fu);
    let hi = unpack4x8unorm((q >> 4u) & 0x0F0F0F0Fu);
    for (var j = 0u; j < 8u; j++) {
      if (j < ne) {
        dl[j] += dot(lo, nx[j * 128u + xv + w]);
        dh[j] += dot(hi, nx[j * 128u + xv + 8u + w]);
      }
    }
  }
  for (var j = 0u; j < 8u; j++) {
    if (j < ne) {
      let o = j * 32u + sv;
      (*acc)[j] += 255.0 * dm.x * (s0.x * dl[j] + s1.x * dh[j])
                 - dm.y * (s0.y * (nsum[o] + nsum[o + 1u]) + s1.y * (nsum[o + 2u] + nsum[o + 3u]));
    }
  }
}

// a Q6_K block quarter (lane l4 of 4) of a row dotted with each staged entry, as n_q4k; the block
// at word b4 * 4, its d
fn n_q6k(b4: u32, d: f32, l4: u32, xi: u32, ne: u32, acc: ptr<function, array<f32, 8>>) {
  let n = l4 >> 1u;
  let is = l4 & 1u;
  let qa = W4[b4 + 4u * n + is]; let qb = W4[b4 + 4u * n + 2u + is]; let qh = W4[b4 + 8u + 2u * n + is];
  let f = q6k_sc(W4[b4 + 12u], n, is);
  let xo = xi + 32u * n + 4u * is;
  var sa = array<vec4<f32>, 8>();
  for (var w = 0u; w < 4u; w++) {
    let q = q6k_bytes(qa[w], qb[w], qh[w]);
    let u0 = unpack4x8unorm(q.x); let u1 = unpack4x8unorm(q.y); let u2 = unpack4x8unorm(q.z); let u3 = unpack4x8unorm(q.w);
    for (var j = 0u; j < 8u; j++) {
      if (j < ne) {
        let x = j * 128u + xo + w;
        sa[j] += vec4<f32>(dot(u0, nx[x]), dot(u1, nx[x + 8u]), dot(u2, nx[x + 16u]), dot(u3, nx[x + 24u]));
      }
    }
  }
  for (var j = 0u; j < 8u; j++) {
    if (j < ne) {
      let o = j * 32u + xo / 4u;
      let t = vec4<f32>(nsum[o], nsum[o + 2u], nsum[o + 4u], nsum[o + 6u]);
      (*acc)[j] += d * dot(f, 255.0 * sa[j] - 32.0 * t);
    }
  }
}

// an F32 or BF16 row's 64 columns 64u.. of a 256-column block dotted with each staged entry, as
// n_q4k; the row's block starts at column c of the matrix at word w, k columns a row
fn n_f(t: u32, w: u32, k: u32, row: u32, c: u32, u: u32, xv: u32, ne: u32, acc: ptr<function, array<f32, 8>>) {
  var d = array<f32, 8>();
  for (var i = 0u; i < 8u; i++) {
    var lo: vec4<f32>;
    var hi: vec4<f32>;
    if (t == T_F32) {
      let b = (w + row * k + c + 64u * u) / 4u + 2u * i;
      lo = bitcast<vec4<f32>>(W4[b]);
      hi = bitcast<vec4<f32>>(W4[b + 1u]);
    } else {
      let v = W4[(w + (row * k + c + 64u * u) / 2u) / 4u + i];
      lo = vec4<f32>(bitcast<f32>(v.x << 16u), bitcast<f32>(v.x & 0xFFFF0000u), bitcast<f32>(v.y << 16u), bitcast<f32>(v.y & 0xFFFF0000u));
      hi = vec4<f32>(bitcast<f32>(v.z << 16u), bitcast<f32>(v.z & 0xFFFF0000u), bitcast<f32>(v.w << 16u), bitcast<f32>(v.w & 0xFFFF0000u));
    }
    for (var j = 0u; j < 8u; j++) {
      if (j < ne) { d[j] += dot(lo, nx[j * 128u + xv + 2u * i]) + dot(hi, nx[j * 128u + xv + 2u * i + 1u]); }
    }
  }
  for (var j = 0u; j < 8u; j++) { if (j < ne) { (*acc)[j] += d[j]; } }
}

// gemm for a chunk of few tokens (q4 uses it for at most 8): the same records, grid and results,
// as matrix-vector products: 64 rows a workgroup, 4 lanes a row, the tokens 8 at a time, each
// weight fetched and unpacked once for them; the columns (p.k, or a split's) in slices of 512
@compute @workgroup_size(256)
fn gemv_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
          @builtin(subgroup_invocation_id) lane: u32, @builtin(num_workgroups) nwg: vec3<u32>) {
  if (lid == 0u) { wu = I[I_NT]; }
  let nt = workgroupUniformLoad(&wu);
  let si = seg_of(wid.x);
  let sa = p.s[2u * si];
  let sb = p.s[2u * si + 1u];
  let r = (wid.x - sb.y) * 64u + (lid / 32u) * 8u + lane / 4u;
  let rok = r < sa.w;
  let rr = min(r, sa.w - 1u);
  let u = lane % 4u;
  let kn = p.k / nwg.z;
  let kb = wid.z * kn;
  for (var e0 = 0u; e0 < nt; e0 += 8u) {
    let nj = min(8u, nt - e0);
    var xr: array<u32, 8>;
    for (var j = 0u; j < 8u; j++) { xr[j] = (p.x + (e0 + j) * p.b + kb) / 4u; }
    var acc = array<f32, 8>();
    for (var k0 = 0u; k0 < kn; k0 += 512u) {
      n_stage(lid, nj, xr, k0);
      for (var ib = 0u; ib < min(2u, (kn - k0) / 256u); ib++) {
        let c = kb + k0 + ib * 256u;  // the block's first column
        let b = rr * (p.k / 256u) + c / 256u;
        switch sa.y {
          case T_Q4K: { n_q4k(sa.x + b * 36u, u, ib * 64u + 16u * u, ib * 16u + 4u * u, nj, &acc); }
          case T_Q6K: { n_q6k((sa.x + b * 52u) / 4u, q6k_d(sa.z, b), u, ib * 64u, nj, &acc); }
          default: { n_f(sa.y, sa.x, p.k, rr, c, u, ib * 64u + 16u * u, nj, &acc); }
        }
      }
      workgroupBarrier();
    }
    for (var j = 0u; j < 8u; j++) {
      if (j < nj) {
        let v = seg_sum(acc[j], 4u) * p.f0;
        let t = e0 + j;
        if (u == 0u && rok) {
          if (p.c == 2u) {
            aset(sb.x + wid.z * p.d + t * sa.w + r, v);
          } else if (p.c == 1u) {
            for (var s = 0u; s < 4u; s++) {
              let ri = p.d + t * 8192u + s * 2048u + r;
              aset(ri, aget(ri) + v * 2.0 * sigmoid(aget(p.z + t * p.e + s)));
            }
          } else {
            aset(sb.x + t * sa.w + r, select(v, silu(v), r < p.a));
          }
        }
      }
    }
  }
}

// the experts' first half for expert columns with at most p.t entries: workgroup (i, e) does rows
// 64i.. of expert column e's gate and up (Q4_K) for all its entries; as moe_gate_v
@compute @workgroup_size(256)
fn moe_gate_n(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
              @builtin(subgroup_invocation_id) lane: u32,
           @builtin(num_workgroups) nwg: vec3<u32>) {
  let na = act_count(lid);
  for (var a = wid.y; a < na; a += nwg.y) {
  let e = I[I_ACT + 1u + a];
  let ne = expert_count(lid, e);
  if (ne == 0u || ne > p.t) { continue; }
    let mg = p.s[0];
    let mu = p.s[2];
    let rb = e * 512u;
    let row = wid.x * 64u + (lid / 32u) * 8u + lane / 4u;
    let u = lane % 4u;
    for (var e0 = 0u; e0 < ne; e0 += 8u) {
      let nj = min(8u, ne - e0);
      var xr: array<u32, 8>;
      var en: array<u32, 8>;
      for (var j = 0u; j < 8u; j++) {
        if (j < nj) {
          en[j] = expert_entry(e, e0 + j);
          xr[j] = (p.x + en[j] / 8u * 2048u) / 4u;
        }
      }
      var g = array<f32, 8>();
      var up = array<f32, 8>();
      for (var k0 = 0u; k0 < 2048u; k0 += 512u) {
        n_stage(lid, nj, xr, k0);
        for (var ib = 0u; ib < 2u; ib++) {
          let b = (rb + row) * 8u + k0 / 256u + ib;
          n_q4k(mg.x + b * 36u, u, ib * 64u + 16u * u, ib * 16u + 4u * u, nj, &g);
          n_q4k(mu.x + b * 36u, u, ib * 64u + 16u * u, ib * 16u + 4u * u, nj, &up);
        }
        workgroupBarrier();
      }
      for (var j = 0u; j < 8u; j++) {
        if (j < nj) {
          let gj = seg_sum(g[j], 4u);
          let uj = seg_sum(up[j], 4u);
          if (u == 0u) { aset(p.y + en[j] * 512u + row, silu(gj) * uj); }
        }
      }
    }
  }
}

// the experts' second half for expert columns with at most p.t entries: workgroup (i, e) does rows
// 64i.. of expert column e's down (Q4_K or Q6_K) for all its entries; as moe_down_v
@compute @workgroup_size(256)
fn moe_down_n(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
              @builtin(subgroup_invocation_id) lane: u32,
           @builtin(num_workgroups) nwg: vec3<u32>) {
  let na = act_count(lid);
  for (var a = wid.y; a < na; a += nwg.y) {
  let e = I[I_ACT + 1u + a];
  let ne = expert_count(lid, e);
  if (ne == 0u || ne > p.t) { continue; }
    let m = p.s[0];
    let rb = e * 2048u;
    let row = wid.x * 64u + (lid / 32u) * 8u + lane / 4u;
    let u = lane % 4u;
    for (var e0 = 0u; e0 < ne; e0 += 8u) {
      let nj = min(8u, ne - e0);
      var xr: array<u32, 8>;
      var en: array<u32, 8>;
      for (var j = 0u; j < 8u; j++) {
        if (j < nj) { en[j] = expert_entry(e, e0 + j); xr[j] = (p.x + en[j] * 512u) / 4u; }
      }
      var y = array<f32, 8>();
      n_stage(lid, nj, xr, 0u);
      for (var ib = 0u; ib < 2u; ib++) {
        let gb = (rb + row) * 2u + ib;
        if (m.y == T_Q6K) { n_q6k((m.x + gb * 52u) / 4u, q6k_d(m.z, gb), u, ib * 64u, nj, &y); }
        else { n_q4k(m.x + gb * 36u, u, ib * 64u + 16u * u, ib * 16u + 4u * u, nj, &y); }
      }
      for (var j = 0u; j < 8u; j++) {
        if (j < nj) {
          let yj = seg_sum(y[j], 4u);
          if (u == 0u) { aset(p.y + en[j] * 2048u + row, yj); }
        }
      }
      workgroupBarrier();
    }
  }
}

// the experts' first half for the chunk, as matrix-vector products: workgroup (i, e) does rows 32i..
// of expert column e's gate and up (4 a subgroup) for its entries, two at a time, their inputs
// staged: h[entry] = silu(gate x) * (up x), x the entry's token's row of p.x (2048 a token), h at
// p.y (512 an entry). Matrices: 0 gate_exps, 1 up_exps, 2 gate_shexp, 3 up_shexp.
@compute @workgroup_size(256)
fn moe_gate_v(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
              @builtin(subgroup_invocation_id) lane: u32,
           @builtin(num_workgroups) nwg: vec3<u32>) {
  let na = act_count(lid);
  for (var a = wid.y; a < na; a += nwg.y) {
  let e = I[I_ACT + 1u + a];
  let ne = expert_count(lid, e);
  if (ne <= p.t) { continue; }
    let mg = p.s[0];
    let mu = p.s[2];
    let rb = e * 512u;
    for (var e0 = 0u; e0 < ne; e0 += 2u) {
      let two = e0 + 1u < ne;
      let ea = expert_entry(e, e0);
      var eb = ea;
      if (two) { eb = expert_entry(e, e0 + 1u); }
      // the token of an entry: entry / 8, or entry - 2048 for the shared expert
      for (var i = lid; i < 1024u; i += WG) {
        let en = select(ea, eb, i >= 512u);
        let tok = en / 8u;
        xe[i] = a4((p.x + tok * 2048u) / 4u + i % 512u);
      }
      workgroupBarrier();
      for (var r = 0u; r < 4u; r++) {
        let row = wid.x * 32u + r * 8u + lid / 32u;
        let g = seg_sum2(mat_part_x2(mg.y, mg.x, mg.z, 2048u, rb + row, lane, 32u, 0u, 512u), 32u);
        let u = seg_sum2(mat_part_x2(mu.y, mu.x, mu.z, 2048u, rb + row, lane, 32u, 0u, 512u), 32u);
        if (lane == 0u) {
          aset(p.y + ea * 512u + row, silu(g.x) * u.x);
          if (two) { aset(p.y + eb * 512u + row, silu(g.y) * u.y); }
        }
      }
      workgroupBarrier();
    }
  }
}

// the experts' second half, as matrix-vector products: workgroup (i, e) does rows 64i.. of expert
// column e's down (2 a subgroup at a time, 4 times) for its entries, 8 staged at a time: y[entry] =
// down h[entry], h at p.x and y at p.y (2048 an entry). Matrices: 0 down_exps, 1 down_shexp.
@compute @workgroup_size(256)
fn moe_down_v(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
              @builtin(subgroup_invocation_id) lane: u32,
           @builtin(num_workgroups) nwg: vec3<u32>) {
  let na = act_count(lid);
  for (var a = wid.y; a < na; a += nwg.y) {
  let e = I[I_ACT + 1u + a];
  let ne = expert_count(lid, e);
  if (ne <= p.t) { continue; }
    let m = p.s[0];
    let rb = e * 2048u;
    let L = 16u;
    for (var e0 = 0u; e0 < ne; e0 += 8u) {
      let n8 = min(8u, ne - e0);
      for (var i = lid; i < 1024u; i += WG) {
        let j = i / 128u;
        var v = vec4<f32>(0.0);
        if (j < n8) { v = a4((p.x + expert_entry(e, e0 + j) * 512u) / 4u + i % 128u); }
        xe[i] = v;
      }
      workgroupBarrier();
      for (var r = 0u; r < 4u; r++) {
        let row = wid.x * 64u + r * 16u + (lid / 32u) * 2u + lane / L;
        for (var j = 0u; j < n8; j += 2u) {
          let v = seg_sum2(mat_part_x2(m.y, m.x, m.z, 512u, rb + row, lane % L, L, j * 128u, (j + 1u) * 128u), L);
          if (lane % L == 0u) {
            aset(p.y + expert_entry(e, e0 + j) * 2048u + row, v.x);
            if (j + 1u < n8) { aset(p.y + expert_entry(e, e0 + j + 1u) * 2048u + row, v.y); }
          }
        }
      }
      workgroupBarrier();
    }
  }
}

// the sum of the p.k partials of gemm's split columns (p.d apart) at p.x for token wid.y's p.n
// values (p.n a token), SiLU on the first p.a, into p.y
@compute @workgroup_size(256)
fn psum_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let i = wid.x * WG + lid;
  if (i >= p.n) { return; }
  let o = wid.y * p.n + i;
  var v = 0.0;
  for (var q = 0u; q < p.k; q++) { v += aget(p.x + q * p.d + o); }
  if (i < p.a) { v = silu(v); }
  aset(p.y + o, v);
}

// ---- decode attention split over the cells: slices of 256 a workgroup, then a combine

// q head wid.x over cells [256 wid.y, +256) of the token's (as op_att): the slice's max score,
// its sum of exp(score - max) and the 256 sums of exp(score - max) * v into p.c + (head * 32 +
// slice) * 260; q at p.z, KV layer p.a of p.b positions, scale f0
@compute @workgroup_size(256)
fn att_s(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  if (lid == 0u) { wu = I[I_POS]; wn = I[I_SELN]; }
  let pos = workgroupUniformLoad(&wu);
  let nsel = workgroupUniformLoad(&wn);
  var n = pos + 1u;
  if (nsel != 0u) { n = 4u * nsel + (pos + 1u) % 4u; }
  let h = wid.x;
  let j0 = wid.y * 256u;
  if (j0 >= n) { return; }
  let kh = h / 8u;
  sh[256u + lid] = aget(p.z + h * 256u + lid);
  workgroupBarrier();
  let j = j0 + lid;
  var s = -3.4e38;
  var cell = 0u;
  if (j < n) {
    cell = att_cell(j, nsel, pos);
    let kw = ((p.a * p.b + cell) * 4u + kh) * 128u;
    s = 0.0;
    for (var i = 0u; i < 128u; i++) {
      let k2 = unpack2x16float(KV[kw + i]);
      s += k2.x * sh[256u + 2u * i] + k2.y * sh[256u + 2u * i + 1u];
    }
    s *= p.f0;
  }
  red[lid] = s;
  let m = reduce_max(lid);
  let e = select(0.0, exp(s - m), j < n);
  sh[lid] = e;
  redi[lid] = cell;
  red[lid] = e;
  let tot = reduce_sum(lid);
  let cnt = min(256u, n - j0);
  let hw = lid / 2u;
  let hi = lid % 2u;
  var o = 0.0;
  for (var jj = 0u; jj < cnt; jj++) {
    let v2 = unpack2x16float(KV[((p.a * p.b + redi[jj]) * 4u + 2u + kh) * 128u + hw]);
    o += sh[jj] * select(v2.x, v2.y, hi == 1u);
  }
  let ob = p.c + (h * 32u + wid.y) * 260u;
  aset(ob + 4u + lid, o);
  if (lid == 0u) { aset(ob, m); aset(ob + 1u, tot); }
}

// the slices of head wid.x combined: the output, gated by sigmoid of x's gate half, into y
@compute @workgroup_size(256)
fn att_c(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let pos = I[I_POS];
  let nsel = I[I_SELN];
  var n = pos + 1u;
  if (nsel != 0u) { n = 4u * nsel + (pos + 1u) % 4u; }
  let ns = (n + 255u) / 256u;
  let h = wid.x;
  var mx = -3.4e38;
  for (var c = 0u; c < ns; c++) { mx = max(mx, aget(p.c + (h * 32u + c) * 260u)); }
  var tot = 0.0;
  var o = 0.0;
  for (var c = 0u; c < ns; c++) {
    let ob = p.c + (h * 32u + c) * 260u;
    let f = exp(aget(ob) - mx);
    tot += aget(ob + 1u) * f;
    o += aget(ob + 4u + lid) * f;
  }
  aset(p.y + h * 256u + lid, o / tot * sigmoid(aget(p.x + h * 512u + 256u + lid)));
}

// ---- the n-gram hash embeddings (PLE), gathered on the GPU

// the token history: the id at each position, written by prefill and, a step at a time, by
// ple_t's decode dispatches
const I_HIST = I_ACT + 512u;
const PLE_DIM = 128u;
const PLE_ROW_WORDS = 18u;  // a row of 128: 4 IQ4_NL blocks of 18 bytes

const IQ4NL = array<f32, 16>(-127.0, -104.0, -83.0, -65.0, -49.0, -35.0, -22.0, -10.0,
                             1.0, 13.0, 25.0, 38.0, 53.0, 69.0, 89.0, 113.0);

// a * m modulo 2^64, a below 2^32 and m as (low word, high word)
fn ple_mul(a: u32, m: vec2<u32>) -> vec2<u32> {
  let al = a & 0xffffu;
  let ah = a >> 16u;
  let bl = m.x & 0xffffu;
  let bh = m.x >> 16u;
  let ll = al * bl;
  let lh = al * bh;
  let hl = ah * bl;
  let hh = ah * bh;
  let mid = lh + hl;
  let midc = select(0u, 1u, mid < lh);
  let lo = ll + (mid << 16u);
  let loc = select(0u, 1u, lo < ll);
  let hi = hh + (mid >> 16u) + (midc << 16u) + loc + a * m.y;
  return vec2<u32>(lo, hi);
}

// v modulo m, v as (low word, high word) and m below 2^24, a byte at a time
fn ple_mod(v: vec2<u32>, m: u32) -> u32 {
  var r = 0u;
  for (var i = 0u; i < 8u; i++) {
    let w = select(v.x, v.y, i < 4u);
    let byte = (w >> (24u - (i % 4u) * 8u)) & 0xffu;
    r = (r * 256u + byte) % m;
  }
  return r;
}

fn ple_byte(b: u32) -> u32 { return (W[b / 4u] >> ((b % 4u) * 8u)) & 0xffu; }

// The 16 rows of 128 of a token, llama.cpp's qwen4exp n-gram embeddings: for n of 2 and 3, the
// last n tokens mixed by the layer multipliers into a 64-bit hash, whose remainder by each of the
// 8 heads' row counts, after the head's offset, is the head's row; a context that reaches the
// start, or an end-of-sequence token, is the eos token from there on. The table is IQ4_NL rows
// of 128; W holds the rows of the four heads of group p.d, from the first's offset.
// p.s words: 0..5 the three multipliers (low, high), 6..21 the heads' row counts, 22..37 their
// offsets. p.e: the eos token. p.c: where the rows go in A, N_EMBD (2048) a token.
// Prefill (p.b == 0): workgroup x is token x of the chunk, its position I[I_POS] + x, its tokens
// in the history. Decode (p.b == 1): one token, at position I[I_POS], its id I[p.g] (I_ARGMAX),
// which group 0's dispatch also writes to the history there.
fn ple_word(i: u32) -> u32 { return p.s[i / 4u][i % 4u]; }

fn ple_tok(pos: u32, cur: u32) -> u32 {
  if (p.b == 1u && pos == cur) { return I[p.g]; }
  return I[I_HIST + pos];
}

@compute @workgroup_size(128)
fn ple_t(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let pos = I[I_POS] + select(wid.x, 0u, p.b == 1u);
  if (p.b == 0u && wid.x >= I[I_NT]) { return; }
  var ctx: array<u32, 3>;
  ctx[0] = ple_tok(pos, pos);
  var cut = false;
  for (var s = 1u; s < 3u; s++) {
    if (!cut && pos >= s) {
      let t = ple_tok(pos - s, pos);
      cut = t == p.e;
      ctx[s] = select(t, p.e, cut);
    } else {
      cut = true;
      ctx[s] = p.e;
    }
  }
  if (p.b == 1u && p.d == 0u && lid == 0u) { I[I_HIST + pos] = ctx[0]; }
  let m0 = vec2<u32>(ple_word(0u), ple_word(1u));
  let m1 = vec2<u32>(ple_word(2u), ple_word(3u));
  let m2 = vec2<u32>(ple_word(4u), ple_word(5u));
  let first = ple_word(22u + p.d * 4u);  // the group's first row
  let j = lid;                           // the dimension
  let blk = j / 32u;
  let jj = j % 32u;
  let out = p.c + select(wid.x, 0u, p.b == 1u) * 2048u;
  for (var q = 0u; q < 4u; q++) {
    let h = p.d * 4u + q;
    let n = 2u + h / 8u;                 // heads 0..7 hash 2 tokens, 8..15 hash 3
    var mixed = ple_mul(ctx[0], m0) ^ ple_mul(ctx[1], m1);
    if (n == 3u) { mixed = mixed ^ ple_mul(ctx[2], m2); }
    let row = ple_mod(mixed, ple_word(6u + h)) + ple_word(22u + h) - first;
    let b = (row * PLE_ROW_WORDS) * 4u + blk * 18u;
    let d = unpack2x16float(ple_byte(b) | (ple_byte(b + 1u) << 8u)).x;
    let qb = ple_byte(b + 2u + jj % 16u);
    let nib = select(qb & 15u, qb >> 4u, jj >= 16u);
    A[out + h * PLE_DIM + j] = d * IQ4NL[nib];
  }
}
