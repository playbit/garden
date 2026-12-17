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
const I32 int = 6
const PAIR int = 7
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
const CALL int = 26
const INTEXT int = 27
const FIELD int = 28
const WRITE int = 29
const EXIT int = 30

-- The caller supplies the permitted signatures and import bindings.
-- A pair contains two integers and occupies two argument slots.
type Signature = rec
  result int,
  n int,
  params arr 16 int,
  imported bool

type Program = rec
  count int,
  functions arr 7 Signature,
  output int,
  quit int

fn runtime -> Program = {
  var p = Program { count = 3 }
  for id in 1..4 {
    let sig = ref p.functions[id]
    sig.result = if id == 1 then INT else UNIT
    sig.n = 2
    sig.params[0] = if id == 1 then STR else VIEW
    sig.params[1] = if id == 3 then BYTE else STR
  }
  p
}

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

fn operation s ref Check, x Op, p ref Program -> bool = {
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
    return ty == p.functions[s.entry].result && (ty == UNIT || pop s ty)
  } else if op == FIELD then {
    if ty != INT || x.id < 1 || x.id > 2 || !pop s PAIR then return false
  } else if op == INTEXT then {
    if ty != INT || x.imm != I32 && x.imm != BYTE || !pop s x.imm then return false
  } else if op == WRITE then {
    return ty == UNIT && x.id >= 1 && x.id <= 8 && p.output > 0
  } else if op == EXIT then {
    return ty == UNIT && p.quit > 0 && pop s INT
  } else if op == CALL then {
    if x.id < 1 || x.id > p.count then return false
    let sig = ref p.functions[x.id]
    if x.imm != sig.n || ty != sig.result then return false
    for i in 0..sig.n { if !pop s sig.params[sig.n - i - 1] then return false }
    if ty == UNIT then return true
  } else if op == DROP then return ty == UNIT && pop s UNIT else return false
  s.stack[s.height] = ty
  s.height = s.height + 1
  true
}

fn check data str -> str = {
  var p = runtime ()
  validate data p
}

fn validate data str, p ref Program -> str = {
  if p.count < 1 || p.count >= p.functions.len then return "bad signature count"
  for i in 1..p.count + 1 {
    let sig = ref p.functions[i]
    if sig.n < 0 || sig.n > sig.params.len then return "bad parameter count"
  }
  let app = p.output != 0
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
    if local && (id < 1 || id > LOCALS) || !local && op != FN && op != CALL && op != FIELD && op != WRITE && id != 0 then return "bad local id"
    if !app && (x.ty > VIEW || op > DROP) then return "bad checked operation"
    if app && (x.ty > PAIR || x.ty == VIEW || x.ty == STR || x.ty == PAIR && op != LOCAL && op != PARAM) then return "unsupported app type"
    if x.site == 0 || op != LITERAL && op != WRITE && op != CALL && op != INTEXT && x.imm != 0 then return "bad operation metadata"
    if op == FN then {
      if s.entry != 0 || done >= p.count || id != done + 1 || x.ty != p.functions[id].result then return "bad entry id or result"
      s = Check { entry = id }
    } else if s.entry == 0 then return "expected function" else if s.params < p.functions[s.entry].n then {
      let want = p.functions[s.entry].params[s.params]
      if op != PARAM || id != s.params + 1 || x.ty != want then return "bad parameter"
      s.params = id
      s.locals[id] = x.ty
      s.last = id
    } else if op == ENDFN then {
      if s.height != 0 || s.depth != 0 || x.ty != UNIT then return "unbalanced function"
      s.entry = 0
      done = done + 1
    } else if p.functions[s.entry].imported then return "import with body" else if op >= IF && op <= ENDFOR then {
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
    } else if !operation s x p then return "bad checked operation"
  }
  if done == p.count && s.entry == 0 then "" else "missing function"
}
