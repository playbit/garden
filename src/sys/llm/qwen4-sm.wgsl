// qwen4-sm.wgsl: entry points on subgroup matrices (chromium_experimental_subgroup_matrix, f32
// 8x8x8). q4 appends this file to qwen4.wgsl, with the enable directive at the top, when the device
// has the feature; without it the plain entry points do the same work.

var<workgroup> gmm: array<f32, 6144>;  // gemm_sm: 64 rows x 32 k of weights, 128 tokens x 32 k of input; then 64 tokens x 64 rows of output

// gemm on subgroup matrices: the same records and results as gemm, in tiles of 64 rows x 128
// tokens (wid.y). Subgroup sg does rows 32 (sg % 2).. and tokens 32 (sg / 2).. of the tile: 4 x 4
// products of 8 x 8.
@compute @workgroup_size(256)
fn gemm_sm(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
           @builtin(num_workgroups) nwg: vec3<u32>) {
  if (lid == 0u) { wu = I[I_NT]; }
  let nt = workgroupUniformLoad(&wu);
  let si = seg_of(wid.x);
  let sa = p.s[2u * si];
  let sb = p.s[2u * si + 1u];
  let r0 = (wid.x - sb.y) * 64u;
  let t0 = wid.y * 128u;
  if (t0 >= nt) { return; }
  let sg = lid / 32u;
  let mr = (sg % 2u) * 32u;
  let mt = (sg / 2u) * 32u;
  var c00 = subgroup_matrix_result<f32, 8, 8>(); var c01 = c00; var c02 = c00; var c03 = c00;
  var c10 = c00; var c11 = c00; var c12 = c00; var c13 = c00;
  var c20 = c00; var c21 = c00; var c22 = c00; var c23 = c00;
  var c30 = c00; var c31 = c00; var c32 = c00; var c33 = c00;
  // loaders: weight row lid / 4, 8 columns from 8 (lid % 4); token lid / 2, 16 columns from 16 (lid % 2)
  let lr = lid / 4u;
  let lk = (lid % 4u) * 8u;
  let xt = lid / 2u;
  let xk = (lid % 2u) * 16u;
  let kn = p.k / nwg.z;
  let kb = wid.z * kn;
  let ke = kb + kn;
  let rok = r0 + lr < sa.w;
  let tok = t0 + xt < nt;
  let xb = (p.x + (t0 + xt) * p.b + xk) / 4u;
  for (var k0 = kb; k0 < ke; k0 += 32u) {
    var wv = array<f32, 8>();
    if (rok) { wv = w8(sa.y, sa.x, sa.z, p.k, r0 + lr, k0 + lk); }
    for (var i = 0u; i < 8u; i++) { gmm[lr * 32u + lk + i] = wv[i]; }
    for (var i = 0u; i < 4u; i++) {
      var v = vec4<f32>(0.0);
      if (tok) { v = a4(xb + k0 / 4u + i); }
      let o = 2048u + xt * 32u + xk + 4u * i;
      gmm[o] = v.x; gmm[o + 1u] = v.y; gmm[o + 2u] = v.z; gmm[o + 3u] = v.w;
    }
    workgroupBarrier();
    for (var kk = 0u; kk < 32u; kk += 8u) {
      // weights: row m, column k at m * 32 + k; input: token n, column k at 2048 + n * 32 + k
      let a0 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&gmm, mr * 32u + kk, false, 32u);
      let a1 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&gmm, (mr + 8u) * 32u + kk, false, 32u);
      let a2 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&gmm, (mr + 16u) * 32u + kk, false, 32u);
      let a3 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&gmm, (mr + 24u) * 32u + kk, false, 32u);
      let b0 = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&gmm, 2048u + mt * 32u + kk, true, 32u);
      let b1 = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&gmm, 2048u + (mt + 8u) * 32u + kk, true, 32u);
      let b2 = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&gmm, 2048u + (mt + 16u) * 32u + kk, true, 32u);
      let b3 = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&gmm, 2048u + (mt + 24u) * 32u + kk, true, 32u);
      c00 = subgroupMatrixMultiplyAccumulate(a0, b0, c00); c01 = subgroupMatrixMultiplyAccumulate(a0, b1, c01);
      c02 = subgroupMatrixMultiplyAccumulate(a0, b2, c02); c03 = subgroupMatrixMultiplyAccumulate(a0, b3, c03);
      c10 = subgroupMatrixMultiplyAccumulate(a1, b0, c10); c11 = subgroupMatrixMultiplyAccumulate(a1, b1, c11);
      c12 = subgroupMatrixMultiplyAccumulate(a1, b2, c12); c13 = subgroupMatrixMultiplyAccumulate(a1, b3, c13);
      c20 = subgroupMatrixMultiplyAccumulate(a2, b0, c20); c21 = subgroupMatrixMultiplyAccumulate(a2, b1, c21);
      c22 = subgroupMatrixMultiplyAccumulate(a2, b2, c22); c23 = subgroupMatrixMultiplyAccumulate(a2, b3, c23);
      c30 = subgroupMatrixMultiplyAccumulate(a3, b0, c30); c31 = subgroupMatrixMultiplyAccumulate(a3, b1, c31);
      c32 = subgroupMatrixMultiplyAccumulate(a3, b2, c32); c33 = subgroupMatrixMultiplyAccumulate(a3, b3, c33);
    }
    workgroupBarrier();
  }
  // the output in two halves of 64 tokens: token n, row m at n * 64 + m; then token lid / 4,
  // rows 16 (lid % 4).. of the half
  for (var half = 0u; half < 2u; half++) {
    if (sg / 4u == half) {
      let tb = (mt % 64u) * 64u + mr;
      subgroupMatrixStore(&gmm, tb, c00, true, 64u); subgroupMatrixStore(&gmm, tb + 512u, c01, true, 64u);
      subgroupMatrixStore(&gmm, tb + 1024u, c02, true, 64u); subgroupMatrixStore(&gmm, tb + 1536u, c03, true, 64u);
      subgroupMatrixStore(&gmm, tb + 8u, c10, true, 64u); subgroupMatrixStore(&gmm, tb + 520u, c11, true, 64u);
      subgroupMatrixStore(&gmm, tb + 1032u, c12, true, 64u); subgroupMatrixStore(&gmm, tb + 1544u, c13, true, 64u);
      subgroupMatrixStore(&gmm, tb + 16u, c20, true, 64u); subgroupMatrixStore(&gmm, tb + 528u, c21, true, 64u);
      subgroupMatrixStore(&gmm, tb + 1040u, c22, true, 64u); subgroupMatrixStore(&gmm, tb + 1552u, c23, true, 64u);
      subgroupMatrixStore(&gmm, tb + 24u, c30, true, 64u); subgroupMatrixStore(&gmm, tb + 536u, c31, true, 64u);
      subgroupMatrixStore(&gmm, tb + 1048u, c32, true, 64u); subgroupMatrixStore(&gmm, tb + 1560u, c33, true, 64u);
    }
    workgroupBarrier();
    let t = t0 + half * 64u + lid / 4u;
    if (t < nt) {
      for (var i = 0u; i < 16u; i++) {
        let rl = (lid % 4u) * 16u + i;
        let r = r0 + rl;
        if (r >= sa.w) { break; }
        var v = gmm[(lid / 4u) * 64u + rl] * p.f0;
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
    workgroupBarrier();
  }
}

var<workgroup> mw: array<f32, 4096>;  // moe_*_sm: weights (gate then up 2048 apart, or down), 64 rows x 32 k; then outputs
var<workgroup> mx: array<f32, 2048>;  // moe_*_sm: 64 entries x 32 k of input

// an expert's input, 64 entries x 32 columns from k0 into mx: entry lid / 4, columns 8 (lid % 4)..
// from the row at x (a vector index; none: zeros)
fn moe_x(lid: u32, x: u32, ok: bool, k0: u32) {
  let e = lid / 4u;
  let k = (lid % 4u) * 8u;
  var v0 = vec4<f32>(0.0);
  var v1 = vec4<f32>(0.0);
  if (ok) { v0 = a4(x + (k0 + k) / 4u); v1 = a4(x + (k0 + k) / 4u + 1u); }
  let o = e * 32u + k;
  mx[o] = v0.x; mx[o + 1u] = v0.y; mx[o + 2u] = v0.z; mx[o + 3u] = v0.w;
  mx[o + 4u] = v1.x; mx[o + 5u] = v1.y; mx[o + 6u] = v1.z; mx[o + 7u] = v1.w;
}

// the experts' first half on subgroup matrices, as moe_gate_v: workgroup (i, e) does rows 64i.. of
// expert column e's gate and up for its entries, 64 at a time; subgroup sg the 8 rows 8 sg.. of
// both, the entries in blocks of 8. h = silu(gate x) * (up x) to p.y + entry * 512.
@compute @workgroup_size(256)
fn moe_gate_sm(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
           @builtin(num_workgroups) nwg: vec3<u32>) {
  let na = act_count(lid);
  for (var a = wid.y; a < na; a += nwg.y) {
  let e = I[I_ACT + 1u + a];
  let ne = expert_count(lid, e);
  if (ne <= p.t) { continue; }
    let mg = p.s[0];
    let mu = p.s[2];
    let rb = e * 512u;
    let r0 = wid.x * 64u;
    let sg = lid / 32u;
    let lr = lid / 4u;           // weight loader: row lr, 8 columns from 8 (lid % 4)
    let lk = (lid % 4u) * 8u;
    for (var e0 = 0u; e0 < ne; e0 += 64u) {
      let nb = (min(ne - e0, 64u) + 7u) / 8u;  // blocks of 8 entries in this pass
      var tok = 0u;
      let xok = e0 + lr < ne;
      if (xok) {
        let en = expert_entry(e, e0 + lr);
        tok = en / 8u;
      }
      let xr = (p.x + tok * 2048u) / 4u;
      var g0 = subgroup_matrix_result<f32, 8, 8>(); var g1 = g0; var g2 = g0; var g3 = g0;
      var g4 = g0; var g5 = g0; var g6 = g0; var g7 = g0;
      var u0 = g0; var u1 = g0; var u2 = g0; var u3 = g0; var u4 = g0; var u5 = g0; var u6 = g0; var u7 = g0;
      for (var k0 = 0u; k0 < 2048u; k0 += 32u) {
        let wg_ = w8(mg.y, mg.x, mg.z, 2048u, rb + r0 + lr, k0 + lk);
        let wu_ = w8(mu.y, mu.x, mu.z, 2048u, rb + r0 + lr, k0 + lk);
        for (var i = 0u; i < 8u; i++) {
          mw[lr * 32u + lk + i] = wg_[i];
          mw[2048u + lr * 32u + lk + i] = wu_[i];
        }
        moe_x(lid, xr, xok, k0);
        workgroupBarrier();
        for (var kk = 0u; kk < 32u; kk += 8u) {
          let ag = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&mw, sg * 256u + kk, false, 32u);
          let au = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&mw, 2048u + sg * 256u + kk, false, 32u);
          let b0 = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, kk, true, 32u);
          g0 = subgroupMatrixMultiplyAccumulate(ag, b0, g0); u0 = subgroupMatrixMultiplyAccumulate(au, b0, u0);
          if (nb > 1u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, 256u + kk, true, 32u);
            g1 = subgroupMatrixMultiplyAccumulate(ag, b, g1); u1 = subgroupMatrixMultiplyAccumulate(au, b, u1);
          }
          if (nb > 2u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, 512u + kk, true, 32u);
            g2 = subgroupMatrixMultiplyAccumulate(ag, b, g2); u2 = subgroupMatrixMultiplyAccumulate(au, b, u2);
          }
          if (nb > 3u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, 768u + kk, true, 32u);
            g3 = subgroupMatrixMultiplyAccumulate(ag, b, g3); u3 = subgroupMatrixMultiplyAccumulate(au, b, u3);
          }
          if (nb > 4u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, 1024u + kk, true, 32u);
            g4 = subgroupMatrixMultiplyAccumulate(ag, b, g4); u4 = subgroupMatrixMultiplyAccumulate(au, b, u4);
          }
          if (nb > 5u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, 1280u + kk, true, 32u);
            g5 = subgroupMatrixMultiplyAccumulate(ag, b, g5); u5 = subgroupMatrixMultiplyAccumulate(au, b, u5);
          }
          if (nb > 6u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, 1536u + kk, true, 32u);
            g6 = subgroupMatrixMultiplyAccumulate(ag, b, g6); u6 = subgroupMatrixMultiplyAccumulate(au, b, u6);
          }
          if (nb > 7u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, 1792u + kk, true, 32u);
            g7 = subgroupMatrixMultiplyAccumulate(ag, b, g7); u7 = subgroupMatrixMultiplyAccumulate(au, b, u7);
          }
        }
        workgroupBarrier();
      }
      // in two halves of 32 entries: gate and up of entry n, row m at n * 64 + m and 2048 + n * 64 + m;
      // then entry lid / 8 of the half, rows 8 (lid % 8)..
      for (var half = 0u; half < 2u; half++) {
        if (half == 0u) {
          subgroupMatrixStore(&mw, sg * 8u, g0, true, 64u); subgroupMatrixStore(&mw, 2048u + sg * 8u, u0, true, 64u);
          subgroupMatrixStore(&mw, 512u + sg * 8u, g1, true, 64u); subgroupMatrixStore(&mw, 2560u + sg * 8u, u1, true, 64u);
          subgroupMatrixStore(&mw, 1024u + sg * 8u, g2, true, 64u); subgroupMatrixStore(&mw, 3072u + sg * 8u, u2, true, 64u);
          subgroupMatrixStore(&mw, 1536u + sg * 8u, g3, true, 64u); subgroupMatrixStore(&mw, 3584u + sg * 8u, u3, true, 64u);
        } else {
          subgroupMatrixStore(&mw, sg * 8u, g4, true, 64u); subgroupMatrixStore(&mw, 2048u + sg * 8u, u4, true, 64u);
          subgroupMatrixStore(&mw, 512u + sg * 8u, g5, true, 64u); subgroupMatrixStore(&mw, 2560u + sg * 8u, u5, true, 64u);
          subgroupMatrixStore(&mw, 1024u + sg * 8u, g6, true, 64u); subgroupMatrixStore(&mw, 3072u + sg * 8u, u6, true, 64u);
          subgroupMatrixStore(&mw, 1536u + sg * 8u, g7, true, 64u); subgroupMatrixStore(&mw, 3584u + sg * 8u, u7, true, 64u);
        }
        workgroupBarrier();
        let ei = e0 + half * 32u + lid / 8u;
        if (ei < ne) {
          let en = expert_entry(e, ei);
          for (var i = 0u; i < 8u; i++) {
            let m = (lid % 8u) * 8u + i;
            aset(p.y + en * 512u + r0 + m, silu(mw[(lid / 8u) * 64u + m]) * mw[2048u + (lid / 8u) * 64u + m]);
          }
        }
        workgroupBarrier();
      }
    }
  }
}

// the experts' second half on subgroup matrices, as moe_down_v: workgroup (i, e) does rows 64i.. of
// expert column e's down for its entries 64 at a time, h at p.x + entry * 512, to p.y + entry *
// 2048; subgroup sg rows 16 (sg % 4).. and entries 32 (sg / 4)..
@compute @workgroup_size(256)
fn moe_down_sm(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32,
           @builtin(num_workgroups) nwg: vec3<u32>) {
  let na = act_count(lid);
  for (var a = wid.y; a < na; a += nwg.y) {
  let e = I[I_ACT + 1u + a];
  let ne = expert_count(lid, e);
  if (ne <= p.t) { continue; }
    let m = p.s[0];
    let rb = e * 2048u;
    let r0 = wid.x * 64u;
    let sg = lid / 32u;
    let mr = (sg % 4u) * 16u;
    let eb = (sg / 4u) * 4u;     // the subgroup's first block of 8 entries
    let lr = lid / 4u;
    let lk = (lid % 4u) * 8u;
    for (var e0 = 0u; e0 < ne; e0 += 64u) {
      let nb = (min(ne - e0, 64u) + 7u) / 8u;
      let xok = e0 + lr < ne;
      var en = 0u;
      if (xok) { en = expert_entry(e, e0 + lr); }
      var c00 = subgroup_matrix_result<f32, 8, 8>(); var c01 = c00; var c02 = c00; var c03 = c00;
      var c10 = c00; var c11 = c00; var c12 = c00; var c13 = c00;
      for (var k0 = 0u; k0 < 512u; k0 += 32u) {
        let wv = w8(m.y, m.x, m.z, 512u, rb + r0 + lr, k0 + lk);
        for (var i = 0u; i < 8u; i++) { mw[lr * 32u + lk + i] = wv[i]; }
        moe_x(lid, (p.x + en * 512u) / 4u, xok, k0);
        workgroupBarrier();
        for (var kk = 0u; kk < 32u; kk += 8u) {
          let a0 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&mw, mr * 32u + kk, false, 32u);
          let a1 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&mw, (mr + 8u) * 32u + kk, false, 32u);
          if (nb > eb) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, eb * 256u + kk, true, 32u);
            c00 = subgroupMatrixMultiplyAccumulate(a0, b, c00); c10 = subgroupMatrixMultiplyAccumulate(a1, b, c10);
          }
          if (nb > eb + 1u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, (eb + 1u) * 256u + kk, true, 32u);
            c01 = subgroupMatrixMultiplyAccumulate(a0, b, c01); c11 = subgroupMatrixMultiplyAccumulate(a1, b, c11);
          }
          if (nb > eb + 2u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, (eb + 2u) * 256u + kk, true, 32u);
            c02 = subgroupMatrixMultiplyAccumulate(a0, b, c02); c12 = subgroupMatrixMultiplyAccumulate(a1, b, c12);
          }
          if (nb > eb + 3u) {
            let b = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&mx, (eb + 3u) * 256u + kk, true, 32u);
            c03 = subgroupMatrixMultiplyAccumulate(a0, b, c03); c13 = subgroupMatrixMultiplyAccumulate(a1, b, c13);
          }
        }
        workgroupBarrier();
      }
      // entry n, row m at n * 64 + m; then entry lid / 4, rows 16 (lid % 4)..
      let ob = eb * 512u + mr;
      subgroupMatrixStore(&mw, ob, c00, true, 64u); subgroupMatrixStore(&mw, ob + 8u, c10, true, 64u);
      subgroupMatrixStore(&mw, ob + 512u, c01, true, 64u); subgroupMatrixStore(&mw, ob + 520u, c11, true, 64u);
      subgroupMatrixStore(&mw, ob + 1024u, c02, true, 64u); subgroupMatrixStore(&mw, ob + 1032u, c12, true, 64u);
      subgroupMatrixStore(&mw, ob + 1536u, c03, true, 64u); subgroupMatrixStore(&mw, ob + 1544u, c13, true, 64u);
      workgroupBarrier();
      if (xok) {
        for (var i = 0u; i < 16u; i++) {
          let r = (lid % 4u) * 16u + i;
          aset(p.y + en * 2048u + r0 + r, mw[lr * 64u + r]);
        }
      }
      workgroupBarrier();
    }
  }
}

// ---- prefill attention on subgroup matrices, for a chunk whose every position is at most 2050
// (attention is dense there): S = Q K^T, its softmax by rows into P, then O = P V. A row is
// (token, q head); the 8 q heads of a KV head make the 8 rows of a matrix. S and P are at p.d, NS
// cells a row, row t * 16 + head.
const NS = 2112u;
var<workgroup> kv8: array<f32, 2048>;  // att_*_sm: 64 cells x 32 dims of K, or 16 cells x 128 dims of V

// S for cells [64 wid.x, +64) of tokens [8 wid.y, +8) and KV head wid.z: subgroup sg does token
// 8 wid.y + sg, its 8 heads by the 64 cells. q at p.z (4096 a token), KV layer p.a of p.b positions.
@compute @workgroup_size(256)
fn att_qk_sm(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  if (lid == 0u) { wu = I[I_POS]; wn = I[I_NT]; }
  let pos0 = workgroupUniformLoad(&wu);
  let nt = workgroupUniformLoad(&wn);
  let t0 = wid.y * 8u;
  let c0 = wid.x * 64u;
  let kh = wid.z;
  // no row of the block sees these cells
  if (t0 >= nt || c0 > pos0 + t0 + 7u) { return; }
  let sg = lid / 32u;
  var s0 = subgroup_matrix_result<f32, 8, 8>(); var s1 = subgroup_matrix_result<f32, 8, 8>();
  var s2 = subgroup_matrix_result<f32, 8, 8>(); var s3 = subgroup_matrix_result<f32, 8, 8>();
  var s4 = subgroup_matrix_result<f32, 8, 8>(); var s5 = subgroup_matrix_result<f32, 8, 8>();
  var s6 = subgroup_matrix_result<f32, 8, 8>(); var s7 = subgroup_matrix_result<f32, 8, 8>();
  let lc = lid / 4u;           // loader: cell c0 + lc, dims 8 (lid % 4).. of the 32
  let ld = (lid % 4u) * 8u;
  let kw = ((p.a * p.b + c0 + lc) * 4u + kh) * 128u;
  let qb = p.z + (t0 + sg) * 4096u + kh * 2048u;
  for (var d0 = 0u; d0 < 256u; d0 += 32u) {
    for (var i = 0u; i < 4u; i++) {
      let k2 = unpack2x16float(KV[kw + (d0 + ld) / 2u + i]);
      kv8[lc * 32u + ld + 2u * i] = k2.x;
      kv8[lc * 32u + ld + 2u * i + 1u] = k2.y;
    }
    workgroupBarrier();
    for (var kk = 0u; kk < 32u; kk += 8u) {
      // q: the 8 heads (256 apart) by 8 dims; K: cell n, dim k at n * 32 + k
      let q = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&A, qb + d0 + kk, false, 256u);
      s0 = subgroupMatrixMultiplyAccumulate(q, subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, kk, true, 32u), s0);
      s1 = subgroupMatrixMultiplyAccumulate(q, subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, 256u + kk, true, 32u), s1);
      s2 = subgroupMatrixMultiplyAccumulate(q, subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, 512u + kk, true, 32u), s2);
      s3 = subgroupMatrixMultiplyAccumulate(q, subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, 768u + kk, true, 32u), s3);
      s4 = subgroupMatrixMultiplyAccumulate(q, subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, 1024u + kk, true, 32u), s4);
      s5 = subgroupMatrixMultiplyAccumulate(q, subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, 1280u + kk, true, 32u), s5);
      s6 = subgroupMatrixMultiplyAccumulate(q, subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, 1536u + kk, true, 32u), s6);
      s7 = subgroupMatrixMultiplyAccumulate(q, subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, 1792u + kk, true, 32u), s7);
    }
    workgroupBarrier();
  }
  if (t0 + sg < nt) {
    let ob = p.d + ((t0 + sg) * 16u + kh * 8u) * NS + c0;
    subgroupMatrixStore(&A, ob, s0, false, NS); subgroupMatrixStore(&A, ob + 8u, s1, false, NS);
    subgroupMatrixStore(&A, ob + 16u, s2, false, NS); subgroupMatrixStore(&A, ob + 24u, s3, false, NS);
    subgroupMatrixStore(&A, ob + 32u, s4, false, NS); subgroupMatrixStore(&A, ob + 40u, s5, false, NS);
    subgroupMatrixStore(&A, ob + 48u, s6, false, NS); subgroupMatrixStore(&A, ob + 56u, s7, false, NS);
  }
}

// the softmax of row (token wid.y, head wid.x) of S at p.d over the token's cells, scale f0, into
// P in place; zeros after them up to the cells its block of 8 tokens reads, a multiple of 16
@compute @workgroup_size(256)
fn att_soft_sm(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let t = wid.y;
  let pos0 = I[I_POS];
  let n = pos0 + t + 1u;
  let rb = p.d + (t * 16u + wid.x) * NS;
  var m = -3.4e38;
  for (var c = lid; c < n; c += WG) { m = max(m, aget(rb + c)); }
  red[lid] = m;
  m = reduce_max(lid);
  var s = 0.0;
  for (var c = lid; c < n; c += WG) { s += exp(p.f0 * (aget(rb + c) - m)); }
  red[lid] = s;
  s = reduce_sum(lid);
  let ne = (pos0 + (t | 7u) + 1u + 15u) / 16u * 16u;
  for (var c = lid; c < ne; c += WG) { aset(rb + c, select(0.0, exp(p.f0 * (aget(rb + c) - m)) / s, c < n)); }
}

// O = P V for tokens [8 wid.y, +8), the 8 heads of KV head wid.z, dims [128 wid.x, +128): subgroup
// sg does tokens 4 (sg / 4).. and dims 32 (sg % 4).. of them, 4 x 4 products of 8 x 8; into p.y
// (4096 a token), ungated
@compute @workgroup_size(256)
fn att_pv_sm(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  if (lid == 0u) { wu = I[I_POS]; wn = I[I_NT]; }
  let pos0 = workgroupUniformLoad(&wu);
  let nt = workgroupUniformLoad(&wn);
  let t0 = wid.y * 8u;
  let kh = wid.z;
  if (t0 >= nt) { return; }
  let sg = lid / 32u;
  let tq = t0 + (sg / 4u) * 4u;
  let dq = (sg % 4u) * 32u;
  var o00 = subgroup_matrix_result<f32, 8, 8>(); var o01 = o00; var o02 = o00; var o03 = o00;
  var o10 = o00; var o11 = o00; var o12 = o00; var o13 = o00;
  var o20 = o00; var o21 = o00; var o22 = o00; var o23 = o00;
  var o30 = o00; var o31 = o00; var o32 = o00; var o33 = o00;
  let ne = (pos0 + t0 + 8u + 15u) / 16u * 16u;
  let vc = lid / 16u;          // loader: cell c0 + vc, dims 8 (lid % 16).. of the 128
  let vd = (lid % 16u) * 8u;
  let pr = p.d + kh * 8u * NS;
  for (var c0 = 0u; c0 < ne; c0 += 16u) {
    let vw = ((p.a * p.b + c0 + vc) * 4u + 2u + kh) * 128u + (wid.x * 128u + vd) / 2u;
    let live = c0 + vc < pos0 + nt;  // cells past the chunk hold old values, whatever P's zeros
    for (var i = 0u; i < 4u; i++) {
      var v2 = vec2<f32>(0.0);
      if (live) { v2 = unpack2x16float(KV[vw + i]); }
      kv8[vc * 128u + vd + 2u * i] = v2.x;
      kv8[vc * 128u + vd + 2u * i + 1u] = v2.y;
    }
    workgroupBarrier();
    for (var kk = 0u; kk < 16u; kk += 8u) {
      // P: the 8 heads (NS apart) by 8 cells; V: cell k, dim n at k * 128 + n
      let p0 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&A, pr + tq * 16u * NS + c0 + kk, false, NS);
      let p1 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&A, pr + (tq + 1u) * 16u * NS + c0 + kk, false, NS);
      let p2 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&A, pr + (tq + 2u) * 16u * NS + c0 + kk, false, NS);
      let p3 = subgroupMatrixLoad<subgroup_matrix_left<f32, 8, 8>>(&A, pr + (tq + 3u) * 16u * NS + c0 + kk, false, NS);
      let v0 = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, kk * 128u + dq, false, 128u);
      let v1 = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, kk * 128u + dq + 8u, false, 128u);
      let v2 = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, kk * 128u + dq + 16u, false, 128u);
      let v3 = subgroupMatrixLoad<subgroup_matrix_right<f32, 8, 8>>(&kv8, kk * 128u + dq + 24u, false, 128u);
      o00 = subgroupMatrixMultiplyAccumulate(p0, v0, o00); o01 = subgroupMatrixMultiplyAccumulate(p0, v1, o01);
      o02 = subgroupMatrixMultiplyAccumulate(p0, v2, o02); o03 = subgroupMatrixMultiplyAccumulate(p0, v3, o03);
      o10 = subgroupMatrixMultiplyAccumulate(p1, v0, o10); o11 = subgroupMatrixMultiplyAccumulate(p1, v1, o11);
      o12 = subgroupMatrixMultiplyAccumulate(p1, v2, o12); o13 = subgroupMatrixMultiplyAccumulate(p1, v3, o13);
      o20 = subgroupMatrixMultiplyAccumulate(p2, v0, o20); o21 = subgroupMatrixMultiplyAccumulate(p2, v1, o21);
      o22 = subgroupMatrixMultiplyAccumulate(p2, v2, o22); o23 = subgroupMatrixMultiplyAccumulate(p2, v3, o23);
      o30 = subgroupMatrixMultiplyAccumulate(p3, v0, o30); o31 = subgroupMatrixMultiplyAccumulate(p3, v1, o31);
      o32 = subgroupMatrixMultiplyAccumulate(p3, v2, o32); o33 = subgroupMatrixMultiplyAccumulate(p3, v3, o33);
    }
    workgroupBarrier();
  }
  // rows: the 8 heads (256 apart) of a token; O at p.y + t * 4096 + head * 256 + dim
  let ob = p.y + kh * 2048u + wid.x * 128u + dq;
  if (tq < nt) {
    let b = ob + tq * 4096u;
    subgroupMatrixStore(&A, b, o00, false, 256u); subgroupMatrixStore(&A, b + 8u, o01, false, 256u);
    subgroupMatrixStore(&A, b + 16u, o02, false, 256u); subgroupMatrixStore(&A, b + 24u, o03, false, 256u);
  }
  if (tq + 1u < nt) {
    let b = ob + (tq + 1u) * 4096u;
    subgroupMatrixStore(&A, b, o10, false, 256u); subgroupMatrixStore(&A, b + 8u, o11, false, 256u);
    subgroupMatrixStore(&A, b + 16u, o12, false, 256u); subgroupMatrixStore(&A, b + 24u, o13, false, 256u);
  }
  if (tq + 2u < nt) {
    let b = ob + (tq + 2u) * 4096u;
    subgroupMatrixStore(&A, b, o20, false, 256u); subgroupMatrixStore(&A, b + 8u, o21, false, 256u);
    subgroupMatrixStore(&A, b + 16u, o22, false, 256u); subgroupMatrixStore(&A, b + 24u, o23, false, 256u);
  }
  if (tq + 3u < nt) {
    let b = ob + (tq + 3u) * 4096u;
    subgroupMatrixStore(&A, b, o30, false, 256u); subgroupMatrixStore(&A, b + 8u, o31, false, 256u);
    subgroupMatrixStore(&A, b + 16u, o32, false, 256u); subgroupMatrixStore(&A, b + 24u, o33, false, 256u);
  }
}

// O (p.y, 4096 a token) times sigmoid of the gate half of q (p.x, 8192 a token), head wid.x of
// token wid.y
@compute @workgroup_size(256)
fn att_gate_sm(@builtin(workgroup_id) wid: vec3<u32>, @builtin(local_invocation_index) lid: u32) {
  let i = p.y + wid.y * 4096u + wid.x * 256u + lid;
  aset(i, aget(i) * sigmoid(aget(p.x + wid.y * 8192u + wid.x * 512u + 256u + lid)));
}
