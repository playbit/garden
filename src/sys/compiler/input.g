-- Private checked function stream from tests/compiler/export.c. The compiler
-- consumes only the checked operations, never a host pointer or emitted C.
type Target = rec
  isa int,
  base int,
  page int,
  header int,
  tag str

type Op = rec
  op int,
  ty int,
  site int,
  id int,
  imm int

const MAX int = 1024
const LOCALS int = 32
const UNIT int = 0
const INT int = 1
const BYTE int = 2
const BOOL int = 3
const STR int = 4
const VIEW int = 5
const FN int = 1
const PARAM int = 2
const ENDFN int = 3
const LITERAL int = 4
const LOCAL int = 5
const LEN int = 6
const LOAD int = 7
const STORE int = 8
const ADD int = 9
const EQ int = 11
const NE int = 12
const LT int = 13
const LE int = 14
const GT int = 15
const GE int = 16
const IF int = 17
const ELSE int = 18
const ENDIF int = 19
const FOR int = 20
const ENDFOR int = 21
const RETURN int = 22
const LET int = 23
const SET int = 24
const DROP int = 25

fn count data str -> int = int (load u32 data 4)

fn read data str, index int -> Op = {
  let i = 8 + 16 * index
  Op { int data[i], int data[i + 1], int (load u16 data (i + 2)), int (load u32 data (i + 4)), load int data (i + 8) }
}

-- Check the postfix stack at each structural boundary. Locals are numbered
-- within a function. A local declared inside one arm expires at its end.
type Scope = rec
  kind int,
  ty int,
  height int,
  last int

type Check = rec
  entry int,
  params int,
  last int,
  locals arr 33 int,
  height int,
  stack arr 1024 int,
  depth int,
  scopes arr 1025 Scope

fn pop s ref Check, ty int -> bool = {
  if s.height <= s.scopes[s.depth].height then return false
  s.height = s.height - 1
  ty == UNIT || s.stack[s.height] == ty
}

fn boundary s ref Check, op Op -> bool = {
  let top = s.scopes[s.depth]
  if op.op == IF || op.op == FOR then {
    if op.op == IF then {
      if !pop s BOOL then return false
    } else if op.ty != INT || !pop s INT || !pop s INT then return false
    s.depth = s.depth + 1
    s.scopes[s.depth] = Scope { op.op, op.ty, s.height, s.last }
    return true
  }
  if s.depth == 0 then return false
  if op.op == ENDFOR then {
    if top.kind != FOR || s.height != top.height then return false
  } else {
    if top.kind != (if op.op == ELSE then IF else ELSE) then return false
    if top.ty != UNIT && !pop s top.ty then return false
    if s.height != top.height then return false
  }
  for i in top.last + 1..s.last + 1 { s.locals[i] = UNIT }
  if op.op == ELSE then s.scopes[s.depth].kind = ELSE else {
    s.depth = s.depth - 1
    if top.kind == ELSE && top.ty != UNIT then {
      s.stack[s.height] = top.ty
      s.height = s.height + 1
    }
  }
  true
}

fn operation s ref Check, x Op -> bool = {
  let op = x.op
  let ty = x.ty
  if op == LITERAL then {
    if ty != INT && !(ty == BYTE && x.imm >= 0 && x.imm < 256) && !(ty == BOOL && (x.imm == 0 || x.imm == 1)) then return false
  } else if op == LOCAL then {
    if ty == UNIT || s.locals[x.id] != ty then return false
  } else if op == LEN || op == LOAD then {
    if op == LOAD && (!pop s INT || ty != BYTE) then return false
    if op == LEN && ty != INT then return false
    if !pop s UNIT || s.stack[s.height] != STR && s.stack[s.height] != VIEW then return false
  } else if op == STORE then {
    return ty == UNIT && pop s INT && pop s VIEW && pop s BYTE
  } else if op == ADD then {
    if ty != INT || !pop s INT || !pop s INT then return false
  } else if op >= EQ && op <= GE then {
    if ty != BOOL || !pop s UNIT then return false
    let a = s.stack[s.height]
    if a != INT && a != BYTE && !(a == BOOL && op <= NE) || !pop s a then return false
  } else if op == RETURN then {
    return if s.entry == 1 then ty == INT && pop s INT else ty == UNIT
  } else if op == DROP then return ty == UNIT && pop s UNIT else return false
  s.stack[s.height] = ty
  s.height = s.height + 1
  true
}

fn check data str -> str = {
  if data.len < 8 || load u32 data 0 != 0x3147304e then return "bad checked input header"
  let n = count data
  if n > MAX || data.len != 8 + 16 * n then return "bad checked input length"
  var s = Check { }
  var done = 0
  for i in 0..n {
    let x = read data i
    let op = x.op
    let id = x.id
    let local = op == LOCAL || op == FOR || op == PARAM || op == LET || op == SET
    if local && (id < 1 || id > LOCALS) || !local && op != FN && id != 0 then return "bad local id"
    if x.ty > VIEW || x.site == 0 || op != LITERAL && x.imm != 0 then return "bad operation metadata"
    if op == FN then {
      if s.entry != 0 || done >= 3 || id != done + 1 || x.ty != (if id == 1 then INT else UNIT) then return "bad entry id or result"
      s = Check { entry = id }
    } else if s.entry == 0 then return "expected function" else if s.params < 2 then {
      let want = if s.params == 0 then if s.entry == 1 then STR else VIEW else if s.entry == 3 then BYTE else STR
      if op != PARAM || id != s.params + 1 || x.ty != want then return "bad parameter"
      s.params = id
      s.locals[id] = x.ty
      s.last = id
    } else if op == ENDFN then {
      if s.height != 0 || s.depth != 0 || x.ty != UNIT then return "unbalanced function"
      s.entry = 0
      done = done + 1
    } else if op >= IF && op <= ENDFOR then {
      if op != IF && op != FOR && x.ty != UNIT then return "bad end type"
      if !boundary s x then return "bad control structure"
      if op == FOR then {
        if id <= s.last then return "bad induction id"
        s.locals[id] = INT
        s.last = id
      }
    } else if op == LET || op == SET then {
      if op == LET then {
        if id <= s.last then return "bad binding id"
        s.last = id
        s.locals[id] = x.ty
      }
      if x.ty == UNIT || s.locals[id] != x.ty || !pop s x.ty then return "bad binding"
    } else if !operation s x then return "bad checked operation"
  }
  if done == 3 && s.entry == 0 then "" else "missing runtime entry"
}
