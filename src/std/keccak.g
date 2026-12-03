-- FIPS 202 sections 3 through 6. Lanes are little-endian 64-bit words
-- indexed by x + 5*y. The cursor is a byte offset in the rate portion.
type State = rec lanes arr 25 u64, rate int, cursor int

type Tables = rec rotations arr 25 u64, constants arr 24 u64

global tables Tables = roundtables ()

-- Generate rho offsets along the 24-lane cycle (algorithm 2) and iota
-- constants from successive bits of the public LFSR (algorithms 5 and 6).
fn roundtables -> Tables = {
  var out = Tables { }
  var x = 1
  var y = 0
  var lfsr = byte 1
  for i in 0..24 {
    out.rotations[x + 5 * y] = u64 ((i + 1) * (i + 2) / 2 % 64)
    let next = (2 * x + 3 * y) % 5
    x = y
    y = next
    for j in 0..7 {
      let bit = (u64 1 << u64 j) - 1
      out.constants[i] = out.constants[i] ^ u64 (lfsr & 1) << bit
      lfsr = lfsr << 1 ^ 0x71 * (lfsr >> 7)
    }
  }
  out
}

fn rotate lane u64, shift u64 -> u64 = lane << shift | lane >> (64 - shift & 63)

fn permute lanes ref arr 25 u64 = {
  for round in 0..24 {
    var parity = arr 5 u64
    for x in 0..5 {
      parity[x] = lanes[x] ^ lanes[5 + x] ^ lanes[10 + x] ^ lanes[15 + x] ^ lanes[20 + x]
    }
    var moved = arr 25 u64
    for x in 0..5 {
      let delta = parity[(x + 4) % 5] ^ rotate parity[(x + 1) % 5] 1
      for y in 0..5 {
        let src = x + 5 * y
        let dst = y + 5 * ((2 * x + 3 * y) % 5)
        moved[dst] = rotate (lanes[src] ^ delta) tables.rotations[src]
      }
    }
    for y in 0..5 {
      let row = y * 5
      for x in 0..5 {
        let next = moved[row + (x + 1) % 5]
        lanes[row + x] = moved[row + x] ^ (next ^ 0xffffffffffffffff) & moved[row + (x + 2) % 5]
      }
    }
    lanes[0] = lanes[0] ^ tables.constants[round]
  }
}

fn absorbbytes state ref State, input str = {
  for b in input {
    let lane = state.cursor / 8
    state.lanes[lane] = state.lanes[lane] ^ u64 b << u64 (8 * (state.cursor % 8))
    state.cursor = state.cursor + 1
    if state.cursor == state.rate then {
      permute state.lanes
      state.cursor = 0
    }
  }
}

-- The suffix includes the first pad bit, which may share the final byte.
fn finish state ref State, suffix byte = {
  let lane = state.cursor / 8
  state.lanes[lane] = state.lanes[lane] ^ u64 suffix << u64 (8 * (state.cursor % 8))
  let last = state.rate / 8 - 1
  state.lanes[last] = state.lanes[last] ^ 0x8000000000000000
  permute state.lanes
  state.cursor = 0
}

fn absorb input str, rate int, suffix byte -> State = {
  var state = State { rate = rate }
  absorbbytes state input
  finish state suffix
  state
}

fn squeeze state ref State, out view byte = {
  for i in 0..out.len {
    if state.cursor == state.rate then {
      permute state.lanes
      state.cursor = 0
    }
    let lane = state.lanes[state.cursor / 8]
    out[i] = byte (lane >> u64 (8 * (state.cursor % 8)) & 255)
    state.cursor = state.cursor + 1
  }
}

fn sha3_256 input str -> arr 32 byte = {
  var state = absorb input 136 0x06
  var out = arr 32 byte
  squeeze state out
  out
}

fn sha3_512 input str -> arr 64 byte = {
  var state = absorb input 72 0x06
  var out = arr 64 byte
  squeeze state out
  out
}

fn shake128 input str -> State = absorb input 168 0x1f

fn shake256 input str, out view byte = {
  var state = absorb input 136 0x1f
  squeeze state out
}
