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

-- sys.home.drawings, the longest stream of the program suite, has 327,332.
const MAX int = 6 * 65536

-- Garden's own root has all of Home, about 4,100 functions. Each one that
-- there can be takes 8 bytes of the compiler's frames.
const FUNCTIONS int = 5120

const PARAMETERS int = 16
const LOCALS int = 1024
const BINDINGS int = LOCALS + 1
const UNIT int = 0
const INT int = 1
const BYTE int = 2
const BOOL int = 3
const STR int = 4
const VIEW int = 5
const I32 int = 6
const PAIR int = 7
const I8 int = 8
const I16 int = 9
const U16 int = 10
const U32 int = 11
const U64 int = 12
const F32 int = 13
const F64 int = 14
const CAP int = 15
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
const SUB int = 31
const MUL int = 32
const DIV int = 33
const REM int = 34
const STRING int = 35
const CHUNK int = 36
const BUILTIN int = 37
const NAME int = 38
const BITAND int = 39
const BITOR int = 40
const BITXOR int = 41
const SHL int = 42
const SHR int = 43
const NOT int = 44
const NEG int = 45
const LOOP int = 46
const TEST int = 47
const ENDLOOP int = 48
const BREAK int = 49
const CONTINUE int = 50
const TYPE int = 51
const PART int = 52
const INIT_FIELD int = 53
const MAKE int = 54
const ZERO int = 55
const SET_FIELD int = 56
const SLICE int = 57
const COPY int = 59
const EXTEND int = 60
const TRIM int = 61
const STACKS int = 64
const ADDR int = 62
const DEREF int = 63
const STORE_REF int = 64
const FIELD_ADDR int = 65
const INDEX_ADDR int = 66
const NULL int = 67
const PRESENT int = 68
const LINK_LOAD int = 69
const LINK_STORE int = 70
const GLOBAL int = 71
const GET_GLOBAL int = 72
const SET_GLOBAL int = 73
const INIT_GLOBAL int = 74
const GLOBAL_ADDR int = 75
const COMMIT int = 76
const BEGIN_MAKE int = 77
const END_MAKE int = 78
const BEGIN_PUSH int = 79
const END_PUSH int = 80
const TUPLE_COPY int = 102
const STACK_IDLE int = 103
const MESSAGE_SCHEMA int = 81
const VARIANT_TAG int = 82
const OUT int = 1
const PANIC int = 2
const ASSERT int = 3
const HZ int = 4
const TICKS int = 5
const CLOCK int = 6
const NOP int = 7
const PUSH int = 8
const FLUSH int = 9
const PRINT int = 10
const APPEND int = 11
const ENDPRINT int = 12
const PUSHWRITE int = 13
const TRY int = 14
const WAIT_UNTIL int = 15
const WALLTIME int = 16
const RANDOM int = 17
const ERASE int = 18
const BLIT int = 19
const SHA int = 20
const AES int = 21
const GHASH int = 22
const READ_BYTES int = 23
const WRITE_BYTES int = 24
const ATOMIC_LOAD int = 25
const ATOMIC_STORE int = 26
const ATOMIC_ADD int = 27
const ATOMIC_SWAP int = 28
const ATOMIC_CAS int = 29
const FENCE int = 30
const MEM_CREATE int = 31
const MEM_SIZE int = 32
const MEM_READ int = 33
const MEM_WRITE int = 34
const MEM_MAP int = 35
const MAP_TYPED int = 36
const MAP_SLICE int = 37
const CAP_CLONE int = 38
const CAP_DROP int = 39
const TRY_CREATE int = 40
const TRY_MAP int = 41
const ENCODE int = 48
const DECODE int = 49
const ASSETS int = 86
const PROGRAM int = 87
const SPACES int = 88
const SPAWN int = 95
const SPAWN_CELL int = 96
const CHILD_NAMED int = 0x1000000000
const ROOT_START int = 97
const SPAWN_PROG int = 98
const SPAWN_PREPARED int = 104
const INLINE int = 99
const LEAVE int = 100
const ENDINLINE int = 101
const WAIT_CELL int = 71
const WIRE_CHANNEL int = 74
const SEND_RECORD int = 90
const RECV_RECORD int = 91
const SPLIT_MAILBOX int = 92
const RECV_FLAT int = 93
const FIXED_CHANNEL int = 110
const ARRAY_CHANNEL int = 111
const PACKED_CHANNEL int = 112
const RECV_PACKED int = 113
const SEND_SIZED int = 114
const RECV_SIZED int = 115
const SIZED_CHANNEL int = 116
const RECV_TYPED int = 94
const SEND_PACKED int = 95
const SEND_BYTES int = 96
const RECV_BYTES int = 97
const SEND_RAW int = 98
const LEND int = 99
const WAIT_LOAN int = 100
const SELECT_RECORD int = 101
const SELECT_CELL int = 117
const SELECT_END int = 118
const SELECT_CAP int = 119
const SELECT_SIZED int = 120
const POST_RECORD int = 121
const SELECT_ARRAY int = 122
const SEND_ARRAY int = 147
const RECV_ARRAY int = 148

-- CHECK_LINKS preserves a fixed payload and consumes its schema.
-- The destination is select (-1), send (0), store (1), or a child ID
-- with the record's two-bit endpoint roles above the low 16 bits.
const CHECK_LINKS int = 102

const RECORD_MOUNT int = 125
const RECORD_STAGE int = 126
const RECORD_EDIT int = 127
const RECORD_EDIT_READ int = 128
const RECORD_ADOPT int = 129
const RECORD_WRITE int = 130
const RECORD_READ int = 131
const RECORD_HASH int = 132
const RECORD_HASH_STEP int = 133
const RECORD_FINISH int = 134
const RECORD_PUBLISH int = 135
const RECORD_RETRY int = 136
const RECORD_DROP int = 137
const RECORD_GRANT int = 138
const RECORD_MAP int = 139
const MAIL_OFFER int = 140
const DISPLAY_INFO int = 141
const DISPLAY_MAP int = 142
const DISPLAY_PRESENT int = 143
const DISPLAY_FRAMES int = 144
const INPUT_EVENTS int = 145
const INPUT_CARET int = 146
const REPLICA_LIMITS int = 150
const REPLICA_RETIRE int = 151
const REPLICA_OPEN int = 152
const REPLICA_FLUSH int = 153
const REPLICA_READ int = 154
const REPLICA_WRITE int = 155
const REPLICA_PUBLISH int = 156
const REPLICA_USAGE int = 157
const REPLICA_ROOT int = 158
const MAIL_VALID int = 160
const RECV_PACKET int = 161
const MAIL_PREFETCH int = 162
const MAIL_SUBMIT int = 163
const MAIL_MANY int = 164
const MAIL_SHARE int = 165
const INPUT_WRITE int = 166
const INSTANCE_INSPECT int = 167
const INSTANCE_IDENTITY int = 168
const INSTANCE_STOP int = 169
const INSTANCE_SPACES int = 170
const INSTANCE_OPEN_BOOT int = 171
const INSTANCE_START int = 172
const OBJ_NEW int = 173
const OBJ_OPEN int = 174
const OBJ_MOVE int = 175
const OBJ_REF int = 176
const KVTS_RESET int = 177
const KVTS_INSERT int = 178
const KVTS_BEGIN int = 179
const KVTS_NEXT int = 180
const KVTS_SELECTED int = 181
const KVTS_PULL int = 182
const KVTS_SNAPSHOT int = 183
const KVTS_FEED int = 184
const KVTS_CANCEL int = 192
const REPLICA_ADAPT int = 193
const REPLICA_IDENTIFY int = 194
const REPLICA_RESTRICT int = 195
const REPLICA_SELECTED int = 196
const REPLICA_UNWATCH int = 197
const INSTANCE_CHANGES int = 198
const SPACE_READ int = 199
const SPACE_WRITE int = 200
const CACHE_READ int = 201
const CACHE_ASSETS int = 202
const INSTANCE_START_PROGRAM int = 203
const BUILTINS int = 204
const CLIPBOARD_OPEN int = 190
const YIELD_TASK int = 64
const WAIT_TASK int = 65
const CHANNEL_PAIR int = 66
const SEND_WORD int = 67
const RECV_WORD int = 68
const TRY_SEND int = 69
const TRY_RECV int = 70
const REGISTER_BLOBS int = 72
const GET_BLOB int = 73
const SELECT_START int = 80
const SELECT_RECV int = 81
const SELECT_SEND int = 82
const SELECT_UNTIL int = 83
const SELECT_WAIT int = 84
const SELECT_SENT int = 85
const SELECT_RECEIVED int = 86
const SELECT_TYPED int = 87

fn signed t int -> bool = t == INT || t == I32 || t == I16 || t == I8
fn unsigned t int -> bool = t == BYTE || t >= U16 && t <= U64
fn integer t int -> bool = signed t || unsigned t
fn floating t int -> bool = t == F32 || t == F64
fn numeric t int -> bool = integer t || floating t
fn scalar t int -> bool = numeric t || t == BOOL

-- RECV_PACKET has its own result storage and schema argument.
fn mailbox_call id int -> bool = id == MAIL_VALID || id >= MAIL_PREFETCH && id <= MAIL_SHARE

fn wordvalue t int -> bool = scalar t || t == CAP
fn width t int -> int = if t == CAP || t == INT || t == U64 || t == F64 then 64 else if t == I32 || t == U32 || t == F32 then 32 else if t == I16 || t == U16 then 16 else 8

-- Imm is the bit pattern for a u64. Narrow integers are canonical.
fn fits t int, x int -> bool = {
  if t == CAP then return x == 0
  if t == BOOL then return x == 0 || x == 1
  if floating t then return t == F64 || x >= 0 && x <= 0xffffffff
  if !integer t then return false
  if width t == 64 then return true
  let bits = width t - (if signed t then 1 else 0)
  let limit = int (u64 1 << u64 bits)
  x < limit && x >= (if signed t then -limit else 0)
}

-- The caller supplies the permitted signatures and import bindings.
-- A pair contains two integers and occupies two argument slots.
type Signature = rec
  scrub bool,
  stacks int,
  task_name int,
  arg_type int,
  arg_shape int,
  arg_roles int,
  arg_len int,
  destinations arr 8 int,
  start int,
  result int,
  n int,
  params arr PARAMETERS int,
  child int,
  reads u32,
  imported bool

type Global = rec
  ty int,
  offset int,
  ready int,
  name int,
  length int,
  schema int,
  schema_len int,
  space int,
  slot int

type Program = rec
  scrub_call int,
  catalog int,
  spaces int,
  space_len int,
  assets int,
  globals arr 1025 Global,
  ng int,
  objects int,
  last_root int,
  last_bound int,
  snapshot int,
  release_snapshot int,
  bss int,
  count int,
  general bool,
  table layout.Table,
  move int,
  clear int,
  stack int,
  stackcopy int,
  claim int,
  tuple_part int,
  idle int,
  desc int,
  place int,
  assign int,
  reset int,
  unpack int,
  keep int,
  borrow int,
  range int,
  split int,
  trim int,
  rootread int,
  commit int,
  start int,
  ready int,
  argument int,
  direction int,
  forkcell int,
  is_root int,
  spawnprog int,
  newtask int,
  taskarg int,
  taskpart int,
  taskrecord int,
  taskholder int,
  awaitparts int,
  tasks bool,
  task_bytes int,
  records bool,
  builtin arr BUILTINS int,
  children bool,
  printers arr 15 int,
  output int,
  quit int,
  functions buffer Signature

fn runtime -> Program = {
  var p = Program { count = 3 }
  for _ in 0..4 { push p.functions Signature { } }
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

-- N0G2 stores four little-endian 16-bit fields and one 64-bit immediate.
-- Type IDs occupy the low 16 bits of combined type/destination operands.
const TYPE_RADIX int = 65536

-- Ten optional fields, at most eight present in one message.
const MESSAGE_FIELDS int = 10

fn read data str, index int -> Op = {
  let i = 8 + 16 * index
  Op { int (load u16 data i), int (load u16 data (i + 6)), int (load u16 data (i + 2)), int (load u16 data (i + 4)), load int data (i + 8) }
}

-- Check the postfix stack at each structural boundary. Locals are numbered
-- within a function. A local declared inside one arm expires at its end.
type Scope = rec
  kind int,
  ty int,
  height int,
  last int,
  stopped bool,
  leftstopped bool,
  endless bool

type Check = rec
  entry int,
  started bool,
  params int,
  last int,
  locals arr BINDINGS int,
  height int,
  stack arr 257 int,
  depth int,
  offers int,
  level int,
  selected bool,
  printing bool,
  remaining int,
  scopes arr 66 Scope

fn pop s ref Check, ty int -> bool = {
  if s.height <= s.scopes[s.depth].height then return false
  s.height = s.height - 1
  s.stack[s.height] < TYPE_RADIX && (ty == UNIT || s.stack[s.height] == ty)
}

-- A typed scope can end with an unreachable value after an endless
-- loop. Check its type if present and require a value on live paths.
-- A typed join keeps its declared stack effect even if both arms
-- exit. A following LET or DROP still consumes the result.
fn boundary s ref Check, op Op -> bool = {
  let top = s.scopes[s.depth]
  if op.op == LOOP || op.op == INLINE then {
    s.depth = s.depth + 1
    s.scopes[s.depth] = Scope { kind = op.op, ty = op.ty, height = s.height, last = s.last, endless = op.op == LOOP }
    return true
  }
  if op.op == TEST then {
    if top.kind != LOOP || !pop s BOOL || s.height != top.height then return false
    s.scopes[s.depth].kind = TEST
    return true
  }
  if op.op == IF || op.op == FOR then {
    if op.op == IF then {
      if !pop s BOOL then return false
    } else if op.ty != INT || !pop s INT || !pop s INT then return false
    s.depth = s.depth + 1
    s.scopes[s.depth] = Scope { kind = op.op, ty = op.ty, height = s.height, last = s.last }
    return true
  }
  if s.depth == 0 then return false
  if op.op == ENDINLINE then {
    if top.kind != INLINE then return false
    if top.ty != UNIT && (!top.stopped || s.height > top.height) && !pop s top.ty then return false
    if s.height != top.height then return false
  } else if op.op == ENDLOOP then {
    if top.kind != TEST || s.height != top.height then return false
  } else if op.op == ENDFOR then {
    if top.kind != FOR || s.height != top.height then return false
  } else {
    if top.kind != (if op.op == ELSE then IF else ELSE) then return false
    if top.ty != UNIT && (!top.stopped || s.height > top.height) && !pop s top.ty then return false
    if s.height != top.height then return false
  }
  for i in top.last + 1..s.last + 1 { s.locals[i] = UNIT }
  if op.op == ELSE then {
    s.scopes[s.depth].kind = ELSE
    s.scopes[s.depth].leftstopped = top.stopped
    s.scopes[s.depth].stopped = false
  } else {
    s.depth = s.depth - 1
    if top.endless || top.kind == ELSE && top.leftstopped && top.stopped then {
      s.scopes[s.depth].stopped = true
    }
    if (top.kind == ELSE || top.kind == INLINE) && top.ty != UNIT then {
      s.stack[s.height] = top.ty
      s.height = s.height + 1
    }
  }
  true
}

-- The print operands are evaluated left to right before any output.
-- Consume them in that same order and reject interleaved operations.
fn builtin s ref Check, x Op, p ref Program -> bool = {
  let id = x.id
  if id == CLIPBOARD_OPEN then {
    if !layout.valid p.table x.ty || !layout.valid p.table x.imm || !reference p.table x.imm CAP then return false
    let result = p.table.types[x.ty]
    if result.kind != layout.RECORD || result.size != 32 || result.count != 2 || !pop s x.imm then return false
    for i in 0..2 {
      let child = p.table.types[p.table.fields[result.first + i].ty]
      if child.size != 16 || child.kind != layout.RECORD || child.count != 2 || p.table.fields[child.first].ty != BOOL || p.table.fields[child.first + 1].ty != CAP then return false
    }
    p.builtin[id] = -1
    s.stack[s.height] = x.ty
    s.height = s.height + 1
    return true
  }
  if id >= MAIL_VALID && id <= MAIL_SHARE || id == SEND_ARRAY || id == RECV_ARRAY || id >= SELECT_CELL && id <= SELECT_ARRAY || id >= PACKED_CHANNEL && id <= SIZED_CHANNEL || id >= SEND_RECORD && id <= SELECT_RECORD || id == WAIT_CELL || id == ARRAY_CHANNEL || id == FIXED_CHANNEL || id == WIRE_CHANNEL || id >= YIELD_TASK && id <= RECV_WORD || id >= SELECT_START && id <= SELECT_TYPED then {
    if id == WAIT_TASK && p.table.types[x.ty].pack == layout.OPTIONAL_PACK then {
      let payload = p.table.fields[p.table.types[x.ty].first + 1].ty
      if !tasks.words p.table payload || !backs p s.entry x.ty x.imm || !pop s CAP then return false
    } else if !tasks.valid s p.table x then return false
    if id == SELECT_TYPED && p.functions[s.entry].stacks != 0 && x.imm > 1 + p.functions[s.entry].stacks / 256 then return false
    if (id == RECV_ARRAY || id == RECV_SIZED || id == RECV_PACKED || id == WAIT_TASK && p.table.types[x.ty].shape >= 2) && p.functions[s.entry].stacks != 0 && x.imm / TYPE_RADIX % TYPE_RADIX > p.functions[s.entry].stacks / 256 then return false
    if id == SEND_ARRAY || id == RECV_ARRAY || id == SELECT_SIZED || id >= PACKED_CHANNEL && id <= SIZED_CHANNEL then p.builtin[id] = -1
    if x.ty != UNIT then {
      s.stack[s.height] = x.ty
      s.height = s.height + 1
    }
    return true
  }
  if id == CHECK_LINKS then {
    if x.imm < -1 || x.imm >= 0x100000 * TYPE_RADIX || !layout.valid p.table x.ty || !layout.aggregate p.table x.ty then return false
    let t = p.table.types[x.ty]
    if !t.flat && x.imm <= 1 || t.size <= 0 || t.size > 4000 || s.height < s.scopes[s.depth].height + 2 then return false
    if s.stack[s.height - 1] != codec.MARKER || s.stack[s.height - 2] != x.ty then return false
    s.height = s.height - 1
    return true
  }
  if id >= KVTS_RESET && id <= KVTS_FEED || id >= KVTS_CANCEL && id <= INSTANCE_CHANGES then {
    if !record.session s p.table x then return false
    p.builtin[id] = -1
    if x.ty != UNIT then {
      s.stack[s.height] = x.ty
      s.height = s.height + 1
    }
    return true
  }
  if id >= OBJ_NEW && id <= OBJ_REF then {
    if !memory.child s p x then return false
    p.children = true
    p.builtin[id] = -1
    if x.ty != UNIT then {
      s.stack[s.height] = x.ty
      s.height = s.height + 1
    }
    return true
  }
  if id == ENCODE || id == DECODE then return codec.check s p.table x
  if id >= WALLTIME && id <= TRY_MAP || id >= RECORD_MOUNT && id <= INPUT_CARET || id >= REPLICA_LIMITS && id <= REPLICA_ROOT || id >= INPUT_WRITE && id <= INSTANCE_START || id >= SPACE_READ && id <= INSTANCE_START_PROGRAM then {
    if id >= REPLICA_LIMITS && id <= REPLICA_ROOT then {
      if !record.replica s p.table x then return false
      p.builtin[id] = -1
    } else if id >= DISPLAY_INFO then {
      if !memory.device s p.table x then return false
      p.builtin[id] = -1
    } else if id >= RECORD_MOUNT then {
      if !record.valid s p.table x then return false
      if id == MAIL_OFFER then p.builtin[id] = -1 else p.records = true
    } else if id <= FENCE then {
      if !bytes.valid s p.table x then return false
    } else if !memory.valid s p.table x then return false
    if x.ty != UNIT then {
      s.stack[s.height] = x.ty
      s.height = s.height + 1
    }
    return true
  }
  if id == GET_BLOB then {
    if x.ty != STR || x.imm < 0 || x.imm >= p.assets then return false
    s.stack[s.height] = STR
    s.height = s.height + 1
    return true
  }
  if id >= HZ && id <= NOP then {
    if x.ty != INT || x.imm != 0 then return false
    s.stack[s.height] = INT
    s.height = s.height + 1
    return true
  }
  if x.ty != UNIT then return false
  if id == WAIT_UNTIL then return x.imm == 1 && pop s INT
  if id == ASSERT || id == TRY || id == TRY_SEND || id == TRY_RECV then return x.imm == 1 && pop s BOOL
  if id == OUT || id == PANIC || id == PUSHWRITE then return x.imm == 1 && pop s STR
  if id == PUSH || id == FLUSH then return x.imm == 0
  if id == PRINT then {
    if s.printing || x.imm < 0 || x.imm > s.height - s.scopes[s.depth].height then return false
    s.remaining = x.imm
    s.printing = true
  } else if id == APPEND then {
    if x.imm != STR && !scalar x.imm || !s.printing || s.remaining <= 0 || s.stack[s.height - s.remaining] != x.imm then return false
    s.remaining = s.remaining - 1
    s.height = s.height - 1
    for i in s.height - s.remaining..s.height { s.stack[i] = s.stack[i + 1] }
  } else if id == ENDPRINT then {
    if !s.printing || s.remaining != 0 || x.imm != 0 then return false
    s.printing = false
  } else return false
  true
}

-- Mark each evaluated operand with its field ordinal until the
-- constructor consumes it. Nested literals have independent operands.
fn construct s ref Check, x Op, t ref layout.Table -> bool = {
  let item = t.types[x.ty]
  if item.kind != layout.RECORD && item.kind != layout.VARIANT || x.id > item.count || x.id > s.height - s.scopes[s.depth].height then return false
  let first = s.height - x.id
  if item.kind == layout.VARIANT && (x.id == 0 || s.stack[first] / TYPE_RADIX != 1) then return false
  for i in first..s.height {
    let field = s.stack[i] / TYPE_RADIX
    if field < 1 || field > item.count || t.fields[item.first + field - 1].ty != s.stack[i] % TYPE_RADIX then return false
    let dst = t.fields[item.first + field - 1]
    for j in first..i {
      let index = s.stack[j] / TYPE_RADIX
      if index == field then return false
      if item.kind == layout.VARIANT then {
        let other = t.fields[item.first + index - 1]
        if other.offset + t.types[other.ty].size > dst.offset && dst.offset + t.types[dst.ty].size > other.offset then return false
      }
    }
  }
  s.height = first
  true
}

fn reference t ref layout.Table, ty int, element int -> bool = t.types[ty].kind == layout.REF && t.fields[t.types[ty].first].ty == element

fn sequence s ref Check, x Op, t ref layout.Table -> bool = {
  let base = if x.imm == 0 then STR else x.imm
  if !layout.valid t base || !pop s base then return false
  let item = t.types[base]
  if base != STR && item.kind != layout.ARRAY && item.kind != layout.BUFFER && !layout.sequence t base && !layout.wide t base then return false
  let elem = if base == STR then BYTE else t.fields[item.first].ty
  let mutable = base != STR && item.kind != layout.SLICE
  if x.op == LEN then return x.ty == INT
  if x.op == SLICE then {
    if x.id > 1 || x.id == 0 && (!pop s INT || !pop s INT) then return false
    if !layout.wide t x.ty || !mutable && t.types[x.ty].kind == layout.VIEW then return false
    return elem == (if x.ty == STR then BYTE else t.fields[t.types[x.ty].first].ty)
  }
  if !pop s INT then return false
  if x.op == LINK_LOAD then return elem == I32 && t.types[x.ty].kind == layout.REF
  if x.op == LINK_STORE then return mutable && elem == I32 && x.ty == UNIT && pop s UNIT && t.types[s.stack[s.height]].kind == layout.REF
  if x.op == INDEX_ADDR then return mutable && reference t x.ty elem
  if x.op == STORE then return mutable && x.ty == UNIT && pop s elem
  x.ty == elem
}

-- The checker colors one stack for each variable-size tuple field.
fn slots value int -> u64 = if value >= 0 then u64 value else u64 0xffffffffffffffff - u64 (-(value + 1))

fn backs p ref Program, entry int, ty int, bits int -> bool = {
  let plan = p.functions[entry].stacks
  let mask = slots bits
  let limit = if plan == 0 then STACKS else plan / 256
  if limit < STACKS && mask >> u64 limit != 0 then return false
  var count = 0
  for i in 0..limit { if mask & u64 1 << u64 i != 0 then count = count + 1 }
  count > 0 && count == p.table.types[ty].parts
}

-- Slots above the stack range name mapped root destinations.
fn operation s ref Check, x Op, p ref Program -> bool = {
  let op = x.op
  let ty = x.ty
  if (op == COPY || op == ZERO || op == BEGIN_MAKE) && x.id > STACKS then {
    let id = x.id - STACKS
    if id > p.ng || p.globals[id].slot >= 0 || p.globals[id].ty != ty then return false
  }
  if op == STACK_IDLE then return p.general && ty == UNIT && x.imm > 0 && x.imm <= p.functions[s.entry].stacks / 256
  if op == TUPLE_COPY then return p.general && backs p s.entry ty x.imm && s.height > s.scopes[s.depth].height && s.stack[s.height - 1] == ty
  if op == LEAVE then {
    if !p.general then return false
    for i in 0..s.depth {
      let scope = s.scopes[s.depth - i]
      if scope.kind == INLINE then return scope.ty == ty && (ty == UNIT || pop s ty)
    }
    return false
  }
  if op == BREAK || op == CONTINUE then {
    if !p.general || ty != UNIT then return false
    for i in 0..s.depth {
      let scope = ref s.scopes[s.depth - i]
      if scope.kind == FOR then return true
      if scope.kind == LOOP || scope.kind == TEST then {
        if op == BREAK then scope.endless = false
        return true
      }
    }
    return false
  }
  if op == LITERAL then {
    if !fits ty x.imm then return false
  } else if op == LOCAL then {
    if ty == UNIT || s.locals[x.id] != ty then return false
  } else if p.general && op >= GET_GLOBAL && op <= GLOBAL_ADDR then {
    if x.id == 0 || x.id > p.ng then return false
    let g = p.globals[x.id]
    if op == GLOBAL_ADDR then {
      if x.imm != g.ty || !reference p.table ty g.ty then return false
    } else {
      if ty != g.ty then return false
      if op == INIT_GLOBAL then return !s.started && g.schema == 0 && s.entry == 1 && pop s ty
      if op == SET_GLOBAL then return g.slot >= 0 && pop s ty
    }
  } else if p.general && (op >= BEGIN_MAKE && op <= END_PUSH || op == INIT_FIELD && x.imm != 0) then return holder.check s x p.table else if p.general && op == INIT_FIELD then {
    if ty == UNIT || x.id < 1 || x.id > p.table.fields.len || !pop s ty then return false
    s.stack[s.height] = x.id * TYPE_RADIX + ty
    s.height = s.height + 1
    return true
  } else if p.general && op == MAKE then {
    if layout.dynamic p.table ty || !construct s x p.table then return false
  } else if p.general && op == ZERO then {
    if layout.dynamic p.table ty then {
      if x.id == 0 then return false
    } else if x.id != 0 || !layout.aggregate p.table ty then return false
  } else if p.general && op == ADDR then {
    if x.id == 0 || x.id > LOCALS || s.locals[x.id] != x.imm || !reference p.table ty x.imm then return false
  } else if p.general && (op == DEREF || op == STORE_REF) then {
    if !layout.valid p.table x.imm || !pop s x.imm then return false
    if op == STORE_REF then return ty == UNIT && pop s UNIT && reference p.table x.imm s.stack[s.height]
    if !reference p.table x.imm ty then return false
  } else if p.general && op == COPY then {
    if layout.dynamic p.table ty then {
      if x.id == 0 || !pop s (if x.imm == 0 then STR else x.imm) then return false
      if !holder.compatible p.table ty x.imm then return false
    } else if x.id != 0 || ty != x.imm || !layout.aggregate p.table ty || !pop s ty then return false
  } else if p.general && (op == EXTEND || op == TRIM) then {
    if !layout.valid p.table x.imm || !pop s x.imm then return false
    let item = p.table.types[x.imm]
    if item.kind != layout.GROW && item.kind != layout.BUFFER then return false
    if op == TRIM then return ty == UNIT && (x.id == 0 || x.id == 1 && item.kind == layout.GROW)
    let elem = p.table.fields[item.first].ty
    if layout.slice p.table elem then {
      if ty != elem || !pop s elem then return false
    } else if !reference p.table ty elem || !pop s elem then return false
  } else if p.general && op == NULL then {
    if p.table.types[ty].kind != layout.REF && p.table.types[ty].kind != layout.VIEW then return false
  } else if p.general && op == PRESENT then {
    if ty != BOOL || !layout.valid p.table x.imm || !pop s x.imm then return false
    let kind = p.table.types[x.imm].kind
    if kind != layout.REF && kind != layout.VIEW then return false
  } else if p.general && x.id == 0 && (op == LINK_LOAD || op == LINK_STORE) then {
    if !sequence s x p.table then return false
    if op == LINK_STORE then return true
  } else if p.general && (op == LINK_LOAD || op == LINK_STORE || op == FIELD || op == FIELD_ADDR || op == SET_FIELD) then {
    if !layout.valid p.table x.imm || !pop s x.imm then return false
    let item = p.table.types[x.imm]
    if item.kind != layout.RECORD && item.kind != layout.VARIANT || x.id < 1 || x.id > item.count then return false
    let field = p.table.fields[item.first + x.id - 1]
    if op == SET_FIELD then {
      if ty == UNIT then return pop s field.ty
      return item.shape == 3 && p.table.types[field.ty].kind == layout.SIZED && layout.wide p.table ty && holder.compatible p.table field.ty ty && pop s ty
    }
    if op == LINK_STORE then return field.ty == I32 && ty == UNIT && pop s UNIT && p.table.types[s.stack[s.height]].kind == layout.REF
    if op == LINK_LOAD then {
      if field.ty != I32 || p.table.types[ty].kind != layout.REF then return false
    } else if op == FIELD_ADDR then {
      if !reference p.table ty field.ty then return false
    } else if ty != field.ty then return false
  } else if p.general && (op == LEN || op == LOAD || op == STORE || op == INDEX_ADDR || op == SLICE) then {
    if !sequence s x p.table then return false
    if op == STORE then return true
  } else if op == LEN || op == LOAD then {
    if op == LOAD && (!pop s INT || ty != BYTE) then return false
    if op == LEN && ty != INT then return false
    if !pop s UNIT || s.stack[s.height] != STR && s.stack[s.height] != VIEW then return false
  } else if op == STORE then {
    return ty == UNIT && pop s INT && pop s VIEW && pop s BYTE
  } else if op == ADD || op >= SUB && op <= REM then {
    if !numeric ty || op == REM && floating ty || !pop s ty || !pop s ty then return false
  } else if op >= BITAND && op <= SHR then {
    if !unsigned ty || !pop s ty || !pop s ty then return false
  } else if op == NEG || op == NOT then {
    if !(if op == NEG then signed ty || floating ty else ty == BOOL || unsigned ty) || !pop s ty then return false
  } else if op >= EQ && op <= GE then {
    if ty != BOOL || !pop s UNIT then return false
    let a = s.stack[s.height]
    if !numeric a && !(a == BOOL && op <= NE) || !pop s a then return false
  } else if op == RETURN then {
    return ty == p.functions[s.entry].result && (ty == UNIT || pop s ty)
  } else if op == FIELD then {
    if ty != INT || x.id < 1 || x.id > 2 || !pop s PAIR then return false
  } else if op == INTEXT then {
    if !numeric ty || !numeric x.imm || !pop s x.imm then return false
  } else if op == WRITE then {
    return ty == UNIT && x.id >= 1 && x.id <= 8 && p.output > 0
  } else if op == EXIT then {
    return ty == UNIT && (p.general || p.quit > 0) && pop s INT
  } else if p.general && op == ROOT_START then {
    if s.entry != 1 || s.started || s.depth != 0 || s.height != 0 || ty != UNIT then return false
    let root = ref p.functions[1]
    if root.n == 0 then {
      if x.imm != 0 then return false
    } else if root.params[0] == CAP && root.arg_shape == 0 then {
      if x.imm < 1 || x.imm > 3 then return false
    } else {
      var slots = arr MESSAGE_FIELDS int
      if !tasks.grants p.table root.params[0] x.imm slots then return false
      if p.table.types[root.params[0]].kind == layout.SIZED != (root.arg_shape == 0) then return false
    }
    p.direction = x.imm
    s.started = true
    return true
  } else if p.general && (op == SPAWN_CELL || op == SPAWN_PROG || op == SPAWN_PREPARED) then {
    if !tasks.child s p x then return false
  } else if op == CALL || p.general && op == SPAWN then {
    if x.id < 1 || x.id > p.count || p.general && x.id == 1 then return false
    let sig = ref p.functions[x.id]
    if x.imm != sig.n then return false
    if op == SPAWN then {
      if x.id == 1 || ty != CAP || sig.n > sig.destinations.len then return false
      var slots = sig.n + (if layout.aggregate p.table sig.result then 1 else 0)
      if sig.result != INT && sig.result != BOOL && sig.result != UNIT && sig.result != CAP && !tasks.fixed_result p.table sig.result then {
        let result = p.table.types[sig.result]
        if sig.stacks == 0 || result.kind != layout.SIZED && !tasks.packed p.table sig.result && !tasks.sized p.table sig.result && (!tasks.words p.table sig.result || result.parts > sig.stacks / 256) then return false
      }
      for i in 0..sig.n {
        let arg = sig.params[i]
        if arg == STR then {
          slots = slots + 1
          continue
        }
        if p.table.types[arg].movable then continue
        let item = p.table.types[arg]
        if item.kind != layout.SIZED && !(item.kind == layout.RECORD && item.shape == 3) then return false
        if sig.destinations[i] < 1 || sig.destinations[i] > sig.stacks / 256 then return false
      }
      if slots > sig.destinations.len then return false
      p.tasks = true
    } else if ty != sig.result || sig.stacks != 0 && sig.stacks != p.functions[s.entry].stacks then return false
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

-- lib/schema.h defines the stored kind independently of the
-- checked stream. Reject a mismatch before reserving storage.
fn schema ty int -> int = match ty {
  INT => 1
  BYTE => 2
  F64 => 3
  BOOL => 4
  I8 => 5
  I16 => 6
  I32 => 7
  U16 => 8
  U32 => 9
  U64 => 10
  F32 => 11
  _ => 0
}

-- Place writable roots in a single zero-filled section. A global
-- with an initialization check has a separate ready byte.
-- A mapped object keeps its value pointer in the global itself.
-- No data-stack slot is consumed.
fn globals data str, p ref Program -> bool = {
  let n = count data
  var i = p.table.end
  while i < n {
    let x = read data i
    if x.op != GLOBAL then break
    i = i + 1
    if x.id != p.ng + 1 || x.id >= p.globals.len || !layout.valid p.table x.ty then return false
    let dynamic = layout.dynamic p.table x.ty || x.site == 3 && layout.slice p.table x.ty
    if x.imm < 0 || x.imm >= 32 * 65536 || x.imm >= 65536 && x.site != 3 then return false
    let slot = x.imm % 65536
    let item = p.table.types[x.ty]
    let mapped = x.site == 3 && item.shape >= 3
    if mapped then {
      p.objects = p.objects + 1
      if p.objects > 32 || slot != 0 then return false
    } else if if dynamic then slot <= 0 || slot > STACKS else slot != 0 then return false
    p.bss = layout.round p.bss item.alignment
    let g = ref p.globals[x.id]
    g.ty = x.ty
    g.offset = p.bss
    g.slot = if mapped then -1 else slot
    g.space = x.imm / 65536
    p.bss = p.bss + (if dynamic then 8 else item.size)
    if x.site == 2 || x.site == 3 || x.site == 4 then {
      if i == n then return false
      let name = read data i
      if name.op != NAME || name.ty != STR || name.id < 1 || name.id > 255 then return false
      g.name = i
      g.length = name.id
      if x.site == 2 then {
        g.ready = p.bss
        p.bss = p.bss + 1
      }
      i = i + 1
      for _ in 0..(name.id + 7) / 8 {
        if i == n || (read data i).op != CHUNK then return false
        i = i + 1
      }
      if x.site == 3 then {
        if i >= n || !item.flat && !dynamic then return false
        let shape = read data i
        if shape.op != MESSAGE_SCHEMA || shape.ty != STR || shape.id < 1 || shape.id > 4096 then return false
        if g.space == 0 then p.last_root = x.id else p.last_bound = x.id
        g.schema = i
        g.schema_len = shape.id
        i = i + 1
        for j in 0..(shape.id + 7) / 8 {
          if i >= n then return false
          let part = read data i
          if part.op != CHUNK || part.ty != STR || part.id != 0 then return false
          if j == 0 then {
            let tag = int (load byte data (8 + i * 16 + 8))
            if scalar x.ty && (shape.id != 1 || schema x.ty != tag) then return false
            if !scalar x.ty && (tag < 12 || tag > 27) then return false
            if mapped then {
              if layout.sequence p.table x.ty then {
                if tag != (if item.kind == layout.GROW then 21 else 20) then return false
              } else if tag != 16 && tag != 17 && tag != 22 && tag != 24 && tag != 27 then return false
            } else if dynamic && tag != 16 && tag != 18 && tag != 22 && tag != 25 then return false
          }
          i = i + 1
        }
        for _ in 0..2 {
          if i >= n then return false
          let text = read data i
          if text.op != NAME || text.ty != STR || text.id < 1 || text.id > 1024 then return false
          i = i + 1
          for _ in 0..(text.id + 7) / 8 {
            if i >= n || (read data i).op != CHUNK then return false
            i = i + 1
          }
        }
      }
    } else if x.site != 1 then return false
    if p.bss > 1073741824 then return false
    p.ng = x.id
  }
  p.table.end = i
  true
}

-- Discover signatures before checking calls, including forward calls.
-- Names are data for diagnostics only. A call always uses a numeric ID.
-- 128 is outside the static stack count and smaller than every
-- private run. A scrub call must execute on the main stack.
fn discover data str, p ref Program -> str = {
  if data.len < 8 || load u32 data 0 != 0x3247304e then return "bad checked input header"
  let n = count data
  if n > MAX || data.len != 8 + 16 * n then return "bad checked input length"
  p.general = true
  push p.functions Signature { }
  if !layout.read p.table data then return "invalid layout"
  if !globals data p then return "invalid global"
  if p.table.end < n then {
    let spaces = read data p.table.end
    if spaces.op == SPACES then {
      if spaces.ty != STR || spaces.id < 16 || spaces.id > 4096 || spaces.id % 4 != 0 || spaces.imm != 0 then return "bad namespace table"
      p.spaces = p.table.end + 1
      p.space_len = spaces.id
      let end = p.spaces + (spaces.id + 7) / 8
      if end > n then return "short namespace table"
      for j in p.spaces..end {
        let piece = read data j
        if piece.op != CHUNK || piece.ty != STR || piece.id != 0 then return "bad namespace table"
      }
      p.table.end = end
    }
  }
  if p.last_bound != 0 && p.spaces == 0 then return "missing namespace table"
  if p.table.end < n then {
    let entry = read data p.table.end
    if entry.op == PROGRAM then {
      if entry.ty != STR || entry.id != 140 || entry.imm != 0 then return "bad program trailer"
      p.catalog = p.table.end + 1
      let end = p.catalog + 18
      if end > n then return "short program trailer"
      for j in p.catalog..end {
        let piece = read data j
        if piece.op != CHUNK || piece.ty != STR || piece.id != 0 then return "bad program trailer"
        if j == end - 1 && u64 piece.imm > 0xffffffff then return "bad program padding"
      }
      p.table.end = end
    }
  }
  if p.table.end < n then {
    let slots = read data p.table.end
    if slots.op == ASSETS then {
      if slots.ty != STR || slots.imm != 0 || slots.id < 32 || slots.id % 32 != 0 || slots.id > 60 * 32 then return "bad asset table"
      let end = p.table.end + 1 + slots.id / 8
      if end > n then return "short asset table"
      for j in p.table.end + 1..end {
        let piece = read data j
        if piece.op != CHUNK || piece.id != 0 || piece.ty != STR then return "bad asset id"
      }
      p.assets = slots.id / 32
      p.table.end = end
    }
  }
  for i in p.table.end..n {
    let x = read data i
    if x.op != FN then continue
    if x.id != p.count + 1 || x.id > FUNCTIONS || i + 1 >= n then return "bad function id"
    if x.ty != UNIT && !layout.valid p.table x.ty then return "unsupported result"
    let name = read data (i + 1)
    if name.op != NAME || name.id == 0 || name.id > 255 then return "bad function name"
    p.count = x.id
    push p.functions Signature { }
    let sig = ref p.functions[x.id]
    sig.scrub = x.imm == 128
    if !sig.scrub then {
      if x.imm < 0 || x.imm > STACKS * 256 + STACKS || x.imm % 256 > STACKS || x.imm != 0 && (x.imm < 256 || x.id == 1) then return "bad coroutine stacks"
      sig.stacks = x.imm
    }
    sig.start = i
    sig.result = x.ty
    var j = i + 2 + (name.id + 7) / 8
    while j < n {
      let param = read data j
      if param.op != PARAM then break
      if sig.n == sig.params.len || !layout.valid p.table param.ty then return "unsupported parameter"
      if sig.scrub && !layout.wide p.table param.ty && p.table.types[param.ty].kind != layout.REF then return "bad scrub parameter"
      if sig.n < sig.destinations.len then sig.destinations[sig.n] = param.imm
      sig.params[sig.n] = param.ty
      sig.n = sig.n + 1
      j = j + 1
    }
    if sig.scrub && (x.id == 1 || sig.n == 0 || sig.result != BOOL) then return "bad scrub signature"
  }
  if p.count == 0 then return "unsupported entry signature"
  let root = ref p.functions[1]
  if root.result != UNIT || root.n > 1 then return "unsupported entry signature"
  validate data p
}

-- Each record can push at most one operand or open one scope.
-- Like looptest in SSA, a constant-true loop falls through
-- only when a break targets that loop.
fn validate data str, p ref Program -> str = {
  if p.count < 1 || p.count >= p.functions.len then return "bad signature count"
  for i in 1..p.count + 1 {
    let sig = ref p.functions[i]
    if sig.n < 0 || sig.n > sig.params.len then return "bad parameter count"
  }
  let app = p.general || p.output != 0
  if data.len < 8 || load u32 data 0 != 0x3247304e then return "bad checked input header"
  let n = count data
  if n > MAX || data.len != 8 + 16 * n then return "bad checked input length"
  var s = Check { }
  var done = 0
  var chunks = 0
  for i in p.table.end..n {
    let x = read data i
    let op = x.op
    let id = x.id
    if x.ty >= layout.TYPES then return "unsupported program type"
    if chunks > 0 then {
      if op != CHUNK || x.ty != STR || id != 0 then return "bad literal chunk"
      chunks = chunks - 1
      continue
    }
    if s.height >= s.stack.len || s.depth + 1 >= s.scopes.len then return "checked stack capacity"
    if p.general && !tasks.sequence s data i x then return "bad select"
    if s.printing && (op != BUILTIN || id != APPEND && id != ENDPRINT) then return "interleaved print"
    if p.general && (op == STRING || op == NAME || op == MESSAGE_SCHEMA) then {
      let length = if op == STRING then x.imm else id
      if s.entry == 0 || (if op == STRING then id != 0 else x.imm != 0) || length < 0 || length > 8 * (n - i - 1) then return "bad literal length"
      if x.ty != STR then {
        if op != STRING || length != 32 || !layout.valid p.table x.ty then return "bad digest type"
        let t = p.table.types[x.ty]
        if t.kind != layout.ARRAY || t.size != 32 || p.table.fields[t.first].ty != BYTE then return "bad digest layout"
      }
      if op == NAME then {
        if i != p.functions[s.entry].start + 1 then return "bad name position"
      } else {
        if s.params != p.functions[s.entry].n || x.site == 0 then return "bad string position"
        if op == MESSAGE_SCHEMA then {
          let next = i + 1 + (id + 7) / 8
          if id < 1 || id > 4096 || next >= n then return "bad message schema"
          let check = read data next
          if check.op == ROOT_START && check.imm >= 4 then {
            p.functions[1].arg_shape = i
            chunks = next - i - 1
            continue
          }
          if check.op != BUILTIN then return "bad message schema"
          if check.id == CHECK_LINKS && check.imm > 1 then {
            let target = check.imm % TYPE_RADIX
            let roles = check.imm / TYPE_RADIX
            if target <= 1 || target > p.count || roles >= 0x100000 then return "bad child schema"
            let sig = ref p.functions[target]
            if sig.n == 0 || sig.arg_shape != 0 && (sig.arg_roles != roles || sig.arg_type != check.ty) then return "bad child record"
            if sig.child != 0 && sig.arg_shape == 0 then return "bad child schema"
            sig.arg_type = check.ty
            sig.arg_shape = i
            sig.arg_roles = roles
          }
          s.stack[s.height] = codec.MARKER
        } else s.stack[s.height] = x.ty
        s.height = s.height + 1
      }
      chunks = (length + 7) / 8
      continue
    }
    if p.general && op == COMMIT then {
      if s.entry == 0 || s.params != p.functions[s.entry].n || x.site == 0 || x.ty != UNIT || id < 1 || id > p.ng || p.globals[id].schema == 0 || p.globals[id].space != 0 then return "bad commit root"
      if x.imm < 0 || x.imm >= p.ng || x.imm >= n - i then return "bad commit group"
      for j in 1..x.imm + 1 {
        let next = read data (i + j)
        if next.op != COMMIT || next.site != x.site || next.imm != x.imm - j || next.id == id then return "bad commit group"
      }
      continue
    }
    if p.general && op == BUILTIN then {
      if s.entry == 0 || s.params != p.functions[s.entry].n || x.site == 0 || !builtin s x p then return "bad builtin"
      if x.id == PANIC then s.scopes[s.depth].stopped = true
      continue
    }
    let local = op == LOCAL || op == FOR || op == PARAM || op == LET || op == SET
    if local && (id < 1 || id > LOCALS) || !local && op != FN && op != CALL && op != FIELD && op != WRITE && !(p.general && (op == SPAWN || op == SPAWN_CELL || op == SPAWN_PROG || op == SPAWN_PREPARED || op >= GET_GLOBAL && op <= GLOBAL_ADDR || op == INIT_FIELD || op == SET_FIELD || op == MAKE || op == FIELD_ADDR || op == SLICE || op == ADDR || op == LINK_LOAD || op == LINK_STORE || op == ZERO || op == COPY || op == BEGIN_MAKE || op == END_PUSH || op == TRIM)) && id != 0 then return "bad local id"
    if !app && (x.ty > VIEW || op > DROP) then return "bad checked operation"
    if p.general && x.ty != UNIT && !layout.valid p.table x.ty then return "unsupported program type"
    if app && !p.general && (x.ty > PAIR || x.ty == VIEW || x.ty == STR || x.ty == PAIR && op != LOCAL && op != PARAM) then return "unsupported app type"
    if x.site == 0 || op != LITERAL && op != WRITE && op != CALL && op != INTEXT && !(p.general && (op == FN || op == SPAWN || op == SPAWN_CELL || op == ROOT_START || op == SPAWN_PROG || op == SPAWN_PREPARED || op == FIELD || op == SET_FIELD || op == LEN || op == LOAD || op == STORE || op == SLICE || op == COPY || op >= EXTEND && op <= INDEX_ADDR || op >= PRESENT && op <= LINK_STORE || op == GLOBAL_ADDR || op == PARAM || op == INIT_FIELD || op == TUPLE_COPY || op == STACK_IDLE || op >= BEGIN_MAKE && op <= END_PUSH)) && x.imm != 0 then return "bad operation metadata"
    if op == FN then {
      if s.entry != 0 || done >= p.count || id != done + 1 || x.ty != p.functions[id].result then return "bad entry id or result"
      s = Check { entry = id }
    } else if s.entry == 0 then return "expected function" else if s.params < p.functions[s.entry].n then {
      let want = p.functions[s.entry].params[s.params]
      if op != PARAM || id != s.params + 1 || x.ty != want then return "bad parameter"
      if p.general && (if layout.dynamic p.table x.ty then x.imm < 0 || x.imm > STACKS else x.imm != 0) then return "bad parameter slot"
      s.params = id
      s.locals[id] = x.ty
      s.last = id
    } else if op == ENDFN then {
      if p.general && s.entry == 1 && !s.started then return "missing root start"
      if s.height != 0 || s.depth != 0 || x.ty != UNIT then return "unbalanced function"
      s.entry = 0
      done = done + 1
    } else if p.functions[s.entry].imported then return "import with body" else if op >= IF && op <= ENDFOR || p.general && (op >= LOOP && op <= ENDLOOP || op == INLINE || op == ENDINLINE) then {
      if op != IF && op != FOR && op != INLINE && x.ty != UNIT then return "bad end type"
      if !boundary s x then return "bad control structure"
      if op == TEST then {
        let test = read data (i - 1)
        s.scopes[s.depth].endless = s.scopes[s.depth].endless && test.op == LITERAL && test.ty == BOOL && test.imm == 1
      }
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
    if op == RETURN || op == EXIT || op == CONTINUE || op == BREAK || op == LEAVE then s.scopes[s.depth].stopped = true
  }
  if done == p.count && s.entry == 0 && chunks == 0 && !s.printing then "" else "missing function"
}
