-- One walk over the dominator tree of a function. A block knows what the
-- branches above it decided, and the range of every value. The walk folds
-- constants, reuses an equal expression that dominates and decides the
-- checks and branches whose outcome those facts give. Trapping checks are
-- removed only here, so the verifier proves the lowered graph first.
const MIN int = -9223372036854775808

const MAX int = 9223372036854775807
const BUCKETS int = 1024
const ROUNDS int = 4
const UNKNOWN int = 0
const TRUE int = 1
const FALSE int = 2

-- Blocks by reverse postorder, and their dominators as intervals of a
-- walk of that tree. Ranges hold signed words. A negative lower bound of
-- a u64 means that nothing is known, since its high bit can be set.
-- known is the outcome of a condition. Of checked arithmetic it says
-- that the result fits.
type State = rec
  rank view int,
  order view int,
  owner view int,
  enter view int,
  leave view int,
  mark view int,
  turn view int,
  alias view int,
  same view int,
  lo view int,
  hi view int,
  known view int,
  next view int,
  sure view int,
  stack view int,
  post view int,
  places view int,
  marks view int,
  log view int,
  facts int,
  heads arr BUCKETS int

const BLOCK_TABLES int = 9
const VALUE_TABLES int = 7

-- A branch teaches at most this many facts.
const LESSONS int = 18

-- The words of a change to what is known of a value, its ID and its facts
-- as they were.
const CHANGE int = 4

-- A cell holds at most 64 buffers, and the compiler comes here with most of
-- them in use. So each pass has its tables in one.
fn tables f ref Func -> int = BLOCK_TABLES * (f.nb + 1) + VALUE_TABLES * (f.nv + 1)

fn zeros words ref buffer int, n int = { for _ in 0..n { push words 0 } }

fn setup f ref Func, words view int, places view int, marks view int, log view int -> State = {
  let n = f.nb + 1
  let m = f.nv + 1
  let values = words[BLOCK_TABLES * n..BLOCK_TABLES * n + VALUE_TABLES * m]
  State { rank = words[0..n], order = words[n..2 * n], owner = words[2 * n..3 * n], enter = words[3 * n..4 * n], leave = words[4 * n..5 * n], mark = words[5 * n..6 * n], turn = words[6 * n..7 * n], stack = words[7 * n..8 * n], post = words[8 * n..9 * n], alias = values[0..m], same = values[m..2 * m], lo = values[2 * m..3 * m], hi = values[3 * m..4 * m], known = values[4 * m..5 * m], next = values[5 * m..6 * m], sure = values[6 * m..7 * m], places = places, marks = marks, log = log }
}

-- Cooper, Harvey and Kennedy, "A Simple, Fast Dominance Algorithm".
-- Until the second walk enters a block, mark holds its first child and
-- leave its next sibling.
fn tree f ref Func, s ref State = {
  s.stack[0] = 1
  s.rank[1] = -1
  var depth = 1
  var n = 0
  while depth > 0 {
    let id = s.stack[depth - 1]
    let b = f.blocks[id]
    let next = if b.no != 0 && s.rank[b.no] == 0 then b.no else if b.yes != 0 && s.rank[b.yes] == 0 then b.yes else 0
    if next != 0 then {
      s.rank[next] = -1
      s.stack[depth] = next
      depth = depth + 1
    } else {
      s.post[n] = id
      n = n + 1
      depth = depth - 1
    }
  }
  for i in 0..n {
    s.order[i + 1] = s.post[n - 1 - i]
    s.rank[s.post[n - 1 - i]] = i + 1
  }
  s.owner[1] = 1
  for _ in 0..f.nb {
    var changed = false
    for i in 2..n + 1 {
      let id = s.order[i]
      let b = f.blocks[id]
      var a = b.p
      var c = if b.q == 0 then a else b.q
      if s.owner[a] == 0 then a = c else if s.owner[c] == 0 then c = a
      while a != c {
        while s.rank[a] > s.rank[c] { a = s.owner[a] }
        while s.rank[c] > s.rank[a] { c = s.owner[c] }
      }
      if s.owner[id] != a then {
        s.owner[id] = a
        changed = true
      }
    }
    if !changed then break
  }
  var i = n
  while i > 1 {
    let id = s.order[i]
    s.leave[id] = s.mark[s.owner[id]]
    s.mark[s.owner[id]] = id
    i = i - 1
  }
  var clock = 0
  s.stack[0] = 1
  depth = 1
  while depth > 0 {
    let id = s.stack[depth - 1]
    if s.enter[id] == 0 then {
      clock = clock + 1
      s.enter[id] = clock
      s.order[clock] = id
    }
    let child = s.mark[id]
    if child != 0 then {
      s.mark[id] = s.leave[child]
      s.stack[depth] = child
      depth = depth + 1
    } else {
      s.leave[id] = clock
      depth = depth - 1
    }
  }
}

fn above s ref State, a int, b int -> bool = s.enter[a] <= s.enter[b] && s.enter[b] <= s.leave[a]

fn extent ty int -> int, int = {
  if ty == BOOL then return 0, 1
  if !input.integer ty || input.width ty == 64 then return MIN, MAX
  let bits = input.width ty - (if input.signed ty then 1 else 0)
  let limit = int (u64 1 << u64 bits)
  if input.signed ty then return -limit, limit - 1
  return 0, limit - 1
}

fn min a int, b int -> int = if a < b then a else b
fn max a int, b int -> int = if a > b then a else b

-- A bound past the signed range is not a bound.
fn plus a int, b int -> int, bool = {
  if over a b then return (if b > 0 then MAX else MIN), true
  return a + b, false
}

fn minus a int, b int -> int, bool = {
  if b == MIN then return MAX, true
  return plus a (-b)
}

fn down n int, by int -> int = int (u64 n >> u64 by)
fn up n int, by int -> int = int (u64 n << u64 by)

-- All bits below the highest one of a or b, neither of them negative.
fn mask a int, b int -> int = {
  var m = u64 a | u64 b
  for k in 0..6 { m = m | m >> (u64 1 << u64 k) }
  int m
}

-- The range that checked arithmetic leaves when it does not trap, and
-- whether it can trap at all. In code that never runs a range can be empty,
-- its least number above its greatest. Nothing is known from one.
fn arithmetic op int, ty int, al int, ah int, bl int, bh int -> int, int, bool = {
  let wide = ty == input.U64
  let least, most = extent ty
  if al > ah || bl > bh then return least, most, false
  if wide && (al < 0 || bl < 0) && op != REM && op != DIV then return MIN, MAX, false
  var lo = MIN
  var hi = MAX
  var fits = true
  if op == ADD then {
    let l, under = plus al bl
    let h, past = plus ah bh
    lo = l
    hi = h
    fits = !under && !past
    if past && wide then return MIN, MAX, false
  } else if op == SUB then {
    let l, under = minus al bh
    let h, past = minus ah bl
    lo = l
    hi = h
    fits = !under && !past
    if wide && lo < 0 then {
      lo = 0
      fits = false
    }
  } else if op == MUL then {
    if al < 0 || bl < 0 then return least, most, false
    lo = if al != 0 && bl > MAX / al then MAX else al * bl
    if ah != 0 && bh > MAX / ah then {
      if wide then return MIN, MAX, false
      fits = false
    } else hi = ah * bh
  } else if op == DIV then {
    if bl <= 0 then return least, most, input.unsigned ty || al > MIN && al >= least + 1
    if al < 0 then {
      if wide then return MIN, MAX, true
      return al, max ah 0, true
    }
    lo = al / bh
    hi = ah / bl
  } else {
    if bl <= 0 then return least, most, input.unsigned ty || al > MIN && al >= least + 1
    if al >= 0 then return 0, min ah (bh - 1), true
    return (if wide then 0 else 1 - bh), bh - 1, true
  }
  if !wide then {
    if lo < least then {
      lo = least
      fits = false
    }
    if hi > most then {
      hi = most
      fits = false
    }
  }
  return lo, hi, fits
}

fn bitwise op int, ty int, al int, ah int, bl int, bh int -> int, int = {
  let least, most = extent ty
  if al > ah || bl > bh then return least, most
  if op == BITAND then {
    if al < 0 && bl < 0 then return least, most
    return 0, if al < 0 then bh else if bl < 0 then ah else min ah bh
  }
  if op == SHR then {
    if bl < 0 || bh > 63 then return least, most
    if al >= 0 then return down al bh, down ah bl
    if bl > 0 then return 0, int (0xffffffffffffffff >> u64 bl)
    return least, most
  }
  if al < 0 || bl < 0 then return least, most
  if op == SHL then {
    if bh > 62 || ah > down most bh then return least, most
    return up al bl, up ah bh
  }
  if op == NOT then return least, most
  return 0, mask ah bh
}

fn learn s ref State, id int, lo int, hi int, known int = {
  let low = max s.lo[id] lo
  let high = min s.hi[id] hi
  let now = if known != UNKNOWN then known else s.known[id]
  if low == s.lo[id] && high == s.hi[id] && now == s.known[id] then return
  let old = s.log[s.facts..s.facts + CHANGE]
  old[0] = id
  old[1] = s.lo[id]
  old[2] = s.hi[id]
  old[3] = s.known[id]
  s.facts = s.facts + CHANGE
  s.lo[id] = low
  s.hi[id] = high
  s.known[id] = now
}

-- A conversion that did not trap has the value of its operand.
fn narrow f ref Func, s ref State, value int, lo int, hi int = {
  var id = value
  for _ in 0..4 {
    learn s id lo hi UNKNOWN
    let v = f.values[id]
    if v.op != CONVERT && v.op != EXTEND || !input.integer v.ty || !input.integer f.values[v.a].ty then return
    if s.lo[id] < 0 && (v.ty == input.U64 || f.values[v.a].ty == input.U64) then return
    id = v.a
  }
}

fn ordered op int -> bool = op >= LT && op <= GE
fn swapped op int -> int = if op == LT then GT else if op == GT then LT else if op == LE then GE else if op == GE then LE else op
fn inverse op int -> int = if op == EQ then NE else if op == NE then EQ else if op == LT then GE else if op == GE then LT else if op == GT then LE else GT

-- A condition holds from here down. Its operands get what it says.
fn assume f ref Func, s ref State, condition int, holds bool = {
  learn s condition MIN MAX (if holds then TRUE else FALSE)
  let v = f.values[condition]
  if v.op == NOT then {
    assume_compare f s f.values[v.a] (!holds)
    learn s v.a MIN MAX (if holds then FALSE else TRUE)
    return
  }
  assume_compare f s v holds
}

fn assume_compare f ref Func, s ref State, v Value, holds bool = {
  if v.op == INBOUNDS then {
    if !holds then {
      if s.lo[v.a] >= 0 then narrow f s v.a s.lo[v.b] MAX
      return
    }
    narrow f s v.a 0 (if s.hi[v.b] == MIN then MIN else s.hi[v.b] - 1)
    narrow f s v.b (if s.lo[v.a] == MAX then MAX else s.lo[v.a] + 1) MAX
    return
  }
  if v.op < EQ || v.op > GE || !input.integer f.values[v.a].ty then return
  let op = if holds then v.op else inverse v.op
  let wide = f.values[v.a].ty == input.U64
  if op == EQ then {
    if wide && s.lo[v.a] < 0 && s.lo[v.b] < 0 then return
    let lo = s.lo[v.a]
    let hi = s.hi[v.a]
    narrow f s v.a s.lo[v.b] s.hi[v.b]
    narrow f s v.b lo hi
    return
  }
  if op == NE then {
    apart f s v.a v.b wide
    apart f s v.b v.a wide
    return
  }
  let small = if op == LT || op == LE then v.a else v.b
  let large = if op == LT || op == LE then v.b else v.a
  let step = if op == LT || op == GT then 1 else 0
  if wide && s.lo[large] < 0 then return
  if s.hi[large] >= MIN + step then narrow f s small (if wide then 0 else MIN) (s.hi[large] - step)
  if s.lo[small] <= MAX - step then narrow f s large (s.lo[small] + step) MAX
}

-- A value that differs from one at the end of its range.
fn apart f ref Func, s ref State, value int, other int, wide bool = {
  let k = s.lo[other]
  if k != s.hi[other] || wide && s.lo[value] < 0 then return
  if s.lo[value] == k && k < MAX then narrow f s value (k + 1) MAX
  if s.hi[value] == k && k > MIN then narrow f s value MIN (k - 1)
}

fn slot_of op int, a int, b int, c int, imm int -> int = {
  var h = u64 op * 31 ^ u64 a * 2654435761 ^ u64 b * 40503 ^ u64 c * 7919
  h = h ^ (u64 (if imm < 0 then -(imm + 1) else imm) & 0xffffffff) * 2246822519
  int ((h ^ h >> 17) % u64 BUCKETS)
}

-- Constants and addresses are made again at each use. Equal ones only
-- count as the same operand.
fn cheap op int -> bool = op == CONST || op == FRAME || op == DATA || op == GLOBAL || op == ENTRY

fn pure op int -> bool = {
  if cheap op || op >= EQ && op <= ADD || op == EXTEND || op >= SUB && op <= CONVERT then return true
  op >= OFFSET && op <= ELEMENT || op >= SPAN && op <= DISTANCE || op >= FNEG && op <= ALIGNED || op == ELEMENTS || op == COUNT
}

-- Another cell can change what it maps too, so only a load from storage
-- of this cell alone can stand for a later one.
-- A LOAD comes only from a checked stream, which has no way to map memory.
fn private f ref Func, v Value -> bool = {
  if v.op == LOAD then return true
  if v.op != READ then return false
  var id = v.a
  while f.values[id].op == OFFSET || f.values[id].op == ELEMENT { id = f.values[id].a }
  let base = f.values[id].op
  base == FRAME || base == GLOBAL || base == DATA
}

-- An earlier value of the same expression. Conditions are looked up by
-- outcome, since only a decided one saves anything.
fn earlier f ref Func, s ref State, v Value, outcome bool -> int = {
  let a = s.same[v.a]
  let b = s.same[v.b]
  let memory = v.op == READ || v.op == LOAD
  let c = if memory then v.c else 0
  var id = s.heads[slot_of v.op a b c v.imm]
  while id != 0 {
    let x = ref f.values[id]
    if x.op == v.op && x.ty == v.ty && x.imm == v.imm && s.same[x.a] == a && s.same[x.b] == b && (!memory || x.c == c) then {
      if outcome then {
        if s.known[id] != UNKNOWN then return id
      } else if above s x.block v.block then return id
    }
    id = s.next[id]
  }
  0
}

fn remember f ref Func, s ref State, id int = {
  let v = f.values[id]
  let c = if v.op == READ || v.op == LOAD then v.c else 0
  let h = slot_of v.op s.same[v.a] s.same[v.b] c v.imm
  s.next[id] = s.heads[h]
  s.heads[h] = id
}

fn flip known int -> int = if known == TRUE then FALSE else if known == FALSE then TRUE else UNKNOWN

-- What the branches above say of this comparison, or of its opposite.
fn decided f ref Func, s ref State, v Value -> int = {
  let same = earlier f s v true
  if same != 0 then return s.known[same]
  if v.op < EQ || v.op > GE then return UNKNOWN
  var w = v
  w.op = swapped v.op
  w.a = v.b
  w.b = v.a
  let turned = earlier f s w true
  if turned != 0 then return s.known[turned]
  if input.floating f.values[v.a].ty then return UNKNOWN
  w.op = inverse w.op
  let opposite = earlier f s w true
  if opposite != 0 then return flip s.known[opposite]
  w = v
  w.op = inverse v.op
  let negated = earlier f s w true
  if negated != 0 then flip s.known[negated] else UNKNOWN
}

fn compared f ref Func, s ref State, v Value -> int = {
  let al = s.lo[v.a]
  let ah = s.hi[v.a]
  let bl = s.lo[v.b]
  let bh = s.hi[v.b]
  if v.op == INBOUNDS then {
    if al >= 0 && ah < bl then return TRUE
    if ah < 0 || bh <= 0 || al >= bh then return FALSE
    if al >= 0 then {
      var w = v
      w.op = LT
      return decided f s w
    }
    return decided f s v
  }
  let ty = f.values[v.a].ty
  if input.integer ty then {
    let wide = ty == input.U64
    if !wide || al >= 0 && bl >= 0 then {
      if ah < bl then return if v.op == LT || v.op == LE || v.op == NE then TRUE else FALSE
      if al > bh then return if v.op == GT || v.op == GE || v.op == NE then TRUE else FALSE
      if al == ah && bl == bh then return if compare v.op al bl then TRUE else FALSE
      if ah <= bl && (v.op == LE || v.op == GT) then return if v.op == LE then TRUE else FALSE
      if al >= bh && (v.op == GE || v.op == LT) then return if v.op == GE then TRUE else FALSE
    } else if bl == 0 && bh == 0 && (v.op == GE || v.op == LT) then return if v.op == GE then TRUE else FALSE
  } else if ty == BOOL && al == ah && bl == bh then return if compare v.op al bl then TRUE else FALSE
  if !input.floating ty && s.same[v.a] == s.same[v.b] then return if v.op == EQ || v.op == LE || v.op == GE then TRUE else FALSE
  decided f s v
}

fn held f ref Func, s ref State, id int -> int, int = {
  if s.alias[id] != 0 then return s.lo[id], s.hi[id]
  let v = f.values[id]
  if v.op == CONST && !input.floating v.ty then return v.imm, v.imm
  if v.op == COUNT then return 0, LENGTHS
  let lo, hi = extent v.ty
  if v.op == EXTEND || v.op == CONVERT && input.integer v.ty && input.integer f.values[v.a].ty then {
    let least, most = extent f.values[v.a].ty
    if least >= 0 then return max lo least, min hi most
  }
  return lo, hi
}

const TERMS int = 24

-- The most elements of a slice. The byte above holds its form.
const LENGTHS int = 72057594037927935

-- What a loop leaves of the range its phi enters with. Follow the value
-- of the next turn back to the phi. Each checked sum on the way moves it
-- in one direction only, and anything else joins the range.
fn turns f ref Func, s ref State, phi int, entry int, back int -> int, int = {
  let ty = f.values[phi].ty
  let least, most = extent ty
  var lo = s.lo[entry]
  var hi = s.hi[entry]
  var rising = false
  var falling = false
  var terms = arr TERMS int
  terms[0] = back
  var n = 1
  var i = 0
  while i < n {
    let id = terms[i]
    i = i + 1
    if id == phi then continue
    let v = f.values[id]
    var first = 0
    var second = 0
    if s.alias[id] == 0 && v.op == PHI then {
      first = v.a
      second = v.b
    } else if s.alias[id] == 0 && (v.op == ADD || v.op == SUB) && input.integer v.ty then {
      let bl, bh = held f s v.b
      let al, _ = held f s v.a
      if bl >= 0 || bh <= 0 && ty != input.U64 then {
        first = v.a
        if bl >= 0 == (v.op == ADD) then rising = true else falling = true
      } else if v.op == ADD && al >= 0 then {
        first = v.b
        rising = true
      }
    }
    if first == 0 then {
      let l, h = held f s id
      lo = min lo l
      hi = max hi h
      continue
    }
    for next in 0..2 {
      let term = if next == 0 then first else second
      var seen = term == 0
      for k in 0..n { if terms[k] == term then seen = true }
      if seen then continue
      if n == TERMS then return least, most
      terms[n] = term
      n = n + 1
    }
  }
  if falling then lo = least
  if rising then {
    hi = most
    hi = min hi (stops f s phi entry back)
  }
  if ty == input.U64 && (lo < 0 || hi == MAX) then return MIN, MAX
  return lo, hi
}

-- A phi that rises by a constant while it is below a bound ends less
-- than one step past it.
-- No bound if the step is a u64 above the greatest int, or its range is
-- empty.
fn stops f ref Func, s ref State, phi int, entry int, back int -> int = {
  let block = f.values[phi].block
  let b = f.blocks[block]
  let next = f.values[back]
  let test = f.values[b.ctrl]
  if b.term != BRANCH || next.op != ADD || next.a != phi || test.op != LT || test.a != phi then return MAX
  let _, step = held f s next.b
  let least, limit = held f s test.b
  if step < 0 then return MAX
  if f.values[phi].ty == input.U64 && least < 0 then return MAX
  if f.blocks[b.yes].q != 0 || !above s b.yes next.block || s.hi[entry] == MAX then return MAX
  let past, over_limit = plus limit (step - 1)
  if over_limit then return MAX
  max past s.hi[entry]
}

-- Mark the integers that are never negative. Assume it of every one that
-- could be, then take back what its operands do not give. Loops hold, since
-- what is left gives itself.
fn positive f ref Func, s ref State = {
  for id in 1..f.nv + 1 { s.sure[id] = 1 }
  for _ in 0..f.nv {
    var changed = false
    for id in 1..f.nv + 1 {
      if s.sure[id] != 0 && !follows f s f.values[id] then {
        s.sure[id] = 0
        changed = true
      }
    }
    if !changed then break
  }
}

-- A sum or a product that leaves its type ends the cell.
fn follows f ref Func, s ref State, v Value -> bool = {
  if !input.integer v.ty then return false
  if v.op == CONST then return v.imm >= 0
  if v.op == ARG then return is_length f v
  if input.width v.ty < 64 && input.unsigned v.ty || v.op == COUNT then return true
  if v.op == CALL then return false
  let a = s.sure[v.a] != 0
  let b = s.sure[v.b] != 0
  if v.op == PHI || v.op == BITOR || v.op == BITXOR || v.op == DIV || v.op == REM then return a && b
  if v.op == BITAND then return a || b
  if v.op == SHR || v.op == EXTEND then return a
  if input.unsigned v.ty then return false
  if v.op == ADD || v.op == MUL then return a && b
  v.op == CONVERT && (a || input.unsigned f.values[v.a].ty)
}

fn constant v ref Value, n int = {
  v.op = CONST
  v.a = 0
  v.b = 0
  v.c = 0
  v.d = 0
  v.imm = n
}

fn exactly s ref State, id int, n int -> bool = s.lo[id] == n && s.hi[id] == n

-- The operand that arithmetic with a neutral constant returns.
fn neutral f ref Func, s ref State, v Value -> int = {
  let integral = input.integer v.ty
  if !integral then return 0
  if (v.op == ADD || v.op == SUB || v.op >= BITOR && v.op <= SHR) && exactly s v.b 0 then return v.a
  if (v.op == ADD || v.op == BITOR || v.op == BITXOR) && exactly s v.a 0 then return v.b
  if (v.op == MUL || v.op == DIV) && exactly s v.b 1 then return v.a
  if v.op == MUL && exactly s v.a 1 then return v.b
  if v.op != BITAND then return 0
  let m = s.lo[v.b]
  if m == s.hi[v.b] && m > 0 && s.lo[v.a] >= 0 && mask m m == m && s.hi[v.a] <= m then v.a else 0
}

-- Whether two offsets into the frame are in the same storage. An access whose
-- check fails can be anywhere, and an empty slice can start at the end.
fn beside f ref Func, s ref State, offset int, other int -> bool = other < f.storage && s.places[offset / 8] == s.places[other / 8]

-- Simplify one value with what is known where it stands. Two rules are
-- for indices. Element i + 3 is at a fixed distance from element i, so it
-- uses that address if it is at hand. A slice from i to i + 8 has a sum
-- less one of its terms for a length, which is the other term.
fn visit f ref Func, s ref State, id int = {
  let v = ref f.values[id]
  s.alias[id] = id
  s.same[id] = id
  let least, most = extent v.ty
  let floor = if s.sure[id] != 0 then max least 0 else least
  s.lo[id] = floor
  s.hi[id] = most
  s.known[id] = UNKNOWN
  if v.op == CALL then {
    for k in v.a..v.a + v.b { if s.alias[f.args[k]] != 0 then f.args[k] = s.alias[f.args[k]] }
    v.d = s.alias[v.d]
    return
  }
  let block = v.block
  if v.op == PHI then {
    let early = s.rank[v.c] < s.rank[block]
    let late = s.rank[v.d] < s.rank[block]
    if early then v.a = s.alias[v.a]
    if late then v.b = s.alias[v.b]
    if v.ty == MEM || !input.scalar v.ty || input.floating v.ty then return
    if early && late then {
      s.lo[id] = max floor (min s.lo[v.a] s.lo[v.b])
      s.hi[id] = max s.hi[v.a] s.hi[v.b]
    } else {
      let lo, hi = if early then turns f s id v.a v.b else turns f s id v.b v.a
      s.lo[id] = max floor lo
      s.hi[id] = hi
    }
    return
  }
  v.a = s.alias[v.a]
  v.b = s.alias[v.b]
  v.c = s.alias[v.c]
  v.d = s.alias[v.d]
  if f.values[v.a].op == CONST && f.values[v.b].op != CONST && input.integer f.values[v.a].ty then {
    let turned = v.op >= EQ && v.op <= GE
    if turned || v.op == ADD || v.op == MUL || v.op >= BITAND && v.op <= BITXOR then {
      let a = v.a
      v.a = v.b
      v.b = a
      if turned then v.op = swapped v.op
    }
  }
  let steps = v.op == ELEMENT || v.op == SPAN || v.op == NEXT
  if (steps || v.op == BYTEADDR) && s.lo[v.b] == s.hi[v.b] && s.lo[v.b] >= 0 && s.lo[v.b] < 1048576 && v.imm < 1048576 then {
    v.imm = s.lo[v.b] * (if steps then v.imm else 1)
    v.op = OFFSET
    v.b = 0
  }
  if (v.op == ELEMENT || v.op == SPAN) && v.imm < 4096 then {
    let index = f.values[v.b]
    if index.op == ADD && index.ty == INT then {
      let by = f.values[index.b]
      if by.op == CONST && by.imm > 0 && by.imm < 4096 then {
        let at_first = earlier f s { op = v.op, ty = PTR, a = v.a, b = index.a, imm = v.imm, block = v.block } false
        if at_first != 0 then {
          v.op = OFFSET
          v.a = at_first
          v.b = 0
          v.imm = v.imm * by.imm
        }
      }
    }
  }
  if v.op == OFFSET then {
    let base = f.values[v.a]
    if base.op == OFFSET then {
      v.a = base.a
      v.imm = v.imm + base.imm
    }
    if v.imm == 0 then {
      s.alias[id] = v.a
      return
    }
    if base.op == FRAME && beside f s base.imm (base.imm + v.imm) then {
      v.op = FRAME
      v.a = 0
      v.imm = v.imm + base.imm
    }
  }
  if v.op == READ then {
    let got = recall f s (copy v)
    if got > 0 then {
      s.alias[id] = got
      return
    }
    if got < 0 then constant v 0
  }
  if (v.op == DIV || v.op == REM) && input.integer v.ty && (s.lo[v.a] >= 0 || input.unsigned v.ty) then v.imm = 1
  if v.op == ELEMENTS && s.lo[v.b] >= 0 then {
    s.alias[id] = v.a
    return
  }
  if v.op == COUNT then {
    s.lo[id] = 0
    s.hi[id] = LENGTHS
    if s.lo[v.a] >= 0 then {
      s.hi[v.a] = min s.hi[v.a] LENGTHS
      s.alias[id] = v.a
      return
    }
  }
  if v.op == OVERFLOW then {
    if s.known[id - 1] == TRUE then {
      constant v 0
      s.lo[id] = 0
      s.hi[id] = 0
    }
    return
  }
  if v.op >= EQ && v.op <= GE || v.op == INBOUNDS || v.op == FITS || v.op == ALIGNED then {
    let known = if v.op == FITS || v.op == ALIGNED then decided f s (copy v) else compared f s (copy v)
    if known != UNKNOWN then constant v (if known == TRUE then 1 else 0) else {
      remember f s id
      return
    }
  }
  if v.op == NOT && v.ty == BOOL && s.lo[v.a] == s.hi[v.a] then constant v (1 - s.lo[v.a])
  var fits = false
  let whole = input.integer v.ty
  if whole && (v.op == ADD || v.op >= SUB && v.op <= REM) then {
    let l, h, ok = arithmetic v.op v.ty s.lo[v.a] s.hi[v.a] s.lo[v.b] s.hi[v.b]
    s.lo[id] = max floor l
    s.hi[id] = h
    fits = ok
  } else if whole && v.op >= BITAND && v.op <= NOT then {
    let l, h = bitwise v.op v.ty s.lo[v.a] s.hi[v.a] s.lo[v.b] s.hi[v.b]
    s.lo[id] = max floor l
    s.hi[id] = h
  } else if (v.op == CONVERT || v.op == EXTEND) && whole && input.integer f.values[v.a].ty then {
    let from_wide = f.values[v.a].ty == input.U64
    let al = s.lo[v.a]
    let ah = s.hi[v.a]
    if v.ty == input.U64 then {
      fits = al >= 0 || from_wide
      if fits then {
        s.lo[id] = al
        s.hi[id] = ah
      } else s.lo[id] = 0
    } else if !from_wide || al >= 0 then {
      fits = al >= least && ah <= most
      s.lo[id] = max floor al
      s.hi[id] = min most ah
    } else s.lo[id] = 0
  } else if v.op == CONST then {
    if !input.floating v.ty then {
      s.lo[id] = v.imm
      s.hi[id] = v.imm
    }
  }
  if fits then s.known[id] = TRUE
  if v.op == CONST then {
    let first = earlier f s (copy v) false
    if first != 0 then s.same[id] = first else remember f s id
    return
  }
  if v.op == SUB && v.ty == INT && f.values[v.a].op == ADD then {
    let sum = f.values[v.a]
    let rest = if s.same[sum.a] == s.same[v.b] then sum.b else if s.same[sum.b] == s.same[v.b] then sum.a else 0
    if rest != 0 then {
      s.known[id] = TRUE
      s.alias[id] = rest
      return
    }
  }
  let trapping = checked (copy v)
  if !trapping || fits then {
    let other = neutral f s (copy v)
    if other != 0 then {
      s.alias[id] = other
      return
    }
    if whole && v.op >= ADD && v.op <= NOT && s.lo[id] == s.hi[id] && (v.ty != input.U64 || s.lo[id] >= 0) then {
      constant v s.lo[id]
      let first = earlier f s (copy v) false
      if first != 0 then s.same[id] = first else remember f s id
      return
    }
  }
  if !pure v.op && !private f (copy v) then return
  let first = earlier f s (copy v) false
  if first == 0 then {
    remember f s id
    return
  }
  if cheap v.op then {
    s.same[id] = first
    return
  }
  if trapping && s.known[first] != TRUE then {
    if s.known[first + 1] != FALSE || f.values[first + 1].op != OVERFLOW then return
    s.known[id] = TRUE
  }
  s.alias[id] = first
}

fn walk f ref Func, s ref State = {
  for i in 1..s.order.len {
    let id = s.order[i]
    let keep = if id == 1 then 0 else s.mark[s.owner[id]]
    while s.facts > keep {
      s.facts = s.facts - CHANGE
      let old = s.log[s.facts..s.facts + CHANGE]
      s.lo[old[0]] = old[1]
      s.hi[old[0]] = old[2]
      s.known[old[0]] = old[3]
    }
    let b = f.blocks[id]
    if id != 1 && b.q == 0 then {
      let from_block = f.blocks[b.p]
      if from_block.term == BRANCH && s.turn[b.p] == 0 then assume f s s.alias[from_block.ctrl] (from_block.yes == id)
    }
    s.mark[id] = s.facts
    for k in b.first..b.end { visit f s k }
    if b.term == BRANCH then {
      let c = s.alias[b.ctrl]
      if s.lo[c] == s.hi[c] then s.turn[id] = 2 - s.lo[c] else s.turn[id] = s.known[c]
    }
  }
}

-- Storage in the frame that an address belongs to, as the word it starts
-- at, and the offset from the start of the frame. The offset is negative
-- if an index chose it. Storage zero means that the address is not known
-- to be in the frame.
fn locate f ref Func, places view int, address int -> int, int = {
  var id = address
  var offset = 0
  var fixed = true
  loop {
    let v = f.values[id]
    if v.op == OFFSET then offset = offset + v.imm else if v.op == ELEMENT || v.op == SPAN || v.op == NEXT || v.op == BYTEADDR then fixed = false else if v.op == FRAME then {
      return places[v.imm / 8], if fixed then v.imm + offset else -1
    } else return 0, -1
    id = v.a
  }
}

-- The first word of the storage that each word of the frame belongs to,
-- plus one. Every place starts with an address of its own, before any
-- offset is folded into one.
fn map_places f ref Func, places ref buffer int = {
  for _ in 0..f.storage / 8 + 1 { push places 0 }
  for id in 1..f.nv + 1 {
    let v = f.values[id]
    if v.op == FRAME then places[v.imm / 8] = v.imm / 8 + 1
  }
  var start = 1
  for i in 0..places.len {
    if places[i] != 0 then start = places[i]
    places[i] = start
  }
}

-- Add the places of two words each that unrolling put after the first had
-- words. The rounds fold an offset into its FRAME, so by now a FRAME can be
-- in the middle of a place, and the map cannot be made again.
fn more_places f ref Func, places ref buffer int, had int = {
  for i in had..f.storage / 8 + 1 {
    let start = i - (i - had) % 2 + 1
    if i < places.len then places[i] = start else push places start
  }
}

const READABLE int = 1
const SHARED int = 2

fn mark f ref Func, places view int, marks view int, id int, how int = {
  if id == 0 || f.values[id].ty != PTR then return
  let place, _ = locate f places id
  if place != 0 then marks[place] = if marks[place] == SHARED then SHARED else how
}

-- What can be read of each place, and which addresses leave the loads and
-- stores of this function.
fn exposures f ref Func, places view int, marks view int = {
  for id in 1..f.nv + 1 {
    let v = f.values[id]
    if v.op == CALL then {
      for k in v.a..v.a + v.b { mark f places marks f.args[k] SHARED }
      continue
    }
    if v.op == OFFSET || v.op == ELEMENT || v.op == SPAN || v.op == NEXT || v.op == BYTEADDR || v.op == WIPE then continue
    if v.op == READ then mark f places marks v.a READABLE else if v.op == MOVE then mark f places marks v.b READABLE else if v.op == UPDATE then mark f places marks v.b SHARED else {
      mark f places marks v.a SHARED
      mark f places marks v.b SHARED
      if v.op != PHI then mark f places marks v.c SHARED
    }
  }
  for i in 1..f.nb + 1 { mark f places marks f.blocks[i].ctrl SHARED }
}

fn bytes_of ty int -> int = if ty == PTR then 8 else input.width ty / 8

const STEPS int = 64

-- The value that a load from the frame finds there, from the stores that
-- lead up to it. Negative one is a zero. Zero means that none says.
fn recall f ref Func, s ref State, v Value -> int = {
  if v.b != 0 then return 0
  var place, offset = locate f s.places v.a
  if place == 0 || offset < 0 then return 0
  offset = offset + v.imm
  let size = bytes_of v.ty
  var id = v.c
  for _ in 0..STEPS {
    let m = f.values[id]
    if m.op == MEMRESULT then {
      let call = f.values[m.a]
      if s.marks[place] == SHARED then return 0
      id = call.d
      continue
    }
    if m.op == CALL || m.op == BARRIER || atomic m.op then {
      if s.marks[place] == SHARED then return 0
      id = m.d
      continue
    }
    if m.op != UPDATE && m.op != MOVE && m.op != WIPE then return 0
    let to, at_start = locate f s.places m.a
    if to == 0 && s.marks[place] == SHARED then return 0
    if to != place then {
      id = m.d
      continue
    }
    if at_start < 0 || m.op == UPDATE && m.c != 0 then return 0
    let start = if m.op == UPDATE then at_start + m.imm else at_start
    let n = if m.op == UPDATE then bytes_of f.values[m.b].ty else m.imm
    if offset + size <= start || offset >= start + n then {
      id = m.d
      continue
    }
    if offset < start || offset + size > start + n then return 0
    if m.op == UPDATE then return if offset == start && f.values[m.b].ty == v.ty then m.b else 0
    if m.op == WIPE then return if input.integer v.ty || v.ty == BOOL then -1 else 0
    let source, source_start = locate f s.places m.b
    if source == 0 || source_start < 0 then return 0
    offset = offset - start + source_start
    place = source
    id = m.d
  }
  0
}

fn atomic op int -> bool = op >= ALOAD && op <= ACAS

-- Drop what is written to places that nothing reads. The memory before a
-- store can have a higher ID than the store, and be a dropped one too.
fn unread f ref Func, places view int, marks view int, alias view int -> bool = {
  var changed = false
  alias[0] = 0
  for id in 1..f.nv + 1 {
    alias[id] = id
    let v = f.values[id]
    if v.op != UPDATE && v.op != MOVE && v.op != WIPE then continue
    let place, _ = locate f places v.a
    if place == 0 || marks[place] != 0 then continue
    alias[id] = v.d
    changed = true
  }
  for id in 1..f.nv + 1 { while alias[id] != alias[alias[id]] { alias[id] = alias[alias[id]] } }
  if changed then compact f alias
  changed
}

-- Whether the block holds nothing but a condition that one entry knows.
fn asks f ref Func, b Block -> bool = {
  if b.term != BRANCH || b.q == 0 || b.end != b.first + 1 || b.ctrl != b.first then return false
  let v = f.values[b.first]
  v.op == PHI && (f.values[v.a].op == CONST || f.values[v.b].op == CONST)
}

-- A block that only asks which way it was entered. An entry that knows
-- the answer goes straight on, through a block that keeps the edge.
-- The tables hold no new block, so an edge from one waits for the next
-- call. Nothing else uses next here, so it counts the uses of each value.
fn thread f ref Func, s ref State -> bool = {
  var changed = false
  let uses = s.next
  for id in 1..f.nv + 1 {
    let v = f.values[id]
    if v.op == CALL then {
      for k in v.a..v.a + v.b { uses[f.args[k]] = uses[f.args[k]] + 1 }
      continue
    }
    uses[v.a] = uses[v.a] + 1
    uses[v.b] = uses[v.b] + 1
    if v.op != PHI then uses[v.c] = uses[v.c] + 1
  }
  for id in 1..f.nb + 1 {
    uses[f.blocks[id].ctrl] = uses[f.blocks[id].ctrl] + 1
    uses[f.lengths[id]] = uses[f.lengths[id]] + 1
  }
  let known = f.nb
  for id in 2..known + 1 {
    let b = f.blocks[id]
    if !asks f b || b.p > known || b.q > known || f.nb == BLOCKS then continue
    let test = f.values[b.first]
    if uses[b.first] != 1 || above s id b.q || above s id b.p || b.yes == b.no then continue
    let left = f.values[test.a].op == CONST
    let from_block = if left then b.p else b.q
    let to = if f.values[if left then test.a else test.b].imm != 0 then b.yes else b.no
    if f.blocks[from_block].yes == f.blocks[from_block].no then continue
    let n = f.nb + 1
    f.nb = n
    f.blocks[n] = Block { term = JUMP, yes = to, p = from_block, q = id, first = f.nv + 1, end = f.nv + 1, mem = b.mem, site = b.site }
    f.reasons[n] = 0
    f.origins[n] = 0
    f.lengths[n] = 0
    let entering = ref f.blocks[from_block]
    if entering.yes == id then entering.yes = n else entering.no = n
    let asking = ref f.blocks[id]
    if asking.yes == to then asking.yes = n else asking.no = n
    asking.p = if left then b.q else b.p
    asking.q = 0
    let phi = ref f.values[b.first]
    phi.a = if left then test.b else test.a
    phi.b = 0
    phi.c = asking.p
    phi.d = 0
    let target = ref f.blocks[to]
    if target.p == id then target.p = n else target.q = n
    for k in target.first..target.end {
      let v = ref f.values[k]
      if v.op != PHI then break
      if v.c == id then v.c = n else if v.d == id then v.d = n
    }
    changed = true
  }
  changed
}

-- Branch past an empty block, other than the one ahead of a loop.
fn shorten f ref Func = {
  for id in 2..f.nb + 1 {
    let b = f.blocks[id]
    if b.term != JUMP || b.first != b.end || b.q != 0 || b.yes == id || b.p == 0 then continue
    let target = ref f.blocks[b.yes]
    if target.p == b.p || target.q == b.p || target.term == 0 then continue
    if target.q != 0 && (f.blocks[b.p].term != JUMP && loops_to f b.yes id) then continue
    let from_block = ref f.blocks[b.p]
    if from_block.yes == id then from_block.yes = b.yes else from_block.no = b.yes
    if target.p == id then target.p = b.p else target.q = b.p
    for k in target.first..target.end {
      let v = ref f.values[k]
      if v.op != PHI then break
      if v.c == id then v.c = b.p else if v.d == id then v.d = b.p
    }
    f.blocks[id] = Block { }
  }
  reachable f
}

-- Whether the other way into this block is the end of a loop.
fn loops_to f ref Func, head int, entry int -> bool = f.blocks[head].p == entry && f.blocks[head].q >= head

-- Returns whether another round can find more.
fn round f ref Func, places view int -> bool = {
  var words = buffer int
  let size = tables f
  let end = size + places.len + 1
  zeros words (end + CHANGE * LESSONS * (f.nb + 1))
  let marks = words[size..end]
  exposures f places marks
  var s = setup f words[0..size] places marks words[end..words.len]
  tree f s
  positive f s
  walk f s
  compact f s.alias
  var changed = false
  for i in 1..f.nb + 1 {
    if s.turn[i] == 0 then continue
    let b = ref f.blocks[i]
    if s.turn[i] == FALSE then b.yes = b.no
    b.term = JUMP
    b.no = 0
    b.ctrl = 0
    changed = true
  }
  if changed then reachable f
  while merge f { reachable f }
  sweep f
  while retrace f words[0..tables f] { changed = true }
  for i in 0..marks.len { marks[i] = 0 }
  exposures f places marks
  if unread f places marks s.alias then {
    sweep f
    changed = true
  }
  changed
}

fn retrace f ref Func, words view int -> bool = {
  var found = false
  for id in 2..f.nb + 1 { if asks f f.blocks[id] then found = true }
  if !found then return false
  for i in 0..words.len { words[i] = 0 }
  var s = setup f words words[0..0] words[0..0] words[0..0]
  tree f s
  if !thread f s then return false
  simplify f
  while merge f { reachable f }
  sweep f
  true
}

-- Give an access the base with its offset or index, so that no value holds
-- the sum. The address is made again in each access that shares it.
fn addresses f ref Func = {
  for id in 1..f.nv + 1 {
    let v = ref f.values[id]
    if v.op == MOVE || v.op == WIPE then {
      let to = f.values[v.a]
      if to.op == OFFSET && to.imm < 32768 then {
        v.a = to.a
        v.imm = v.imm + 256 * to.imm
      }
      let source = f.values[v.b]
      if source.op == OFFSET && source.imm < 32768 then {
        v.b = source.a
        v.imm = v.imm + 8388608 * source.imm
      }
      continue
    }
    if v.op != READ && v.op != UPDATE then continue
    let ty = if v.op == READ then v.ty else f.values[v.b].ty
    let size = bytes_of ty
    let base = f.values[v.a]
    if base.op == OFFSET then {
      if base.imm % size != 0 || base.imm / size > 4095 then continue
      v.a = base.a
      v.imm = base.imm
    } else if base.op == BYTEADDR || base.op == ELEMENT && (base.imm == size || base.imm == 1) then {
      v.a = base.a
      if v.op == READ then v.b = base.b else v.c = base.b
      v.imm = if base.op == BYTEADDR then 1 else base.imm
    }
  }
}

-- What a loop holds still, and the order of the blocks. inner is the
-- header of the innermost loop around a block, depth how many there are
-- and outer the loop around the loop of a header. home is the block that
-- a value ends up in.
type Shape = rec
  inner view int,
  outer view int,
  depth view int,
  number view int,
  lineup view int,
  home view int

-- Enter the loops from the outside in, so that the last to claim a block
-- is the innermost.
fn loops f ref Func, s ref State, shape ref Shape = {
  for i in 1..f.nb + 1 { s.turn[i] = 0 }
  for at_block in 1..f.nb + 1 {
    let head = s.order[at_block]
    let latch = f.blocks[head].q
    if latch == 0 || !above s head latch then continue
    shape.outer[head] = shape.inner[head]
    s.turn[head] = head
    s.stack[0] = head
    var n = 1
    if latch != head then {
      s.turn[latch] = head
      s.stack[1] = latch
      n = 2
    }
    var i = 0
    while i < n {
      let id = s.stack[i]
      i = i + 1
      shape.inner[id] = head
      shape.depth[id] = shape.depth[id] + 1
      if id == head then continue
      let b = f.blocks[id]
      for side in 0..2 {
        let from_block = if side == 0 then b.p else b.q
        if from_block == 0 || s.turn[from_block] == head then continue
        s.turn[from_block] = head
        s.stack[n] = from_block
        n = n + 1
      }
    }
  }
}

-- Nothing of these can fault, so they may run in a loop that never turns.
-- A constant or an address is made where it is used. Loads of a fixed
-- place stay in step with the memory of the loop.
fn movable f ref Func, v Value, memory int -> bool = {
  if v.op == READ then {
    var id = v.a
    while f.values[id].op == OFFSET { id = f.values[id].a }
    let base = f.values[id].op
    return v.b == 0 && v.c == memory && (base == FRAME || base == GLOBAL || base == DATA)
  }
  if cheap v.op || v.op == READ || v.op == LOAD || v.op >= EQ && v.op <= INBOUNDS || v.op == FITS || v.op == ALIGNED then return false
  if v.op == DIV || v.op == REM || v.op == OFFSET then return false
  pure v.op
}

fn still f ref Func, s ref State, shape ref Shape, id int, before int -> bool = id == 0 || cheap f.values[id].op || above s shape.home[id] before

-- A constant or an address goes along with the value that uses it.
fn bring f ref Func, s ref State, shape ref Shape, id int, before int = {
  if id != 0 && !above s shape.home[id] before then shape.home[id] = before
}

fn hoist f ref Func, s ref State, shape ref Shape = {
  for i in 1..f.nb + 1 {
    let id = s.order[i]
    for k in f.blocks[id].first..f.blocks[id].end {
      let v = f.values[k]
      shape.home[k] = id
      var head = shape.inner[id]
      while head != 0 {
        let before = f.blocks[head].p
        let memory = f.blocks[before].mem
        if f.blocks[before].term != JUMP || !movable f v memory || k + 1 < f.blocks[id].end && f.values[k + 1].op == OVERFLOW then break
        if !still f s shape v.a before || !still f s shape v.b before || v.op == ELEMENTS && !still f s shape v.c before then break
        shape.home[k] = before
        bring f s shape v.a before
        bring f s shape v.b before
        if v.op == ELEMENTS then bring f s shape v.c before
        head = shape.outer[head]
      }
    }
  }
}

-- Lay a loop out in one piece ahead of what follows it, and failures at
-- the end. The block visited last comes directly after its predecessor.
fn lineup f ref Func, s ref State, shape ref Shape = {
  for i in 1..f.nb + 1 { s.turn[i] = 0 }
  s.stack[0] = 1
  s.turn[1] = 1
  var depth = 1
  var n = 0
  while depth > 0 {
    let id = s.stack[depth - 1]
    let b = f.blocks[id]
    var first = b.no
    var second = b.yes
    if first != 0 && second != 0 then {
      let failing = f.blocks[second].term == TRAP && f.blocks[first].term != TRAP
      if failing || f.blocks[first].term != TRAP && shape.depth[first] > shape.depth[second] then {
        first = b.yes
        second = b.no
      }
    }
    let next = if first != 0 && s.turn[first] == 0 then first else if second != 0 && s.turn[second] == 0 then second else 0
    if next != 0 then {
      s.turn[next] = 1
      s.stack[depth] = next
      depth = depth + 1
    } else {
      s.post[n] = id
      n = n + 1
      depth = depth - 1
    }
  }
  for i in 0..n {
    let id = s.post[n - 1 - i]
    shape.lineup[i + 1] = id
    shape.number[id] = i + 1
  }
}

fn exchange f ref Func, a int, b int = {
  let block = f.blocks[a]
  let reason = f.reasons[a]
  let origin = f.origins[a]
  let length = f.lengths[a]
  f.blocks[a] = f.blocks[b]
  f.reasons[a] = f.reasons[b]
  f.origins[a] = f.origins[b]
  f.lengths[a] = f.lengths[b]
  f.blocks[b] = block
  f.reasons[b] = reason
  f.origins[b] = origin
  f.lengths[b] = length
}

fn place f ref Func, count int, id int, block int = {
  var v = f.values[id]
  v.block = block
  let at_value = f.nv + count
  if at_value < f.values.len then f.values[at_value] = v else push f.values v
}

-- Move values to their homes and renumber the blocks. What a block gets
-- from its loops comes after its own values, in the order of the walk, so
-- an operand still comes first.
-- next chains the values that each block gets, in the order of the walk.
-- The values in their new order wait past the old ones. Each block changes
-- places with the one it comes before, so an earlier change can have moved
-- the next one.
fn arrange f ref Func = {
  var words = buffer int
  let size = tables f
  let n = f.nb + 1
  zeros words (size + 5 * n + f.nv + 1)
  var s = setup f words[0..size] words[0..0] words[0..0] words[0..0]
  tree f s
  let more = words[size..words.len]
  var shape = Shape { inner = more[0..n], outer = more[n..2 * n], depth = more[2 * n..3 * n], number = more[3 * n..4 * n], lineup = more[4 * n..5 * n], home = more[5 * n..more.len] }
  loops f s shape
  hoist f s shape
  lineup f s shape
  for i in 1..n {
    let id = s.order[i]
    for k in f.blocks[id].first..f.blocks[id].end {
      let to = shape.home[k]
      if to == id then continue
      if s.mark[to] == 0 || s.owner[to] >= 0 then {
        s.owner[to] = -k
        s.mark[to] = k
      } else {
        s.next[s.mark[to]] = k
        s.mark[to] = k
      }
    }
  }
  var count = 0
  for i in 1..n {
    let id = shape.lineup[i]
    var now = id
    while now < i { now = shape.lineup[now] }
    exchange f i now
    var b = f.blocks[i]
    let first = count + 1
    for k in b.first..b.end {
      if shape.home[k] != id then continue
      count = count + 1
      s.same[k] = count
      place f count k i
    }
    var k = if s.owner[id] < 0 then -s.owner[id] else 0
    while k != 0 {
      count = count + 1
      s.same[k] = count
      place f count k i
      k = s.next[k]
    }
    b.first = first
    b.end = count + 1
    b.p = shape.number[b.p]
    b.q = shape.number[b.q]
    b.yes = shape.number[b.yes]
    b.no = shape.number[b.no]
    f.blocks[i] = b
  }
  for id in 1..f.nv + 1 {
    f.values[id] = f.values[f.nv + id]
    let v = ref f.values[id]
    if v.op != CALL then {
      v.a = s.same[v.a]
      v.b = s.same[v.b]
      v.c = if v.op == PHI then shape.number[v.c] else s.same[v.c]
    }
    v.d = if v.op == PHI then shape.number[v.d] else s.same[v.d]
  }
  for i in 1..n {
    let b = ref f.blocks[i]
    b.ctrl = s.same[b.ctrl]
    b.mem = s.same[b.mem]
    f.lengths[i] = s.same[f.lengths[i]]
  }
  for i in 0..f.na { f.args[i] = s.same[f.args[i]] }
}

-- A copy or a clear of a few bytes takes fewer instructions than its call
-- would run.
fn brief f ref Func = {
  for id in 1..f.nv + 1 {
    let v = ref f.values[id]
    if v.op != CALL || v.b != 3 || v.c != f.move && v.c != f.clear then continue
    let size = f.values[f.args[v.a + 2]]
    let from_id = f.args[v.a + 1]
    if size.op != CONST || size.imm < 1 || size.imm > 64 then continue
    if v.c == f.clear then {
      if f.values[from_id].op != CONST || f.values[from_id].imm != 0 then continue
      v.op = WIPE
      v.b = 0
    } else {
      v.op = MOVE
      v.b = from_id
    }
    v.a = f.args[v.a]
    v.c = 0
    v.imm = size.imm
  }
}

fn run f ref Func -> str = {
  brief f
  var places = buffer int
  map_places f places
  for _ in 0..ROUNDS { if !round f places[0..places.len] then break }
  for _ in 0..unroll.NESTED {
    let had = f.storage / 8
    if !unroll.short_loops f then break
    more_places f places had
    for _ in 0..ROUNDS { if !round f places[0..places.len] then break }
  }
  shorten f
  arrange f
  addresses f
  sweep f
  f.proven = true
  verify f
}
