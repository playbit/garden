-- Lower a checked function directly from the source tree.
-- Keep just the expression path and the builder's open control frames.
-- Node zero restores the visible bindings on leaving a block.
type Step = rec node u32, phase int

-- A statement can produce a value, even inside another expression.
-- Save the operand count on entry and check it again after dropping
-- just that result. Pending operands of the enclosing expression stay live.
-- In an integer block, move the discard below the scope restore onto
-- the last child. A pushed nop has no result left to drop.
fn schedule stack ref buffer Step, depth int, node u32, count int, statement bool -> int = {
  var top = depth
  if statement then top = instance.save stack top Step { node, -1 - count }
  instance.save stack top Step { node, 0 }
}

-- An operand that owns something belongs to its form once it is evaluated.
-- Until the form is complete, a path that leaves closes it (release).
-- Call this before scheduling the operand.
fn mark_owner s ref Builder, t ref types.Table, depth int, want u32 = {
  if !owner t want then return
  if s.marked == s.marks.len then {
    s.failed = 3
    return
  }
  s.marks[s.marked] = Mark { depth, want }
  s.marked = s.marked + 1
}

fn owner t ref types.Table, id u32 -> bool = {
  let item = instance.outer t id
  representation t id == input.CAP || owns_fields t item || owning_option t item || nested_owner t item || owned_array t item
}

fn scalar kind types.Kind -> int = match kind {
  types.Int => INT
  types.Byte => BYTE
  types.I8 => input.I8
  types.I16 => input.I16
  types.I32 => input.I32
  types.U16 => input.U16
  types.U32 => input.U32
  types.U64 => input.U64
  types.Bool => BOOL
  types.Float => input.F64
  types.F32 => input.F32
  types.Unit | types.Never => input.UNIT
  _ => -1
}

-- Runtime diagnostic names have the same 32-byte prefix as
-- lang/check.c tok_len. Binding still uses the full identifier.
fn fault_name tree ref types.Source, decl parse.Node -> str = {
  let word = types.spelling tree decl
  if word.len > 32 then word[0..32] else word
}

-- Optional references and views use a null address for None.
-- Link fields and array elements hold displacements. Reading one yields a reference.
fn relative_link t ref types.Table, item types.Type -> bool = item.kind == types.Link || item.kind == types.Optional && (instance.outer t item.a).kind == types.Link

-- A present view keeps its element count in the second word.
fn nullable t ref types.Table, item types.Type -> bool = {
  if item.kind != types.Optional then return false
  let kind = (instance.outer t item.a).kind
  kind == types.Ref || kind == types.View
}

fn storage_type t ref types.Table, id u32 -> types.Type = {
  let item = instance.outer t id
  if nullable t item then instance.outer t item.a else item
}

fn endpoint item types.Type -> bool = item.kind == types.Send || item.kind == types.Receive

-- Channel is represented by its typed endpoints. An erased Any
-- cannot supply a transfer role for a message field.
fn cap_handle item types.Type -> bool = {
  if item.kind == types.Program || item.kind == types.Opened then return true
  if item.kind != types.Cap then return false
  let kind = item.a
  kind == types.capability "Memory" || kind == types.capability "Space" || kind == types.capability "Mailbox" || kind == types.capability "Display" || kind == types.capability "Input" || kind == types.capability "Instance" || kind == types.capability "Clipboard"
}

fn memory_handle item types.Type -> bool = item.kind == types.Cap && item.a == types.capability "Memory"

-- STR is the SSA address and element count pair. The checked
-- element type determines the stride at each projection.
fn representation t ref types.Table, id u32 -> int = {
  let x = storage_type t id
  if cap_handle x || x.kind == types.Cap && x.a == types.capability "Any" || endpoint x || x.kind == types.Task || x.kind == types.Cell then return input.CAP
  if (x.kind == types.Slice || x.kind == types.View) && stride_of t x != 0 then return input.STR
  scalar x.kind
}

-- A small source pack can repeat a large constant at every use.
-- Bound decoded bytes as they enter the literal pool.
fn decode pool ref Pool, word str -> str = {
  let room = linker.PROGRAM_MAX - pool.n
  extend pool (if word.len < room then word.len else room)
  var i = 1
  while i < word.len - 1 {
    var c = word[i]
    i = i + 1
    if c == 92 then {
      if i == word.len - 1 then return "unknown string escape"
      let decoded = lex.escape word[i]
      if decoded < 0 then return "unknown string escape"
      c = byte decoded
      i = i + 1
    }
    if pool.n == linker.PROGRAM_MAX then {
      pool.oversized = true
      return "literal pool capacity"
    }
    pool.bytes[pool.n] = c
    pool.n = pool.n + 1
  }
  ""
}

-- A literal-only print writes one concatenated string. It has one
-- address even when several of the arguments are empty.
fn text f ref Func, s ref Builder, pool ref Pool, tree ref types.Source, first u32, joined bool -> str = {
  let start = pool.n
  if !fits pool 1 then return "literal pool capacity"
  var id = first
  while id != 0 {
    let arg = types.operand tree id
    var literal = arg
    if instance.string_constant tree arg then {
      let member = compiler.fold.declaration tree arg
      let constant = tree.nodes[int tree.definitions[member].node]
      literal = tree.nodes[int constant.b]
    }
    if literal.kind != parse.String then return "expected a string literal"
    let why = decode pool (types.spelling tree literal)
    if why.len != 0 then return why
    if !joined then break
    id = arg.next
  }
  let length = pool.n - start
  if length == 0 then pool.n = pool.n + 1
  let base = emit f s { op = DATA, ty = PTR, imm = start }
  putwide s base (aggregate.literal f s length)
  ""
}

-- Globals without a valid all-zero value have a ready byte
-- immediately after their storage. Even taking the address
-- before initialization faults at the access site.
type Global = rec
  document int,
  descriptor int,
  space u32,
  mapped bool,
  size u32,
  length u16,
  schema_len u16,
  offset u32,
  ready u32,
  name u32,
  stack u32

fn global_place f ref Func, s ref Builder, g Global, initializing bool -> int, int = {
  let base = emit f s { op = GLOBAL, ty = PTR, imm = int g.offset - 1 }
  if g.ready == 0 then return base, 0
  let flag = emit f s { op = GLOBAL, ty = PTR, imm = int g.ready }
  if !initializing then guard f s (aggregate.read f s flag BOOL) true (13 + 256 * int g.name)
  base, flag
}

-- Callees marked with this bit start on a separate native stack.
const SPAWNED int = 0x4000

const CHILD int = 0x8000

-- A child's records each have 12 bits of a word for their size, and of
-- another for the length of their schema.
const CHILD_RECORDS int = 5

-- stack_size is where the literal pool has the size of a spawned
-- function's machine stack, known once its callees are compiled.
type TaskPlan = rec
  stack_size int,
  reads u32,
  member u32,
  owned_result int,
  drops int,
  name int,
  child int,
  records int,
  payloads arr CHILD_RECORDS u32,
  widths int,
  schema int,
  lengths int,
  slots arr input.MESSAGE_FIELDS int

type Signature = rec ty u32, formals u32, scrub bool

type Imports = rec
  table layout.Table,
  lent bool,
  tuple_part int,
  programs slice hash.Identity,
  spawnprog int,
  checkpacked int,
  statements slice u32,
  roots int,
  snapshot int,
  snapshot_end int,
  spaces slice u32,
  reads u32,
  documents bool,
  objects int,
  rootread int,
  is_root int,
  commit int,
  plans slice TaskPlan,
  main int,
  start int,
  forkcell int,
  idle int,
  homes int,
  parts bool,
  leave int,
  claim int,
  newtask int,
  taskarg int,
  taskrecord int,
  taskholder int,
  taskpart int,
  awaitparts int,
  awaittake int,
  channels slice u32,
  grants int,
  message_size int,
  message_type int,
  slots arr input.MESSAGE_FIELDS int,
  owner u32,
  schema int,
  schema_len int,
  direction int,
  argument int,
  assets int,
  stack int,
  stackcopy int,
  fill int,
  place int,
  split int,
  reset int,
  assign int,
  keep int,
  borrow int,
  unpack int,
  range int,
  desc int,
  descriptors slice u16,
  owners arr input.BINDINGS u32,
  trim int,
  base int,
  quit int,
  clear int,
  move int,
  builtin arr input.BUILTINS int,
  printers arr 15 int,
  source_print bool,
  local_printers arr resolve.PRINTERS int,
  signatures slice Signature,
  scrub_call int,
  fields slice u32,
  offsets slice Global

fn counted kind types.Kind -> bool = kind == types.Bound || instance.stack_sequence kind
fn inline_array kind types.Kind -> bool = kind == types.Fixed || kind == types.Bound

-- Records with owned slices or a variable tail need a field-walk table.
-- Remember the erased types in expression order, then complete
-- their fields once all reachable bodies have been discovered.
type Catalog = rec
  tuples bool,
  reads u32,
  initial u32,
  documents bool,
  persistent bool,
  spaces buffer 31 u32,
  launcher int,
  builtin arr input.BUILTINS int,
  count int,
  needed bool,
  records bool,
  initial_records bool,
  order arr layout.TYPES u32,
  ids buffer u16

fn sequence_payload t ref types.Table, part types.Type -> bool = instance.stack_sequence part.kind && !split_buffer t part && stride_of t part != 0
fn optional_array t ref types.Table, item types.Type -> bool = item.kind == types.Optional && sequence_payload t (instance.outer t item.a)
fn owns_fields t ref types.Table, item types.Type -> bool = (item.kind == types.Named || item.kind == types.Tuple && int item.plain < t.layouts.len && t.layouts[int item.plain].parts != 0) && int item.plain < t.layouts.len && t.layouts[int item.plain].flags & placement.HANDLE != 0

fn stack_record t ref types.Table, item types.Type -> bool = {
  if item.kind == types.Packed || optional_array t item || optional_record_stack t item then return true
  if item.kind == types.Fixed && int item.plain < t.layouts.len then {
    let row = t.layouts[int item.plain]
    return row.shape == placement.HELD && row.flags & placement.HANDLE == 0
  }
  if item.kind != types.Named || int item.plain >= t.layouts.len then return false
  let row = t.layouts[int item.plain]
  row.state >= placement.COMPLETE && row.shape >= placement.HELD
}

fn remember c ref Catalog, t ref types.Table, value u32 -> int = {
  let item = storage_type t value
  let ty = scalar item.kind
  if ty >= 0 then return ty
  if relative_link t item then return input.I32
  if item.kind == types.Opened || item.kind == types.Cap || item.kind == types.Program || item.kind == types.Send || item.kind == types.Receive || item.kind == types.Task || item.kind == types.Cell then return input.CAP
  if item.kind == types.Slice && (instance.outer t item.a).kind == types.Byte then return input.STR
  let id = int item.plain
  if id == 0 || id >= c.ids.len then return 0
  if c.ids[id] == 0 then {
    if stack_record t item || split_buffer t item then c.needed = true
    if c.count == layout.TYPES then return 0
    c.order[c.count] = item.plain
    c.ids[id] = u16 c.count
    c.count = c.count + 1
  }
  int c.ids[id]
}

-- A global string stores a pointer and a length. Until the
-- checker proves other roots live for the whole cell, only
-- accept literals, constants and other global strings.
fn store_string f ref Func, s ref Builder, tree ref types.Source, rhs u32, base int, value int -> bool = {
  let n = types.operand tree rhs
  if n.kind != parse.String then {
    if n.kind != parse.Name then return false
    let member = compiler.fold.declaration tree n
    if member < 0 then return false
    let decl = tree.nodes[int tree.definitions[member].node]
    if decl.kind != parse.Constant && decl.kind != parse.Global then return false
  }
  aggregate.store_value f s base value
  aggregate.store_value f s (aggregate.address f s base 8) s.extra[s.count]
  true
}

-- Enum values have aggregate storage even when only the tag is present.
fn enum_tag tree ref types.Source, item types.Type -> int = {
  if item.kind != types.Named then return 0
  let body = tree.nodes[int tree.nodes[int item.a].a]
  if body.kind != parse.Enumeration then return 0
  if body.b == 0 then BYTE else scalar (types.scalar (types.spelling tree tree.nodes[int body.b]))
}

fn variant tree ref types.Source, n parse.Node -> int, u32 = {
  let token = tree.refs[int n.token] - 1
  let decl = tree.nodes[int tree.definitions[types.member tree.definitions token].node]
  var id = tree.nodes[int decl.a].a
  var start = u32 0
  while id != 0 && tree.nodes[int id].token != token {
    start = start + boot.count tree tree.nodes[int id].a
    id = tree.nodes[int id].next
  }
  assert id != 0
  variant_tag tree tree.nodes[int id], start
}

fn variant_tag tree ref types.Source, v parse.Node -> int = {
  if v.b == 0 then return int v.d
  let tag, _ = parse.unsigned (types.spelling tree tree.nodes[int v.b]) 0xffffffffffffffff
  literal_bits tag false
}

-- Fields are erased and ordered by declaration. The field positions
-- of an enum span all variants, but each payload starts at offset zero
-- within the union. Position zero requests only the extent.
-- NONPLAIN alone only rules out a raw mapping. An embedded
-- scalar option can still travel with its enclosing record.
-- A tuple carries the borrowed address and count together.
-- A nested view is a fixed pointer and length. Copies preserve
-- that borrow. Link fields keep their four-byte storage width.
-- A tuple stores a pointer for each variable-sized part.
-- Unlike a record tail, that part can precede other fields.
fn field_layout imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, position u32 -> int, int, int = {
  let plain = t.items[int item.plain]
  if plain.first == 0 || position > plain.count then return 0, 0, 0
  let tag = enum_tag tree plain
  if tag != 0 && stack_record t plain then return sized_variant imports tree t plain position
  if tag == 0 && plain.kind != types.Tuple && (plain.kind != types.Named || tree.nodes[int tree.nodes[int plain.a].a].kind != parse.Record) then return 0, 0, 0
  var arm = if tag == 0 then u32 0 else tree.nodes[int tree.nodes[int plain.a].a].a
  var bytes = 0
  var alignment = byte 1
  var offset = 0
  var cursor = u32 0
  loop {
    let end = if tag == 0 then plain.count else cursor + boot.count tree tree.nodes[int arm].a
    var size = 0
    var arm_width = byte 1
    while cursor < end {
      let id = int imports.fields[int (plain.first + cursor)]
      if id >= t.layouts.len then return 0, 0, 0
      let kind = t.items[id].kind
      if plain.kind == types.Tuple && t.layouts[id].shape >= placement.SIZED then {
        arm_width = 8
        size = placement.aligned size 8
        cursor = cursor + 1
        if cursor == position then offset = size
        size = size + 8
        continue
      }
      if position != 0 && tag == 0 && kind == types.Packed && cursor + 1 == end then {
        let width = t.layouts[int (instance.outer t t.items[id].a).plain].alignment
        if width == 0 then return 0, 0, 0
        if cursor + 1 == position then offset = placement.aligned size width
        return placement.aligned size width + 8, offset, int width
      }
      if position != 0 && tag == 0 && optional_array t t.items[id] && cursor + 1 == end then {
        if cursor + 1 == position then offset = placement.aligned size 8
        return placement.aligned size 8 + 16, offset, 8
      }
      if position != 0 && tag == 0 && instance.stack_sequence kind && cursor + 1 == end then {
        if stride_of t t.items[id] == 0 then return 0, 0, 0
        if cursor + 1 == position then offset = placement.aligned size 8
        return placement.aligned size 8 + 8, offset, 8
      }
      let field = t.layouts[id]
      let held = field.shape == placement.HELD && (kind == types.Named || inline_array kind) && stack_record t item && position != 0 && tag == 0
      if !input.scalar (scalar kind) && !held && !relative_link t t.items[id] then {
        if tag == 0 && (cap_handle t.items[id] || endpoint t.items[id] || kind == types.Ref) then {
          if t.layouts[id].size != 8 then return 0, 0, 0
        } else if tag == 0 && (kind == types.View || kind == types.Slice) then {
          if representation t (u32 id) != input.STR then return 0, 0, 0
        } else if tag != 0 && field.flags & (placement.HANDLE | placement.SLICE | placement.REFERENCE) != 0 then return 0, 0, 0 else if inline_array kind then {
          if stride_of t t.items[id] == 0 then return 0, 0, 0
        } else if kind == types.Optional then {
          if !nullable t t.items[id] && !optional_handle t t.items[id] && payload_offset t t.items[id] == 0 then return 0, 0, 0
        } else if kind != types.Tuple && kind != types.Object && kind != types.Named && kind != types.Prog && kind != types.Cell && kind != types.Task then return 0, 0, 0
      }
      if field.state < placement.COMPLETE || field.shape != placement.FIXED && !held then return 0, 0, 0
      if kind == types.Named && !held && field.flags & placement.SLICE != 0 then return 0, 0, 0
      if field.alignment > arm_width then arm_width = field.alignment
      size = placement.aligned size field.alignment
      cursor = cursor + 1
      if cursor == position then offset = size
      size = size + int field.size
    }
    size = placement.aligned size arm_width
    if size > bytes then bytes = size
    if arm_width > alignment then alignment = arm_width
    if tag == 0 then break
    arm = tree.nodes[int arm].next
    if arm == 0 then break
  }
  if tag != 0 then {
    let width = byte (input.width tag / 8)
    if width > alignment then alignment = width
    offset = offset + int alignment
    bytes = bytes + int alignment
  }
  if bytes == 0 then bytes = 1
  placement.aligned bytes alignment, offset, int alignment
}

fn inline_value t ref types.Table, item types.Type -> bool = item.kind == types.Prog || inline_array item.kind || item.kind == types.Named || item.kind == types.Tuple || item.kind == types.Optional && !nullable t item

fn inline_size imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type -> int = {
  if item.kind == types.Optional then return option_size t item
  if item.kind == types.Prog then return 32
  if !inline_array item.kind then {
    if stack_record t item then return 0
    let bytes, _, _ = field_layout imports tree t item 0
    return bytes
  }
  let stride = stride_of t item
  if stride == 0 then return 0
  placement.array_bytes item (u32 stride)
}

fn owned_array t ref types.Table, item types.Type -> bool = item.kind == types.Fixed && int item.plain < t.layouts.len && t.layouts[int item.plain].flags & placement.HANDLE != 0

fn handle_buffer t ref types.Table, item types.Type -> bool = {
  if item.kind != types.Buffer && item.kind != types.Bound then return false
  let part = instance.outer t item.a
  part.kind == types.Task || endpoint part || cap_handle part || owns_fields t part || optional_handle t part
}

-- The stack copy, push, index and iterator must agree on
-- the stride. A fixed record travels by address, including
-- its padding. A holder would need a deep copy.
fn stride_of t ref types.Table, seq types.Type -> int = {
  let item = instance.outer t seq.a
  if (seq.kind == types.Fixed || seq.kind == types.View) && item.kind == types.Slice && plain_stride t (instance.outer t item.a) != 0 then return 16
  if split_buffer t seq || (seq.kind == types.Fixed || seq.kind == types.View || seq.kind == types.Slice) && item.kind == types.Named && int item.plain < t.layouts.len && !owns_fields t item && t.layouts[int item.plain].shape == placement.HELD then return int t.layouts[int item.plain].size
  if nullable t item && (instance.outer t item.a).kind == types.View then return 16
  if owned_array t seq then {
    let info = t.layouts[int item.plain]
    if info.shape != placement.FIXED || info.flags & (placement.OBJECT | placement.SLICE | placement.LINK) != 0 then return 0
    if !owned_array t item && !optional_record t item && !owns_fields t item && !optional_handle t item && !(item.kind == types.Optional && (instance.outer t item.a).kind == types.Task) then return 0
    return int info.size
  }
  if handle_buffer t seq then {
    if optional_handle t item then return 16
    if !owns_fields t item then return 8
    let row = t.layouts[int item.plain]
    if row.shape != placement.FIXED || row.flags & (placement.REFERENCE | placement.LINK | placement.SLICE | placement.OBJECT) != 0 then return 0
    return int row.size
  }
  plain_stride t item
}

-- An element that is copied as it is, and so has no slice of its own.
fn plain_stride t ref types.Table, item types.Type -> int = {
  let ty = scalar item.kind
  if input.scalar ty then return input.width ty / 8
  if relative_link t item then return 4
  if item.kind != types.Named && item.kind != types.Fixed && item.kind != types.Optional && item.kind != types.Bound then return 0
  let id = int item.plain
  if id >= t.layouts.len then return 0
  let field = t.layouts[id]
  if field.state < placement.COMPLETE || field.flags & placement.NONPLAIN - 1 - placement.LINK - placement.OBJECT != 0 || field.shape != placement.FIXED then return 0
  int field.size
}

-- The caller supplies storage for a reference argument.
fn sequence_ref t ref types.Table, value types.Type -> bool = {
  if value.kind != types.Ref then return false
  let seq = instance.outer t value.a
  counted seq.kind && stride_of t seq != 0
}

fn supported_ref imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type -> bool = {
  if item.kind != types.Ref then return false
  let target = instance.outer t item.a
  endpoint target || cap_handle target || input.scalar (scalar target.kind) || stack_record t target || (target.kind == types.Named || target.kind == types.Fixed || target.kind == types.Optional) && inline_size imports tree t target != 0
}

-- A fixed option stores the tag followed by its aligned payload.
-- An optional and a decoded value both place a payload after
-- a one-byte tag. Reject owning fields and links, which need
-- more than a byte copy.
fn payload_layout t ref types.Table, item types.Type -> int, int = {
  let ty = scalar item.kind
  if input.scalar ty then {
    let width = input.width ty / 8
    return width, width
  }
  if !inline_value t item || int item.plain >= t.layouts.len then return 0, 0
  let row = t.layouts[int item.plain]
  if row.state < placement.COMPLETE || row.shape != placement.FIXED || row.parts != 0 || row.size == 0 then return 0, 0
  if item.kind == types.Tuple && row.flags & (placement.HANDLE | placement.OBJECT) == 0 then return int row.size, int row.alignment
  if row.flags & placement.NONPLAIN - 1 - placement.LINK != 0 && (!owns_fields t item || row.flags & (placement.REFERENCE | placement.SLICE | placement.LINK | placement.OBJECT) != 0) then return 0, 0
  int row.size, int row.alignment
}

fn option_layout t ref types.Table, option types.Type -> int, int = some_layout t (instance.outer t option.a)

-- The width of a payload and its offset behind the tag. A view tied to
-- an owned handle moves with its record. Keep this internal representation
-- separate from a wire payload.
fn some_layout t ref types.Table, part types.Type -> int, int = {
  if nullable t part then return (if (instance.outer t part.a).kind == types.View then 16 else 8), 8
  if handle_role part != 0 || part.kind == types.Task then return 8, 8
  if part.kind == types.Tuple && int part.plain < t.layouts.len && t.layouts[int part.plain].parts != 0 then return int t.layouts[int part.plain].size, 8
  if owns_fields t part || optional_record t part then {
    let row = t.layouts[int part.plain]
    if row.state >= placement.COMPLETE && row.shape == placement.FIXED && row.alignment == 8 && row.flags & (placement.SLICE | placement.LINK | placement.OBJECT) == 0 then return int row.size, 8
  }
  payload_layout t part
}

fn narrow_offset t ref types.Table, binding u32, want types.Type -> int = {
  var ty = instance.outer t (binding - instance.NARROWED)
  var offset = 0
  while ty.kind == types.Optional && ty.plain != want.plain {
    if !nullable t ty then {
      let _, alignment = option_layout t ty
      if alignment == 0 then return 0
      offset = offset + alignment
    }
    ty = instance.outer t ty.a
  }
  if ty.plain == want.plain then offset else 0
}

fn payload_offset t ref types.Table, option types.Type -> int = {
  let _, offset = option_layout t option
  offset
}

fn option_size t ref types.Table, option types.Type -> int = {
  let width, offset = option_layout t option
  width + offset
}

-- A fixed array reference supplies its count at a view parameter
-- or a builtin byte operand (no declared parameter type).
-- A plain value can initialize an option. Schedule the tag before
-- evaluating the payload, just like an explicit Some constructor.
-- A relative link stores None as the zero displacement. LINK_STORE
-- consumes the address directly, without a tag or payload slot.
fn schedule_value t ref types.Table, inferred slice u32, stack ref buffer Step, depth int, node u32, want u32 -> int = {
  let item = storage_type t want
  let actual = instance.outer t inferred[int node]
  if (want == 0 || item.kind == types.View || item.kind == types.Slice) && actual.kind == types.Ref && (instance.outer t actual.a).kind == types.Fixed then {
    let pending = instance.save stack depth Step { 0, -3 - int inferred[int node] }
    return instance.save stack pending Step { node, 0 }
  }
  if item.kind != types.Optional || relative_link t item || actual.kind == types.Optional || actual.kind == types.Never then return instance.save stack depth Step { node, 0 }
  schedule_some stack depth node want
}

fn schedule_some stack ref buffer Step, depth int, node u32, want u32 -> int = {
  var top = instance.save stack depth Step { 0, -3 - int want }
  top = instance.save stack top Step { node, 0 }
  instance.save stack top Step { 0, -2 }
}

-- A negative origin is the local being moved into Some. Finish the
-- copy before retiring its owner, ahead of any later argument.
fn some f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type -> bool = {
  let handle = optional_handle t item
  let offset = if handle then 8 else payload_offset t item
  if offset == 0 then return false
  let size = if handle then 16 else option_size t item
  let dst = aggregate.slot f s size
  if !aggregate.transfer_bytes f s dst 0 size imports.clear imports.move then return false
  let value = take s
  let origin = s.origin[s.count]
  let length = s.extra[s.count]
  let tag = take s
  aggregate.store_value f s dst tag
  let addr = aggregate.address f s dst offset
  if nullable t (instance.outer t item.a) then {
    aggregate.store_value f s addr value
    if size - offset == 16 then {
      if length == 0 then return false
      aggregate.store_value f s (aggregate.address f s addr 8) length
    }
  } else if handle || (instance.outer t item.a).kind == types.Task || input.scalar (scalar (instance.outer t item.a).kind) then aggregate.store_value f s addr value else {
    if !aggregate.transfer_bytes f s addr value (size - offset) imports.clear imports.move then return false
  }
  if origin < 0 then {
    if handle then s.path.slots[-origin] = emit f s { op = CONST, ty = input.CAP } else s.path.slots[input.LOCALS - origin] = emit f s { op = CONST, ty = BOOL }
  }
  put s dst
  s.failed == 0
}

-- Save the tested option once for try and if let. A plain
-- boolean condition and a non-binding test need no temporary.
fn option_base f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, save bool -> int = {
  if optional_array t item || optional_record_stack t item then return take s
  let part = instance.outer t item.a
  let size = if handle_role part != 0 then 16 else if optional_handle t part then 24 else if owns_fields t part || optional_record t part then 8 + int t.layouts[int part.plain].size else option_size t item
  if size == 0 then return -1
  let base = take s
  if !save then return base
  let dst = aggregate.slot f s size
  if !aggregate.transfer_bytes f s dst base size imports.clear imports.move then return -1
  dst
}

fn present f ref Func, s ref Builder, address int -> int = {
  let null = emit f s { op = CONST, ty = PTR }
  emit f s { op = NE, ty = BOOL, a = address, b = null }
}

-- The address that takes_result describes, tested for None.
fn take_present f ref Func, s ref Builder -> int, int = {
  let address = take s
  put s (present f s address)
  address, 0
}

fn test_value f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, bind_value bool -> int, int = {
  if item.kind != types.Optional then return 0, 0
  if nullable t item then {
    let address = take s
    let length = s.extra[s.count]
    put s (present f s address)
    return address, length
  }
  let base = option_base f s imports t item bind_value
  if base < 0 then return -1, 0
  put s (aggregate.read f s base BOOL)
  base, 0
}

fn payload f ref Func, s ref Builder, t ref types.Table, item types.Type, base int -> int = {
  if nullable t item then return base
  let ty = representation t item.a
  let addr = aggregate.address f s base (if ty == input.CAP || optional_handle t (instance.outer t item.a) || owns_fields t (instance.outer t item.a) || optional_record t (instance.outer t item.a) then 8 else payload_offset t item)
  if input.wordvalue ty then aggregate.read f s addr ty else addr
}

-- Pattern bindings own their aggregate payload even when the
-- original option is changed in the arm.
fn bind_payload f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, base int, length int, local int, homes view byte, home int -> bool = {
  if optional_record_stack t item || optional_array t item then {
    if home <= 0 then return false
    let part = instance.outer t item.a
    let value = aggregate.address f s base 8
    if optional_array t item then {
      let why = fill_stack f s imports (imports.base + home) (stride_of t part) value (aggregate.read f s value INT) false
      if why.len != 0 then return false
    } else if !place_record f s imports part home value then return false
    homes[local] = byte home
    s.path.slots[local] = take s
    if optional_record t item then retain f s imports local part.plain
    return true
  }
  if nullable t (instance.outer t item.a) then {
    s.path.slots[local] = aggregate.read f s (aggregate.address f s base 8) PTR
    if option_size t item == 24 then s.path.slots[local + input.LOCALS] = aggregate.read f s (aggregate.address f s base 16) INT
    return true
  }
  let value = payload f s t item base
  if nullable t item || input.wordvalue (representation t item.a) then {
    s.path.slots[local] = value
    s.path.slots[local + input.LOCALS] = length
    return true
  }
  let part = instance.outer t item.a
  let size = if optional_handle t part then 16 else if owns_fields t part || optional_record t part then int t.layouts[int part.plain].size else option_size t item - payload_offset t item
  let dst = aggregate.slot f s size
  s.path.slots[local] = dst
  if !aggregate.transfer_bytes f s dst value size imports.clear imports.move then return false
  if owns_fields t part || owning_option t part then retain f s imports local part.plain
  true
}

-- The payload stays on the await's stack, which outlives the arm.
fn bind_taken f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, value int, local int = {
  s.path.slots[local] = value
  if optional_record t item then retain f s imports local (instance.outer t item.a).plain
}

-- Emit the tag before any payload expressions. Keep its value on
-- the operand stack while those expressions run.
fn begin_variant f ref Func, s ref Builder, tree ref types.Source, item types.Type, n parse.Node -> u32 = {
  let tag = enum_tag tree item
  if tag == 0 then return 0
  let bits, skip = variant tree n
  put s (emit f s { op = CONST, ty = tag, imm = bits })
  skip
}

-- A local choice converts its arms to the common inferred tuple.
-- Only a choice returned directly uses the caller's declared layout.
-- A return inside an expanded call uses that call's result
-- layout, even when the enclosing function also returns a tuple.
fn result_type tree ref types.Source, t ref types.Table, stack slice Step, inferred slice u32, node u32, output u32 -> types.Type = {
  var item = instance.outer t inferred[int node]
  if item.kind != types.Tuple then return item
  var i = stack.len
  while i > 0 {
    i = i - 1
    let step = stack[i]
    if step.node == 0 then continue
    match tree.nodes[int step.node].kind {
      parse.Return => {
        let target = tree.nodes[int step.node].d
        if target != 0 then return instance.outer t inferred[int target]
        break
      }
      parse.Block => {
        if step.phase < tree.nodes.len then return item
        let block = instance.outer t inferred[int step.node]
        if block.kind == types.Tuple then return block
        return item
      }
      parse.If | parse.IfLet | parse.Match => {
        let joined = instance.outer t inferred[int step.node]
        if joined.kind != types.Tuple then return item
        item = joined
      }
      _ => return item
    }
  }
  if output != 0 && (instance.outer t output).kind == types.Tuple then instance.outer t output else item
}

fn schedule_field tree ref types.Source, t ref types.Table, inferred slice u32, stack ref buffer Step, depth int, node u32, want u32 -> int = {
  let item = storage_type t want
  let actual = instance.outer t inferred[int node]
  let source = types.operand tree node
  let header = source.kind == parse.Name || source.kind == parse.Field || source.kind == parse.Prefix && tree.input.tokens[int source.token].kind == lex.Try
  if (item.kind == types.View || item.kind == types.Slice) && (actual.kind == types.Fixed || header && counted (instance.through t inferred[int node]).kind) then {
    let pending = instance.save stack depth Step { 0, -3 - int item.plain }
    return instance.save stack pending Step { node, 0 }
  }
  schedule_value t inferred stack depth node want
}

-- The last value of an expanded call's body, as its declared result.
-- A slice of a borrowed sequence is made from its header (discover_args).
fn schedule_tail tree ref types.Source, t ref types.Table, inferred slice u32, stack ref buffer Step, depth int, node u32, want u32 -> int = {
  let kind = (storage_type t want).kind
  if (kind == types.View || kind == types.Slice) && sequence_ref t (instance.outer t inferred[int node]) then {
    let pending = instance.save stack depth Step { 0, -3 - int inferred[int node] }
    return instance.save stack pending Step { node, 0 }
  }
  schedule_field tree t inferred stack depth node want
}

-- A construction leaves a handle that it takes by name with the name until
-- its fixed operands are evaluated. A later one can still map that Memory.
fn kept_handle tree ref types.Source, t ref types.Table, inferred slice u32, form parse.Node, item types.Type, node u32 -> bool = {
  let source = raw_operand tree node
  let value = instance.outer t inferred[int source]
  form.kind == parse.Construct && owns_fields t item && (cap_handle value || endpoint value) && tree.nodes[int source].kind == parse.Name
}

-- Schedule operands in reverse so implicit Some tags stay with
-- their payloads, including reordered named fields.
-- A counted tail initializes in place after the fixed operands.
-- The pending constructor carries its operand instead of an
-- enum field offset. Only the last written field can be a tail.
-- A later operand can change the source of a fixed field
-- before we place the enclosing record on its stack.
-- A field that holds slices itself waits until nested builds it.
fn schedule_fields s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int, fields ref buffer u32, item types.Type, n parse.Node, start u32 -> str = {
  var count = 0
  var arg = n.a
  while arg != 0 {
    count = instance.save fields count arg
    arg = tree.nodes[int arg].next
  }
  let resume = copy depth - 1
  let plain = t.items[int item.plain]
  let held = stack_record t item && t.layouts[int item.plain].shape == placement.HELD
  while count > 0 {
    count = count - 1
    let node = fields[count]
    let field = tree.nodes[int node]
    let named = field.kind == parse.Named
    let ordinal = if named then targets[int node] else u32 (count + 1)
    if plain.first == 0 || ordinal == 0 || start + ordinal > plain.count then return "missing field position"
    let want = imports.fields[int (plain.first + start + ordinal - 1)]
    let operand = if named then field.a else node
    if held && stack_record t (instance.outer t want) then continue
    if plain.kind != types.Tuple && instance.stack_sequence (instance.outer t want).kind then {
      if start + ordinal != plain.count && enum_tag tree item == 0 || !stack_record t item then return "unsupported tail order"
      stack[resume].phase = int operand + 1
    } else {
      let part = instance.outer t want
      if !kept_handle tree t inferred n item operand then mark_owner s t (copy depth) want
      if stack_record t item && inline_value t part && !stack_record t part && !relative_link t part then depth = instance.save stack (copy depth) Step { 0, -3 - t.items.len - int want }
      depth = schedule_field tree t inferred stack (copy depth) operand want
    }
  }
  ""
}

-- Local stacks are relative to this function. A negative home names
-- the absolute stack of a global, shared by every caller.
fn place_record f ref Func, s ref Builder, imports ref Imports, item types.Type, home int, src int -> bool = {
  if home == 0 || imports.base % input.STACKS + home > input.STACKS || int item.plain >= imports.descriptors.len then return false
  let descriptor = int imports.descriptors[int item.plain]
  let slot = if home < 0 then 0 - home else imports.base + home
  descriptor >= layout.FIRST && holder.local f s imports.desc imports.place descriptor (slot - 1) src
}

-- A slice borrowed from a record or a fixed array outlives an assignment
-- of the whole value. The new elements go behind the old ones on the same
-- stack, as they do when the assignment is through a reference. An option
-- takes a record without its Some.
fn replace_holder f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, wraps bool, dst int, src int -> bool = {
  let part = if wraps then instance.outer t item.a else item
  let descriptor = int imports.descriptors[int part.plain]
  if wraps then aggregate.store_value f s dst (emit f s { op = CONST, ty = BOOL, imm = 1 })
  descriptor >= layout.FIRST && holder.assign_with f s imports.desc imports.assign descriptor (if wraps then aggregate.address f s dst 8 else dst) src
}

-- Addressable owners keep their slots. Their live flags
-- record the move. Raw handles use a null value for cleanup.
-- Capturing an optional argument can already have moved it.
fn move_field f ref Func, s ref Builder, tree ref types.Source, arg u32 -> bool = {
  let field = tree.nodes[int arg]
  let value = tree.nodes[int (raw_operand tree (if field.kind == parse.Named then field.a else arg))]
  if value.kind != parse.Name || lex.same (types.spelling tree value) "None" then return true
  let slot = tree.refs[int value.token]
  if slot <= ADDRESS || slot > ADDRESS + u32 input.LOCALS then return false
  let local = int (slot - ADDRESS)
  let flag = s.path.slots[local + input.LOCALS]
  if flag != 0 && f.values[flag].ty == BOOL then {
    if f.values[flag].op != CONST || f.values[flag].imm != 0 then consume_owner f s tree value
  } else s.path.slots[local] = emit f s { op = CONST, ty = input.CAP }
  true
}

fn store_part f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, dst int, offset int, ordinal u32, arg u32, i int, placed bool -> str = {
  let addr = aggregate.address f s dst offset
  let part = int imports.fields[int (t.items[int item.plain].first + ordinal - 1)]
  if item.kind == types.Tuple && t.layouts[part].shape >= placement.SIZED then {
    aggregate.store_value f s addr s.stack[i]
    return ""
  }
  if relative_link t t.items[part] then {
    let field = tree.nodes[int arg]
    let value = if field.kind == parse.Named then tree.nodes[int field.a] else field
    if value.kind != parse.Name || !lex.same (types.spelling tree value) "None" then return "expected empty link"
    aggregate.store_value f s addr (emit f s { op = CONST, ty = input.I32 })
    return ""
  }
  if instance.stack_sequence t.items[part].kind then return "unsupported tail initializer"
  if t.items[part].kind == types.Slice && item.kind == types.Named then {
    if !holder.keep_slice f s imports.keep addr s.stack[i] s.extra[i] (stride_of t t.items[part]) then return "slice field capacity"
  } else if stack_record t t.items[part] then {
    let ty = int imports.descriptors[part]
    if ty < layout.FIRST || !holder.assign_with f s imports.desc imports.assign ty addr s.stack[i] then return "nested record capacity"
  } else if inline_value t t.items[part] then {
    if !aggregate.transfer_bytes f s addr s.stack[i] (int t.layouts[part].size) imports.clear imports.move then return "nested field capacity"
    if placed && optional_handle t t.items[part] && !move_field f s tree arg then return "expected local handle"
  } else {
    aggregate.store_value f s addr s.stack[i]
    if placed && (cap_handle t.items[part] || endpoint t.items[part]) && !move_field f s tree arg then return "expected local handle"
    if representation t (u32 part) == input.STR then {
      if s.extra[i] == 0 then return "missing field length"
      aggregate.store_value f s (aggregate.address f s addr 8) s.extra[i]
    }
  }
  ""
}

-- Evaluate the written operands before clearing the destination.
-- Named initializers carry the checked field position in targets.
-- A constructor assigned through a reference reuses its
-- destination after evaluating the fixed operands.
fn construct f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, targets slice u32, n parse.Node, start u32, home int -> str = {
  let head = if n.kind == parse.Name || item.kind == types.Tuple then u32 0 else n.a
  if owns_fields t item && !stack_record t item then {
    let plain = t.items[int item.plain]
    var field = head
    var ordinal = u32 0
    while field != 0 {
      let arg = tree.nodes[int field]
      ordinal = if arg.kind == parse.Named then targets[int field] else ordinal + 1
      if ordinal == 0 || ordinal > plain.count then return "missing handle field"
      let part = t.items[int imports.fields[int (plain.first + ordinal - 1)]]
      if (cap_handle part || endpoint part || optional_handle t part) && !move_field f s tree field then return "expected local handle"
      field = arg.next
    }
  }
  var dst = 0
  if stack_record t item then {
    if home > int ADDRESS then {
      dst = s.path.slots[home - int ADDRESS]
      let bytes, _, _ = field_layout imports tree t item t.items[int item.plain].count
      if bytes == 0 || !aggregate.transfer_bytes f s dst 0 bytes imports.clear imports.move then return "record reset capacity"
    } else {
      if !place_record f s imports item home 0 then return "record capacity"
      dst = take s
    }
  } else {
    let bytes = inline_size imports tree t item
    if bytes == 0 then return "unsupported constructor"
    dst = aggregate.slot f s bytes
    if !aggregate.transfer_bytes f s dst 0 bytes imports.clear imports.move || s.failed != 0 then return "constructor capacity"
  }
  let tagged = enum_tag tree item != 0
  let count = if item.kind == types.Tuple then t.items[int item.plain].count else boot.count tree head
  var position = if home == 0 then start else u32 0
  let tail = home != 0 && start != 0
  if home != 0 && tagged then {
    let bits, skip = variant tree n
    position = skip
    aggregate.store_value f s dst (emit f s { op = CONST, ty = enum_tag tree item, imm = bits })
  }
  let saved = tagged && home == 0
  let first = s.count - int count + (if tail then 1 else 0)
  if first < 0 || saved && first == 0 then return "missing field value"
  if saved then aggregate.store_value f s dst s.stack[first - 1]
  var arg = head
  for i in first..s.count {
    if tail && tree.nodes[int arg].kind == parse.Named && tree.nodes[int arg].a == start then arg = tree.nodes[int arg].next
    let field = tree.nodes[int arg]
    let ordinal = if field.kind == parse.Named then targets[int arg] else u32 (i - first + 1)
    let size, offset, _ = field_layout imports tree t item (position + ordinal)
    if ordinal == 0 || size == 0 then return "missing field position"
    let why = store_part f s imports tree t item dst offset (position + ordinal) arg i (home != 0)
    if why.len != 0 then return why
    arg = field.next
  }
  s.count = if saved then first - 1 else first
  put s dst
  ""
}

-- The pending conversion takes the original bytes, even when a
-- later constructor operand writes through another view of them.
fn lends_view t ref types.Table, stack slice Step -> bool = {
  if stack.len == 0 then return false
  let next = stack[stack.len - 1]
  let id = -3 - next.phase
  if next.node != 0 || id < 0 || id >= t.items.len then return false
  let target = storage_type t (u32 id)
  let kind = if target.kind == types.Optional then (storage_type t target.a).kind else target.kind
  kind == types.View || kind == types.Slice
}

-- Only a projection or an implicit view needs a length.
-- Globals accept a direct zero. The shared copy pass redirects
-- temporary clears once it can see every use, including joins.
-- Other arguments may still be scheduled above their call.
-- Iterating a counted value captures its bytes. A named
-- buffer stays live, including mutations in the loop body.
-- A block or choice owns its borrowed result until the statement
-- ends. Each block leaves a scope restore above the consumer.
-- An if arm has its own restore, even without a block.
-- The tag, payload and constructor scheduled by schedule_value
-- belong to one later argument.
-- A tuple element is captured before the next operand unless the
-- declared result borrows its storage as a view or slice.
-- A push evaluates its fixed element before the destination.
-- Spawn copies its last argument immediately into the new
-- context. Earlier operands must survive later side effects.
-- The child schema check runs immediately after this value.
-- Count the remaining arguments beyond it for capture.
-- A call that never runs has no target. Its operands are only dropped,
-- so an owner keeps the value it had.
-- The slices of a held array point into its own stack. A copy of
-- its slots alone would lose them, so it goes by address, as a record.
fn inline_result f ref Func, s ref Builder, imports ref Imports, targets slice u32, tree ref types.Source, stack slice Step, t ref types.Table, item types.Type, source int, choice bool -> str = {
  if inline_array item.kind && source != 0 && lends_view t stack then {
    if item.kind == types.Fixed then putwide s source (aggregate.literal f s (int item.b)) else {
      let data, length = aggregate.counted f s source
      putwide s data length
    }
    return ""
  }
  var next = stack.len
  var later = 0
  var scopes = 0
  while next > 0 {
    let pending = stack[next - 1]
    if pending.node == 0 && pending.phase == -2 then {
      next = next - 3
      later = later + 1
    } else if pending.node == 0 && pending.phase <= -3 then {
      next = next - 1
    } else if pending.phase >= 2 && tree.nodes[int pending.node].kind == parse.Prefix && tree.input.tokens[int tree.nodes[int pending.node].token].kind == lex.Spawn then {
      next = next - 1
    } else if pending.node == 0 && pending.phase >= 0 then {
      next = next - 1
      scopes = scopes + 1
    } else if pending.phase == tree.nodes.len + 1 && tree.nodes[int pending.node].kind == parse.Block then {
      next = next - 1
    } else if pending.phase == 0 then {
      next = next - 1
      later = later + 1
    } else break
  }
  let bytes = inline_size imports tree t item
  if bytes == 0 then return "unsupported inline value"
  let step = if next == 0 then Step { } else stack[next - 1]
  let parent = resolve.invocation tree.nodes tree.nodes[int step.node]
  var discard = step.phase < 0
  if !discard && parent.kind == parse.Global && next == stack.len then {
    put s source
    return ""
  }
  var capture = !discard && parent.kind == parse.For && (choice || scopes != 0 || item.kind == types.Bound && (types.operand tree parent.a).kind != parse.Name)
  if !discard && later != 0 && (parent.kind == parse.Construct || parent.kind == parse.Assign) then capture = true
  if !discard && parent.kind == parse.Assign && owns_fields t item && tree.nodes[int parent.a].kind == parse.Name && tree.nodes[int parent.b].kind == parse.Name then capture = true
  var borrowed = false
  if !discard && parent.kind == parse.Multi then {
    let result = t.items[step.phase - 1]
    if result.first == 0 || later >= int result.count then return "missing tuple field"
    let kind = t.items[int imports.fields[int result.first + int result.count - later - 1]].kind
    borrowed = kind == types.Slice || kind == types.View
    capture = !borrowed && later != 0
  }
  if !discard && parent.kind == parse.Call then {
    let head = tree.nodes[int parent.a]
    let member = compiler.fold.declaration tree head
    let pushing = tree.refs[int head.token] == 0 && lex.same (types.spelling tree head) "push"
    borrowed = !pushing && !encoding tree parent && !(item.kind == types.Fixed && member < 0 && lex.same (types.spelling tree head) "send")
    if pushing && later != 0 then capture = true
    if item.kind != types.Tuple && later == 1 && intrinsic tree head == input.WRITE_BYTES then capture = true
    if member >= 0 && tree.nodes[int tree.definitions[member].node].c != 0 then {
      let target = int targets[int step.node]
      if target == 0 then {
        capture = owner t item.plain
        discard = !capture
      } else {
        if target < 2 || target > imports.signatures.len then return "missing array callee"
        let signature = imports.signatures[target - 1].ty
        var param = t.items[int signature].a
        let index = int (types.count t param) - later - 1
        if index < 0 then return "missing array parameter"
        for _ in 0..index { param = t.items[int param].b }
        let formal = instance.outer t t.items[int param].a
        borrowed = !inline_value t formal
        capture = formal.kind != types.Tuple && !borrowed && (later != 0 || tree.nodes[int step.node].kind == parse.Call)
      }
    }
  }
  let held = item.kind == types.Fixed && stack_record t item
  var base = source
  if base == 0 || capture && !held then {
    base = aggregate.slot f s bytes
    if !aggregate.transfer_bytes f s base source bytes imports.clear imports.move then return "array capture capacity"
  }
  if discard || capture || !inline_array item.kind then put s base else if next == 0 || parent.kind == parse.Return then {
    if f.result == input.STR && source != 0 then {
      if item.kind == types.Fixed then putwide s base (aggregate.literal f s (int item.b)) else {
        let data, length = aggregate.counted f s base
        putwide s data length
      }
    } else {
      if f.result < layout.FIRST then return "expected array result"
      put s base
    }
  } else {
    let wide = match parent.kind {
      parse.Let | parse.For | parse.Construct | parse.Global | parse.Case => false
      parse.Block => if s.top != 0 && s.frames[s.top - 1].inlined then s.frames[s.top - 1].ty == input.STR else f.result == input.STR
      parse.Assign => (types.operand tree parent.a).kind == parse.Index
      parse.If | parse.IfLet | parse.Match | parse.Select => s.top != 0 && s.frames[s.top - 1].ty == input.STR
      parse.Multi | parse.Call => borrowed
      parse.Panic | parse.Field | parse.Index => true
      _ => { return "unsupported array use" }
    }
    let block = scopes > (if parent.kind == parse.If || parent.kind == parse.IfLet || parent.kind == parse.Match then 1 else 0)
    if wide && (choice || block) && source != 0 && !held then {
      base = aggregate.slot f s bytes
      if !aggregate.transfer_bytes f s base source bytes imports.clear imports.move then return "array choice capacity"
    }
    if !wide then put s base else if item.kind == types.Bound then {
      let data, length = aggregate.counted f s base
      putwide s data length
    } else putwide s base (aggregate.literal f s (int item.b))
  }
  ""
}

-- Resolve the implicit printer edges after visiting all operands,
-- in the same order as the calls that consume them.
fn printer t ref types.Table, id u32 -> int = {
  if id == 0 then return resolve.PRINTERS - 1
  let name = resolve.printer (instance.through t id).kind
  for i in 0..resolve.PRINTERS - 1 { if lex.same (resolve.printer_name i) name then return i }
  -1
}

-- All arguments have finished evaluating, including nested prints.
-- Reuse the first consumed slot for each call, in source order.
-- Unpacking uses extra stack slots. Preserve later print arguments.
fn print_values f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, first u32 -> str = {
  let count = int (boot.count tree first)
  if count > s.count then return "missing print arguments"
  if !imports.source_print && imports.builtin[input.ENDPRINT] == 0 then return "unsupported prelude printer"
  let start = s.count - count
  if imports.unpack == 0 then s.count = start
  var arg = first
  for i in start..start + count {
    let item = instance.through t inferred[int arg]
    let kind = if (inline_array item.kind || instance.stack_sequence item.kind) && (instance.outer t item.a).kind == types.Byte then input.STR else representation t item.plain
    if kind <= 0 || kind >= imports.printers.len then return "unsupported print argument"
    let value = if (instance.outer t inferred[int arg]).kind == types.Ref && input.scalar kind then aggregate.read f s s.stack[i] kind else s.stack[i]
    var dest = imports.printers[kind]
    if imports.source_print then {
      let index = printer t inferred[int arg]
      if index < 0 then return "unsupported print argument"
      dest = imports.local_printers[index]
      if dest <= 1 || dest > imports.signatures.len then return "missing prelude printer"
      let signature = t.items[int imports.signatures[dest - 1].ty]
      let param = signature.a
      if param == 0 || t.items[int param].b != 0 || signature.b != 0 then return "unsupported printer signature"
      let formal = instance.outer t t.items[int param].a
      if kind == input.STR && (formal.kind != types.Slice || (instance.outer t formal.a).kind != types.Byte) then return "unsupported printer parameter"
      let want = representation t t.items[int param].a
      if want == kind then putwide s value s.extra[i] else if input.numeric kind && input.numeric want then convert f s want value else return "unsupported printer parameter"
    } else if kind == input.F32 then put s (emit f s { op = CONVERT, ty = input.F64, a = value }) else putwide s value s.extra[i]
    if !imports.source_print && kind == input.STR && !holder.unpack_with f s imports.unpack (s.count - 1) then return "print slice capacity"
    if dest == 0 then return "unsupported prelude printer"
    if !invoke f s dest 1 input.UNIT then return "call capacity"
    arg = tree.nodes[int arg].next
  }
  s.count = start
  let flush = if imports.source_print then imports.local_printers[resolve.PRINTERS - 1] else imports.builtin[input.ENDPRINT]
  if imports.source_print then {
    if flush <= 1 || flush > imports.signatures.len then return "missing prelude printer"
    let signature = t.items[int imports.signatures[flush - 1].ty]
    if signature.a != 0 || signature.b != 0 then return "unsupported printer signature"
  }
  if flush == 0 || !invoke f s flush 0 input.UNIT then return "call capacity"
  ""
}

fn service word str -> int = {
  if lex.same word "sendraw" then return input.SEND_RAW
  if lex.same word "send" then return input.SEND_WORD
  if lex.same word "recv" then return input.RECV_WORD
  if lex.same word "yield" then return input.YIELD_TASK
  if lex.same word "memcreate" then return input.MEM_CREATE
  if lex.same word "map" then return input.MEM_MAP
  if lex.same word "lend" then return input.LEND
  if lex.same word "memsize" then return input.MEM_SIZE
  if lex.same word "clone" then return input.CAP_CLONE
  if lex.same word "nop" then return input.NOP
  if lex.same word "cpuTicks" then return input.TICKS
  if lex.same word "cpuHz" then return input.HZ
  if lex.same word "monotime" then return input.CLOCK
  if lex.same word "walltime" then return input.WALLTIME
  if lex.same word "write" then return input.OUT
  if lex.same word "randombytes" then return input.RANDOM
  if lex.same word "erasebytes" then return input.ERASE
  if lex.same word "print" then return input.PRINT
  0
}

-- Only calls that need no argument evaluation can share a doorbell.
fn pushable tree ref types.Source, id u32, keep_last bool -> int = {
  if id == 0 then return 0
  let n = tree.nodes[int id]
  if n.kind != parse.Call then return 0
  let head = tree.nodes[int n.a]
  if head.kind != parse.Name || tree.refs[int head.token] != 0 then return 0
  let op = service (types.spelling tree head)
  if op == input.NOP then return if keep_last && n.next == 0 then 0 else input.PUSH
  if op != input.OUT && op != input.PRINT || n.b == 0 then return 0
  var arg = n.b
  while arg != 0 {
    let a = types.operand tree arg
    if a.kind != parse.String && !instance.string_constant tree a then return 0
    arg = a.next
  }
  input.PUSHWRITE
}

-- A lone call is synchronous. A longer run can still stop before
-- the last nop when that call supplies the value of the block.
fn batch f ref Func, s ref Builder, pool ref Pool, tree ref types.Source, imports ref Imports, child u32, keep_last bool, top bool -> u32, str = {
  var id = child
  var op = pushable tree id keep_last
  if op == 0 || pushable tree tree.nodes[int id].next keep_last == 0 then return 0, ""
  loop {
    let call = tree.nodes[int id]
    if op == input.PUSHWRITE then {
      let why = text f s pool tree call.b true
      if why.len != 0 then return 0, why
      if !holder.unpack_with f s imports.unpack (s.count - 1) then return 0, "write slice capacity"
    }
    if !invoke f s imports.builtin[op] (if op == input.PUSH then 0 else 1) input.UNIT then return 0, "call capacity"
    op = pushable tree call.next keep_last
    if op == 0 then break
    id = call.next
    if top then s.site = s.site + 1
  }
  if !invoke f s imports.builtin[input.FLUSH] 0 input.UNIT then return 0, "call capacity"
  id, ""
}

fn nop_loop tree ref types.Source, block u32 -> bool = {
  var id = tree.nodes[int block].b
  if id == 0 then return false
  while id != 0 {
    if pushable tree id false != input.PUSH then return false
    id = tree.nodes[int id].next
  }
  true
}

-- Ignore the result of every nop in a loop body and flush once
-- on loop exit. A break in the condition takes that exit even if
-- the body is unreachable. A checked nop stays synchronous.
fn loop_body f ref Func, s ref Builder, tree ref types.Source, imports ref Imports, block u32, stack ref buffer Step, depth int -> int = {
  let pushed = f.entry == 0 && nop_loop tree block
  if pushed then stack[depth - 1].phase = 4
  if s.path.current == 0 then return depth
  if !pushed then return schedule stack depth block s.count true
  var id = tree.nodes[int block].b
  while id != 0 {
    if !invoke f s imports.builtin[input.PUSH] 0 input.UNIT then return -1
    id = tree.nodes[int id].next
  }
  depth
}

fn global_string f ref Func, s ref Builder, offset int, ptr ref int, length ref int = {
  let base = emit f s { op = GLOBAL, ty = PTR, imm = offset - 1 }
  ptr = aggregate.read f s base PTR
  length = aggregate.read f s (aggregate.address f s base 8) INT
}

-- A small slice can be packed into the two words of the value.
-- Decode it at each length test and load, retaining the original
-- pair for the next iteration when the iterable is an expression.
fn unpack_iteration f ref Func, s ref Builder, symbol int, base int, length int -> int, int = {
  putwide s base length
  if !holder.unpack_with f s symbol (s.count - 1) then return 0, 0
  let data = take s
  data, s.extra[s.count]
}

-- Allocate hidden counters from the high end of the local slots.
-- The checked binding numbers in the body stay unchanged.
-- Capture the initial extent once and read elements at each turn.
-- An array expression supplies a view once. A local array
-- supplies its fixed count at the bound and again at the load.
-- A slice variable can be rebound to a shorter slice in the body.
-- Slice offsets are relative to the field. Rebase them while copying
-- the value, before the body can mutate the original element.
fn iterate f ref Func, s ref Builder, imports ref Imports, seq types.Type, part types.Type, home int, element int, stride int, local int, global_slot int, binding int, index int, lastset ref arr input.BINDINGS int, start int -> bool = {
  if stride == 0 then return false
  var base = 0
  var length = 0
  if global_slot == 0 then {
    base = take s
    length = if seq.kind == types.Fixed && local == 0 then aggregate.literal f s (int seq.b) else s.extra[s.count]
  }
  if counted seq.kind && length != 0 then return false
  var header = base
  s.path.slots[index] = aggregate.literal f s 0
  if global_slot != 0 then global_string f s global_slot base length
  if seq.kind == types.Fixed && local != 0 then length = aggregate.literal f s (int seq.b)
  if counted seq.kind then {
    let _, initial = aggregate.counted f s header
    length = initial
  }
  let packed = seq.kind == types.Slice && imports.unpack != 0
  var limit = length
  if packed then {
    let _, count = unpack_iteration f s imports.unpack base length
    if count == 0 then return false
    limit = count
  }
  loophead f s s.frames[s.top - 1] index lastset start
  if seq.kind == types.Buffer && local != 0 then header = s.path.slots[local]
  let i = s.path.slots[index]
  let cond = emit f s { op = LT, ty = BOOL, a = i, b = limit }
  looptest f s s.frames[s.top - 1] cond
  if seq.kind == types.Slice || counted seq.kind then {
    if counted seq.kind then {
      let _, current = aggregate.counted f s header
      length = current
    } else if local != 0 then {
      base = s.path.slots[local]
      length = s.path.slots[local + input.LOCALS]
    } else if global_slot != 0 then global_string f s global_slot base length
    var bound = length
    if packed then {
      let _, count = unpack_iteration f s imports.unpack base length
      if count == 0 then return false
      bound = count
    }
    put s (emit f s { op = GE, ty = BOOL, a = i, b = bound })
    s.top = instance.save s.frames s.top Frame { }
    branch f s s.frames[s.top - 1] input.UNIT
    if !escape f s input.BREAK then return false
    other f s s.frames[s.top - 1]
    s.top = s.top - 1
    join f s s.frames[s.top]
  }
  if seq.kind == types.Fixed && local != 0 then length = aggregate.literal f s (int seq.b)
  if global_slot != 0 then global_string f s global_slot base length
  if counted seq.kind then {
    let data, current = aggregate.counted f s header
    length = current
    base = data
  } else if packed then {
    let data, current = unpack_iteration f s imports.unpack base length
    if current == 0 then return false
    base = data
    length = current
  }
  put s i
  let ptr = aggregate.element f s base length stride
  if element == input.STR then {
    put s ptr
    if !invoke f s imports.borrow 1 input.STR then return false
    s.path.slots[binding] = take s
    s.path.slots[binding + input.LOCALS] = s.extra[s.count]
  } else if input.scalar element then s.path.slots[binding] = aggregate.read f s ptr element else if home != 0 then {
    if !place_record f s imports part home ptr then return false
    s.path.slots[binding] = take s
  } else {
    let dst = aggregate.slot f s stride
    if !aggregate.transfer_bytes f s dst ptr stride imports.clear imports.move then return false
    s.path.slots[binding] = dst
  }
  true
}

-- An SSA constant carries the low 64 bits in a signed word.
-- Form the minimum signed value without overflowing its magnitude.
fn literal_bits bits u64, negative bool -> int = {
  if negative && bits != 0 then return -1 - int (bits - 1)
  if bits > 0x7fffffffffffffff then return -1 - int (0xffffffffffffffff - bits)
  int bits
}

-- Integer tokens and folded units enter the floating path as
-- binary64 values. Decimal tokens are rounded directly to width.
fn float_bits value float, ty int -> u64 = {
  if ty == input.F64 then return decimal.bits value
  var bytes = arr 4 byte
  store bytes 0 (f32 value)
  u64 (load u32 bytes 0)
}

-- Each statement releases its temporaries. On block exit
-- the result can still read a local stack, even through a call
-- or a scalar projection. Only the departing locals are retired.
-- A block that lends keeps them all, since its value can be one of them.
-- An inlined call's scope can have the stack of the binding that the call
-- initializes, which returns reach by the block.
type Scope = rec
  before u64,
  owned u64,
  held u64,
  block u32,
  result u16,
  wide bool,
  lends bool,
  home u32

-- A sequence constructed for an argument lasts through
-- the statement. Its stack belongs to no local binding.
const TEMPORARY u32 = 0xffffffff

-- Among uses of a sequence name, distinguish the address
-- of its header from a projection to data and length.
const SEQUENCE_DATA u32 = 0x40000000

const BORROW_HANDLE u32 = 0x20000000

-- A value that lowers to a place is copied to the stack in the low bits as
-- soon as it is evaluated: a new value for an argument, or a sequence that a
-- branch or return gives to a binding.
const SETTLED_VALUE u32 = 0x10000000

fn take_stack scopes view Scope, binding u32, active ref u64, need ref int -> u32 = {
  var mask = u64 1
  for i in 0..input.STACKS {
    if copy active & mask == 0 then {
      active = copy active | mask
      if binding != TEMPORARY then {
        if scopes.len == 0 then return 0
        let scope = ref scopes[scopes.len - 1]
        scope.owned = scope.owned | mask
        if binding != 0 && u32 scope.result == binding then scope.held = scope.held | mask
      }
      if copy need <= i then need = i + 1
      return u32 (i + 1)
    }
    mask = mask << 1
  }
  0
}

-- A returned sequence lives on the callee's stacks until its
-- caller copies it. A named result already has a header.
-- Preserve the callee until discovery reaches this operand.
-- A whole result keeps its header after copying to our stack.
fn sequence_source tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, node u32 -> bool = {
  let id = instance.sequence_tail tree node
  if id == 0 then return false
  let actual = types.operand tree id
  let unwrapped = actual.kind == parse.Prefix && tree.input.tokens[int actual.token].kind == lex.Try && optional_array t (instance.outer t inferred[int actual.a])
  if actual.kind == parse.Name || unwrapped || actual.kind == parse.Field && instance.stack_sequence (instance.outer t inferred[int id]).kind || encoding tree actual || receive tree actual != 0 then {
    push writes Write { id, ADDRESS }
  } else if actual.kind == parse.Call && tree.refs[int tree.nodes[int actual.a].token] != 0 then {
    targets[int id] = targets[int id] | ADDRESS
  } else if actual.kind == parse.Prefix && tree.input.tokens[int actual.token].kind == lex.Copy && (representation t inferred[int actual.a] == input.STR || sequence_ref t (instance.outer t inferred[int actual.a])) then {
    targets[int id] = TEMPORARY
  } else if actual.kind == parse.Call && tree.refs[int tree.nodes[int actual.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int actual.a]) "buffer" then {
    targets[int id] = TEMPORARY
  } else return false
  let _ = lend_home tree targets node 0
  true
}

fn sequence_choice tree ref types.Source, node u32 -> bool = {
  let kind = tree.nodes[int node].kind
  kind == parse.If || kind == parse.IfLet || kind == parse.Match || kind == parse.Select
}

-- These leave their value on a stack of the initializer. A global keeps a copy.
fn branches tree ref types.Source, node u32 -> bool = tree.nodes[int node].kind == parse.Block || sequence_choice tree node

-- The scope of the inlined call that a return leaves.
fn inlined_scope scopes slice Scope, node u32 -> int = {
  for i in 0..scopes.len {
    if scopes[scopes.len - i - 1].block == node then return scopes.len - i - 1
  }
  -1
}

-- The value of a return from an inlined call is read after its statement and
-- its block have ended. Keep every stack that the value can lie on. An
-- argument's value is copied before the next operand and needs them no longer,
-- but then they only cost the statement a stack for each argument.
fn hold_return scope ref Scope, active u64 = { scope.held = scope.held | active ^ scope.before }

fn array_message t ref types.Table, port types.Type -> bool = {
  let item = instance.outer t port.a
  item.kind == types.Array && stride_of t item != 0
}

fn receive_port tree ref types.Source, call parse.Node -> u32 = {
  if call.kind != parse.Call then return 0
  let head = tree.nodes[int call.a]
  if tree.refs[int head.token] == 0 && lex.same (types.spelling tree head) "recv" then call.b else 0
}

fn receive tree ref types.Source, n parse.Node -> u32 = {
  if n.kind != parse.Prefix || tree.input.tokens[int n.token].kind != lex.Try then return 0
  receive_port tree tree.nodes[int n.a]
}

fn encoding tree ref types.Source, n parse.Node -> bool = {
  if n.kind != parse.Call then return false
  let head = tree.nodes[int n.a]
  tree.refs[int head.token] == 0 && lex.same (types.spelling tree head) "encode"
}

-- Number a call before its arguments, even though the checker
-- finishes the arguments first. If an argument never returns, only
-- visit the prefix through that argument. There is no call to emit.
-- Record the last assignment by binding, since slots are reused.
-- With no callees, leave unsupported expressions to lowering.
-- A dead suffix may never need them.
-- Builtin names can be shadowed. Select a device operation only
-- for a resolved bodyless declaration with its checked signature.
fn intrinsic tree ref types.Source, head parse.Node -> int = {
  let refid = tree.refs[int head.token]
  if refid == 0 then {
    let word = types.spelling tree head
    if lex.same word "recordmount" then return input.RECORD_MOUNT
    if lex.same word "recordstage" then return input.RECORD_STAGE
    if lex.same word "recordedit" then return input.RECORD_EDIT
    if lex.same word "recordeditread" then return input.RECORD_EDIT_READ
    if lex.same word "recordadopt" then return input.RECORD_ADOPT
    if lex.same word "recordwrite" then return input.RECORD_WRITE
    if lex.same word "recordread" then return input.RECORD_READ
    if lex.same word "recordhash" then return input.RECORD_HASH
    if lex.same word "recordhashstep" then return input.RECORD_HASH_STEP
    if lex.same word "recordfinish" then return input.RECORD_FINISH
    if lex.same word "recordpublish" then return input.RECORD_PUBLISH
    if lex.same word "recordretry" then return input.RECORD_RETRY
    if lex.same word "recorddrop" then return input.RECORD_DROP
    if lex.same word "recordgrant" then return input.RECORD_GRANT
    if lex.same word "recordmap" then return input.RECORD_MAP
    if lex.same word "memread" then return input.MEM_READ
    if lex.same word "memwrite" then return input.MEM_WRITE
    if lex.same word "sha256" then return input.SHA
    if lex.same word "load" then return input.READ_BYTES
    if lex.same word "store" then return input.WRITE_BYTES
    return 0
  }
  if refid >= 0x80000000 then return 0
  let d = tree.definitions[types.member tree.definitions (refid - 1)]
  if tree.nodes[int d.node].c != 0 then return 0
  let name = tree.input.source[d.name..d.end]
  if lex.same name "std.input.write" then return input.INPUT_WRITE
  if lex.same name "std.instance.inspect" then return input.INSTANCE_INSPECT
  if lex.same name "std.instance.identity" then return input.INSTANCE_IDENTITY
  if lex.same name "std.instance.open_boot" then return input.INSTANCE_OPEN_BOOT
  if lex.same name "std.instance.start" || lex.same name "std.instance.start0" then return input.INSTANCE_START
  if lex.same name "std.instance.start_program" then return input.INSTANCE_START_PROGRAM
  if lex.same name "std.instance.group0" then return input.INSTANCE_GROUP
  if lex.same name "std.instance.finish" then return input.TAKE_GROUP
  if lex.same name "std.instance.stop" then return input.INSTANCE_STOP
  if lex.same name "std.instance.spaces" then return input.INSTANCE_SPACES
  if lex.same name "std.instance.changes" then return input.INSTANCE_CHANGES
  if lex.same name "std.space.read" then return input.SPACE_READ
  if lex.same name "std.space.write" then return input.SPACE_WRITE
  if lex.same name "std.binary_cache.read" then return input.CACHE_READ
  if lex.same name "std.binary_cache.assets" then return input.CACHE_ASSETS
  if lex.same name "std.display.info" then return input.DISPLAY_INFO
  if lex.same name "std.display.map" then return input.DISPLAY_MAP
  if lex.same name "std.display.present" then return input.DISPLAY_PRESENT
  if lex.same name "std.display.frames" then return input.DISPLAY_FRAMES
  if lex.same name "std.input.events" then return input.INPUT_EVENTS
  if lex.same name "std.input.caret" then return input.INPUT_CARET
  if lex.same name "std.crypto.aes" then return input.AES
  if lex.same name "std.crypto.ghashmul" then return input.GHASH
  if lex.same name "std.kvts.reset" then return input.KVTS_RESET
  if lex.same name "std.kvts.insert" then return input.KVTS_INSERT
  if lex.same name "std.kvts.begin" then return input.KVTS_BEGIN
  if lex.same name "std.kvts.selected" then return input.KVTS_SELECTED
  if lex.same name "std.kvts.next" then return input.KVTS_NEXT
  if lex.same name "std.kvts.pull" then return input.KVTS_PULL
  if lex.same name "std.kvts.snapshot" then return input.KVTS_SNAPSHOT
  if lex.same name "std.kvts.feed" then return input.KVTS_FEED
  if lex.same name "std.kvts.cancel" then return input.KVTS_CANCEL
  if lex.same name "std.clipboard.device.open" then return input.CLIPBOARD_OPEN
  if lex.same name "std.replica.limits" then return input.REPLICA_LIMITS
  if lex.same name "std.replica.retire" then return input.REPLICA_RETIRE
  if lex.same name "std.replica.open" then return input.REPLICA_OPEN
  if lex.same name "std.replica.flush" then return input.REPLICA_FLUSH
  if lex.same name "std.replica.read" then return input.REPLICA_READ
  if lex.same name "std.replica.write" then return input.REPLICA_WRITE
  if lex.same name "std.replica.publish" then return input.REPLICA_PUBLISH
  if lex.same name "std.replica.usage" then return input.REPLICA_USAGE
  if lex.same name "std.replica.root" then return input.REPLICA_ROOT
  if lex.same name "std.replica.adapt" then return input.REPLICA_ADAPT
  if lex.same name "std.replica.identify" then return input.REPLICA_IDENTIFY
  if lex.same name "std.replica.restrict" then return input.REPLICA_RESTRICT
  if lex.same name "std.replica.selected" then return input.REPLICA_SELECTED
  if lex.same name "std.replica.unwatch" then return input.REPLICA_UNWATCH
  if lex.same name "std.mailbox.offer" then return input.MAIL_OFFER
  if lex.same name "std.mailbox.post" then return input.POST_RECORD
  if lex.same name "std.mailbox.valid" then return input.MAIL_VALID
  if lex.same name "std.mailbox.submit" then return input.MAIL_SUBMIT
  if lex.same name "std.mailbox.submit_many" then return input.MAIL_MANY
  if lex.same name "std.mailbox.prefetch" then return input.MAIL_PREFETCH
  if lex.same name "std.mailbox.share" then return input.MAIL_SHARE
  if lex.same name "std.blit" then return input.BLIT
  if lex.same name "std.atomic.load" then return input.ATOMIC_LOAD
  if lex.same name "std.atomic.store" then return input.ATOMIC_STORE
  if lex.same name "std.atomic.add" then return input.ATOMIC_ADD
  if lex.same name "std.atomic.swap" then return input.ATOMIC_SWAP
  if lex.same name "std.atomic.cas" then return input.ATOMIC_CAS
  if lex.same name "std.atomic.fence" then return input.FENCE
  0
}

-- Discovery and emission visit the same expressions in the same
-- order. The byte address is taken after the offset and values.
fn admission_op op int -> bool = op == input.INSTANCE_GROUP || op == input.INSTANCE_START || op == input.INSTANCE_START_PROGRAM || op == input.INSTANCE_OPEN_BOOT

fn intrinsic_args tree ref types.Source, op int, first u32 -> arr 9 u32 = {
  var args = arr 9 u32
  if op == input.REPLICA_FLUSH || op == input.REPLICA_UNWATCH || op == input.INSTANCE_CHANGES || op == input.INSTANCE_IDENTITY || op == input.FENCE || op == input.DISPLAY_FRAMES || op == input.INPUT_EVENTS then return args
  var data = first
  if op == input.DISPLAY_INFO then {
    while tree.nodes[int data].next != 0 { data = tree.nodes[int data].next }
    args[0] = data
    return args
  }
  if op == input.TAKE_GROUP || op == input.MAIL_OFFER || op == input.CLIPBOARD_OPEN || op == input.CACHE_READ || op == input.CACHE_ASSETS || admission_op op || record.replica_op op || memory.management op || op >= input.DISPLAY_INFO && op <= input.INPUT_CARET || op >= input.RECORD_MOUNT && op <= input.RECORD_MAP || op == input.MEM_READ || op == input.MEM_WRITE || op >= input.BLIT && op <= input.GHASH || record.inventory_op op || input.mailbox_call op || op == input.POST_RECORD then {
    for i in 0..args.len {
      if data == 0 then break
      args[i] = data
      data = tree.nodes[int data].next
    }
    return args
  }
  if op == input.READ_BYTES || op == input.ATOMIC_LOAD then {
    while tree.nodes[int tree.nodes[int data].next].next != 0 { data = tree.nodes[int data].next }
  }
  let off = tree.nodes[int data].next
  args[0] = off
  var i = 1
  var id = tree.nodes[int off].next
  while id != 0 {
    args[i] = id
    i = i + 1
    id = tree.nodes[int id].next
  }
  args[i] = data
  args
}

fn byte_call f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, op int, args slice u32, result int -> str = {
  if op == input.FENCE then bytes.fence f s else if op == input.BLIT then {
    if !bytes.blit f s imports.move then return "blit capacity"
  } else {
    let read = op == input.READ_BYTES || op == input.ATOMIC_LOAD
    let ty = if read then result else representation t inferred[int args[1]]
    var size = 0
    if input.scalar ty then size = input.width ty / 8 else if op == input.WRITE_BYTES then {
      let item = instance.outer t inferred[int args[1]]
      if inline_value t item then size = inline_size imports tree t item
    }
    if size == 0 then return "unsupported byte operand"
    if op == input.WRITE_BYTES then {
      let ptr, value, _ = bytes.address f s op size
      bytes.fence f s
      if input.scalar ty then aggregate.store_value f s ptr value else if !aggregate.transfer_bytes f s ptr value size imports.clear imports.move then return "byte store capacity"
    } else bytes.access f s op ty result size
  }
  ""
}

-- The low bits hold the last write position. A scalar whose
-- address is taken lives in a slot from its declaration onward.
-- Mark both the declaration and the use that needs its address.
const ADDRESS u32 = 0x80000000

type Write = rec node u32, value u32

-- A node has one entry for its stack and for how its value is used. A second
-- note that would replace either means that two uses of the node disagree.
-- Only a binding and a loop are noted again, at each later write.
fn conflicts kind parse.Kind, old u32, value u32 -> bool = {
  if value == ADDRESS then return false
  let uses = SEQUENCE_DATA | BORROW_HANDLE | SETTLED_VALUE
  let stacks = SETTLED_VALUE - 1
  let rewritten = kind == parse.Name || kind == parse.Loop || kind == parse.While
  let moved = !rewritten && old & stacks != 0 && value & stacks != 0 && (old ^ value) & stacks != 0
  moved || old & uses & (0xffffffff ^ value) != 0
}

type Edge = rec node u32, target u16

fn address_use tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, writes ref buffer Write, id u32 -> str = {
  let value = instance.outer t inferred[int id]
  if endpoint value || cap_handle value then {
    let place = types.operand tree id
    if place.kind != parse.Name && place.kind != parse.Field then return "expected borrowed endpoint"
    if place.kind == parse.Name && tree.refs[int place.token] > ADDRESS then {
      let binding = int targets[int id]
      if binding <= 0 || binding >= tree.nodes.len then return "missing owner binding"
      push writes Write { u32 binding, ADDRESS }
    }
    push writes Write { id, ADDRESS }
    return ""
  }
  if owning_option t value && ((types.operand tree id).kind == parse.Name || (types.operand tree id).kind == parse.Field) then {
    push writes Write { id, BORROW_HANDLE }
    return ""
  }
  if counted value.kind || sequence_ref t value then {
    let actual = types.operand tree id
    if actual.kind == parse.Prefix && tree.input.tokens[int actual.token].kind == lex.Ref || actual.kind == parse.Call && sequence_ref t value then return ""
    if actual.kind != parse.Name && actual.kind != parse.Field && !(actual.kind == parse.Index && value.kind == types.Bound) then return "expected buffer argument"
    push writes Write { id, ADDRESS }
    return ""
  }
  if value.kind == types.Fixed || (value.kind == types.Named || value.kind == types.Optional) && (types.operand tree id).kind == parse.Index then {
    push writes Write { id, ADDRESS }
    return ""
  }
  if owns_fields t value then {
    let place = types.operand tree id
    if place.kind == parse.Name then push writes Write { id, BORROW_HANDLE }
    if place.kind == parse.Index then push writes Write { id, ADDRESS }
  }
  if !input.scalar (representation t inferred[int id]) then return ""
  let n = types.operand tree id
  if n.kind == parse.Name then {
    if tree.refs[int n.token] > 0x80000000 then {
      let binding = int targets[int id]
      if binding == 0 || binding >= tree.nodes.len then return "unsupported local address"
      push writes Write { u32 binding, ADDRESS }
    }
  } else if n.kind != parse.Field && n.kind != parse.Index then return "unsupported scalar address"
  push writes Write { id, ADDRESS }
  ""
}

-- The replica calls that consume a grant borrow a name and give it up after
-- the call. Any other argument, such as a try, gives up its own.
fn discover_intrinsic catalog ref Catalog, tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, stack ref buffer int, depth ref int, op int, first u32, initializing bool -> str = {
  if op >= input.RECORD_MOUNT && op <= input.RECORD_MAP then {
    catalog.records = true
    if initializing then catalog.initial_records = true
  }
  if op == input.TAKE_GROUP || op == input.MAIL_OFFER || op == input.CLIPBOARD_OPEN || op == input.CACHE_READ || op == input.CACHE_ASSETS || admission_op op || record.replica_op op || memory.management op || record.inventory_op op || op >= input.DISPLAY_INFO && op <= input.INPUT_CARET then catalog.builtin[op] = -1
  if op == input.WRITE_BYTES || op >= input.ATOMIC_STORE && op <= input.ATOMIC_CAS then {
    let bytes = types.intern t types.View (types.intern t types.Byte 0 0) 0
    if bytes == 0 then return "missing byte view"
    if t.items[int bytes].plain == 0 then types.normalize_range t tree (int bytes) (int bytes + 1)
    while catalog.ids.len < t.items.len { push catalog.ids 0 }
    let _ = remember catalog t bytes
  }
  let args = intrinsic_args tree op first
  for i in 0..args.len {
    let child = args[args.len - 1 - i]
    if child != 0 then {
      let arg = types.operand tree child
      let item = instance.outer t inferred[int child]
      if op == input.TAKE_GROUP || admission_op op && (handle_role item != 0 || item.kind == types.Optional) then {
        if arg.kind != parse.Name && arg.kind != parse.Field then return "expected admission binding"
        push writes Write { child, BORROW_HANDLE }
      }
      if child == first && (op == input.REPLICA_PUBLISH || op == input.KVTS_SELECTED) && item.kind != types.Ref then {
        let issue = address_use tree t inferred targets writes child
        if issue.len != 0 then return issue
      }
      if child == first && (op == input.REPLICA_SELECTED || arg.kind == parse.Name && (op == input.REPLICA_ADAPT || op == input.REPLICA_IDENTIFY || op == input.REPLICA_RESTRICT)) then push writes Write { child, BORROW_HANDLE }
      if (op == input.RECORD_MAP || op == input.RECORD_MOUNT) && child == first && arg.kind == parse.Name then push writes Write { child, BORROW_HANDLE }
      if op == input.CACHE_READ && (arg.kind == parse.Name || arg.kind == parse.Field) then push writes Write { child, ADDRESS }
      if op == input.CACHE_ASSETS && (child == args[0] || child == args[2]) then push writes Write { child, BORROW_HANDLE }
      if (memory.management op || op == input.MEM_READ || op == input.MEM_WRITE || op >= input.DISPLAY_INFO && op <= input.INPUT_CARET) && child == args[0] then {
        if arg.kind != parse.Name && arg.kind != parse.Field && arg.kind != parse.Index then return "expected capability binding"
        push writes Write { child, BORROW_HANDLE }
      }
      if (op == input.MAIL_OFFER || input.mailbox_call op) && (endpoint item || memory_handle item || item.kind == types.Ref && endpoint (instance.outer t item.a)) || op == input.POST_RECORD && child == first then {
        if arg.kind != parse.Name && arg.kind != parse.Field then return "expected mailbox binding"
        push writes Write { child, BORROW_HANDLE }
      }
      var returned = false
      if (arg.kind == parse.Name || arg.kind == parse.Field) && counted (instance.through t inferred[int child]).kind then push writes Write { child, SEQUENCE_DATA } else if instance.stack_sequence item.kind then {
        returned = arg.kind == parse.Call && tree.refs[int tree.nodes[int arg.a].token] != 0
        if !returned && !sequence_source tree t inferred targets writes child then return "unsupported byte sequence"
      }
      depth = instance.save stack (copy depth) (if returned then 0 - tree.nodes.len - int child else int child)
    }
  }
  ""
}

-- A buffer mutation needs its header. Place a record argument only
-- once, even when a call supplies it to a split buffer.
fn buffer_operand catalog ref Catalog, tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, arms ref buffer Write, pending int, n parse.Node -> int = {
  if n.b == 0 then return pending
  let word = types.spelling tree tree.nodes[int n.a]
  if !lex.same word "push" && !lex.same word "trim" then return pending
  let item = instance.through t inferred[int n.b]
  let split = split_buffer t item
  let target = types.operand tree n.b
  if !split && (target.kind != parse.Field && target.kind != parse.Index || !counted item.kind) then return pending
  push writes Write { n.b, ADDRESS }
  let element = tree.nodes[int n.b].next
  if element == 0 then return pending
  let _ = remember catalog t inferred[int element]
  if split then {
    if tree.nodes[int element].kind == parse.Construct then targets[int element] = TEMPORARY
    if tree.nodes[int element].kind == parse.Call then return instance.save arms pending Write { element, 0 }
  }
  pending
}

-- A record constructed for a global is built in it, unless the record's
-- size varies or it owns something. That one is built apart and copied, so
-- its variable-size parts can read what the global had.
fn built_there tree ref types.Source, t ref types.Table, value u32, item types.Type -> bool = tree.nodes[int value].kind == parse.Construct && int item.plain < t.layouts.len && t.layouts[int item.plain].shape < placement.SIZED && !owns_fields t item

-- Remember the destination of an assignment to a local or global
-- before visiting the expression which initializes its storage.
-- Without its Some the record has no place of its own in the option.
fn assigned_name tree ref types.Source, t ref types.Table, inferred slice u32, writes ref buffer Write, stack ref buffer int, depth ref int, initializer ref u32, n parse.Node, place parse.Node, rhs_type types.Type -> str = {
  let rhs = (instance.outer t inferred[int n.b]).kind
  let through_ref = (instance.outer t inferred[int n.a]).kind == types.Ref && rhs != types.Ref
  if tree.nodes[int n.b].kind == parse.Construct && stack_record t rhs_type then {
    let slot = tree.refs[int place.token]
    if slot > ADDRESS + u32 input.LOCALS || slot <= ADDRESS && through_ref then return "expected local record reference"
    let wrapped = !through_ref && (instance.outer t inferred[int n.a]).kind == types.Optional
    if !wrapped && (slot > ADDRESS || built_there tree t n.b rhs_type) then initializer = n.b
    if through_ref then push writes Write { n.b, slot }
  }
  if stack_record t rhs_type && !owns_fields t rhs_type && t.layouts[int rhs_type.plain].shape < placement.SIZED && tree.nodes[int n.b].kind == parse.Call && compiler.fold.declaration tree place >= 0 then initializer = n.b
  if rhs == types.Buffer || rhs == types.Array && (receive tree tree.nodes[int n.b] != 0 || returned_sequence tree t inferred n.b) then initializer = n.b
  if optional_array t rhs_type && receive_port tree tree.nodes[int n.b] != 0 then initializer = n.b
  if !through_ref && compiler.fold.declaration tree place < 0 && rhs != types.Never then {
    let source = tree.refs[tree.input.tokens.len + int n.token]
    if source == 0 || int source >= tree.nodes.len then return "unsupported local assignment"
    depth = instance.save stack (copy depth) (0 - int source)
  }
  ""
}

-- Each destructured variable-sized part needs independent storage.
-- Its callee can reuse all of the original parts on the next call.
fn part_stacks scopes view Scope, count int, active ref u64, need ref int -> u32 = {
  if scopes.len == 0 then return 0
  let before = copy active
  let first = stack_run count active need
  let scope = ref scopes[scopes.len - 1]
  scope.owned = scope.owned | copy active ^ before
  first
}

-- Adjacent stacks, held until the statement ends.
fn stack_run count int, active ref u64, need ref int -> u32 = {
  if count < 1 || count > input.STACKS then return 0
  let mask = if count == input.STACKS then u64 0xffffffffffffffff else (u64 1 << u64 count) - 1
  for first in 0..input.STACKS - count + 1 {
    let slots = mask << u64 first
    if copy active & slots != 0 then continue
    active = copy active | slots
    if copy need < first + count then need = first + count
    return u32 first + 1
  }
  0
}

-- The await that gives a binding its whole value, or zero. It can build
-- that in the binding's own home.
fn awaited tree ref types.Source, node u32 -> u32 = {
  let n = tree.nodes[int node]
  if n.kind == parse.Await then return node
  if n.kind != parse.Prefix || tree.input.tokens[int n.token].kind != lex.Try then return 0
  if tree.nodes[int n.a].kind == parse.Await && tree.nodes[int tree.nodes[int n.a].a].next == 0 then n.a else 0
}

-- An awaited tuple's variable-size parts go straight to the homes of the
-- binding, one after another from home.
fn lend_homes tree ref types.Source, node u32, home u32, targets view u32 = {
  let wait = awaited tree node
  if wait != 0 then targets[int wait] = home
}

fn tuple_homes catalog ref Catalog, tree ref types.Source, t ref types.Table, fields slice u32, targets view u32, scopes view Scope, active ref u64, need ref int, n parse.Node, rhs_type types.Type -> bool = {
  if n.kind == parse.Let && rhs_type.kind == types.Tuple && tree.nodes[int n.a].next != 0 && t.layouts[int rhs_type.plain].parts != 0 then {
    let plain = t.items[int rhs_type.plain]
    var count = 0
    for j in 0..int plain.count {
      if t.layouts[int (instance.outer t fields[int plain.first + j]).plain].shape >= placement.SIZED then count = count + 1
    }
    var home = u32 0
    if awaited tree n.b != 0 && count == int t.layouts[int rhs_type.plain].parts then {
      home = part_stacks scopes count active need
      if home == 0 then return false
      lend_homes tree n.b home targets
    }
    var binding = n.a
    for j in 0..int plain.count {
      let part = instance.outer t fields[int plain.first + j]
      let row = t.layouts[int part.plain]
      if row.parts != 0 then {
        catalog.tuples = true
        targets[int binding] = part_stacks scopes (int row.parts) active need
      } else if row.shape >= placement.SIZED then targets[int binding] = if home != 0 then home else take_stack scopes 0 active need
      if row.parts != 0 || row.shape >= placement.SIZED then {
        if targets[int binding] == 0 || remember catalog t part.plain == 0 then return false
        if home != 0 then home = home + 1
      }
      binding = tree.nodes[int binding].next
    }
  }
  true
}

-- Whether a choice, or a push, gave this value its place before it was
-- visited. The next value is on top, so anything above this one was given a
-- place that it never took. Drop those with it.
fn arm_placed arms slice Write, pending ref int, id u32 -> bool = {
  var i = copy pending
  while i > 0 {
    i = i - 1
    if arms[i].node == id then {
      pending = i
      return true
    }
  }
  false
}

-- Keep a record temporary live through the enclosing statement.
fn record_home tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, scopes view Scope, active ref u64, need ref int, arms slice Write, pending ref int, initializer u32, n parse.Node, id int -> str = {
  let option = if n.kind == parse.Name || n.kind == parse.Call then instance.outer t inferred[id] else types.Type { }
  let absent = n.kind == parse.Name && (optional_array t option || optional_record_stack t option) && lex.same (types.spelling tree n) "None"
  if n.kind == parse.Call && optional_array t option && tree.refs[int tree.nodes[int n.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int n.a]) "Some" then {
    let source = tree.nodes[int n.b]
    let tail = source.kind == parse.Prefix && tree.input.tokens[int source.token].kind == lex.Copy && representation t inferred[int source.a] == input.STR
    if !tail && !sequence_source tree t inferred targets writes n.b then return "unsupported optional sequence"
  }
  if (n.kind == parse.Await || (absent || makes_record tree n || n.kind == parse.Call) && u32 id != initializer) && targets[id] != TEMPORARY && stack_record t (instance.outer t inferred[id]) then {
    let placed = arm_placed arms pending (u32 id)
    let home = if placed then arms[copy pending].value else take_stack scopes TEMPORARY active need
    if !placed && home == 0 then return "data stack capacity"
    if home != 0 then push writes Write { u32 id, home }
  }
  ""
}

-- Compare stores and headers in evaluation order, since the index
-- and slice bounds run before the base. Negative stack entries mark
-- a position after an assignment RHS or after both for bounds.
-- A print offset by the node count follows its arguments.
-- A write through a reference leaves its address unchanged.
-- An unbraced binding still owns its destination
-- while nested operands choose their stacks.
-- Each arm starts with the stacks live after the condition.
-- The join holds the union until the enclosing statement ends.
-- Discovery also sees dead suffixes. A returned sequence
-- needs the receiving binding's stack even there.
-- A negative node beyond the write positions requests a
-- stack for a projected call after evaluating any index.
-- Taking an element address needs the container descriptor
-- before the element is read through the new reference.
-- The saved field has its declared type before the
-- operand converts a view to a slice.
-- Two constructor arms can initialize the same binding directly.
-- Pop them in source order, including under a nested condition.
-- These operations lend their handle. Other by-value uses
-- transfer it, even when another argument is still pending.
-- A returned record is copied straight into the reserved slot.
-- The channel payload is a type expression. A generic
-- application here has no runtime arguments to evaluate.
fn binding_arms tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, arms ref buffer Write, before int, n parse.Node, binding u32, rhs_type types.Type, home u32 -> int = {
  let wait = awaited tree n.b
  if wait != 0 && (instance.outer t inferred[int n.b]).plain == rhs_type.plain && stack_record t (instance.outer t inferred[int wait]) then return instance.save arms before Write { wait, home }
  var pending = before
  if stack_record t rhs_type then {
    let rhs = tree.nodes[int n.b]
    if rhs.kind == parse.Name && owns_fields t rhs_type then push writes Write { n.b, BORROW_HANDLE }
    if makes_record tree rhs || receive_port tree rhs != 0 || rhs.kind == parse.Call && (optional_array t rhs_type || optional_record_stack t rhs_type) && (lex.same (types.spelling tree tree.nodes[int rhs.a]) "Some" || lex.same (types.spelling tree tree.nodes[int rhs.a]) "decode") then push writes Write { n.b, home }
    if rhs.kind == parse.If || rhs.kind == parse.IfLet then pending = record_arms tree t inferred writes arms pending binding n.b home
  }
  if encoding tree tree.nodes[int n.b] then push writes Write { n.b, home | ADDRESS }
  if instance.stack_sequence rhs_type.kind && (tree.nodes[int n.b].kind == parse.Block || (types.operand tree n.b).kind == parse.Field || sequence_choice tree n.b) then pending = sequence_arms tree t inferred targets writes arms pending n.b home
  pending
}

-- A type application can itself look like a call. Only the last
-- operand of map and decode is evaluated. A block lends the header of
-- the buffer it ends in, unless a field or element is read from it. Await
-- uses its operand in place, so the option that a try looks into keeps it.
fn discover_args tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, fields slice u32, writes ref buffer Write, stack ref buffer int, depth ref int, id int, n parse.Node, op int, projected bool, next_arm int, statement_end int -> u32, str = {
  var arg = if n.kind == parse.Construct || n.kind == parse.Multi || n.kind == parse.Await then n.a else n.b
  if n.kind == parse.Call && tree.refs[int tree.nodes[int n.a].token] == 0 && (op == input.MEM_MAP || lex.same (types.spelling tree tree.nodes[int n.a]) "decode") then {
    while tree.nodes[int arg].next != 0 { arg = tree.nodes[int arg].next }
  }
  let record = instance.outer t inferred[id]
  let held = n.kind == parse.Construct && stack_record t record && t.layouts[int record.plain].shape == placement.HELD
  let first = copy depth
  var ordinal = u32 0
  while arg != 0 {
    let field = tree.nodes[int arg]
    let child = if n.kind == parse.Construct && field.kind == parse.Named then field.a else arg
    let tail = n.kind == parse.Block && field.next == 0
    let viewed = tail && (record.kind == types.View || record.kind == types.Slice)
    if (op == input.PRINT || held || n.kind == parse.Call && lex.same (types.spelling tree tree.nodes[int n.a]) "push") && tree.nodes[int child].kind == parse.Prefix && tree.input.tokens[int tree.nodes[int child].token].kind == lex.Copy && instance.stack_sequence (instance.outer t inferred[int child]).kind then {
      targets[int child] = TEMPORARY
      push writes Write { child, SEQUENCE_DATA }
    } else if (n.kind == parse.Multi || viewed || tail && !projected) && sequence_ref t (instance.outer t inferred[int arg]) && tree.nodes[int arg].kind == parse.Name then {
      push writes Write { arg, ADDRESS }
    } else if n.kind == parse.Multi && instance.stack_sequence (instance.outer t inferred[int arg]).kind then {
      if !sequence_source tree t inferred targets writes arg then return 0, "unsupported tuple sequence"
    } else if (op == input.PRINT || op == input.OUT || op == input.SEND_RAW || n.kind == parse.Multi) && (types.operand tree arg).kind == parse.Name && counted (instance.through t inferred[int arg]).kind then push writes Write { arg, SEQUENCE_DATA }
    if n.kind == parse.Await then {
      push writes Write { arg, BORROW_HANDLE }
      if tree.nodes[int arg].kind == parse.Prefix && instance.named_part tree arg then push writes Write { tree.nodes[int arg].a, BORROW_HANDLE }
    }
    if n.kind == parse.Construct && instance.stack_sequence (instance.outer t inferred[int child]).kind then {
      if tree.nodes[int child].kind == parse.Name then push writes Write { child, SEQUENCE_DATA }
      if tree.nodes[int child].kind == parse.Block then {
        if !sequence_source tree t inferred targets writes child then return 0, "unsupported block tail"
      }
    }
    if kept_handle tree t inferred n record child then push writes Write { raw_operand tree child, BORROW_HANDLE }
    if n.kind == parse.Construct && record.kind == types.Named && enum_tag tree record == 0 then {
      ordinal = if field.kind == parse.Named then targets[int arg] else ordinal + 1
      let plain = t.items[int record.plain]
      if ordinal == 0 || ordinal > plain.count then return 0, "missing field position"
      let want = fields[int (plain.first + ordinal - 1)]
      if sequence_ref t (instance.outer t want) && tree.nodes[int child].kind == parse.Name then push writes Write { child, ADDRESS }
      if held && tree.nodes[int child].kind == parse.Construct && stack_record t (instance.outer t want) then targets[int child] = TEMPORARY
      if held || (instance.outer t want).kind == types.View then depth = instance.save stack (copy depth) (next_arm + int want)
    }
    let projection = (op == input.SEND_RAW || held && ordinal != 0 && (instance.outer t fields[int (t.items[int record.plain].first + ordinal - 1)]).kind == types.Slice) && returned_sequence tree t inferred child || tail && projected && field.kind == parse.Block
    depth = instance.save stack (copy depth) (if projection then 0 - tree.nodes.len - int child else int child)
    if n.kind == parse.Block && field.next != 0 then depth = instance.save stack (copy depth) (if lends_argument t tree inferred field then tree.nodes.len + int arg else statement_end)
    if n.kind == parse.Call && (instance.outer t inferred[int arg]).kind == types.Never then break
    arg = tree.nodes[int arg].next
  }
  if held && ordinal != 0 then late_last t stack first (copy depth) next_arm
  arg, ""
}

-- Visit the operands of a construction in the order they run in, so that
-- none gets a data stack that one still to come has freed. Each is a pair,
-- the type of its field and its node.
fn late_last t ref types.Table, stack ref buffer int, first int, depth int, next_arm int = {
  var out = first
  var end = depth
  var i = first
  while i < depth {
    if stack_record t (instance.outer t (u32 (stack[i] - next_arm))) then {
      end = instance.save stack end stack[i]
      end = instance.save stack end stack[i + 1]
    } else {
      stack[out] = stack[i]
      stack[out + 1] = stack[i + 1]
      out = out + 2
    }
    i = i + 2
  }
  for j in depth..end {
    stack[out] = stack[j]
    out = out + 1
  }
}

fn namespace_mask tree ref types.Source, names slice u32, token u32 -> u32 = {
  if token == 0 then return 1
  let name = parse.spelling tree.input (int token)
  for i in 0..names.len {
    if lex.same name (parse.spelling tree.input (int names[i])) then return u32 1 << u32 (i + 1)
  }
  0
}

fn note_root catalog ref Catalog, tree ref types.Source, n parse.Node, initializing bool = {
  let use_node = if n.kind == parse.Assign then types.operand tree n.a else n
  if use_node.kind != parse.Name then return
  let member = compiler.fold.declaration tree use_node
  if member < 0 then return
  let decl = tree.nodes[int tree.definitions[member].node]
  if decl.kind != parse.Persist then return
  let mask = namespace_mask tree catalog.spaces[0..catalog.spaces.len] decl.b
  catalog.reads = catalog.reads | mask
  if initializing then catalog.initial = catalog.initial | mask
}

-- What a choice can end in: its arms, the last expressions of blocks and
-- those of the choices within them.
fn choice_ends tree ref types.Source, node u32 -> buffer u32 = {
  var ends = buffer u32
  var rest = buffer u32
  var waiting = instance.save rest 0 node
  while waiting > 0 {
    waiting = waiting - 1
    let id = instance.sequence_tail tree rest[waiting]
    let next = instance.save_arms tree rest waiting id
    if next == waiting then push ends id
    waiting = next
  }
  ends
}

-- Each owner that a choice can name keeps its handles. So does an option
-- that try only looks into, and each one that a choice under try can name.
fn lend_owners tree ref types.Source, writes ref buffer Write, node u32 = {
  var bases = buffer u32
  push bases node
  var done = 0
  while done < bases.len {
    for id in choice_ends tree bases[done] {
      let n = tree.nodes[int id]
      if n.kind == parse.Name || done != 0 && n.kind == parse.Field then push writes Write { id, BORROW_HANDLE }
      if n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Try && instance.named_part tree id then {
        push writes Write { id, BORROW_HANDLE }
        push bases n.a
      }
    }
    done = done + 1
  }
}

-- Whether a block's value can be a place, which can lie on a local's stack.
-- A direct call and a constructor have stacks of the statement's.
fn lends_place tree ref types.Source, node u32 -> bool = {
  for id in choice_ends tree node {
    let n = types.operand tree id
    let direct = n.kind == parse.Call && tree.refs[int tree.nodes[int n.a].token] != 0
    if !direct && n.kind != parse.Construct then return true
  }
  false
}

-- A sequence returned by a call or produced by copy needs a
-- temporary header until its field or element has been read.
-- Projecting from an owner selected in place borrows whichever
-- local the branch chose. Its scope still drops both locals.
fn discover_projection tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, stack ref buffer int, depth ref int, n parse.Node = {
  let id_base = int n.a
  let base = tree.nodes[id_base]
  let whole = instance.outer t inferred[id_base]
  if n.kind == parse.Field && owns_fields t whole || handle_buffer t whole then lend_owners tree writes n.a
  let call = (base.kind == parse.Call || base.kind == parse.Prefix && tree.input.tokens[int base.token].kind == lex.Copy) && instance.stack_sequence (instance.outer t inferred[id_base]).kind
  if call && base.kind == parse.Prefix then {
    targets[id_base] = TEMPORARY
    push writes Write { n.a, SEQUENCE_DATA }
  }
  depth = instance.save stack (copy depth) (if call || base.kind == parse.Block then 0 - tree.nodes.len - id_base else id_base)
  if n.kind == parse.Index then depth = instance.save stack (copy depth) (int n.b)
}

fn discover_start tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, stack ref buffer int, depth ref int, n parse.Node -> str = {
  let call = resolve.invocation tree.nodes n
  let head = instance.program_head tree call
  if (instance.outer t inferred[int head]).kind == types.Program then {
    if tree.nodes[int head].kind != parse.Name && tree.nodes[int head].kind != parse.Field then return "expected borrowed prepared program"
    push writes Write { head, BORROW_HANDLE }
  }
  if call.b != 0 && (instance.outer t inferred[int call.b]).kind == types.Array then {
    let value = tree.nodes[int call.b]
    if value.kind == parse.IfLet && (instance.outer t inferred[int value.c]).kind == types.Never then {
      if !sequence_source tree t inferred targets writes value.b then return "unsupported program bytes"
    } else if !sequence_source tree t inferred targets writes call.b then return "unsupported program bytes"
  }
  if call.b != 0 then depth = instance.save stack (copy depth) (int call.b)
  depth = instance.save stack (copy depth) (int head)
  ""
}

-- An explicit Some around a buffer reference lends the header, just
-- as call_operands does for an implicit one.
-- An arm that encodes writes to the binding of its branch.
fn discover catalog ref Catalog, fields slice u32, tree ref types.Source, t ref types.Table, q ref instance.Queue, body u32, function_index int, inferred slice u32, targets view u32, order ref buffer int, writes ref buffer Write, symbols view u32, callees ref buffer Edge, printers slice int, need ref int, first_body_call ref int -> str = {
  let statement_end = 2 * tree.nodes.len
  let scope_end = statement_end + 1
  let branch_start = statement_end + 2
  let return_end = statement_end + 3
  let next_arm = statement_end + 4
  var scopes = buffer Scope
  var open = 0
  var active = (u64 1 << u64 (copy need)) - 1
  let root = function_index == 0
  var arms = buffer Write
  var pending = 0
  let output = instance.result t q.functions[order[function_index]].signature
  if instance.stack_sequence (instance.outer t output).kind && instance.stack_sequence (instance.outer t inferred[int body]).kind then {
    if sequence_arms tree t inferred targets writes arms 0 body 0 < 0 then return "unsupported sequence result"
  }
  var initializer = u32 0
  var initializing = root
  var stack = buffer int
  var depth = instance.save stack 0 (int body)
  if root then {
    for i in 0..tree.program.len {
      let d = tree.definitions[int tree.program[tree.program.len - 1 - i]]
      let n = tree.nodes[int d.node]
      if n.kind == parse.Global && n.b != 0 then depth = instance.save stack depth (int d.node)
    }
  }
  var position = u32 0
  while depth > 0 {
    depth = depth - 1
    let projected = stack[depth] < 0 - tree.nodes.len
    let id = if projected then 0 - tree.nodes.len - stack[depth] else stack[depth]
    if id == 0 then continue
    if id > next_arm then {
      let _ = remember catalog t (u32 (id - next_arm))
      continue
    }
    if id == branch_start then {
      depth = depth - 1
      let branch = tree.nodes[stack[depth]]
      open = instance.save scopes open Scope { before = active }
      if branch.kind == parse.IfLet && (optional_array t (instance.outer t inferred[int branch.a]) || optional_record_stack t (instance.outer t inferred[int branch.a])) then {
        let home = take_stack scopes[0..open] 0 active need
        if home == 0 then return "data stack capacity"
        push writes Write { u32 stack[depth], home }
      }
      continue
    }
    if id == return_end then {
      depth = depth - 1
      let call = inlined_scope scopes[0..open] tree.nodes[stack[depth]].d
      hold_return (ref scopes[call]) active
      continue
    }
    if id >= statement_end then {
      let scope = scopes[open - 1]
      if id == next_arm then {
        scopes[open - 1].held = scope.held | active
        active = scope.before
      } else if id == statement_end then active = scope.before | scope.owned else {
        active = (if scope.wide || scope.lends then active else active ^ scope.owned) | scope.held
        open = open - 1
      }
      continue
    }
    if id < 0 then {
      position = position + 1
      push writes Write { u32 (0 - id), position }
      continue
    }
    if id >= tree.nodes.len then {
      let call = tree.nodes[id - tree.nodes.len]
      if call.kind == parse.Let then {
        scopes[open - 1].before = scopes[open - 1].before | active
        continue
      }
      if call.kind == parse.Case then {
        let home = take_stack scopes[0..open] TEMPORARY active need
        if home == 0 then return "data stack capacity"
        targets[id - tree.nodes.len] = home
        continue
      }
      let why = discover_print t tree call inferred printers symbols order callees
      if why.len != 0 then return why
      continue
    }
    if initializing && id == int body then {
      first_body_call = callees.len
      initializing = false
    }
    let form = tree.nodes[id]
    if catalog.persistent then note_root catalog tree (types.operand tree (u32 id)) initializing
    let spawn_task = form.kind == parse.Prefix && (form.flags == 1 || form.flags == 2)
    let n = if spawn_task then resolve.invocation tree.nodes form else form
    if n.kind == parse.Let then {
      let _ = remember catalog t inferred[int n.b]
    } else if n.kind == parse.Call || n.kind == parse.Field || n.kind == parse.Construct || n.kind == parse.Index || n.kind == parse.Prefix then {
      let _ = remember catalog t inferred[id]
    }
    let issue = record_home tree t inferred targets writes scopes[0..open] active need arms[0..pending] pending initializer n id
    if issue.len != 0 then return issue
    if (n.kind == parse.Prefix || n.kind == parse.Call) && targets[id] == TEMPORARY then {
      let sequence = instance.outer t inferred[id]
      if stride_of t sequence == 0 then return "unsupported temporary element"
      targets[id] = take_stack scopes[0..open] TEMPORARY active need
      if targets[id] == 0 then return "data stack capacity"
      if n.kind == parse.Call then continue
    }
    if n.kind == parse.Loop || n.kind == parse.While then push writes Write { u32 id, position }
    match n.kind {
      parse.Block | parse.Call | parse.Construct | parse.Multi | parse.Await => {
        if n.kind == parse.Await && inferred[id] != 0 then {
          let item = instance.outer t inferred[id]
          if targets[id] == 0 && int item.plain < t.layouts.len && t.layouts[int item.plain].parts != 0 then {
            let count = int t.layouts[int item.plain].parts
            let start = stack_run count active need
            if start == 0 then return "await stack capacity"
            targets[id] = start
          }
        }
        if n.kind == parse.Await && stack_record t (instance.outer t inferred[id]) then {
          if remember catalog t inferred[id] == 0 then return "missing task destination"
        }
        if n.kind == parse.Call then {
          if program_literal tree tree.nodes[int n.a] || tree.refs[int tree.nodes[int n.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int n.a]) "bedrock" then continue
          let port = instance.split_port tree n
          if port != 0 then {
            depth = instance.save stack depth (int port)
            continue
          }
          if tree.refs[int tree.nodes[int n.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int n.a]) "channel" then {
            let pair = t.items[int (instance.outer t inferred[id]).plain]
            if pair.kind != types.Tuple || pair.count != 2 then return "expected channel pair"
            let tx = instance.outer t fields[int pair.first]
            if (instance.outer t tx.a).kind == types.Buffer then catalog.needed = true
            if (instance.outer t tx.a).kind == types.Buffer || array_message t tx && t.parents.len != 0 && t.parents[id] != 0 then {
              let _ = remember catalog t tx.a
            }
            continue
          }
          let op = intrinsic tree tree.nodes[int n.a]
          if op != 0 then {
            let why = discover_intrinsic catalog tree t inferred targets writes stack depth op n.b initializing
            if why.len != 0 then return why
            continue
          }
        }
        if n.kind == parse.Multi then {
          var part = n.a
          while part != 0 {
            if addressed t (instance.outer t inferred[int part]) && !settle_values catalog tree t inferred targets writes active need part false then return "data stack capacity"
            part = tree.nodes[int part].next
          }
        }
        if n.kind == parse.Construct && (instance.outer t inferred[id]).kind == types.Named && enum_tag tree (instance.outer t inferred[id]) == 0 then {
          let plain = t.items[int (instance.outer t inferred[id]).plain]
          var field = n.a
          var ordinal = u32 0
          while field != 0 {
            let part = tree.nodes[int field]
            ordinal = if part.kind == parse.Named then targets[int field] else ordinal + 1
            if ordinal == 0 || ordinal > plain.count then return "missing field position"
            let value = if part.kind == parse.Named then part.a else field
            let item = instance.outer t inferred[int value]
            if (instance.borrows t fields[int (plain.first + ordinal - 1)] || addressed t item && !variable t item) && !settle_values catalog tree t inferred targets writes active need value true then return "data stack capacity"
            field = part.next
          }
        }
        if n.kind == parse.Block then {
          var scope = Scope { before = active, block = u32 id, lends = variable t (instance.outer t inferred[id]) && lends_place tree (u32 id) }
          if n.d == u32 id then {
            scope.home = targets[id] & ADDRESS - 1
            if targets[id] != 0 then push writes Write { n.d, ADDRESS }
            targets[id] = 0
          } else if targets[id] != 0 then {
            let loan = t.loans[int targets[id] - 1]
            scope.result = loan.local
            scope.wide = loan.wide && loan.last_local >= loan.first_closed
          }
          open = instance.save scopes open scope
          depth = instance.save stack depth scope_end
        }
        let direct = n.kind == parse.Call && tree.refs[int tree.nodes[int n.a].token] != 0
        if n.kind == parse.Call && !direct then {
          let kind = (instance.outer t inferred[id]).kind
          if catalog.documents then {
            let word = types.spelling tree tree.nodes[int n.a]
            if lex.same word "objref" then push writes Write { n.b, BORROW_HANDLE }
            if lex.same word "newobj" || lex.same word "openobj" then {
              let field = instance.outer t inferred[int n.b]
              let part = instance.outer t field.a
              if remember catalog t part.plain == 0 then return "object type capacity"
              if lex.same word "newobj" then {
                let arg = tree.nodes[int n.b].next
                let value = instance.outer t inferred[int arg]
                if instance.stack_sequence value.kind then push writes Write { arg, ADDRESS }
                if optional_array t part && value.plain != part.plain then {
                  catalog.needed = true
                  targets[id] = take_stack scopes[0..open] TEMPORARY active need
                  if targets[id] == 0 then return "data stack capacity"
                }
              }
            }
          }
          pending = buffer_operand catalog tree t inferred targets writes arms pending n
          let lent = types.operand tree n.b
          if lex.same (types.spelling tree tree.nodes[int n.a]) "Some" && nullable t (instance.outer t inferred[id]) && lent.kind != parse.Prefix && lent.kind != parse.Block && sequence_ref t (instance.outer t inferred[int n.b]) then {
            let why = address_use tree t inferred targets writes n.b
            if why.len != 0 then return why
          }
          if encoding tree n && (instance.outer t inferred[int n.b]).kind == types.Array && !sequence_source tree t inferred targets writes n.b then return "unsupported encode array"
          if encoding tree n && tree.nodes[int n.b].kind == parse.Prefix && tree.input.tokens[int tree.nodes[int n.b].token].kind == lex.Copy && (instance.outer t inferred[int n.b]).kind == types.Array then {
            targets[int n.b] = take_stack scopes[0..open] TEMPORARY active need
            if targets[int n.b] == 0 then return "data stack capacity"
          }
          if kind == types.Array && encoding tree n && u32 id != initializer then {
            let home = if targets[id] != 0 then targets[id] | ADDRESS else take_stack scopes[0..open] TEMPORARY active need
            if home == 0 then return "data stack capacity"
            push writes Write { u32 id, home }
          }
          if inline_array kind || kind == types.Buffer then {
            let word = types.spelling tree tree.nodes[int n.a]
            if lex.same word "arr" || lex.same word "buffer" then continue
          }
        }
        let printing = printers.len != 0 && n.kind == parse.Call && !direct && lex.same (types.spelling tree tree.nodes[int n.a]) "print" && pushable tree (u32 id) false == 0
        if printing then depth = instance.save stack depth (tree.nodes.len + id)
        let op = if n.kind == parse.Call && !direct then service (types.spelling tree tree.nodes[int n.a]) else 0
        if op != 0 then {
          let why = handle_operands tree t inferred targets writes op n
          if why.len != 0 then return why
        }
        if op == input.PRINT then {
          var value = n.b
          while value != 0 && tree.nodes[int value].next != 0 {
            let ty = instance.outer t inferred[int value]
            if (instance.borrows t inferred[int value] || inline_array ty.kind || variable t ty) && !settle_values catalog tree t inferred targets writes active need value true then return "data stack capacity"
            value = tree.nodes[int value].next
          }
        }
        let first = depth
        let arg, error = discover_args tree t inferred targets fields writes stack depth id n op projected next_arm statement_end
        if error.len != 0 then return error
        reverse stack[first..depth]
        if printing && arg != 0 then stack[first - 1] = 0
        if !direct then continue
        let stop = arg
        let header = targets[id] & ADDRESS
        let target = int (targets[id] & ADDRESS - 1) - 1
        if target < 0 || target >= symbols.len then return "unsupported call target"
        let why = call_operands catalog tree t inferred targets writes stack[first..depth] n.b stop q.functions[target].signature
        let placed = arm_placed arms[0..pending] pending (u32 id)
        if why.len != 0 then {
          if stop == 0 then return why
          targets[id] = u32 input.FUNCTIONS + 1
          continue
        }
        if stop == 0 && instance.stack_sequence (instance.outer t inferred[id]).kind && u32 id != initializer then {
          let home = if placed then arms[pending].value else take_stack scopes[0..open] TEMPORARY active need
          if home == 0 then return "data stack capacity"
          push writes Write { u32 id, home | (if placed then ADDRESS else header) }
        }
        let callee = q.functions[target]
        var value = n.b
        var param = t.items[int callee.signature].a
        while value != stop {
          let lent = instance.borrows t t.items[int param].a
          if (lent || addressed t (instance.outer t inferred[int value])) && !settle_values catalog tree t inferred targets writes active need value lent then return "data stack capacity"
          if !lent && !settle_owners tree t inferred writes active need value then return "data stack capacity"
          value = tree.nodes[int value].next
          param = t.items[int param].b
        }
        if stop != 0 then {
          targets[id] = 0
          push writes Write { n.a, callee.signature }
          continue
        }
        if !spawn_task then {
          let formals = tree.nodes[int tree.definitions[int callee.member].node].a
          let _, copies = if instance.copies_parameters q callee then u32 0, 0 else copied_arguments tree t inferred n.b Signature { callee.signature, formals, false }
          if copies != 0 then {
            let home = stack_run copies active need
            if home == 0 then return "data stack capacity"
            push writes Write { n.a, home }
          }
        }
        if symbols[target] == 0 then {
          push order target
          symbols[target] = u32 order.len
        }
        targets[id] = symbols[target]
        push callees Edge { u32 id, u16 (int symbols[target] + (if !spawn_task then 0 else if form.flags == 2 then CHILD else SPAWNED)) }
      }
      parse.Global => {
        initializer = n.b
        open = instance.save scopes open Scope { before = active }
        depth = instance.save stack depth scope_end
        depth = instance.save stack depth statement_end
        let item = instance.outer t (instance.field_type t tree n 0)
        if instance.stack_sequence item.kind && branches tree n.b then {
          let home = take_stack scopes[0..open] TEMPORARY active need
          if home == 0 then return "data stack capacity"
          pending = sequence_arms tree t inferred targets writes arms pending n.b home
          if pending < 0 then return "unsupported sequence branch"
        }
        depth = instance.save stack depth (int n.b)
      }
      parse.Let | parse.Assign => {
        let rhs_type = instance.outer t (binding_type t inferred n)
        if !tuple_homes catalog tree t fields targets scopes[0..open] active need n rhs_type then return "tuple stack capacity"
        if n.kind == parse.Let && tree.nodes[int n.a].next == 0 && int rhs_type.plain < t.layouts.len && t.layouts[int rhs_type.plain].parts != 0 then {
          catalog.tuples = true
          if remember catalog t rhs_type.plain == 0 then return "missing tuple descriptor"
          targets[id] = part_stacks scopes[0..open] (int t.layouts[int rhs_type.plain].parts) active need
          if targets[id] == 0 then return "tuple stack capacity"
          if (instance.outer t inferred[int n.b]).plain == rhs_type.plain then lend_homes tree n.b targets[id] targets
        }
        if optional_handle t rhs_type && (n.kind != parse.Assign || tree.nodes[int n.a].kind != parse.Index) then {
          let source = raw_operand tree n.b
          if tree.nodes[int source].kind == parse.Name && handle_role (instance.outer t inferred[int source]) != 0 then push writes Write { source, BORROW_HANDLE }
        }
        let lent = n.kind == parse.Let && n.flags == lending.LENT
        if lent && instance.stack_sequence rhs_type.kind && !sequence_source tree t inferred targets writes n.b then return "unsupported sequence argument"
        if n.kind == parse.Let && n.c == n.a && instance.borrows t (binding_type t inferred n) && !settle_values catalog tree t inferred targets writes active need n.b true then return "data stack capacity"
        if n.kind == parse.Let && !lent && (instance.stack_sequence rhs_type.kind || stack_record t rhs_type) then {
          initializer = n.b
          if targets[id] == 0 then {
            open = instance.save scopes open Scope { before = active }
            depth = instance.save stack depth scope_end
          }
          targets[id] = take_stack scopes[0..open] targets[id] active need
          if targets[id] == 0 then return "data stack capacity"
          pending = binding_arms tree t inferred targets writes arms pending n (u32 id) rhs_type targets[id]
          if pending < 0 then return "unsupported sequence branch"
        }
        if n.kind == parse.Assign && (types.operand tree n.a).kind == parse.Field && (rhs_type.kind == types.Array && receive tree tree.nodes[int n.b] != 0 || stack_record t rhs_type && tree.nodes[int n.b].kind == parse.Construct) then {
          initializer = n.b
          if tree.nodes[int n.b].kind == parse.Construct then push writes Write { n.b, ADDRESS }
          let before = t.items.len
          let addr = types.intern t types.Ref rhs_type.plain 0
          types.normalize t tree before
          while catalog.ids.len < t.items.len { push catalog.ids 0 }
          if tree.nodes[int n.b].kind == parse.Construct then {
            depth = instance.save stack depth (next_arm + int addr)
          } else {
            let _ = remember catalog t addr
          }
        }
        if n.kind == parse.Assign && (tree.nodes[int n.a].kind == parse.Index || (types.operand tree n.a).kind == parse.Field) then {
          let place = types.operand tree n.a
          if place.kind == parse.Field && tree.nodes[int place.a].kind == parse.Index && owns_fields t (instance.outer t inferred[int place.a]) then push writes Write { place.a, ADDRESS }
          if (types.operand tree n.a).kind == parse.Field && instance.stack_sequence (instance.outer t inferred[int n.a]).kind && tree.nodes[int n.b].kind == parse.Name then push writes Write { n.b, ADDRESS }
          if (instance.outer t inferred[int n.b]).kind != types.Never then depth = instance.save stack depth (int n.a)
        } else if n.kind == parse.Assign then {
          let place = types.operand tree n.a
          if place.kind != parse.Name then {
            if symbols.len > 1 then return "unsupported local assignment"
            continue
          }
          let why = assigned_name tree t inferred writes stack depth initializer n place rhs_type
          if why.len != 0 then return why
        }
        let want = instance.outer t inferred[int n.a]
        if n.kind == parse.Assign && want.kind == types.Slice && tree.nodes[int n.b].kind == parse.Prefix && tree.input.tokens[int tree.nodes[int n.b].token].kind == lex.Copy then {
          targets[int n.b] = TEMPORARY
          push writes Write { n.b, SEQUENCE_DATA }
        }
        let projection = n.kind == parse.Assign && (want.kind == types.Slice || want.kind == types.View) && returned_sequence tree t inferred n.b
        depth = instance.save stack depth (if projection then 0 - tree.nodes.len - int n.b else int n.b)
      }
      parse.Select => {
        if optional_array t (instance.outer t inferred[id]) then {
          var arm = n.a
          while arm != 0 {
            let a = tree.nodes[int arm]
            if (instance.outer t inferred[int a.c]).kind == types.Array then {
              targets[id] = take_stack scopes[0..open] TEMPORARY active need
              if targets[id] == 0 then return "data stack capacity"
              break
            }
            arm = a.next
          }
        }
        depth = instance.save stack depth scope_end
        depth = instance.save stack depth (int n.a)
        depth = instance.save stack depth id
        depth = instance.save stack depth branch_start
        let why = select_heads catalog tree t inferred targets writes stack depth n
        if why.len != 0 then return why
      }
      parse.Case | parse.Arm => {
        if n.next != 0 then {
          depth = instance.save stack depth (int n.next)
          depth = instance.save stack depth next_arm
        }
        if !arm_storage catalog t inferred targets scopes[0..open] active need n id then return "data stack capacity"
        depth = instance.save stack depth (int (if n.kind == parse.Case then n.c else n.b))
      }
      parse.If | parse.IfLet | parse.Match => {
        depth = instance.save stack depth scope_end
        if n.kind == parse.Match then mark_tails tree t fields (instance.through t inferred[int n.a]) n.b targets
        if n.kind != parse.Match && n.c != 0 then {
          depth = instance.save stack depth (int n.c)
          depth = instance.save stack depth next_arm
        }
        depth = instance.save stack depth (int n.b)
        depth = instance.save stack depth id
        depth = instance.save stack depth branch_start
        depth = instance.save stack depth (int n.a)
      }
      parse.Binary | parse.For | parse.While | parse.Range => {
        depth = instance.save stack depth (int n.b)
        if n.kind == parse.For then {
          let port = instance.outer t inferred[int n.a]
          let kind = port.kind
          if kind == types.Receive then push writes Write { n.a, BORROW_HANDLE }
          if kind == types.Receive && (array_message t port || stack_record t (instance.outer t port.a)) then {
            let _ = remember catalog t (types.intern t types.Optional port.a 0)
            targets[id] = take_stack scopes[0..open] TEMPORARY active need
            if targets[id] == 0 then return "data stack capacity"
          }
          if instance.stack_sequence kind && !sequence_source tree t inferred targets writes n.a then return "unsupported sequence iterable"
          if kind != types.Receive && !settle_values catalog tree t inferred targets writes active need n.a (kind == types.Slice || kind == types.View) then return "data stack capacity"
          if kind == types.Bound && (types.operand tree n.a).kind == parse.Field then push writes Write { n.a, ADDRESS }
          if tree.nodes[int n.a].kind != parse.Range then {
            let seq = instance.through t inferred[int n.a]
            if kind != types.Receive && stack_record t (instance.outer t seq.a) then {
              let _ = remember catalog t seq.a
              targets[id] = take_stack scopes[0..open] TEMPORARY active need
              if targets[id] == 0 then return "iteration stack capacity"
            }
            depth = instance.save stack depth (next_arm + int seq.a)
          }
          depth = instance.save stack depth (0 - id)
        }
        depth = instance.save stack depth (int n.a)
      }
      parse.Index | parse.Field => {
        discover_projection tree t inferred targets writes stack depth n
      }
      parse.Prefix => {
        let op = tree.input.tokens[int n.token].kind
        if op == lex.Spawn && n.flags == 3 then {
          catalog.launcher = function_index + 1
          let why = discover_start tree t inferred targets writes stack depth n
          if why.len != 0 then return why
          continue
        }
        let port = receive tree n
        if port != 0 && u32 id == initializer && ((instance.outer t inferred[id]).kind == types.Buffer || array_message t (instance.outer t inferred[int port]) || stack_record t (instance.outer t inferred[id])) then {
          if !handle_place tree t inferred port then return "expected handle binding"
          push writes Write { port, BORROW_HANDLE }
          if tree.nodes[int port].kind == parse.Prefix then push writes Write { tree.nodes[int port].a, BORROW_HANDLE }
          depth = instance.save stack depth (int port)
          continue
        }
        if op == lex.Ref || op == lex.Copy && sequence_ref t (instance.outer t inferred[int n.a]) then {
          let place = types.operand tree n.a
          if op == lex.Ref && place.kind == parse.Index then {
            let _ = remember catalog t inferred[int place.a]
          }
          let why = address_use tree t inferred targets writes n.a
          if why.len != 0 then {
            if op == lex.Ref then return why
            targets[id] = TEMPORARY
          }
        }
        depth = instance.save stack depth (int n.a)
      }
      parse.Return => {
        let value = instance.outer t inferred[int n.a]
        var home = u32 0
        if n.d != 0 && n.a != 0 && scalar value.kind < 0 then {
          let call = inlined_scope scopes[0..open] n.d
          if call < 0 then return "missing inline scope"
          home = scopes[call].home
          depth = instance.save stack depth id
          depth = instance.save stack depth return_end
        }
        if n.a != 0 && instance.stack_sequence value.kind then {
          pending = sequence_arms tree t inferred targets writes arms pending n.a home
          if pending < 0 then return "unsupported sequence result"
        }
        depth = instance.save stack depth (int n.a)
      }
      parse.Unary | parse.Assert | parse.Panic | parse.Loop => depth = instance.save stack depth (int n.a)
      parse.Boolean | parse.Integer | parse.Decimal | parse.Name | parse.Break | parse.Continue | parse.String | parse.Blob | parse.Use => { }
      _ => if symbols.len > 1 then return "unsupported application expression"
    }
  }
  ""
}

fn bind_scalar f ref Func, s ref Builder, value int, write u32 -> int = {
  if write & ADDRESS == 0 || !input.scalar f.values[value].ty then return value
  let base = aggregate.slot f s (input.width f.values[value].ty / 8)
  aggregate.store_value f s base value
  base
}

-- Destructure one result in declaration order. Every binding,
-- including a blank, consumes a resolver slot.
fn bind_value f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, head u32, start int, limit int, lastset ref arr input.BINDINGS int, writes slice u32, targets slice u32, homes view byte -> str = {
  var locals = start
  let value = take s
  if tree.nodes[int head].next != 0 then {
    let plain = t.items[int item.plain]
    if plain.kind != types.Tuple || plain.count != boot.count tree head then return "unsupported binding"
    let bytes = inline_size imports tree t item
    let base = aggregate.slot f s bytes
    if !aggregate.transfer_bytes f s base value bytes imports.clear imports.move then return "tuple binding capacity"
    var binding = head
    for i in 0..int plain.count {
      if locals == limit then return "local capacity"
      locals = locals + 1
      let _, offset, _ = field_layout imports tree t item (u32 (i + 1))
      let part = t.items[int imports.fields[int plain.first + i]]
      if nested_owner t (instance.outer t part.plain) then return "unsupported nested option"
      let addr = aggregate.address f s base offset
      if t.layouts[int part.plain].shape >= placement.SIZED then {
        let home = int targets[int binding]
        if home == 0 then return "missing tuple home"
        homes[locals] = byte home
        let src = aggregate.read f s addr PTR
        if instance.stack_sequence part.kind then {
          let why = fill_stack f s imports (imports.base + home) (stride_of t part) src (aggregate.read f s src INT) false
          if why.len != 0 then return why
        } else if !place_record f s imports part home src then return "tuple part capacity"
        s.path.slots[locals] = take s
      } else if representation t part.plain == input.STR then {
        s.path.slots[locals] = aggregate.read f s addr PTR
        s.path.slots[locals + input.LOCALS] = aggregate.read f s (aggregate.address f s addr 8) INT
      } else if inline_value t part then {
        let row = t.layouts[int part.plain]
        if row.parts != 0 then {
          let home = int targets[int binding]
          let desc = int imports.descriptors[int part.plain]
          put s addr
          if home == 0 || desc < layout.FIRST || !aggregate.copy_parts f s imports.table imports.tuple_part imports.clear imports.move (imports.base + home - 1) desc 0xffffffffffffffff 0 then return "nested tuple copy capacity"
          s.path.slots[locals] = take s
        } else {
          let dst = aggregate.slot f s (int row.size)
          if !aggregate.transfer_bytes f s dst addr (int row.size) imports.clear imports.move then return "tuple field capacity"
          s.path.slots[locals] = dst
        }
        if owns_fields t part || owning_option t part then retain f s imports locals part.plain
      } else {
        let scalar_value = aggregate.read f s addr (if part.kind == types.Ref then PTR else representation t part.plain)
        s.path.slots[locals] = bind_scalar f s scalar_value writes[int binding]
      }
      lastset[locals] = int (writes[int binding] & ADDRESS - 1)
      binding = tree.nodes[int binding].next
    }
    return ""
  }
  if locals == limit then return "local capacity"
  locals = locals + 1
  lastset[locals] = if inline_value t item then 0 else int (writes[int head] & ADDRESS - 1)
  if inline_value t item then {
    let owner = owns_fields t item || owning_option t item || handle_buffer t item || owned_array t item
    if tree.input.tokens[int tree.nodes[int head].token].kind == lex.Blank && !owner then return ""
    let bytes = if optional_handle t item then 16 else inline_size imports tree t item
    let base = aggregate.slot f s bytes
    if !aggregate.transfer_bytes f s base value bytes imports.clear imports.move then return "array binding capacity"
    s.path.slots[locals] = base
    if owner then {
      lastset[locals] = 0 - int (writes[int head] & ADDRESS - 1)
      retain f s imports locals item.plain
    }
  } else {
    if (cap_handle item || endpoint item) && writes[int head] & ADDRESS != 0 then {
      let addr = aggregate.slot f s 8
      aggregate.store_value f s addr value
      s.path.slots[locals] = addr
      retain f s imports locals item.plain
    } else {
      s.path.slots[locals] = bind_scalar f s value writes[int head]
      s.path.slots[locals + input.LOCALS] = s.extra[s.count]
    }
  }
  ""
}

-- A call or an array reference supplies a header. A view
-- supplies the data and length separately.
fn sequence_operand tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, id u32, kind types.Kind -> u32, str = {
  let init = tree.nodes[int id]
  if sequence_choice tree id || init.kind == parse.Block || (types.operand tree id).kind == parse.Field then return id, ""
  if init.kind == parse.Call && (tree.refs[int tree.nodes[int init.a].token] != 0 || encoding tree init) then return id, ""
  if init.kind == parse.Prefix then {
    let port = receive tree init
    if port != 0 then return port, ""
    if targets[int id] == TEMPORARY then return 0, "expected local array reference"
    let source = instance.outer t inferred[int init.a]
    if tree.input.tokens[int init.token].kind == lex.Try && optional_array t source then return id, ""
    if tree.input.tokens[int init.token].kind != lex.Copy || !sequence_ref t source && (kind != types.Array || source.kind != types.View && source.kind != types.Slice) then return 0, "expected sequence copy"
    return init.a, ""
  }
  0, ""
}

-- Stack numbers here are one-based, with globals before local stacks.
-- Empty construction keeps mapped pages. On assignment the
-- destination already exists. A local copy includes its header.
-- A view supplies only data and the element count.
-- Encode writes a new binding directly. For reassignment it writes
-- to a temporary first, so the input can alias the destination.
fn place_sequence f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, n parse.Node, item types.Type, home int, locals int, current int -> str = {
  let init = types.operand tree n.b
  let stride = stride_of t item
  if stride == 0 || n.kind == parse.Let && tree.nodes[int n.a].next != 0 then return "unsupported buffer initializer"
  if home == 0 && current == 0 || imports.stack == 0 then return "buffer capacity"
  if n.kind == parse.Let && (encoding tree init || sequence_choice tree n.b || init.kind == parse.Block || init.kind == parse.Field) then return ""
  let port = receive tree init
  if port != 0 && item.kind == types.Buffer then return receive_sized f s imports tree t item (home - imports.base) 0
  if port != 0 then { return receive_array f s pool imports tree t item home 0 }
  var source = 0
  var length = 0
  let encoded = encoding tree init
  let from_view = encoded || init.kind == parse.Prefix && representation t inferred[int init.a] == input.STR
  if encoded || init.kind == parse.Prefix then {
    if !encoded && (instance.through t inferred[int init.a]).kind == types.Slice && !holder.unpack_with f s imports.unpack (s.count - 1) then return "copy slice capacity"
    source = take s
    length = if from_view then s.extra[s.count] else aggregate.read f s source INT
  } else if init.kind == parse.Call && tree.refs[int tree.nodes[int init.a].token] != 0 then {
    source = take s
    if !split_buffer t item then length = aggregate.read f s source INT
  } else if init.kind == parse.Name then {
    let slot = tree.refs[int init.token]
    if slot > 0x80000000 + u32 locals then return "expected buffer"
    if slot > 0x80000000 then source = s.path.slots[int (slot - 0x80000000)] else {
      let member = compiler.fold.declaration tree init
      if member < 0 || imports.offsets[member].stack == 0 && !imports.offsets[member].mapped then return "expected global buffer"
      let base, _ = global_place f s imports.offsets[member] false
      source = aggregate.read f s base PTR
    }
    if !split_buffer t item then length = aggregate.read f s source INT
  } else if init.kind == parse.Call && item.kind == types.Buffer then {
    let head = tree.nodes[int init.a]
    if head.kind != parse.Name || tree.refs[int head.token] != 0 || !lex.same (types.spelling tree head) "buffer" then return "expected buffer constructor"
    if current != 0 then {
      put s current
      put s (aggregate.literal f s 1)
      if !invoke f s (if split_buffer t item then imports.reset else imports.trim) 2 input.UNIT then return "call capacity"
      put s current
      return ""
    }
  } else return "unsupported buffer initializer"
  if split_buffer t item then {
    let descriptor = int imports.descriptors[int item.plain]
    if descriptor < layout.FIRST || from_view then return "unsupported holder buffer destination"
    if home == 0 then {
      if !holder.assign_with f s imports.desc imports.assign descriptor current source then return "holder assignment capacity"
      put s current
      return ""
    }
    if !holder.local f s imports.desc imports.place descriptor (home - 1) source then return "holder buffer capacity"
    return ""
  }
  if home == 0 then {
    if !aggregate.replace_buffer f s imports.stackcopy current source length stride from_view then return "buffer assignment"
    put s current
    return ""
  }
  fill_stack f s imports home stride source length from_view
}

fn parameters f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, signature u32, locals ref int, result_size int, result_addr ref int -> str = {
  var param = t.items[int signature].a
  var arg = 0
  while param != 0 {
    let item = t.items[int param]
    let value = storage_type t item.a
    if handle_buffer t value || owned_array t value then return "unsupported handle buffer parameter"
    if nested_owner t value then return "unsupported nested option"
    let indirect = stack_record t value || inline_value t value && inline_size imports tree t value != 0 || supported_ref imports tree t value || sequence_ref t value || instance.stack_sequence value.kind
    let ty = representation t item.a
    if !indirect && ty <= input.UNIT || copy locals == input.PARAMETERS then return "unsupported parameter"
    locals = copy locals + 1
    s.path.slots[copy locals] = emit f s { op = ARG, ty = (if indirect || ty == input.STR then PTR else ty), imm = arg }
    arg = arg + 1
    if ty == input.STR then {
      s.path.slots[copy locals + input.LOCALS] = emit f s { op = ARG, ty = INT, imm = arg }
      arg = arg + 1
    }
    param = item.b
  }
  if result_size != 0 then result_addr = emit f s { op = ARG, ty = PTR, imm = arg }
  ""
}

-- The program and a started function own their variable-size parameters
-- on their first stacks. Any other uses them where the caller has them.
fn copy_parameters f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, signature u32, homes view byte -> str = {
  var param = t.items[int signature].a
  var local = 1
  var home = 0
  while param != 0 {
    let item = t.items[int param]
    let ty = instance.outer t item.a
    if !imports.lent && (stack_record t ty || instance.stack_sequence ty.kind) then {
      home = home + 1
      homes[local] = byte home
      let why = copy_whole f s imports t ty home s.path.slots[local]
      if why.len != 0 then return why
      s.path.slots[local] = take s
    }
    if owns_fields t ty || owning_option t ty then retain f s imports local ty.plain
    local = local + 1
    param = item.b
  }
  ""
}

fn copy_whole f ref Func, s ref Builder, imports ref Imports, t ref types.Table, ty types.Type, home int, src int -> str = {
  if !stack_record t ty then return copy_choice f s imports t ty home src
  if place_record f s imports ty home src then "" else "record copy capacity"
}

fn fill_stack f ref Func, s ref Builder, imports ref Imports, home int, stride int, source int, length int, from_view bool -> str = {
  put s (aggregate.home f s (home - 1))
  if source == 0 then {
    if !aggregate.claim f s imports.stack 1 layout.FIRST then return "call capacity"
    aggregate.store_value f s s.stack[s.count - 1] (aggregate.literal f s 0)
  } else {
    put s source
    put s length
    put s (aggregate.literal f s stride)
    put s (aggregate.literal f s (if from_view then 0 else 1))
    if !aggregate.claim f s imports.fill 5 layout.FIRST then return "call capacity"
  }
  ""
}

-- The handles the variable has now go after the new value gave up its own.
-- It has none once they moved out.
fn assign_sequence f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, n parse.Node, place parse.Node, locals int, homes slice byte -> str = {
  let slot = tree.refs[int place.token]
  if slot > 0x80000000 + u32 locals then return "expected buffer"
  let item = instance.outer t inferred[int n.b]
  let owned = handle_buffer t item
  let init = tree.nodes[int n.b]
  if owned && init.kind == parse.Name && !take_owner f s tree init then return "expected local buffer"
  if slot <= 0x80000000 then {
    let member = compiler.fold.declaration tree place
    if member < 0 || imports.offsets[member].stack == 0 && !imports.offsets[member].mapped then return "expected global buffer"
    let g = imports.offsets[member]
    let rhs = types.operand tree n.b
    let empty = rhs.kind == parse.Call && tree.refs[int tree.nodes[int rhs.a].token] == 0 && !encoding tree rhs
    var current = 0
    if empty || g.mapped || owned then {
      let base, _ = global_place f s g false
      current = aggregate.read f s base PTR
    }
    if owned && !release_value f s imports tree t item current then return "buffer release capacity"
    let why = place_sequence f s pool imports tree t inferred n item (int g.stack) locals current
    if why.len != 0 then return why
    let header = take s
    if !empty && !g.mapped then {
      let base, _ = global_place f s g false
      aggregate.store_value f s base header
    }
    return ""
  }
  let local = int (slot - 0x80000000)
  let indirect = (instance.outer t inferred[int n.a]).kind == types.Ref
  if !indirect && homes[local] == 0 then return "expected local buffer"
  let home = if indirect then 0 else imports.base + int homes[local]
  let current = s.path.slots[local]
  if owned then {
    if indirect then {
      if !release_value f s imports tree t item current then return "buffer release capacity"
    } else if !release_fields f s imports tree t local current s.path.slots[local + input.LOCALS] then return "buffer release capacity"
  }
  let why = place_sequence f s pool imports tree t inferred n item home locals current
  if why.len != 0 then return why
  s.path.slots[local] = take s
  if owned && !indirect then retain f s imports local item.plain
  ""
}

-- A nested push can change the count. Read it only after the
-- scalar operand has finished, for both kinds of buffer.
-- Evaluate a field address once, after the pushed element.
fn buffer_op f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, n parse.Node, stack ref buffer Step, depth ref int, step Step, locals int -> str = {
  let phase = step.phase
  let dst = types.operand tree n.b
  let slot = tree.refs[int dst.token]
  let seq = instance.through t inferred[int n.b]
  let field = (dst.kind == parse.Field || dst.kind == parse.Index) && counted seq.kind
  if !field && (dst.kind != parse.Name || slot > 0x80000000 + u32 locals || !counted seq.kind) then return "expected buffer"
  if dst.next != 0 && split_buffer t seq then return push_record f s imports tree t seq stack depth step n.b dst.next
  if phase == 0 && (field || dst.next != 0) then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    if field then depth = instance.save stack (copy depth) Step { n.b, 0 }
    if dst.next != 0 then {
      mark_owner s t (copy depth) seq.a
      depth = schedule_field tree t inferred stack (copy depth) dst.next seq.a
    }
    return ""
  }
  var header = 0
  if field then header = take s else if slot > 0x80000000 then header = s.path.slots[int (slot - 0x80000000)] else {
    let member = compiler.fold.declaration tree dst
    if member < 0 || imports.offsets[member].offset == 0 then return "expected global buffer"
    let base, _ = global_place f s imports.offsets[member] false
    header = if seq.kind == types.Bound then base else aggregate.read f s base PTR
  }
  if dst.next == 0 then {
    if handle_buffer t seq then {
      if seq.kind == types.Buffer then {
        if !release_value f s imports tree t seq header then return "trim capacity"
      } else {
        let bytes = inline_size imports tree t seq
        if bytes <= 0 || bytes > 4080 then return "unsupported handle buffer size"
        let snapshot = aggregate.slot f s bytes
        if !aggregate.transfer_bytes f s snapshot header bytes imports.clear imports.move || !release_value f s imports tree t seq snapshot then return "trim capacity"
      }
    }
    if seq.kind == types.Bound then aggregate.store_value f s header (aggregate.literal f s 0) else {
      put s header
      put s (aggregate.literal f s 0)
      if !invoke f s (if split_buffer t seq then imports.reset else imports.trim) 2 input.UNIT then return "call capacity"
    }
  } else {
    let stride = stride_of t seq
    if stride == 0 then return "unsupported buffer element"
    let count = if seq.kind == types.Bound then aggregate.checked_count f s header (int seq.b) else aggregate.read f s header INT
    let base = aggregate.address f s header 8
    let addr = emit f s { op = (if seq.kind == types.Bound then ELEMENT else NEXT), ty = PTR, a = base, b = count, imm = stride }
    if seq.kind == types.Buffer then {
      put s addr
      put s (aggregate.literal f s stride)
      if !invoke f s imports.claim 2 input.UNIT then return "push capacity"
    }
    let value = take s
    if inline_value t (instance.outer t seq.a) then {
      if !aggregate.transfer_bytes f s addr value stride imports.clear imports.move then return "buffer element capacity"
    } else {
      aggregate.store_value f s addr value
      if representation t seq.a == input.STR then {
        if s.extra[s.count] == 0 then return "missing view length"
        aggregate.store_value f s (aggregate.address f s addr 8) s.extra[s.count]
      }
    }
    aggregate.store_value f s header (sum f s count (aggregate.literal f s 1))
    put s addr
  }
  ""
}

fn schema_literal f ref Func, s ref Builder, pool ref Pool, tree ref types.Source, t ref types.Table, id u32, message bool -> str = {
  var w = compiler.shape.Writer { message = message }
  compiler.shape.write w t tree id false
  if w.failed || w.invalid || t.error.len != 0 || w.bytes.len == 0 then return "unsupported codec schema"
  if !fits pool w.bytes.len then return "literal pool capacity"
  extend pool w.bytes.len
  std.blit pool.bytes[pool.n..pool.n + w.bytes.len] w.bytes[0..w.bytes.len]
  let schema = emit f s { op = DATA, ty = PTR, imm = pool.n }
  pool.n = pool.n + w.bytes.len
  let schema_length = aggregate.literal f s w.bytes.len
  putwide s schema schema_length
  ""
}

-- Decode fills the aligned payload of a cleared optional.
-- Encode writes to a fresh byte array. A fixed value needs
-- its schema and size but no dynamic field-walk table.
-- Transient numeric enums use the explicit tag width and permitted
-- values. This schema is never used to describe a persistent root.
fn value_codec f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, t ref types.Table, id u32, home int, decode bool -> str = {
  let item = instance.outer t id
  let primitive = input.scalar (scalar item.kind)
  let held = stack_record t item
  var width, offset = payload_layout t item
  let variant = held && t.layouts[int item.plain].shape == placement.SIZED
  if held then {
    let row = t.layouts[int item.plain]
    if row.shape != placement.HELD && !variant || row.flags & (placement.REFERENCE | placement.LINK | placement.OBJECT | placement.HANDLE) != 0 then return "unsupported codec layout"
    width = int row.size
    offset = 8
  }
  let array = !decode && item.kind == types.Array && stride_of t item != 0
  if array then offset = 8 else if width == 0 && !variant then return "unsupported codec layout"
  let tag = enum_tag tree item
  if tag != 0 && tag != input.U32 && tree.nodes[int tree.nodes[int item.a].a].b != 0 then {
    for i in 0..int item.count {
      if !instance.numeric (instance.outer t imports.fields[int item.first + i]).kind then return "unsupported codec payload"
    }
    let body = tree.nodes[int tree.nodes[int item.a].a]
    let size = 2 + 8 * int (boot.count tree body.a)
    if size > 4096 || !fits pool size then return "enum schema capacity"
    extend pool size
    pool.bytes[pool.n] = 0xff
    pool.bytes[pool.n + 1] = byte (input.width tag / 8)
    var arm = body.a
    var cursor = pool.n + 2
    while arm != 0 {
      let v = tree.nodes[int arm]
      store pool.bytes cursor (variant_tag tree v)
      arm = v.next
      cursor = cursor + 8
    }
    putwide s (emit f s { op = DATA, ty = PTR, imm = pool.n }) (aggregate.literal f s size)
    pool.n = pool.n + size
  } else {
    let why = schema_literal f s pool tree t item.plain false
    if why.len != 0 then return why
  }
  let schema = take s
  let schema_length = s.extra[s.count]
  if decode && !holder.unpack_with f s imports.unpack (s.count - 1) then return "decode slice capacity"
  let value = take s
  let length = s.extra[s.count]
  var result = 0
  if decode then {
    if length == 0 then return "expected byte slice"
    if held then {
      let target = instance.outer t (types.intern t types.Optional id 0)
      if !place_record f s imports target home 0 then return "decode destination capacity"
      result = take s
    } else {
      result = aggregate.slot f s (offset + width)
      if !aggregate.transfer_bytes f s result 0 (offset + width) imports.clear imports.move then return "decode capacity"
    }
  } else {
    put s (aggregate.home f s (imports.base + home - 1))
    if !aggregate.claim f s imports.stack 1 layout.FIRST then return "encode capacity"
    result = take s
    aggregate.store_value f s result (aggregate.literal f s 0)
  }
  putwide s schema schema_length
  if decode then {
    putwide s value length
    put s (aggregate.address f s result offset)
  } else {
    if primitive then {
      let tmp = aggregate.slot f s width
      aggregate.store_value f s tmp value
      put s tmp
    } else put s value
    put s result
    put s (aggregate.literal f s (if array then stride_of t item else if variant then 1 else 0))
  }
  put s (aggregate.literal f s width)
  if held then {
    put s (emit f s { op = DATA, ty = PTR, imm = imports.desc })
    put s (aggregate.literal f s (int imports.descriptors[int item.plain]))
  } else {
    let zero = aggregate.literal f s 0
    put s zero
    put s zero
  }
  let op = if decode then input.DECODE else input.ENCODE
  if !codec.finish f s imports.builtin[op] decode result then return "codec capacity"
  ""
}

-- Each field names one aligned word. The low two bits select a
-- writer, reader or Memory. Reject owners we cannot release here.
-- Walk in declaration order. Each nested offset is relative to
-- its parent, while the wire table addresses the entire message.
-- The tag takes the first word of an optional grant.
-- A boot message reaches another cell, so it holds no task.
fn attachments imports ref Imports, tree ref types.Source, t ref types.Table, record u32, slots ref arr input.MESSAGE_FIELDS int, boot bool, checked ref bool -> int = {
  let root = instance.outer t record
  if boot && (root.kind == types.Program || optional_handle t root) then {
    let optional = root.kind == types.Optional
    let field = if optional then instance.outer t root.a else root
    let role = handle_role field
    if role == 3 && !memory_handle field && field.kind != types.Program then return 0
    slots[0] = role + (if optional then 8 + 4 else 0)
    return 4 + 16 * role + (if field.kind == types.Program then input.tasks.PROGRAM_BITS else 0)
  }
  var path = arr 64 Cleanup
  var depth = 1
  path[0].ty = record
  var count = 0
  var scale = 16
  var direction = 4
  while depth > 0 {
    let frame = ref path[depth - 1]
    let item = t.items[int frame.ty]
    if frame.field == item.count then {
      depth = depth - 1
      continue
    }
    let id = int imports.fields[int (item.first + frame.field)]
    frame.field = frame.field + 1
    if t.layouts[id].flags & placement.HANDLE == 0 then {
      if t.layouts[id].flags & placement.NONPLAIN != 0 then checked = true
      if !boot && t.layouts[id].flags & (placement.REFERENCE | placement.OBJECT | placement.LINK) != 0 then return 0
      continue
    }
    let part = t.items[id]
    let size, start, _ = field_layout imports tree t item frame.field
    if size == 0 then return 0
    if part.kind == types.Named && enum_tag tree part == 0 then {
      if depth == path.len || int t.layouts[id].size > size - start then return 0
      path[depth] = Cleanup { part.plain, frame.base + start, 0 }
      depth = depth + 1
      continue
    }
    let optional = optional_message t part
    let field = if optional then instance.outer t part.a else part
    let role = message_role field
    if role == 0 || count == slots.len || boot && (field.kind == types.Task || role == 3 && !memory_handle field && field.kind != types.Program) then return 0
    if boot && field.kind == types.Program then direction = direction + int (u64 input.tasks.PROGRAM_BITS << u64 count)
    let offset = start + (if optional then 8 else 0)
    if offset % 8 != 0 || offset + 8 > size || frame.base + offset >= 4096 then return 0
    slots[count] = frame.base + offset + role + (if optional then 4 else 0) + object_kind field * 4096
    direction = direction + scale * role
    scale = scale * 4
    count = count + 1
  }
  if count == 0 then 0 else direction
}

-- This adapter writes a fixed record, including a handle at a
-- known offset. Check the declaration before binding either end.
fn mailbox_packet tree ref types.Source, t ref types.Table, fields slice u32, item types.Type -> bool = {
  if item.kind != types.Named || item.count != 3 || item.b != 0 then return false
  let decl = tree.nodes[int item.a]
  let d = tree.definitions[types.member tree.definitions decl.token]
  if !lex.same tree.input.source[d.name..d.end] "std.mailbox.Packet" then return false
  let body = tree.nodes[int decl.a]
  if body.kind != parse.Record then return false
  var field = body.a
  for i in 0..3 {
    if field == 0 then return false
    let node = tree.nodes[int field]
    let word = types.spelling tree node
    let ty = instance.outer t fields[int item.first + i]
    if i == 0 then {
      if !lex.same word "size" || ty.kind != types.Int then return false
    } else if i == 1 then {
      if !lex.same word "gift" || ty.kind != types.Optional || !memory_handle (instance.outer t ty.a) then return false
    } else if !lex.same word "bytes" || ty.kind != types.Fixed || ty.b != 4000 || (instance.outer t ty.a).kind != types.Byte then return false
    field = node.next
  }
  field == 0 && int item.plain < t.layouts.len && t.layouts[int item.plain].size == 4024
}

-- The sending call consumes the attachments on either outcome.
-- On receipt only a successful test transfers them to the caller.
-- SELECT_EXPECT describes that receipt to the select before it.
fn record_message f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, op int -> str = {
  if (op == input.SEND_RECORD || op == input.SELECT_RECORD) && sized_message t item then {
    if int item.plain >= imports.descriptors.len then return "missing sized descriptor"
    let ty = int imports.descriptors[int item.plain]
    if ty < layout.FIRST then return "missing sized descriptor"
    put s (emit f s { op = DATA, ty = PTR, imm = imports.desc })
    put s (aggregate.literal f s ty)
    if op == input.SELECT_RECORD then {
      put s (aggregate.slot f s 16)
      if !invoke f s imports.builtin[input.SELECT_SIZED] 5 input.UNIT then return "sized offer capacity"
    } else if !invoke f s imports.builtin[input.SEND_SIZED] 4 BOOL then return "sized send capacity"
    return ""
  }
  let expecting = op == input.SELECT_EXPECT
  let send_value = op != input.RECV_RECORD && !expecting
  let handle = message_role item
  let word = handle != 0 || input.scalar (scalar item.kind)
  let optional = optional_message t item
  if !word && item.kind != types.Optional && item.kind != types.Named && item.kind != types.Fixed then return "unsupported channel payload"
  let owning = handle != 0 || optional || owns_fields t item
  var offset = 8
  var schema = 0
  var length = 0
  if int item.plain >= t.layouts.len then return "missing payload layout"
  let row = t.layouts[int item.plain]
  if !send_value && row.size > 4000 && mailbox_packet tree t imports.fields item then {
    if expecting then {
      var none = arr input.MESSAGE_FIELDS int
      if !tasks.expect f s imports.builtin[op] 0 none 0 0 0 tasks.PACKET then return "select capacity"
      return ""
    }
    if !tasks.receive_packet f s imports.builtin[input.RECV_PACKET] (8 + int row.size) 8 then return "packet capacity"
    return ""
  }
  let packed = send_value && item.kind == types.Named && (row.shape == placement.HELD || row.shape == placement.SIZED && owning) && row.flags & (placement.REFERENCE | placement.OBJECT | placement.LINK) == 0
  if !owning && !packed then {
    let width, alignment = payload_layout t item
    if width == 0 then return "unsupported channel payload"
    offset = alignment
    if !send_value && row.size <= 4000 then {
      let why = schema_literal f s pool tree t item.plain false
      if why.len != 0 then return why
      schema = take s
      length = s.extra[s.count]
    }
  }
  var size = int row.size
  if packed && row.shape == placement.SIZED then {
    let prefix, _, _ = field_layout imports tree t item t.items[int item.plain].count
    size = prefix - 8
  }
  if !packed && row.shape != placement.FIXED || size <= 0 || size > 65536 - 8 || packed && size > 4000 || owning && row.shape == placement.FIXED && row.alignment != 8 then return "unsupported record message"
  var slots = arr input.MESSAGE_FIELDS int
  var checked = false
  if handle != 0 then slots[0] = handle else if optional then slots[0] = 12 + message_role (instance.outer t item.a) else if owning && attachments imports tree t item.plain slots false checked == 0 then return "unsupported record attachments"
  if !send_value && checked then {
    let why = schema_literal f s pool tree t item.plain true
    if why.len != 0 then return why
    schema = take s
    length = s.extra[s.count]
  }
  if send_value then {
    if row.flags & placement.LINK != 0 then {
      if owning || packed then return "unsupported linked message"
      let value = s.stack[s.count - 1]
      let why = schema_literal f s pool tree t item.plain false
      if why.len != 0 then return why
      put s (aggregate.literal f s size)
      if !invoke f s imports.builtin[input.CHECK_LINKS] 3 BOOL then return "link check capacity"
      guard f s (take s) true 102
      put s value
    }
    if word then {
      let tmp = aggregate.slot f s size
      aggregate.store_value f s tmp (take s)
      put s tmp
    }
    put s (aggregate.literal f s size)
    tasks.attachments f s slots
    if packed then {
      if int item.plain >= imports.descriptors.len then return "missing packed descriptor"
      let ty = int imports.descriptors[int item.plain]
      if ty < layout.FIRST then return "missing packed descriptor"
      put s (emit f s { op = DATA, ty = PTR, imm = imports.desc })
      put s (aggregate.literal f s ty)
      if op != input.SELECT_RECORD then {
        put s (aggregate.literal f s 0)
        if !invoke f s imports.builtin[input.SEND_PACKED] 8 BOOL then return "packed send capacity"
        return ""
      }
    } else if op == input.SELECT_RECORD then {
      put s (aggregate.literal f s 0)
      put s (aggregate.literal f s 0)
    }
    if op == input.SELECT_RECORD then {
      put s (aggregate.slot f s (if packed && row.shape == placement.HELD then 4056 else 32))
      if !invoke f s imports.builtin[op] 8 input.UNIT then return "select capacity"
    } else {
      let hinted = op == input.SEND_RECORD
      if hinted then put s (aggregate.literal f s 0)
      if !invoke f s imports.builtin[op] (if hinted then 6 else 5) BOOL then return "send capacity"
    }
    return ""
  }
  if expecting then {
    if !tasks.expect f s imports.builtin[op] size slots schema length 0 0 then return "select capacity"
    return ""
  }
  let dst = aggregate.slot f s (size + offset)
  if !aggregate.transfer_bytes f s dst 0 (size + offset) imports.clear imports.move then return "receive capacity"
  put s (aggregate.address f s dst offset)
  put s (aggregate.literal f s size)
  if owning || size > 4000 then {
    tasks.attachments f s slots
    if schema != 0 then {
      putwide s schema length
      if !invoke f s imports.builtin[input.RECV_TYPED] 6 BOOL then return "receive capacity"
    } else if !invoke f s imports.builtin[input.RECV_RECORD] 5 BOOL then return "receive capacity"
  } else {
    putwide s schema length
    if !invoke f s imports.builtin[input.RECV_FLAT] 4 BOOL then return "receive capacity"
  }
  aggregate.store_value f s dst (take s)
  put s dst
  ""
}

-- A channel loop tests the receive tag at the header. The element
-- belongs to one turn and must be released on each exit edge.
fn receive_loop f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, port types.Type, local int, home int, lastset ref arr input.BINDINGS int -> str = {
  let item = instance.outer t port.a
  if array_message t port || stack_record t item then {
    if home == 0 then return "missing receive destination"
    let issue = if array_message t port then receive_array f s pool imports tree t item (imports.base + home) 8 else if sized_message t item then receive_sized f s imports tree t item home 8 else receive_packed f s pool imports tree t item input.RECV_PACKED home true
    if issue.len != 0 then return issue
    let base = take s
    looptest f s s.frames[s.top - 1] (aggregate.read f s base BOOL)
    s.path.slots[local] = aggregate.address f s base 8
    if owns_fields t item then retain f s imports local item.plain
    lastset[local] = 0
    return ""
  }
  var size = 16
  var offset = 8
  if item.kind == types.Int then {
    if !tasks.word_result f s imports.builtin[input.RECV_WORD] input.RECV_WORD 1 0 8 then return "receive capacity"
  } else {
    let why = record_message f s pool imports tree t item input.RECV_RECORD
    if why.len != 0 then return why
    offset = int t.layouts[int item.plain].alignment
    size = int t.layouts[int item.plain].size + offset
  }
  let dst = aggregate.slot f s size
  if !aggregate.transfer_bytes f s dst (take s) size imports.clear imports.move then return "receive capacity"
  looptest f s s.frames[s.top - 1] (aggregate.read f s dst BOOL)
  let value = aggregate.address f s dst offset
  if message_role item != 0 then {
    s.path.slots[local] = aggregate.read f s value input.CAP
  } else if input.scalar (scalar item.kind) then s.path.slots[local] = aggregate.read f s value (scalar item.kind) else {
    let base = aggregate.slot f s (size - offset)
    if !aggregate.transfer_bytes f s base value (size - offset) imports.clear imports.move then return "binding capacity"
    s.path.slots[local] = base
    if message_owner t item then retain f s imports local item.plain
  }
  lastset[local] = 0
  ""
}

-- A fixed message uses an inline destination and the checked schema.
-- A byte message uses a stack header and no schema.
fn message_argument f ref Func, s ref Builder, imports ref Imports, boot int -> int = {
  var dst = 0
  if imports.message_type != 0 then {
    if !holder.local f s imports.desc imports.place imports.message_type imports.base 0 then return 0
    dst = take s
  } else if imports.message_size != 0 then dst = aggregate.slot f s imports.message_size else {
    put s (aggregate.home f s imports.base)
    if !aggregate.claim f s imports.stack 1 layout.FIRST then return 0
    dst = take s
    aggregate.store_value f s dst (aggregate.literal f s 0)
  }
  put s boot
  put s dst
  put s (emit f s { op = DATA, ty = PTR, imm = imports.schema })
  put s (aggregate.literal f s imports.schema_len)
  put s (aggregate.literal f s imports.message_size)
  tasks.attachments f s imports.slots
  if imports.message_type != 0 then put s (emit f s { op = DATA, ty = PTR, imm = imports.desc }) else put s (aggregate.literal f s 0)
  put s (aggregate.literal f s imports.message_type)
  put s (aggregate.literal f s (imports.direction / input.tasks.PROGRAM_BITS))
  if !invoke f s imports.grants 10 input.UNIT then return 0
  dst
}

-- A local channel and a split mailbox both return two adjacent
-- owners. Scope cleanup releases the reader before the writer.
fn pair_binding f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, op int, width int, binding u32, locals int, limit int -> str = {
  if boot.count tree binding != 2 || locals + 2 > limit then return "expected channel pair"
  if !tasks.word_result f s imports.builtin[op] op 1 width 8 then return "channel capacity"
  let dst = take s
  let base = aggregate.slot f s 16
  if !aggregate.transfer_bytes f s base dst 16 imports.clear imports.move then return "tuple binding capacity"
  s.path.slots[locals + 1] = aggregate.read f s base input.CAP
  s.path.slots[locals + 2] = aggregate.read f s (aggregate.address f s base 8) input.CAP
  ""
}

-- A moved record can still be the argument to a call. Leave its
-- fields intact and carry its live flag in the second slot.
fn retain f ref Func, s ref Builder, imports ref Imports, local int, id u32 = {
  imports.owners[local] = id
  s.path.slots[local + input.LOCALS] = emit f s { op = CONST, ty = BOOL, imm = 1 }
}

-- The local at a name gives what it owns to the binding made from it.
fn take_owner f ref Func, s ref Builder, tree ref types.Source, name parse.Node -> bool = {
  let slot = tree.refs[int name.token]
  if slot <= ADDRESS || slot > ADDRESS + u32 input.LOCALS then return false
  s.path.slots[int (slot - ADDRESS) + input.LOCALS] = emit f s { op = CONST, ty = BOOL }
  true
}

-- Visit only fields with owners. Preserve each aggregate before a
-- drop can revoke its backing. An optional guards its payload, and
-- an array or bounded buffer loops over its initialized elements.
type Cleanup = rec ty u32, base int, field u32

fn release_value f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, base int -> bool = {
  if handle_role item != 0 then {
    put s (aggregate.read f s base input.CAP)
    return memory.drop_handle f s imports.builtin[input.CAP_DROP]
  }
  var pending = buffer Cleanup
  var depth = 0
  var frame = Cleanup { item.plain, base, 0 }
  loop {
    let owner = t.items[int frame.ty]
    var child = u32 0
    var addr = 0
    if owner.kind == types.Fixed || owner.kind == types.Bound || owner.kind == types.Buffer then {
      if frame.field == 0 then {
        if !handle_buffer t owner && !owned_array t owner then return false
        let stride = stride_of t owner
        if stride == 0 then return false
        addr = release_loop f s owner frame.base stride
        if addr == 0 then return false
        child = owner.a
        frame.field = 1
      } else {
        s.top = s.top - 1
        endfor f s s.frames[s.top]
      }
    } else if owner.kind == types.Optional then {
      if frame.field == 0 then {
        let part = instance.outer t owner.a
        if !owning_option t owner && !owning_option t part then return false
        put s (aggregate.read f s frame.base BOOL)
        s.top = instance.save s.frames s.top Frame { }
        branch f s s.frames[s.top - 1] input.UNIT
        addr = aggregate.address f s frame.base 8
        child = owner.a
        frame.field = 1
      } else {
        other f s s.frames[s.top - 1]
        join f s s.frames[s.top - 1]
        s.top = s.top - 1
      }
    } else if owner.kind == types.Named || owner.kind == types.Tuple then {
      while frame.field < owner.count {
        let id = imports.fields[int (owner.first + frame.field)]
        frame.field = frame.field + 1
        if t.layouts[int id].flags & placement.HANDLE == 0 then continue
        let size, offset, _ = field_layout imports tree t owner frame.field
        if size == 0 then return false
        addr = aggregate.address f s frame.base offset
        child = id
        break
      }
    } else return false
    if child == 0 then {
      if depth == 0 then break
      depth = depth - 1
      frame = pending[depth]
      continue
    }
    let part = instance.outer t child
    if handle_role part != 0 || part.kind == types.Task then {
      put s (aggregate.read f s addr input.CAP)
      if !memory.drop_handle f s imports.builtin[input.CAP_DROP] then return false
    } else {
      if part.kind == types.Buffer && handle_buffer t part then {
        depth = instance.save pending depth frame
        frame = Cleanup { part.plain, addr, 0 }
        continue
      }
      let row = t.layouts[int part.plain]
      if row.shape > placement.HELD || row.size == 0 then return false
      let saved = aggregate.slot f s (int row.size)
      if !aggregate.transfer_bytes f s saved addr (int row.size) imports.clear imports.move then return false
      depth = instance.save pending depth frame
      frame = Cleanup { part.plain, saved, 0 }
    }
  }
  true
}

fn release_loop f ref Func, s ref Builder, seq types.Type, header int, stride int -> int = {
  var index = input.LOCALS
  while index > 0 && (s.path.slots[index] != 0 || s.path.slots[index + input.LOCALS] != 0) {
    index = index - 1
  }
  if index == 0 then return 0
  var lastset = arr input.BINDINGS int
  s.path.slots[index] = aggregate.literal f s 0
  var count = 0
  if seq.kind == types.Fixed then count = aggregate.literal f s (int seq.b) else {
    let _, length = aggregate.counted f s header
    count = length
  }
  s.top = instance.save s.frames s.top Frame { }
  loophead f s s.frames[s.top - 1] index lastset 0
  let cond = emit f s { op = LT, ty = BOOL, a = s.path.slots[index], b = count }
  looptest f s s.frames[s.top - 1] cond
  put s s.path.slots[index]
  if seq.kind == types.Fixed then return aggregate.element f s header (aggregate.literal f s (int seq.b)) stride
  let data, length = aggregate.counted f s header
  aggregate.element f s data length stride
}

fn release_fields f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, local int, base int, live int -> bool = {
  let item = t.items[int imports.owners[local]]
  put s live
  s.top = instance.save s.frames s.top Frame { }
  branch f s s.frames[s.top - 1] input.UNIT
  if !release_value f s imports tree t item base then return false
  other f s s.frames[s.top - 1]
  join f s s.frames[s.top - 1]
  s.top = s.top - 1
  true
}

fn capture_result f ref Func, s ref Builder, imports ref Imports, save ref int, captures ref arr SLOTS bool -> bool = {
  if copy save == 0 || s.count == 0 || s.extra[s.count - 1] != 0 then return true
  let dst = aggregate.slot f s (copy save)
  if !aggregate.transfer_bytes f s dst (take s) (copy save) imports.clear imports.move then return false
  captures[dst] = true
  put s dst
  save = 0
  true
}

-- Moving a scalar handle leaves a null handle for scope cleanup.
-- A fixed result may still point into this owner's mapping.
-- Capture a result before releasing any owner that may back it.
-- The aggregate pass can forward this copy to the hidden result.
-- The operands from the slot first on belong to forms that the path
-- leaves before they are complete.
fn release f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, first int, locals int, keep int, bytes int, captures ref arr SLOTS bool -> bool = {
  var save = bytes
  if s.path.current == 0 then return true
  for i in 0..s.count - first {
    let slot = s.count - 1 - i
    if s.owner[slot] == 0 then continue
    let item = instance.outer t s.owner[slot]
    if !capture_result f s imports save captures then return false
    if representation t s.owner[slot] == input.CAP then {
      put s s.stack[slot]
      if !memory.drop_handle f s imports.builtin[input.CAP_DROP] then return false
    } else if !release_value f s imports tree t item s.stack[slot] then return false
  }
  for i in 0..locals - keep {
    let local = locals - i
    let value = s.path.slots[local]
    let flag = s.path.slots[local + input.LOCALS]
    let record = flag != 0 && f.values[flag].ty == BOOL
    if value == 0 || !record && f.values[value].ty != input.CAP then continue
    if !capture_result f s imports save captures then return false
    if record then {
      if !release_fields f s imports tree t local value flag then return false
    } else {
      put s value
      if !memory.drop_handle f s imports.builtin[input.CAP_DROP] then return false
    }
  }
  true
}

-- Scope restore steps carry the first free local and the checked
-- type of the outgoing expression. A loop escape has no result.
fn restore locals int, result u32 -> Step = Step { 0, locals + input.BINDINGS * int result }

fn capture_size t ref types.Table, result u32 -> int = {
  if result == 0 then return 0
  let item = instance.outer t result
  if !inline_value t item || int item.plain >= t.layouts.len then return 0
  let row = t.layouts[int item.plain]
  if row.shape != placement.FIXED || row.flags & (placement.HANDLE | placement.REFERENCE | placement.SLICE | placement.LINK) != 0 then return 0
  int row.size
}

-- Fresh aggregates already occupy independent storage. A call
-- or a named result can still alias storage held by the scope.
fn return_capture tree ref types.Source, t ref types.Table, id u32, result u32 -> int = {
  let n = tree.nodes[int id]
  if n.kind == parse.Multi || n.kind == parse.Construct then return 0
  if n.kind == parse.Call && tree.refs[int tree.nodes[int n.a].token] == 0 then {
    let word = types.spelling tree tree.nodes[int n.a]
    if lex.same word "arr" || lex.same word "buffer" || lex.same word "Some" then return 0
  }
  capture_size t result
}

fn return_value f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, dst int, bytes int, locals int, save int, captures ref arr SLOTS bool -> bool = {
  if !release f s imports tree t 0 locals 0 save captures then return false
  var value = if f.result != input.UNIT then take s else if f.entry == 0 then 0 else s.path.slots[1]
  if dst != 0 then {
    if !aggregate.transfer_bytes f s dst value bytes imports.clear imports.move then return false
    value = dst
  }
  if f.result == input.STR then f.lengths[s.path.current] = s.extra[s.count]
  let owner = if dst != 0 then imports.parts else value != 0 && f.values[value].ty >= PTR
  if !aggregate.leave f s imports.leave (if owner then value else 0) (if owner && dst != 0 then bytes / 8 else 0) then return false
  finish f s RETURN value 0 0
  true
}

-- The runtime optimizer compares signed constant words.
-- Only the application path accepts the wider literal types.
fn number f ref Func, s ref Builder, t ref types.Table, tree ref types.Source, stack ref buffer Step, depth ref int, step Step, n parse.Node, ty int -> str = {
  let entry = f.entry
  let phase = step.phase
  let token = tree.input.tokens[int n.token]
  let atom, negative = resolve.signed_atom tree.nodes tree.input step.node
  let negate = entry == 0 && token.kind == lex.Minus && (atom.kind != parse.Integer && atom.kind != parse.Decimal || atom.a != 0)
  if token.kind == lex.Bang || negate then {
    if phase == 0 then {
      depth = instance.save stack (copy depth) Step { step.node, 1 }
      depth = instance.save stack (copy depth) Step { n.a, 0 }
    } else {
      let operand = take s
      if negate && input.floating ty then put s (emit f s { op = FNEG, ty = ty, a = operand }) else if negate then {
        if !input.signed ty then return "unsupported application negation"
        let zero = emit f s { op = CONST, ty = ty }
        checked_integer f s SUB ty zero operand
      } else put s (emit f s { op = NOT, ty = BOOL, a = operand })
      if s.failed != 0 then return "runtime SSA capacity"
    }
    return ""
  }
  if !input.numeric ty || entry != 0 && ty != INT && ty != BYTE then return "invalid runtime literal"
  var value = 0
  if n.kind != parse.Unary && atom.a != 0 then {
    let _, v = instance.quantity t tree atom
    if t.error.len != 0 then return "invalid runtime unit"
    value = if input.floating ty then literal_bits (float_bits (decimal.value v.magnitude) ty) false else literal_bits v.magnitude (v.negative != 0)
  } else if input.floating ty then {
    var bits = u64 0
    if atom.kind == parse.Decimal then bits = decimal.read (types.spelling tree atom) (ty == input.F32) else {
      let magnitude, ok = parse.unsigned (types.spelling tree atom) 0xffffffffffffffff
      if !ok then return "invalid integer literal"
      bits = float_bits (float magnitude) ty
    }
    if negative then bits = bits | u64 1 << (if ty == input.F32 then 31 else 63)
    value = literal_bits bits false
  } else {
    if atom.kind != parse.Integer || atom.a != 0 then return "unsupported runtime negation"
    let bits, ok = parse.unsigned (types.spelling tree atom) 0xffffffffffffffff
    if !ok then return "invalid runtime literal"
    value = literal_bits bits negative
  }
  put s (emit f s { op = CONST, ty = ty, imm = value })
  ""
}

fn binary f ref Func, s ref Builder, operator lex.Kind, ty int -> str = {
  let right = take s
  let left = take s
  let op = EQ + int (byte operator) - int (byte lex.Eq)
  if op >= EQ && op <= GE then put s (emit f s { op = op, ty = BOOL, a = left, b = right }) else {
    if f.entry != 0 then return "unsupported runtime arithmetic"
    if !input.numeric ty then return "unsupported application arithmetic"
    let kind = match operator {
      lex.Plus => ADD
      lex.Minus => SUB
      lex.Star => MUL
      lex.Slash => DIV
      lex.Percent => REM
      lex.Amp => BITAND
      lex.Bar => BITOR
      lex.Caret => BITXOR
      lex.Shl => SHL
      lex.Shr => SHR
      _ => 0
    }
    if kind == 0 then return "unsupported application arithmetic"
    if input.floating ty then {
      if kind != ADD && kind != SUB && kind != MUL && kind != DIV then return "unsupported floating operation"
      put s (emit f s { op = kind, ty = ty, a = left, b = right })
    } else checked_integer f s kind ty left right
  }
  ""
}

-- Evaluate the subject once. Each later pattern in an arm runs
-- only after all previous comparisons have failed.
type Choice = rec
  subject int,
  length int,
  tag int,
  arm u32,
  mark int,
  pending int,
  group bool

fn patterns f ref Func, s ref Builder, tree ref types.Source, t ref types.Table, choice ref Choice, first u32 -> str = {
  let mark = s.top
  let subject = choice.subject
  let ty = if choice.tag == PTR then BOOL else if choice.tag != 0 then choice.tag else f.values[subject].ty
  var id = first
  while id != 0 {
    let n = tree.nodes[int id]
    var value = 0
    var actual = subject
    if choice.tag != 0 then {
      actual = if choice.tag == PTR then present f s subject else aggregate.read f s subject ty
      if ty != BOOL then {
        let bits, _ = variant tree n
        value = bits
      } else if lex.same (types.spelling tree n) "Some" then value = 1
    } else if n.kind == parse.Integer then {
      let bits, ok = parse.unsigned (types.spelling tree n) 0xffffffffffffffff
      if !ok then return "invalid integer pattern"
      value = literal_bits bits false
    } else {
      let member = compiler.fold.declaration tree n
      if member < 0 || t.values[member].state != compiler.fold.FOLDED then return "unchecked integer pattern"
      let v = t.values[member]
      value = literal_bits v.magnitude (v.negative != 0)
    }
    let constant = emit f s { op = CONST, ty = ty, imm = value }
    put s (emit f s { op = EQ, ty = BOOL, a = actual, b = constant })
    id = n.next
    if id != 0 then {
      s.top = instance.save s.frames s.top Frame { }
      branch f s s.frames[s.top - 1] BOOL
      put s (emit f s { op = CONST, ty = BOOL, imm = 1 })
      other f s s.frames[s.top - 1]
    }
    if s.failed != 0 then return "pattern capacity"
    if s.top > f.depth then f.depth = s.top
  }
  while s.top > mark {
    s.top = s.top - 1
    join f s s.frames[s.top]
  }
  ""
}

-- An inline value is one address. An arm that ends in a call's copy of an
-- array can leave the length too, which the arms do not all have. The reader
-- of the choice adds it.
fn end_arm s ref Builder = if s.path.current != 0 then { s.extra[s.count - 1] = 0 }

-- Long statement matches close eight tests at a time. Carry
-- only whether a later group still needs to test its patterns.
fn close_arms f ref Func, s ref Builder, choice ref Choice = {
  while s.top > choice.mark {
    s.top = s.top - 1
    join f s s.frames[s.top]
  }
  if choice.group then {
    s.top = s.top - 1
    other f s s.frames[s.top]
    join f s s.frames[s.top]
  }
}

fn next_arm f ref Func, s ref Builder, tree ref types.Source, t ref types.Table, choice ref Choice, ty int -> str = {
  if choice.pending != 0 && s.top - choice.mark == 8 then {
    close_arms f s choice
    put s s.path.slots[choice.pending]
    s.top = instance.save s.frames s.top Frame { }
    branch f s s.frames[s.top - 1] input.UNIT
    choice.mark = s.top
    choice.group = true
  }
  let arm = tree.nodes[int choice.arm]
  if arm.next == 0 then return ""
  let why = patterns f s tree t choice arm.c
  if why.len != 0 then return why
  s.top = instance.save s.frames s.top Frame { }
  branch f s s.frames[s.top - 1] ty
  if choice.pending != 0 then s.path.slots[choice.pending] = emit f s { op = CONST, ty = BOOL }
  ""
}

-- The subject and group flag survive nested matches. Reserve the
-- hidden local from the same end as a loop's hidden index.
fn match_arm f ref Func, s ref Builder, tree ref types.Source, t ref types.Table, choices ref buffer Choice, open ref int, limit ref int, lastset ref arr input.BINDINGS int, locals int, result u32, n parse.Node, tag int, first bool -> u32, str = {
  if first then {
    var pending = 0
    if (instance.outer t result).kind == types.Unit && boot.count tree n.b > 16 then {
      if locals == copy limit then return 0, "local capacity"
      pending = copy limit
      limit = pending - 1
      lastset[pending] = 0
      s.path.slots[pending] = emit f s { op = CONST, ty = BOOL, imm = 1 }
    }
    let subject = take s
    open = instance.save choices (copy open) Choice { subject = subject, length = s.extra[s.count], tag = tag, arm = n.b, mark = s.top, pending = pending }
  } else {
    let index = copy open - 1
    let prev = tree.nodes[int choices[index].arm]
    if inline_value t (instance.outer t result) then end_arm s
    if prev.next == 0 then {
      open = index
      close_arms f s choices[index]
      if choices[index].pending != 0 then {
        limit = choices[index].pending
        s.path.slots[copy limit] = 0
      }
      return 0, ""
    }
    other f s s.frames[s.top - 1]
    choices[index].arm = prev.next
  }
  let index = copy open - 1
  let item = instance.outer t result
  let ty = if inline_value t item then layout.FIRST else if item.kind == types.Ref || nullable t item then PTR else representation t result
  let why = next_arm f s tree t choices[index] ty
  tree.nodes[int choices[index].arm].b, why
}

-- Loops and reference bindings keep the header. An element,
-- range or view consumer needs the data pointer and length.
fn read_sequence f ref Func, s ref Builder, tree ref types.Source, t ref types.Table, id u32, stack slice Step, writes slice u32, header int -> str = {
  if stack.len == 0 then return "unsupported buffer value"
  let parent = tree.nodes[int stack[stack.len - 1].node]
  if parent.kind == parse.For && parent.a == id || parent.kind == parse.Let || parent.kind == parse.Assign && parent.b == id then put s header else {
    let storing = parent.kind == parse.Assign && tree.nodes[int parent.a].kind == parse.Index && tree.nodes[int parent.a].a == id
    let decoding = parent.kind == parse.Call && tree.refs[int tree.nodes[int parent.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int parent.a]) "decode"
    if parent.kind != parse.Index && !storing && parent.kind != parse.Field && !decoding && !(stack[stack.len - 1].node == 0 && stack[stack.len - 1].phase >= 0) && !lends_view t stack && (writes.len == 0 || writes[int id] & SEQUENCE_DATA == 0) then return "unsupported buffer use"
    let base, length = aggregate.counted f s header
    putwide s base length
  }
  ""
}

-- The header can be of an option's payload or a global.
fn copy_choice f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, home int, header int -> str = {
  if home > input.STACKS then return "unsupported sequence choice"
  if split_buffer t item then {
    if !place_record f s imports item home header then return "sequence choice capacity"
    return ""
  }
  return fill_stack f s imports (imports.base + home) (stride_of t item) header (aggregate.read f s header INT) false
}

-- The end of a function, a block or an arm and the right side of an
-- assignment take a named array of owners from its binding.
fn moves_array tree ref types.Source, stack slice Step, id u32 -> bool = {
  var next = stack.len
  while next > 0 {
    let step = stack[next - 1]
    if step.node == 0 then {
      if step.phase < 0 && step.phase > -3 then return false
    } else {
      let n = tree.nodes[int step.node]
      if n.kind == parse.Return then return true
      if n.kind == parse.Assign || n.kind == parse.Let then return step.phase > 0 && (next < stack.len || n.kind == parse.Assign && n.b == id)
      if step.phase <= 0 || n.kind != parse.Block && n.kind != parse.If && n.kind != parse.IfLet && n.kind != parse.Match then return false
    }
    next = next - 1
  }
  true
}

-- A guard narrows an immutable option without changing its storage.
-- A handle lies behind its tag. Moving it ends the option's life.
-- An option of an option that owns something is refused.
-- The scheduler copies the last argument before another
-- expression can mutate its slot.
-- A block result or an explicit return transfers ownership
-- before the outgoing scope releases its other locals.
-- A local whose address was borrowed keeps a pointer to its
-- owner slot. Transfer the handle, never the slot, into Some.
-- Standalone runtime bodies have no ownership or placement tables.
-- A result and an arm of a choice take a buffer's handles along.
-- settle_value's step takes no handles. Who takes them is below it.
fn read_name f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, t ref types.Table, id u32, value u32, locals int, stack slice Step, targets slice u32, writes slice u32 -> str = {
  let n = types.operand tree id
  let discarded = stack.len > 0 && stack[stack.len - 1].node == id && stack[stack.len - 1].phase < 0
  let address = writes.len != 0 && writes[int id] & ADDRESS != 0
  let ty = representation t value
  let slot = tree.refs[int n.token]
  if owned_array t (instance.outer t value) then {
    if !address && moves_array tree stack id then {
      if slot <= ADDRESS || slot > ADDRESS + u32 locals then return "expected owner array binding"
      let why = inline_result f s imports targets tree stack t (instance.outer t value) s.path.slots[int (slot - ADDRESS)] false
      consume_owner f s tree n
      return why
    }
    if stack.len == 0 then return "unsupported owner array result"
    let parent = tree.nodes[int stack[stack.len - 1].node]
    let indexing = parent.kind == parse.Assign && tree.nodes[int parent.a].kind == parse.Index && tree.nodes[int parent.a].a == id
    if !address && parent.kind == parse.Let && tree.input.tokens[int tree.nodes[int parent.a].token].kind == lex.Blank then {
      if slot <= ADDRESS || slot > ADDRESS + u32 locals then return "expected owner array binding"
      consume_owner f s tree n
      put s s.path.slots[int (slot - ADDRESS)]
      return ""
    }
    if !address && parent.kind != parse.Index && parent.kind != parse.Field && !indexing then return "unsupported owner array use"
  }
  if handle_buffer t (instance.outer t value) then {
    let settles = stack.len != 0 && stack[stack.len - 1].node == id && stack[stack.len - 1].phase == tree.nodes.len + 2
    let depth = if settles then stack.len - 1 else stack.len
    if depth == 0 then return "unsupported handle buffer result"
    let next = stack[depth - 1]
    let parent = tree.nodes[int next.node]
    if parent.kind != parse.Index && parent.kind != parse.Field && !split_buffer t (instance.outer t value) then return "unsupported handle buffer use"
    let result = next.node == 0 && next.phase >= 0 || parent.kind == parse.Return
    if writes[int id] & BORROW_HANDLE == 0 && result then consume_owner f s tree n
  }
  if slot > 0x80000000 && slot <= 0x80000000 + u32 locals then {
    let local = int (slot - 0x80000000)
    let item = instance.outer t value
    if handle_role item != 0 && f.values[s.path.slots[local]].ty == PTR then {
      if targets.len != 0 && targets[int id] & instance.NARROWED != 0 then {
        if targets[int id] != instance.NARROWED then return "unsupported narrowed handle"
        let handle = aggregate.address f s s.path.slots[local] 8
        if address then put s handle else {
          put s (aggregate.read f s handle input.CAP)
          if writes[int id] != BORROW_HANDLE then consume_owner f s tree n
        }
        return ""
      }
      let ptr = s.path.slots[local]
      if address then put s ptr else {
        put s (aggregate.read f s ptr input.CAP)
        if writes[int id] != BORROW_HANDLE then aggregate.store_value f s ptr (emit f s { op = CONST, ty = input.CAP })
      }
      return ""
    }
    if writes.len != 0 && stack.len > 0 && writes[int id] != BORROW_HANDLE && (handle_role item != 0 || owns_fields t item) && targets[int id] != instance.NARROWED then {
      let finish = stack[stack.len - 1]
      let next = -3 - finish.phase
      if finish.node == 0 && next > 0 && next < t.items.len && (optional_handle t (instance.outer t (u32 next)) || optional_record t (instance.outer t (u32 next))) then {
        put s s.path.slots[local]
        if s.failed != 0 then return "option argument capacity"
        s.origin[s.count - 1] = 0 - local
        return ""
      }
    }
    if item.kind == types.Ref && (endpoint (instance.outer t item.a) || cap_handle (instance.outer t item.a)) && writes[int id] == BORROW_HANDLE then {
      put s (aggregate.read f s s.path.slots[local] input.CAP)
      return ""
    }
    if item.kind == types.Opened || item.kind == types.Cap || item.kind == types.Program || endpoint item || item.kind == types.Task || item.kind == types.Cell then {
      if item.kind == types.Cap && !cap_handle item && item.a != types.capability "Any" then return "unsupported peer use"
      if address && (endpoint item || cap_handle item) then {
        let dst = aggregate.slot f s 8
        aggregate.store_value f s dst s.path.slots[local]
        put s dst
        return ""
      }
      if address || targets[int id] == instance.NARROWED then return "unsupported handle reference"
      put s s.path.slots[local]
      if writes[int id] != BORROW_HANDLE then s.path.slots[local] = emit f s { op = CONST, ty = input.CAP }
      return ""
    }
    if owning_option t item then {
      if targets.len != 0 && targets[int id] & instance.NARROWED != 0 then return "unsupported nested option"
      if stack_record t item && writes[int id] > 0 && writes[int id] <= u32 input.STACKS then {
        if !place_record f s imports item (int writes[int id]) s.path.slots[local] then return "choice copy capacity"
        consume_owner f s tree n
        return ""
      }
      if writes[int id] != BORROW_HANDLE && (stack.len == 0 || writes[int id] & SETTLED_VALUE != 0 || stack[stack.len - 1].node == 0 && stack[stack.len - 1].phase >= 0 || tree.nodes[int stack[stack.len - 1].node].kind == parse.Return) then {
        put s s.path.slots[local]
        consume_owner f s tree n
        return ""
      }
      if stack.len == 0 then return "unsupported option use"
      let parent = tree.nodes[int stack[stack.len - 1].node]
      var consumer = stack.len - 1
      while consumer > 0 && (stack[consumer].phase == 0 || stack[consumer].node == 0 && stack[consumer].phase < -2) {
        consumer = consumer - 1
      }
      let origin = tree.nodes[int stack[consumer].node]
      let store = resolve.invocation tree.nodes origin
      if (origin.kind == parse.Prefix && (origin.flags == 1 || origin.flags == 3) && n.next == 0 || store.kind == parse.Let && store.b == id) && writes[int id] != BORROW_HANDLE then {
        put s s.path.slots[local]
        s.path.slots[local + input.LOCALS] = emit f s { op = CONST, ty = BOOL }
        return ""
      }
      let argument = store.kind == parse.Call && tree.refs[int tree.nodes[int store.a].token] != 0 && writes[int id] != BORROW_HANDLE
      if writes[int id] != BORROW_HANDLE && (store.kind == parse.Construct || store.kind == parse.Multi) || argument || store.kind == parse.Assign && store.b == id && (owning_option t item || optional_handle t item && tree.nodes[int store.a].kind == parse.Field) then {
        let bytes = option_size t item
        if bytes == 0 then return "missing option size"
        let saved = aggregate.slot f s bytes
        if !aggregate.transfer_bytes f s saved s.path.slots[local] bytes imports.clear imports.move then return "capture option capacity"
        put s saved
        s.path.slots[local + input.LOCALS] = emit f s { op = CONST, ty = BOOL }
        return ""
      }
      if writes[int id] != BORROW_HANDLE && parent.kind != parse.Assert && parent.kind != parse.If && parent.kind != parse.IfLet && parent.kind != parse.Match && (parent.kind != parse.Prefix || tree.input.tokens[int parent.token].kind != lex.Try) then return "unsupported option use"
      put s s.path.slots[local]
      return ""
    }
    if stack_record t item && writes[int id] > 0 && writes[int id] <= u32 input.STACKS then {
      if !place_record f s imports item (int writes[int id]) s.path.slots[local] then return "choice copy capacity"
      if item.kind == types.Fixed then return inline_result f s imports targets tree stack t item (take s) false
      return ""
    }
    if owns_fields t item then {
      if targets[int id] == instance.NARROWED then {
        if writes[int id] != BORROW_HANDLE then return "unsupported narrowed owner"
        put s (aggregate.address f s s.path.slots[local] 8)
        return ""
      }
      if targets.len != 0 && targets[int id] & instance.NARROWED != 0 then return "unsupported nested option"
      if stack_record t item then put s s.path.slots[local] else {
        let why = inline_result f s imports targets tree stack t item s.path.slots[local] false
        if why.len != 0 then return why
      }
      if writes[int id] != BORROW_HANDLE then s.path.slots[local + input.LOCALS] = emit f s { op = CONST, ty = BOOL }
      return ""
    }
    if targets.len != 0 && targets[int id] & instance.NARROWED != 0 && targets[int id] != instance.NARROWED then {
      let offset = narrow_offset t targets[int id] item
      if offset == 0 then return "missing option layout"
      let addr = aggregate.address f s s.path.slots[local] offset
      let kind = (storage_type t item.plain).kind
      if kind == types.View || kind == types.Ref then {
        let data = aggregate.read f s addr PTR
        if kind == types.View then putwide s data (aggregate.read f s (aggregate.address f s addr 8) INT) else put s data
      } else if input.scalar ty then put s (aggregate.read f s addr ty) else put s addr
      return ""
    }
    if nullable t item || (item.kind == types.Ref || item.kind == types.View) && targets.len != 0 && targets[int id] == instance.NARROWED then {
      putwide s s.path.slots[local] s.path.slots[local + input.LOCALS]
      return ""
    }
    if targets.len != 0 && targets[int id] == instance.NARROWED then {
      if address && sequence_payload t item then {
        put s (aggregate.address f s s.path.slots[local] 8)
        return ""
      }
      if item.kind == types.Array && (instance.outer t item.a).kind == types.Byte then {
        let header = aggregate.address f s s.path.slots[local] 8
        if !address && stack.len != 0 && stack[stack.len - 1].node == 0 then {
          let phase = stack[stack.len - 1].phase
          if phase >= 0 && (instance.outer t (u32 (phase / input.BINDINGS))).kind == types.Array then {
            put s header
            return ""
          }
        }
        return read_sequence f s tree t id stack writes header
      }
      if !input.scalar ty && (int item.plain >= t.layouts.len || !inline_value t item) then return "unsupported narrowed value"
      let offset = if input.scalar ty then input.width ty / 8 else int t.layouts[int item.plain].alignment
      let addr = aggregate.address f s s.path.slots[local] offset
      if input.scalar ty then put s (aggregate.read f s addr ty) else return inline_result f s imports targets tree stack t item addr false
      return ""
    }
    if (address && !lends_view t stack || discarded && instance.stack_sequence (instance.through t value).kind) && counted (instance.through t value).kind then {
      put s s.path.slots[local]
    } else if instance.stack_sequence item.kind || sequence_ref t item then {
      return read_sequence f s tree t id stack writes s.path.slots[local]
    } else if item.kind == types.Fixed && address || item.kind != types.Fixed && stack_record t item then put s s.path.slots[local] else if inline_value t item then {
      let why = inline_result f s imports targets tree stack t item s.path.slots[local] false
      if why.len != 0 then return why
    } else if input.scalar ty && writes.len != 0 && writes[int targets[int id]] & ADDRESS != 0 then {
      let base = s.path.slots[local]
      put s (if address then base else aggregate.read f s base ty)
    } else putwide s s.path.slots[local] s.path.slots[local + input.LOCALS]
  } else {
    if f.entry != 0 then return "runtime needs a local"
    if slot == 0 && lex.same (types.spelling tree n) "None" then {
      let item = instance.outer t value
      if item.kind != types.Optional then return "expected option"
      if nullable t item || relative_link t item then {
        let ptr = emit f s { op = CONST, ty = PTR }
        putwide s ptr (if ty == input.STR then aggregate.literal f s 0 else 0)
        return ""
      }
      if optional_array t item || optional_record_stack t item then {
        if !place_record f s imports item (int writes[int id]) 0 then return "empty option capacity"
        return ""
      }
      if optional_handle t item then {
        let dst = aggregate.slot f s 16
        if !aggregate.transfer_bytes f s dst 0 16 imports.clear imports.move then return "option capacity"
        put s dst
        return ""
      }
      return inline_result f s imports targets tree stack t item 0 false
    }
    let member = compiler.fold.declaration tree n
    if member < 0 then return "expected a constant"
    let constant = tree.nodes[int tree.definitions[member].node]
    if constant.kind == parse.Type then {
      let item = instance.outer t value
      if sized_message t item then return construct f s imports tree t item targets n 0 (int writes[int id])
      let start = begin_variant f s tree item n
      return construct f s imports tree t item targets n start 0
    }
    if constant.kind == parse.Global || constant.kind == parse.Persist then {
      let offset = int imports.offsets[member].offset
      if offset == 0 then return "unsupported application global"
      if ty == input.STR && constant.kind == parse.Persist then {
        let base, _ = global_place f s imports.offsets[member] false
        put s (aggregate.read f s base PTR)
        if !invoke f s imports.borrow 1 input.STR then return "root slice capacity"
        return ""
      }
      if ty == input.STR then {
        var ptr = 0
        var length = 0
        global_string f s offset ptr length
        putwide s ptr length
        return ""
      }
      let base, _ = global_place f s imports.offsets[member] false
      let item = instance.outer t value
      if stack_record t item then put s (aggregate.read f s base PTR) else if instance.stack_sequence item.kind then {
        let header = aggregate.read f s base PTR
        if address || discarded then put s header else return read_sequence f s tree t id stack writes header
      } else if optional_handle t item then {
        if writes[int id] != BORROW_HANDLE then {
          if stack.len == 0 then return "unsupported global handle use"
          let parent = tree.nodes[int stack[stack.len - 1].node]
          if parent.a != id || parent.kind != parse.If && parent.kind != parse.Assert then return "unsupported global handle use"
        }
        put s base
      } else if inline_array item.kind && address then put s base else if inline_value t item then {
        let why = inline_result f s imports targets tree stack t item base false
        if why.len != 0 then return why
      } else put s (if address then base else aggregate.read f s base ty)
    } else if constant.kind != parse.Constant then return "expected a constant" else if ty == input.STR then {
      if tree.nodes[int constant.b].kind == parse.Blob then {
        let asset = int imports.offsets[member].offset - 1
        if asset < 0 || asset >= imports.assets then return "missing asset slot"
        put s (aggregate.literal f s asset)
        if !invoke f s imports.builtin[input.GET_BLOB] 1 input.STR then return "asset call capacity"
      } else {
        let why = text f s pool tree constant.b false
        if why.len != 0 then return why
      }
    } else {
      if ty != BOOL && !input.numeric ty then return "expected a scalar constant"
      let v = t.values[member]
      if v.state != compiler.fold.FOLDED then return "unchecked constant"
      let bits = if input.floating ty then float_bits (decimal.value v.magnitude) ty else v.magnitude
      put s (emit f s { op = CONST, ty = ty, imm = literal_bits bits (v.negative != 0) })
    }
  }
  ""
}

-- A forwarded tuple is evaluated once. Project its parts in order
-- before constructing the declared tuple (e.g. view T to slice T).
fn forward_tuple f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, result types.Type, base int, targets slice u32, n parse.Node -> str = {
  let src = t.items[int item.plain]
  let dst = t.items[int result.plain]
  let bytes = inline_size imports tree t item
  if src.count != dst.count || bytes == 0 then return "unsupported tuple conversion"
  let tmp = aggregate.slot f s bytes
  if !aggregate.transfer_bytes f s tmp base bytes imports.clear imports.move then return "tuple conversion capacity"
  for i in 0..int src.count {
    let _, offset, _ = field_layout imports tree t item (u32 (i + 1))
    let addr = aggregate.address f s tmp offset
    let source_type = imports.fields[int src.first + i]
    let target_type = imports.fields[int dst.first + i]
    let ty = representation t source_type
    if sequence_ref t (instance.outer t source_type) && representation t target_type == input.STR then {
      let data, length = aggregate.counted f s (aggregate.read f s addr PTR)
      putwide s data length
      continue
    }
    if ty != representation t target_type then return "unsupported tuple field conversion"
    if inline_value t t.items[int source_type] then {
      if source_type != target_type then return "unsupported tuple field conversion"
      put s addr
    } else if ty == input.STR then {
      let ptr = aggregate.read f s addr PTR
      putwide s ptr (aggregate.read f s (aggregate.address f s addr 8) INT)
    } else put s (aggregate.read f s addr ty)
  }
  construct f s imports tree t result targets n 0 0
}

fn memory_call f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, stack ref buffer Step, depth ref int, step Step, op int, n parse.Node -> str = {
  var arg = n.b
  while tree.nodes[int arg].next != 0 { arg = tree.nodes[int arg].next }
  let owner = instance.outer t inferred[int arg]
  if op != input.MEM_CREATE && !memory_handle owner && !(op == input.CAP_CLONE && endpoint owner) then return "expected Memory"
  if step.phase == 0 then {
    if op == input.MEM_CREATE then {
      if copy depth == 0 then return "expected memory binding"
      var consumer = copy depth - 1
      while consumer > 0 && (stack[consumer].phase == 0 || stack[consumer].node == 0 && stack[consumer].phase < 0) {
        consumer = consumer - 1
      }
      let parent = tree.nodes[int stack[consumer].node]
      if parent.kind != parse.Match && parent.kind != parse.Call && parent.kind != parse.IfLet && parent.kind != parse.Prefix && parent.kind != parse.Let && parent.kind != parse.Assign && parent.kind != parse.Construct then return "expected memory binding"
    }
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    depth = instance.save stack (copy depth) Step { arg, 0 }
  } else if op == input.MEM_MAP then {
    let seq = storage_type t inferred[int step.node]
    let stride = stride_of t seq
    if stride == 0 then return "unsupported mapping element"
    put s (aggregate.literal f s stride)
    put s (aggregate.literal f s (if arg == n.b then 0 else if seq.kind == types.Slice then 2 else 1))
    if !invoke f s imports.builtin[op] 3 input.STR then return "map capacity"
  } else if !memory.acquire f s imports.builtin[op] op 16 8 then return "memory call capacity"
  ""
}

-- A return inside an argument interrupts an ordinary call or a
-- spawn before a callee is needed. Evaluate through that argument
-- in source order. A call to a function drops what the earlier operands
-- own, and a built-in one discards them. An operand for a parameter that
-- borrows still belongs to its variable.
fn schedule_arguments s ref Builder, tree ref types.Source, t ref types.Table, inferred slice u32, stack ref buffer Step, depth ref int, step Step, first u32, direct bool, signature u32 -> str = {
  var interrupted = false
  var args = arr 32 u32
  var wants = arr 32 u32
  var param = if signature == 0 then u32 0 else t.items[int signature].a
  var count = 0
  var id = first
  while id != 0 {
    if count == args.len || direct && count == input.PARAMETERS then return "argument capacity"
    args[count] = id
    if param != 0 then {
      wants[count] = t.items[int param].a
      param = t.items[int param].b
    }
    count = count + 1
    if (instance.outer t inferred[int id]).kind == types.Never then {
      interrupted = true
      break
    }
    id = tree.nodes[int id].next
  }
  if direct && signature == 0 && !interrupted then return "missing call target"
  if !interrupted || direct then depth = instance.save stack (copy depth) Step { step.node, 1 }
  for i in 0..count {
    let k = count - 1 - i
    if interrupted && !direct then depth = schedule stack (copy depth) args[k] s.count true else {
      let want = if wants[k] == 0 || interrupted && !instance.borrows t wants[k] then inferred[int args[k]] else wants[k]
      if direct then mark_owner s t (copy depth) want
      depth = schedule_value t inferred stack (copy depth) args[k] (if interrupted then u32 0 else wants[k])
    }
  }
  ""
}

-- A cached read takes only the address of its digest. One that a call
-- returned also carries its length.
fn lower_call f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int, step Step, locals int, writes slice u32, output_type u32 -> str = {
  let n = tree.nodes[int step.node]
  let home = int writes[int step.node]
  let ty = expression_type imports tree t n inferred[int step.node]
  let phase = step.phase
  let head = tree.nodes[int n.a]
  if program_literal tree head then return program_digest f s imports pool tree n
  if instance.split_port tree n != 0 then return "expected mailbox binding"
  let service_id = intrinsic tree head
  if service_id != 0 then {
    let args = intrinsic_args tree service_id n.b
    if phase == 0 then {
      depth = instance.save stack (copy depth) Step { step.node, 1 }
      for i in 0..args.len {
        let child = args[args.len - 1 - i]
        if child == 0 then continue
        let arg = types.operand tree child
        let item = instance.outer t inferred[int child]
        let temporary = instance.stack_sequence item.kind && (arg.kind == parse.Prefix || arg.kind == parse.Call && tree.refs[int tree.nodes[int arg.a].token] == 0)
        if temporary || arg.kind == parse.Prefix && sequence_ref t item then depth = instance.save stack (copy depth) Step { 0, -3 - int inferred[int child] }
        depth = schedule_value t inferred stack (copy depth) child 0
      }
      return ""
    }
    if service_id == input.CLIPBOARD_OPEN then {
      let dst = aggregate.slot f s 32
      put s dst
      if !invoke f s imports.builtin[service_id] 2 input.UNIT then return "clipboard open capacity"
      put s dst
      return ""
    }
    if service_id == input.TAKE_GROUP then {
      let result = instance.outer t inferred[int step.node]
      let item = t.items[int (instance.outer t result.a).plain]
      if result.kind != types.Optional || option_size t result != 24 || item.kind != types.Named || item.count != 2 then return "invalid group result"
      for i in 0..2 {
        if (instance.outer t imports.fields[int item.first + i]).kind != types.Int then return "invalid group field"
      }
      let dst = aggregate.slot f s 24
      put s dst
      if !invoke f s imports.builtin[service_id] 2 input.UNIT then return "group result capacity"
      put s dst
      return ""
    }
    if admission_op service_id then return admission f s imports pool tree t inferred n service_id args
    if record.replica_op service_id then {
      let symbol = imports.builtin[service_id]
      let count = int (boot.count tree n.b)
      if service_id <= input.REPLICA_ROOT then {
        if !record.replica f s symbol service_id count imports.unpack then return "replica call capacity"
      } else if service_id == input.REPLICA_UNWATCH then {
        if !invoke f s symbol 0 input.UNIT then return "replica watch capacity"
      } else if service_id == input.REPLICA_SELECTED then {
        if !invoke f s symbol count INT then return "replica read capacity"
      } else {
        if service_id == input.REPLICA_ADAPT then {
          if !invoke f s symbol 1 input.CAP then return "replica adapter capacity"
        } else {
          let result = instance.outer t inferred[int step.node]
          let width, offset = option_layout t result
          if width == 0 || !record.pair f s symbol BOOL (width + offset) offset imports.clear imports.move then return "replica result capacity"
        }
        if !move_field f s tree n.b then return "expected replica owner"
      }
      return ""
    }
    if service_id == input.CACHE_READ then {
      let result = instance.outer t inferred[int step.node]
      let digest = instance.outer t inferred[int n.b]
      if digest.kind != types.Fixed || digest.b != 32 || (instance.outer t digest.a).kind != types.Byte then return "invalid cache digest"
      if result.kind != types.Tuple || result.count != 2 || inline_size imports tree t result != 24 then return "invalid cache result"
      let gift = instance.outer t imports.fields[int result.first + 1]
      if (instance.outer t imports.fields[int result.first]).kind != types.Int || !optional_handle t gift || !memory_handle (instance.outer t gift.a) then return "invalid cache response"
      let address = take s
      put s address
      if !record.access f s imports.builtin[service_id] service_id 1 imports.unpack imports.clear imports.move 24 8 8 then return "cache read capacity"
      return ""
    }
    if service_id == input.CACHE_ASSETS then {
      if !invoke f s imports.builtin[service_id] 4 INT then return "asset check capacity"
      return ""
    }
    if memory.management service_id then {
      let result = instance.outer t inferred[int step.node]
      if service_id == input.INSTANCE_IDENTITY then {
        if result.kind != types.Fixed || result.b != 16 || (instance.outer t result.a).kind != types.Byte then return "invalid instance identity"
      } else if service_id == input.INSTANCE_SPACES then {
        if result.kind != types.Tuple || result.count != 3 || inline_size imports tree t result != 40 then return "invalid spaces result"
        if (instance.outer t imports.fields[int result.first]).kind != types.Int then return "invalid spaces status"
        for i in 1..3 {
          let part = instance.outer t imports.fields[int result.first + i]
          if !optional_handle t part || (instance.outer t part.a).a != types.capability "Space" then return "invalid space capability"
        }
      } else if service_id == input.INSTANCE_CHANGES then {
        if result.kind != types.Receive || (instance.outer t result.a).kind != types.Bool then return "invalid changes channel"
      } else if result.kind != types.Int then return "invalid instance result"
      if !memory.manage f s imports.builtin[service_id] service_id imports.unpack then return "instance call capacity"
      if service_id == input.INSTANCE_IDENTITY then return inline_result f s imports targets tree stack[0..copy depth] t result (take s) false
      return ""
    }
    if service_id >= input.DISPLAY_INFO && service_id <= input.INPUT_CARET then {
      let result = instance.outer t inferred[int step.node]
      var size = 0
      var offset = 0
      if service_id == input.DISPLAY_INFO || service_id == input.INPUT_EVENTS || service_id == input.DISPLAY_FRAMES then {
        let elem = instance.outer t result.a
        if elem.kind != types.Named || int elem.plain >= t.layouts.len then return "expected device record"
        let row = t.layouts[int elem.plain]
        let expected = if service_id == input.DISPLAY_INFO then u32 40 else if service_id == input.DISPLAY_FRAMES then u32 24 else u32 240
        if row.state < placement.COMPLETE || row.shape != placement.FIXED || row.size != expected || row.flags & placement.NONPLAIN - 1 != 0 || service_id == input.DISPLAY_INFO && row.flags != 0 then return "unsupported device layout"
      }
      if service_id == input.DISPLAY_INFO || service_id == input.DISPLAY_PRESENT then {
        size = option_size t result
        offset = payload_offset t result
      }
      let count = if service_id == input.DISPLAY_INFO then 1 else 2
      if !memory.device f s imports.builtin[service_id] service_id count size offset imports.clear imports.move then return "device call capacity"
      return ""
    }
    if service_id >= input.RECORD_MOUNT && service_id <= input.MAIL_OFFER then {
      var size = 0
      var field = 0
      if service_id == input.MAIL_OFFER || service_id == input.RECORD_GRANT || service_id == input.RECORD_HASH || service_id == input.RECORD_MAP then {
        let width, offset, _ = field_layout imports tree t (instance.outer t inferred[int step.node]) 2
        if width == 0 then return "unsupported record result"
        size = width
        field = offset
      }
      if !record.access f s imports.builtin[service_id] service_id (int (boot.count tree n.b)) imports.unpack imports.clear imports.move size field 8 then return "record call capacity"
      if (service_id == input.RECORD_MAP || service_id == input.RECORD_MOUNT) && !move_field f s tree n.b then return "expected record owner"
      return ""
    }
    if service_id == input.MEM_READ || service_id == input.MEM_WRITE then {
      if service_id == input.MEM_WRITE && !holder.unpack_with f s imports.unpack (s.count - 1) then return "memory slice capacity"
      if !invoke f s imports.builtin[service_id] 3 BOOL then return "memory transfer capacity"
      return ""
    }
    if service_id == input.POST_RECORD then {
      let port = instance.outer t inferred[int n.b]
      return record_message f s pool imports tree t (instance.outer t port.a) input.POST_RECORD
    }
    if input.mailbox_call service_id then {
      if !tasks.mailbox f s imports.builtin[service_id] imports.unpack service_id then return "mailbox capacity"
      return ""
    }
    if record.inventory_op service_id then {
      if !record.inventory f s imports.builtin[service_id] service_id (int (boot.count tree n.b)) imports.unpack imports.clear imports.move then return "inventory call capacity"
      return ""
    }
    if !bytes.unpack_args f s imports.unpack service_id then return "byte slice capacity"
    if service_id >= input.SHA && service_id <= input.GHASH then {
      let item = instance.outer t inferred[int step.node]
      let bytes_count = inline_size imports tree t item
      if bytes_count == 0 || !bytes.fixed_call f s imports.builtin[service_id] service_id (int (boot.count tree n.b)) bytes_count then return "byte result capacity"
      let base = take s
      return inline_result f s imports targets tree stack[0..copy depth] t item base false
    } else {
      let why = byte_call f s imports tree t inferred service_id args[0..args.len] ty
      if why.len != 0 then return why
    }
    if s.failed != 0 then return "byte access capacity"
    return ""
  }
  let direct = tree.refs[int head.token] != 0
  if !direct && targets[int step.node] != 0 && (instance.outer t inferred[int step.node]).kind == types.Buffer then {
    let empty = instance.outer t inferred[int step.node]
    if split_buffer t empty then {
      if !place_record f s imports empty (int targets[int step.node]) 0 then return "empty record buffer capacity"
    } else {
      let issue = fill_stack f s imports (imports.base + int targets[int step.node]) 0 0 0 false
      if issue.len != 0 then return issue
    }
    if home == int SEQUENCE_DATA then {
      let base, length = aggregate.counted f s (take s)
      putwide s base length
    }
    return ""
  }
  if !direct && lex.same (types.spelling tree head) "Some" then {
    if nullable t (instance.outer t inferred[int step.node]) then {
      depth = instance.save stack (copy depth) Step { n.b, 0 }
      return ""
    }
    let option = instance.outer t inferred[int step.node]
    if optional_array t option || optional_record_stack t option then {
      let source = tree.nodes[int n.b]
      let tail = optional_array t option && source.kind == parse.Prefix && tree.input.tokens[int source.token].kind == lex.Copy && representation t inferred[int source.a] == input.STR
      if phase == 0 then {
        if !place_record f s imports option home 0 then return "option placement capacity"
        aggregate.store_value f s s.stack[s.count - 1] (emit f s { op = CONST, ty = BOOL, imm = 1 })
        depth = instance.save stack (copy depth) Step { step.node, 1 }
        depth = instance.save stack (copy depth) Step { (if tail then source.a else n.b), 0 }
      } else {
        let part = instance.outer t option.a
        let addr = aggregate.address f s s.stack[s.count - 2] 8
        if tail then {
          if !holder.copy_tail f s imports.unpack imports.stackcopy addr (stride_of t part) then return "option tail capacity"
        } else {
          let desc = int imports.descriptors[int part.plain]
          if desc < layout.FIRST || !holder.assign_with f s imports.desc imports.assign desc addr (take s) then return "option payload capacity"
        }
      }
      return ""
    }
    if !optional_handle t option && payload_offset t option == 0 then return "unsupported option"
    depth = schedule_some stack (copy depth) n.b inferred[int step.node]
    return ""
  }
  if !direct && inline_array (instance.outer t inferred[int step.node]).kind && (lex.same (types.spelling tree head) "arr" || lex.same (types.spelling tree head) "buffer") then {
    let why = inline_result f s imports targets tree stack[0..copy depth] t (instance.outer t inferred[int step.node]) 0 false
    if why.len != 0 then return why
    return ""
  }
  let printing = !direct && head.kind == parse.Name && lex.same (types.spelling tree head) "print" && pushable tree step.node false == 0
  if direct || printing then {
    let target = if printing then 0 else int targets[int step.node]
    let item = instance.outer t inferred[int step.node]
    let sequence = instance.stack_sequence item.kind
    if target == 1 || target > input.FUNCTIONS || ty < 0 && !inline_value t item && !sequence then return "unsupported direct call"
    if phase == 0 then {
      let signature = if target != 0 then imports.signatures[target - 1].ty else if direct then writes[int n.a] else u32 0
      return schedule_arguments s tree t inferred stack depth step n.b direct signature
    }
    let copied = copy_arguments f s imports tree t inferred n target (if printing then 0 else int writes[int n.a])
    if copied.len != 0 then return copied
    if printing then {
      let why = print_values f s imports tree t inferred n.b
      if why.len != 0 then return why
    } else if imports.scrub_call != 0 && imports.signatures[target - 1].scrub then {
      if !scrub_call f s imports.scrub_call imports.builtin[input.ERASE] target (int (boot.count tree n.b)) then return "scrub call capacity"
    } else if stack_record t item then {
      if !invoke f s target (int (boot.count tree n.b)) layout.FIRST then return "call capacity"
      if home != 0 && !place_record f s imports item home (take s) then return "record call capacity"
      if item.kind == types.Fixed then {
        let why = inline_result f s imports targets tree stack[0..copy depth] t item (take s) false
        if why.len != 0 then return why
      }
    } else if inline_value t item then {
      let bytes = inline_size imports tree t item
      if bytes == 0 then return "unsupported array result"
      put s (aggregate.slot f s bytes)
      if !invoke f s target (int (boot.count tree n.b) + 1) layout.FIRST then return "call capacity"
      let base = take s
      if item.kind == types.Tuple then {
        let result = result_type tree t stack[0..copy depth] inferred step.node output_type
        if result.plain != item.plain then return forward_tuple f s imports tree t item result base targets n
      }
      let why = inline_result f s imports targets tree stack[0..copy depth] t item base false
      if why.len != 0 then return why
    } else if !invoke f s target (int (boot.count tree n.b)) (if sequence then layout.FIRST else ty) then return "call capacity" else if sequence && home != 0 then {
      let header = take s
      let stride = stride_of t item
      if stride == 0 then return "unsupported sequence element"
      let slot = int (u32 home & ADDRESS - 1)
      if split_buffer t item then {
        if !place_record f s imports item slot header then return "returned record buffer capacity"
      } else {
        let why = fill_stack f s imports (imports.base + slot) stride header (aggregate.read f s header INT) false
        if why.len != 0 then return why
      }
      if home == slot then {
        let base, length = aggregate.counted f s (take s)
        putwide s base length
      }
    }
  } else {
    if head.kind != parse.Name then return "unsupported application call"
    let word = types.spelling tree head
    let op = service word
    if op == input.SEND_RAW then return raw_send f s imports tree t inferred stack depth step n
    if lex.same word "bedrock" && ty == input.UNIT then return ""
    if lex.same word "commit" then return commit_roots f s imports tree n.b
    if imports.documents && instance.persistent_call word then return object_call f s pool imports tree t inferred targets stack depth step n word
    if lex.same word "sourceof" then {
      let member = compiler.fold.declaration tree (types.operand tree n.b)
      if member < 0 || !fits pool 32 then return "source digest capacity"
      let base = emit f s { op = DATA, ty = PTR, imm = pool.n }
      extend pool 32
      std.blit pool.bytes[pool.n..pool.n + 32] tree.definitions[member].hash
      pool.n = pool.n + 32
      let digest = aggregate.slot f s 32
      if !aggregate.transfer_bytes f s digest base 32 imports.clear imports.move then return "source digest copy"
      return inline_result f s imports targets tree stack[0..copy depth] t (instance.outer t inferred[int step.node]) digest false
    } else if op == input.SEND_WORD || op == input.RECV_WORD then {
      let port = instance.outer t inferred[int n.b]
      let array = array_message t port
      if !endpoint port then return "unsupported channel payload"
      if phase == 0 then {
        depth = instance.save stack (copy depth) Step { step.node, 1 }
        if op == input.SEND_WORD then depth = instance.save stack (copy depth) Step { tree.nodes[int n.b].next, 0 }
        depth = instance.save stack (copy depth) Step { n.b, 0 }
      } else if op == input.RECV_WORD && stack_record t (instance.outer t port.a) && !sized_message t (instance.outer t port.a) then {
        return receive_packed f s pool imports tree t (instance.outer t port.a) input.RECV_PACKED home true
      } else if op == input.RECV_WORD && sized_message t (instance.outer t port.a) then {
        return receive_sized f s imports tree t (instance.outer t port.a) home 8
      } else if !array && (instance.outer t port.a).kind != types.Int then {
        if op == input.RECV_WORD && (owns_fields t (instance.outer t port.a) || message_role (instance.outer t port.a) != 0 || optional_message t (instance.outer t port.a)) then {
          if copy depth == 0 then return "unsupported owning receive"
          var consumer = copy depth - 1
          while consumer > 0 && stack[consumer].phase == 0 { consumer = consumer - 1 }
          let parent = tree.nodes[int stack[consumer].node]
          let option = instance.outer t inferred[int step.node]
          let local = parent.kind == parse.Let && parent.b == step.node && (optional_record t option || optional_message t option)
          let binding = local || parent.kind == parse.IfLet && parent.a == step.node
          let tail = stack[consumer].node == 0 && stack[consumer].phase / input.BINDINGS == int inferred[int step.node]
          if !binding && !tail && parent.kind != parse.Return && parent.kind != parse.Assign && (parent.kind != parse.Prefix || tree.input.tokens[int parent.token].kind != lex.Try) then return "unsupported owning receive"
        }
        if op == input.SEND_WORD && optional_message t (instance.outer t port.a) then {
          let message = tree.nodes[int n.b].next
          if (instance.outer t inferred[int message]).kind != types.Optional || !move_field f s tree message then return "expected optional message"
        }
        return record_message f s pool imports tree t (instance.outer t port.a) (if op == input.SEND_WORD then input.SEND_RECORD else input.RECV_RECORD)
      } else if op == input.SEND_WORD then {
        if array && (instance.outer t (instance.outer t port.a).a).kind != types.Byte then return offer_array f s pool imports tree t port false
        let symbol = imports.builtin[if array then input.SEND_BYTES else input.SEND_WORD]
        put s (aggregate.literal f s 0)
        if !invoke f s symbol 3 BOOL then return "send capacity"
      } else if array then {
        if home == 0 then return "missing receive destination"
        let issue = receive_array f s pool imports tree t (instance.outer t port.a) (imports.base + home) 8
        if issue.len != 0 then return issue
      } else if !tasks.word_result f s imports.builtin[op] op 1 0 8 then return "receive capacity"
    } else if op == input.MEM_CREATE || op == input.MEM_MAP || op == input.CAP_CLONE then {
      return memory_call f s imports tree t inferred stack depth step op n
    } else if lex.same word "encode" then {
      let slot = int (u32 home & ADDRESS - 1)
      if slot == 0 then return "missing encode destination"
      if phase == 0 then {
        depth = instance.save stack (copy depth) Step { step.node, 1 }
        depth = instance.save stack (copy depth) Step { n.b, 0 }
      } else {
        let why = value_codec f s imports pool tree t inferred[int n.b] slot false
        if why.len != 0 then return why
        if home == slot then {
          let base, length = aggregate.counted f s (take s)
          putwide s base length
        }
      }
    } else if lex.same word "decode" then {
      let result = instance.outer t inferred[int step.node]
      var arg = n.b
      while tree.nodes[int arg].next != 0 { arg = tree.nodes[int arg].next }
      if arg == n.b || result.kind != types.Optional then return "unsupported decode"
      if phase == 0 then {
        depth = instance.save stack (copy depth) Step { step.node, 1 }
        depth = instance.save stack (copy depth) Step { arg, 0 }
      } else return value_codec f s imports pool tree t result.a home true
    } else if lex.same word "drop" then {
      let operand = tree.nodes[int n.b]
      if operand.kind != parse.Name then return "unsupported drop"
      let slot = int tree.refs[int operand.token] - 0x80000000
      if slot < 1 || slot > locals then return "unsupported drop"
      let owner = instance.outer t inferred[int n.b]
      var base = s.path.slots[slot]
      if targets.len != 0 && targets[int n.b] & instance.NARROWED != 0 then {
        if targets[int n.b] != instance.NARROWED then return "unsupported narrowed drop"
        base = aggregate.address f s base 8
      }
      if owns_fields t owner || owning_option t owner then {
        let size = int t.layouts[int owner.plain].size
        if !stack_record t owner then {
          let saved = aggregate.slot f s size
          if !aggregate.transfer_bytes f s saved base size imports.clear imports.move then return "drop capacity"
          base = saved
        }
        consume_owner f s tree operand
        if !release_value f s imports tree t owner base then return "drop capacity"
        return ""
      }
      if handle_role owner != 0 && f.values[s.path.slots[slot]].ty == PTR then {
        if !release_value f s imports tree t owner base then return "drop capacity"
        consume_owner f s tree operand
        return ""
      }
      if f.values[s.path.slots[slot]].ty != input.CAP then return "unsupported drop"
      put s s.path.slots[slot]
      if !memory.drop_handle f s imports.builtin[input.CAP_DROP] then return "drop capacity"
      s.path.slots[slot] = emit f s { op = CONST, ty = input.CAP }
    } else if lex.same word "push" || lex.same word "trim" then {
      return buffer_op f s imports tree t inferred n stack depth step locals
    } else if op == input.PRINT then {
      let why = text f s pool tree n.b true
      if why.len != 0 then return why
      if !holder.unpack_with f s imports.unpack (s.count - 1) then return "write slice capacity"
      if !invoke f s imports.builtin[input.OUT] 1 input.UNIT then return "call capacity"
    } else if op != 0 && n.b == 0 then {
      if !invoke f s imports.builtin[op] 0 ty then return "call capacity"
    } else if phase == 0 then {
      if op == 0 && !lex.same word "exit" then {
        if !input.numeric ty || scalar (types.scalar word) != ty then return "unsupported application call"
        let operand = instance.outer t inferred[int n.b]
        if operand.kind != types.Packed && enum_tag tree operand == 0 && !input.numeric (scalar operand.kind) then return "unsupported conversion operand"
      }
      depth = instance.save stack (copy depth) Step { step.node, 1 }
      depth = schedule_value t inferred stack (copy depth) n.b 0
    } else if op != 0 || lex.same word "exit" then {
      if op == input.OUT && !holder.unpack_with f s imports.unpack (s.count - 1) then return "write slice capacity"
      let callee = if op != 0 then imports.builtin[op] else imports.quit
      if !invoke f s callee 1 ty then return "call capacity"
    } else {
      let operand = take s
      let ty_arg = instance.outer t inferred[int n.b]
      let tag = enum_tag tree (if ty_arg.kind == types.Packed then instance.outer t ty_arg.a else ty_arg)
      if tag != 0 then put s (aggregate.read f s operand tag) else convert f s ty operand
    }
  }
  ""
}

-- Store a new value over an old one. The parts of a tuple are copied to the
-- places that the old value has.
fn replace_value f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, dst int, value int, size int -> bool = {
  var src = value
  if int item.plain < t.layouts.len && t.layouts[int item.plain].parts != 0 then {
    let desc = int imports.descriptors[int item.plain]
    put s value
    if desc < layout.FIRST || !aggregate.copy_parts f s imports.table imports.tuple_part imports.clear imports.move 0 desc 0 dst then return false
    src = take s
  }
  aggregate.transfer_bytes f s dst src size imports.clear imports.move
}

-- A store evaluates the value before the index and the base.
-- Once an application path returns, skip its remaining operands
-- and statements. Only an open branch or loop can resume control.
-- Both range bounds run once before entering the header.
-- The condition can itself leave the loop. Always close
-- the frame, even if the test has no fallthrough path.
-- The discard, if present, sits below the scope restore.
-- A pushed nop produces no value to discard.
-- Execute in program order before reporting entry readiness.
-- Initializer names lead the literal pool in the same order.
-- The initializer can end in nested blocks. Only scope restores
-- may intervene between the zero value and its final store.
-- Do not extend borrowed returns until calls track result roots.
-- Import before globals, but the parameter is visible only in
-- the entry body. Initializer locals can use the same slot.
-- A block cursor and a constructor field offset can exceed
-- one without denoting a branch that must rejoin the path.
-- An option behind a reference was dropped before its value, which may have
-- given it another. Drop that one here.
fn store_name f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, writes slice u32, n parse.Node, place parse.Node, locals int -> str = {
  let slot = tree.refs[int place.token]
  let value = take s
  let target = instance.outer t inferred[int n.a]
  let source = instance.outer t inferred[int n.b]
  let destination = instance.through t inferred[int n.a]
  let item = if destination.kind == types.Optional && source.kind != types.Ref then destination else source
  if handle_buffer t item then return "unsupported handle buffer replacement"
  var base = 0
  if optional_handle t item then {
    if writes[int (raw_operand tree n.b)] == BORROW_HANDLE && !move_field f s tree n.b then return "expected option owner"
    if slot > ADDRESS then {
      let local = int (slot - ADDRESS)
      if local > locals || target.kind == types.Ref then return "unsupported local handle replacement"
      let addr = s.path.slots[local]
      if target.kind == types.Ref then {
        if !release_value f s imports tree t item addr then return "owner release capacity"
      } else if !release_fields f s imports tree t local addr s.path.slots[local + input.LOCALS] then return "owner release capacity"
      if !aggregate.transfer_bytes f s addr value 16 imports.clear imports.move then return "local handle store capacity"
      retain f s imports local item.plain
      return ""
    }
    let member = compiler.fold.declaration tree place
    if member < 0 || imports.offsets[member].offset == 0 then return "missing option global"
    let old, _ = global_place f s imports.offsets[member] false
    if !release_previous f s imports t item old then return "global handle release capacity"
    let dst, _ = global_place f s imports.offsets[member] false
    if !aggregate.transfer_bytes f s dst value 16 imports.clear imports.move then return "global handle store capacity"
    return ""
  }
  if slot > 0x80000000 && slot <= 0x80000000 + u32 locals then {
    let local = int (slot - 0x80000000)
    if target.kind == types.Ref && targets[int n.a] > instance.NARROWED && targets[int n.a] < ADDRESS then {
      let offset = narrow_offset t targets[int n.a] target
      if offset == 0 then return "missing option layout"
      let ptr = aggregate.read f s (aggregate.address f s s.path.slots[local] offset) PTR
      if handle_role item != 0 && !release_value f s imports tree t item ptr then return "handle release capacity"
      aggregate.store_value f s ptr value
      return ""
    }
    if owning_option t item && optional_record_stack t item then {
      if target.kind != types.Ref then return "unsupported owner assignment"
    } else if owning_option t item then {
      let size = inline_size imports tree t item
      if size == 0 then return "unsupported owner assignment"
      let addr = s.path.slots[local]
      if target.kind == types.Ref then {
        let old = aggregate.slot f s size
        if !aggregate.transfer_bytes f s old addr size imports.clear imports.move || !release_value f s imports tree t item old then return "owner release capacity"
      } else if !release_fields f s imports tree t local addr s.path.slots[local + input.LOCALS] then return "owner release capacity"
      if !replace_value f s imports t item addr value size then return "owner assignment capacity"
      if target.kind != types.Ref then retain f s imports local item.plain
      return ""
    }
    if owns_fields t item then {
      if target.kind == types.Ref && tree.nodes[int n.b].kind == parse.Construct && t.layouts[int item.plain].shape == placement.HELD then return ""
      let size = inline_size imports tree t item
      if size == 0 then return "unsupported owner assignment"
      var saved = value
      let rhs = tree.nodes[int n.b]
      if rhs.kind != parse.Construct && rhs.kind != parse.Name then {
        saved = aggregate.slot f s size
        if !aggregate.transfer_bytes f s saved value size imports.clear imports.move then return "owner copy capacity"
      }
      let addr = s.path.slots[local]
      if target.kind == types.Ref then {
        if !release_value f s imports tree t item addr then return "owner release capacity"
      } else if !release_fields f s imports tree t local addr s.path.slots[local + input.LOCALS] then return "owner release capacity"
      if !replace_value f s imports t item addr saved size then return "owner assignment capacity"
      if target.kind != types.Ref then retain f s imports local item.plain
      return ""
    }
    if (endpoint item || cap_handle item) && f.values[s.path.slots[local]].ty == PTR then {
      let addr = s.path.slots[local]
      let live = s.path.slots[local + input.LOCALS]
      let owned = live != 0 && f.values[live].ty == BOOL
      if !(if owned then release_fields f s imports tree t local addr live else release_value f s imports tree t item addr) then return "handle release capacity"
      aggregate.store_value f s addr value
      if owned then retain f s imports local item.plain
      return ""
    }
    if target.kind == types.Ref && stack_record t item then {
      if tree.nodes[int n.b].kind == parse.Construct && writes[int n.b] > ADDRESS then return ""
      if int item.plain >= imports.descriptors.len then return "missing record descriptor"
      let ty = int imports.descriptors[int item.plain]
      if owning_option t item && !release_value f s imports tree t item s.path.slots[local] then return "owner release capacity"
      if ty < layout.FIRST || !holder.assign_with f s imports.desc imports.assign ty s.path.slots[local] value then return "record assignment capacity"
      return ""
    }
    if input.scalar (scalar item.kind) && (target.kind == types.Ref || writes[int tree.refs[tree.input.tokens.len + int n.token]] & ADDRESS != 0) then {
      aggregate.store_value f s s.path.slots[local] value
      return ""
    }
    if !inline_value t item then {
      if cap_handle item || endpoint item || item.kind == types.Task || item.kind == types.Cell then {
        put s s.path.slots[local]
        if !memory.drop_handle f s imports.builtin[input.CAP_DROP] then return "drop capacity"
      }
      s.path.slots[local] = value
      s.path.slots[local + input.LOCALS] = s.extra[s.count]
      return ""
    }
    base = s.path.slots[local]
    if int item.plain < t.layouts.len && t.layouts[int item.plain].parts != 0 then {
      if !replace_value f s imports t item base value (int t.layouts[int item.plain].size) then return "tuple assignment capacity"
      return ""
    }
  } else {
    let member = compiler.fold.declaration tree place
    if member < 0 || imports.offsets[member].offset == 0 then return "unsupported application global"
    if owns_fields t item || owning_option t item then {
      let previous, _ = global_place f s imports.offsets[member] false
      let size = inline_size imports tree t item
      if size == 0 then return "unsupported owner assignment"
      let old = aggregate.slot f s size
      if !aggregate.transfer_bytes f s old previous size imports.clear imports.move || !release_value f s imports tree t item old then return "global release capacity"
    }
    let addr, _ = global_place f s imports.offsets[member] false
    base = addr
    if target.kind == types.View then {
      if item.kind != types.View || s.extra[s.count] == 0 || !global_view tree t inferred n.b then return "unsupported global view assignment"
      aggregate.store_value f s base value
      aggregate.store_value f s (aggregate.address f s base 8) s.extra[s.count]
      return ""
    }
    if target.kind == types.Slice then {
      if imports.offsets[member].schema_len != 0 then {
        if !holder.keep_slice f s imports.keep (aggregate.read f s base PTR) value s.extra[s.count] (stride_of t target) then return "slice root store capacity"
        return ""
      }
      if item.kind != types.Slice || !store_string f s tree n.b base value then return "unsupported global string assignment"
      return ""
    }
    if representation t item.plain == input.CAP then {
      put s (aggregate.read f s base input.CAP)
      if !memory.drop_handle f s imports.builtin[input.CAP_DROP] then return "drop capacity"
    }
  }
  if inline_value t item then {
    let size = inline_size imports tree t item
    if size == 0 then return "unsupported aggregate assignment"
    if !aggregate.transfer_bytes f s base value size imports.clear imports.move then return "array store capacity"
  } else aggregate.store_value f s base value
  ""
}

-- A projection from a packed slice points into the unpack scratch.
-- Keep its origin through record and array projections. At a conversion
-- to a slice, repack the selected bytes before the scratch expires.
fn projected f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, stack slice Step, original int -> str = {
  if original == 0 then return ""
  if s.count == 0 then return "missing projection"
  let next = if stack.len > 0 then tree.nodes[int stack[stack.len - 1].node].kind else parse.Return
  if item.kind == types.Named || inline_array item.kind && (next == parse.Index || next == parse.Field) then {
    s.origin[s.count - 1] = original
  } else if inline_array item.kind && s.extra[s.count - 1] != 0 then {
    put s original
    put s (aggregate.literal f s (stride_of t item))
    if !invoke f s imports.range 3 input.STR then return "projected slice capacity"
  }
  ""
}

fn lower_index f ref Func, s ref Builder, imports ref Imports, targets slice u32, tree ref types.Source, t ref types.Table, inferred slice u32, writes slice u32, stack ref buffer Step, depth ref int, step Step, place parse.Node, storing bool, entry int, size int -> str = {
  let phase = step.phase
  if phase == 0 then {
    if place.kind != parse.Index then return "expected index"
    let index = tree.nodes[int place.b]
    if entry == 0 then {
      let seq = instance.through t inferred[int place.a]
      if !instance.stack_sequence seq.kind && !inline_array seq.kind && (storing && seq.kind != types.View || representation t inferred[int place.a] != input.STR) then return "expected scalar sequence"
    }
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    depth = instance.save stack (copy depth) Step { place.a, 0 }
    if index.kind == parse.Range then {
      if entry != 0 then return "expected runtime byte index"
      depth = instance.save stack (copy depth) Step { index.b, 0 }
      depth = instance.save stack (copy depth) Step { index.a, 0 }
    } else depth = instance.save stack (copy depth) Step { place.b, 0 }
    if storing then {
      let rhs = tree.nodes[int step.node].b
      if entry == 0 then {
        let want = (instance.through t inferred[int place.a]).a
        mark_owner s t (copy depth) want
        depth = schedule_value t inferred stack (copy depth) rhs want
      } else depth = instance.save stack (copy depth) Step { rhs, 0 }
    }
  } else {
    var original = if s.count > 0 then s.origin[s.count - 1] else 0
    if entry == 0 && imports.unpack != 0 && (instance.through t inferred[int place.a]).kind == types.Slice then {
      original = s.extra[s.count - 1]
      if !holder.unpack_with f s imports.unpack (s.count - 1) then return "slice capacity"
    }
    let base = take s
    if entry == 0 then {
      let seq = instance.through t inferred[int place.a]
      let length = if seq.kind == types.Fixed && (instance.outer t inferred[int place.a]).kind == types.Ref then aggregate.literal f s (int seq.b) else s.extra[s.count]
      let part = instance.outer t seq.a
      if owned_array t seq && tree.nodes[int place.b].kind == parse.Range then return "unsupported owning range"
      if handle_buffer t seq && !optional_handle t part && !split_buffer t seq then {
        let waiting = part.kind == types.Task && copy depth != 0 && tree.nodes[int stack[copy depth - 1].node].kind == parse.Await
        let field = owns_fields t part && copy depth != 0 && tree.nodes[int stack[copy depth - 1].node].kind == parse.Field
        if storing || tree.nodes[int place.b].kind == parse.Range || !field && !waiting && writes[int step.node] != BORROW_HANDLE then return "unsupported handle buffer access"
      }
      let element = if handle_buffer t seq then input.CAP else scalar part.kind
      let held = part.kind != types.Slice && split_buffer t seq || (seq.kind == types.Fixed || seq.kind == types.View || seq.kind == types.Slice) && stack_record t part && t.layouts[int part.plain].shape == placement.HELD
      let stride = if held then int t.layouts[int part.plain].size else stride_of t seq
      if stride == 0 then return "unsupported indexed element"
      if tree.nodes[int place.b].kind == parse.Range then {
        aggregate.subrange f s base length stride
        if original != 0 && (instance.outer t inferred[int step.node]).kind == types.Slice then {
          put s original
          put s (aggregate.literal f s stride)
          if !invoke f s imports.range 3 input.STR then return "slice range capacity"
        }
      } else {
        let ptr = aggregate.element f s base length stride
        if relative_link t part then {
          if !aggregate.link f s ptr { op = (if storing then input.LINK_STORE else input.LINK_LOAD) } then return "link element capacity"
        } else if owned_array t seq || handle_buffer t seq && optional_handle t part then {
          return owner_element f s imports tree t inferred step.node part stack[0..copy depth] ptr stride storing (writes[int step.node] & (ADDRESS | BORROW_HANDLE) != 0)
        } else if held then {
          if storing then {
            let ty = int imports.descriptors[int part.plain]
            if owns_fields t part && !release_value f s imports tree t part ptr then return "element release capacity"
            if ty < layout.FIRST || !holder.assign_with f s imports.desc imports.assign ty ptr (take s) then return "element assignment capacity"
          } else put s ptr
        } else if part.kind == types.Slice then {
          if storing then {
            let data = take s
            if !holder.keep_slice f s imports.keep ptr data s.extra[s.count] (stride_of t part) then return "slice element capacity"
          } else {
            put s ptr
            if !invoke f s imports.borrow 1 input.STR then return "slice element capacity"
          }
        } else if nullable t part && (instance.outer t part.a).kind == types.View then {
          if storing then return "unsupported view element assignment"
          let data = aggregate.read f s ptr PTR
          putwide s data (aggregate.read f s (aggregate.address f s ptr 8) INT)
        } else if part.kind == types.Named || inline_array part.kind || part.kind == types.Optional then {
          if storing then {
            if !aggregate.transfer_bytes f s ptr (take s) stride imports.clear imports.move then return "buffer element capacity"
          } else if writes[int step.node] & ADDRESS != 0 then put s ptr else {
            let why = inline_result f s imports targets tree stack[0..copy depth] t part ptr false
            if why.len != 0 then return why
            return projected f s imports tree t part stack[0..copy depth] original
          }
        } else if storing then aggregate.store_value f s ptr (take s) else if writes[int step.node] & ADDRESS != 0 then put s ptr else put s (aggregate.read f s ptr element)
      }
    } else {
      let index = take s
      if storing && (entry == 1 || base != s.path.slots[1]) then return "invalid runtime destination"
      byte_access f s base index size storing
    }
  }
  return ""
}

fn function_result f ref Func, imports ref Imports, tree ref types.Source, t ref types.Table, signature u32, result_size ref int -> str = {
  let result = instance.result t signature
  let output = instance.outer t result
  if nullable t output && (instance.outer t output.a).kind == types.Ref || stack_record t output then f.result = layout.FIRST else if instance.stack_sequence output.kind then {
    if stride_of t output == 0 then return "unsupported sequence result"
    f.result = layout.FIRST
  } else if output.kind == types.Ref && (supported_ref imports tree t output || sequence_ref t output) then {
    f.result = layout.FIRST
  } else if inline_value t output then {
    result_size = inline_size imports tree t output
    if copy result_size == 0 then return "unsupported array result"
    f.result = layout.FIRST
  } else {
    f.result = representation t result
    if f.result < 0 then return "expected a scalar result"
  }
  return ""
}

fn expression_type imports ref Imports, tree ref types.Source, t ref types.Table, n parse.Node, id u32 -> int = {
  let result = instance.outer t id
  if nullable t result then {
    if (instance.outer t result.a).kind == types.View then return input.STR
    return if n.kind == parse.Call then layout.FIRST else PTR
  }
  if n.kind == parse.If || n.kind == parse.IfLet || n.kind == parse.Match || n.kind == parse.Select then {
    if supported_ref imports tree t result || instance.stack_sequence result.kind then return PTR
  }
  if n.kind == parse.Call && (supported_ref imports tree t result || sequence_ref t result) then return layout.FIRST
  representation t id
}

-- Even an earlier initializer can read or grow a zero-valued
-- global buffer. Set up every header before the first expression.
fn prepare_globals f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int -> str = {
  for member in tree.program {
    let g = imports.offsets[int member]
    if g.stack == 0 || g.schema_len != 0 then continue
    let item = instance.outer t inferred[int tree.definitions[int member].node]
    if stack_record t item || split_buffer t item then {
      let descriptor = int imports.descriptors[int item.plain]
      if descriptor < layout.FIRST || !holder.local f s imports.desc imports.place descriptor (int g.stack - 1) 0 then return "global record capacity"
    } else {
      let why = fill_stack f s imports (int g.stack) 0 0 0 false
      if why.len != 0 then return why
    }
    let base, _ = global_place f s g true
    aggregate.store_value f s base (take s)
  }
  depth = instance.save stack (copy depth) Step { 0, -1 }
  for i in 0..tree.program.len {
    let member = int tree.program[tree.program.len - 1 - i]
    let node = tree.definitions[member].node
    let data = tree.nodes[int node]
    if data.kind != parse.Global || data.b == 0 then continue
    depth = instance.save stack (copy depth) Step { node, member + 1 }
    if imports.offsets[member].stack == 0 || stack_record t (instance.outer t inferred[int node]) then depth = schedule_value t inferred stack (copy depth) data.b inferred[int node] else {
      let operand, error = sequence_operand tree t inferred targets data.b types.Buffer
      if error.len != 0 then return error
      if operand != 0 then depth = instance.save stack (copy depth) Step { operand, 0 }
    }
  }
  ""
}

fn program_literal tree ref types.Source, head parse.Node -> bool = {
  if tree.refs[int head.token] != 0 then return false
  let word = types.spelling tree head
  lex.same word "prog" || lex.same word "binary"
}

fn program_digest f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, n parse.Node -> str = {
  let member = compiler.fold.declaration tree (types.operand tree n.b)
  for row in imports.programs {
    if int row.member != member then continue
    if !fits pool 32 then return "program digest capacity"
    extend pool 32
    std.blit pool.bytes[pool.n..pool.n + 32] row.digest
    let src = emit f s { op = DATA, ty = PTR, imm = pool.n }
    pool.n = pool.n + 32
    let dst = aggregate.slot f s 32
    if !aggregate.transfer_bytes f s dst src 32 imports.clear imports.move then return "program digest copy"
    put s dst
    return ""
  }
  "missing program identity"
}

-- Instance admission borrows the handle values and the original
-- addresses of all options. Only the runtime decides whether to move.
fn admission f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, t ref types.Table, inferred slice u32, n parse.Node, op int, args arr 9 u32 -> str = {
  let count = int (boot.count tree n.b)
  let prepared = op == input.INSTANCE_START_PROGRAM
  let opening = op == input.INSTANCE_OPEN_BOOT
  if op == input.INSTANCE_GROUP && count != 8 || opening && count != 3 || prepared && count != 7 || op == input.INSTANCE_START && count != 8 && count != 9 then return "bad admission arity"
  let base = s.count - count
  if base < 0 then return "missing admission arguments"
  for i in 0..count {
    if (i == 0 || i == 2 && !opening) && (instance.outer t inferred[int args[i]]).kind == types.Ref then {
      s.stack[base + i] = aggregate.read f s s.stack[base + i] input.CAP
    }
  }
  var arg = types.intern t types.Unit 0 0
  if count != 8 then {
    let option = instance.through t inferred[int args[count - 1]]
    if option.kind != types.Optional then return "expected admission option"
    arg = option.a
    if opening then arg = (instance.outer t arg).a
  }
  let item = instance.outer t arg
  var found = false
  for row in imports.programs {
    if row.member != code.NAMED + item.plain then continue
    if !fits pool 32 then return "admission metadata capacity"
    extend pool 32
    std.blit pool.bytes[pool.n..pool.n + 32] row.digest
    putwide s (emit f s { op = DATA, ty = PTR, imm = pool.n }) (aggregate.literal f s 32)
    pool.n = pool.n + 32
    found = true
    break
  }
  if !found then return "missing admission interface"
  if opening then {
    if !holder.unpack_with f s imports.unpack (base + 1) || !invoke f s imports.builtin[op] 4 INT then return "boot program capacity"
    return ""
  }
  var slots = arr input.MESSAGE_FIELDS int
  var size = 0
  var ty = 0
  if endpoint item then {
    size = 8
    slots[0] = handle_role item
  } else if item.kind == types.Array && (instance.outer t item.a).kind == types.Byte then size = -1 else if item.kind == types.Named then {
    let layout_info = t.layouts[int item.plain]
    size = int layout_info.size
    if size == 0 || size > 4000 || layout_info.alignment != 8 || layout_info.shape > placement.HELD then return "unsupported admission message"
    var checked = false
    if owns_fields t item && attachments imports tree t item.plain slots false checked == 0 then return "invalid admission handles"
    if layout_info.shape == placement.HELD then {
      ty = int imports.descriptors[int item.plain]
      if ty < layout.FIRST then return "missing admission descriptor"
    }
  } else if item.kind != types.Unit then return "unsupported admission argument"
  if !tasks.admission f s imports.builtin[op] imports.unpack prepared count size slots imports.desc ty then return "admission call capacity"
  ""
}

-- The links of a program's argument land in the argument. The strings of
-- a held record follow it in the message, so that one is packed first.
fn check_message f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, t ref types.Table, item types.Type -> str = {
  if owns_fields t item then return "unsupported linked message"
  let row = t.layouts[int item.plain]
  let value = s.stack[s.count - 1]
  let why = schema_literal f s pool tree t item.plain false
  if why.len != 0 then return why
  put s (aggregate.literal f s (int row.size))
  if row.shape == placement.HELD then {
    let descriptor = int imports.descriptors[int item.plain]
    if descriptor < layout.FIRST then return "missing program descriptor"
    put s (emit f s { op = DATA, ty = PTR, imm = imports.desc })
    put s (aggregate.literal f s descriptor)
    if !invoke f s imports.checkpacked 5 BOOL then return "link check capacity"
  } else if !invoke f s imports.builtin[input.CHECK_LINKS] 3 BOOL then return "link check capacity"
  guard f s (take s) true 104
  put s value
  ""
}

-- Target, independently checked interface and one argument, in that
-- order. The application runtime consumes the arguments on refusal too.
-- sys_cell_spawn uses a 32-byte boot digest and a 64-byte
-- cell name, followed by 65-byte namespace names, all padded.
-- The runtime copies a fixed message from an address. Materialize
-- the evaluated scalar at its wire width, including floating point.
fn start_program f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, t ref types.Table, inferred slice u32, stack ref buffer Step, depth ref int, step Step, n parse.Node -> str = {
  let call = resolve.invocation tree.nodes n
  let head = instance.program_head tree call
  let target = instance.outer t inferred[int head]
  if target.kind != types.Prog && target.kind != types.Program then return "unsupported program target"
  if step.phase == 0 then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    depth = instance.save stack (copy depth) Step { head, 0 }
    return ""
  }
  let item = instance.outer t target.a
  if step.phase == 1 then {
    let original = tree.nodes[int n.a].b
    var size = 96
    var name = n.b
    while name != 0 {
      if size >= 96 + 65 * 32 then return "too many program bindings"
      size = size + 65
      name = tree.nodes[int name].next
    }
    var found = false
    var digest = arr 32 byte
    for row in imports.programs {
      if row.member == code.NAMED + item.plain then {
        digest = row.digest
        found = true
        break
      }
    }
    if !found then return "missing program interface"
    if !fits pool size then return "program metadata capacity"
    extend pool size
    std.blit pool.bytes[pool.n..pool.n + 32] digest
    for i in 32..size { pool.bytes[pool.n + i] = 0 }
    if original != call.b then {
      let word = types.spelling tree tree.nodes[int original]
      if word.len < 3 || word.len > 65 then return "invalid cell name"
      std.blit pool.bytes[pool.n + 32..pool.n + 32 + word.len - 2] word[1..word.len - 1]
    }
    var offset = pool.n + 96
    name = n.b
    while name != 0 {
      let word = types.spelling tree tree.nodes[int name]
      if word.len == 0 || word.len >= 65 then return "invalid program binding"
      std.blit pool.bytes[offset..offset + word.len] word
      offset = offset + 65
      name = tree.nodes[int name].next
    }
    putwide s (emit f s { op = DATA, ty = PTR, imm = pool.n }) (aggregate.literal f s size)
    pool.n = pool.n + size
    depth = instance.save stack (copy depth) Step { step.node, 2 }
    if call.b != 0 then depth = schedule_value t inferred stack (copy depth) call.b item.plain
    return ""
  }
  var slots = arr input.MESSAGE_FIELDS int
  var width = 0
  var direction = 0
  if endpoint item then direction = handle_role item else if input.scalar (scalar item.kind) then {
    width = int (placement.width item.kind)
    direction = 4
    let value = take s
    put s (bind_scalar f s value ADDRESS)
  } else if item.kind == types.Named || optional_handle t item then {
    let row = t.layouts[int item.plain]
    if row.shape > placement.HELD || row.size == 0 || row.size > 4000 || row.flags & (placement.REFERENCE | placement.OBJECT) != 0 then return "unsupported program message"
    width = int row.size
    direction = 4
    if row.flags & placement.LINK != 0 then {
      let why = check_message f s imports pool tree t item
      if why.len != 0 then return why
    }
    if message_owner t item then {
      var checked = false
      direction = attachments imports tree t item.plain slots true checked
      if direction == 0 then return "unsupported program attachments"
    }
  } else if item.kind == types.Array && (instance.outer t item.a).kind == types.Byte then direction = 4 else if item.kind != types.Unit then return "unsupported program argument"
  let dst = aggregate.slot f s 16
  if direction == 0 then put s (aggregate.literal f s 0)
  if s.count < 3 then return "missing program argument"
  let i = s.count - 3
  let zero = aggregate.literal f s 0
  if target.kind == types.Program then {
    s.extra[i] = s.stack[i]
    s.stack[i] = zero
  } else s.extra[i] = zero
  put s (aggregate.literal f s direction)
  put s (aggregate.literal f s width)
  tasks.attachments f s slots
  if item.kind == types.Named && t.layouts[int item.plain].shape == placement.HELD then {
    let descriptor = int imports.descriptors[int item.plain]
    if descriptor < layout.FIRST then return "missing program descriptor"
    put s (emit f s { op = DATA, ty = PTR, imm = imports.desc })
    put s (aggregate.literal f s descriptor)
  } else {
    put s (aggregate.literal f s 0)
    put s (aggregate.literal f s 0)
  }
  if !invoke f s imports.spawnprog 9 input.STR || !tasks.finish_fork f s dst then return "program spawn capacity"
  ""
}

-- The kind that Bedrock reports with an attachment, or 0 for cap Any.
fn object_kind item types.Type -> int = match item.kind {
  types.Cap => if memory_handle item then 1 else if item.a == types.capability "Mailbox" then 2 else if item.a == types.capability "Space" then 3 else 0
  types.Cell => 7
  types.Program => 13
  _ => 0
}

-- SYS_ENTRY kinds occupy four bits per word after the count.
-- Zero marks a plain integer. Add one to distinguish a child
-- taking no arguments from an ordinary function.
fn child_shape t ref types.Table, signature u32, plan ref TaskPlan -> int = {
  var param = t.items[int signature].a
  var shape = 0
  var scale = 16
  var count = 0
  while param != 0 {
    if count == 8 then return 0
    let formal = t.items[int param]
    let item = instance.outer t formal.a
    let kind = match item.kind {
      types.Int => 0
      types.Cap | types.Cell | types.Program => if object_kind item == 0 then -1 else object_kind item
      types.Named | types.Fixed => 15
      types.Send => 9
      types.Receive => 10
      types.Byte => 11
      types.U32 => 12
      types.Bool => 14
      _ => -1
    }
    if kind < 0 then return 0
    if kind == 15 then {
      if plan.records == CHILD_RECORDS then return 0
      plan.payloads[plan.records] = item.plain
      plan.records = plan.records + 1
    }
    shape = shape + kind * scale
    count = count + 1
    scale = scale * 16
    param = formal.b
  }
  var bytes = (count - plan.records) * 8
  var place = 1
  for i in 0..plan.records {
    let row = t.layouts[int plan.payloads[i]]
    if row.state < placement.COMPLETE || row.shape != placement.FIXED || row.flags & (placement.REFERENCE | placement.SLICE | placement.OBJECT) != 0 then return 0
    bytes = bytes + placement.aligned (int row.size) 8
    if row.size == 0 || bytes > 4000 then return 0
    plan.widths = plan.widths + int row.size * place
    place = place * 4096
  }
  shape + count + 1
}

fn children f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, boot int -> bool = {
  for id in 2..imports.plans.len {
    let plan = imports.plans[id]
    if plan.child == 0 then continue
    var sig = input.Signature { child_name = plan.name, child = plan.child, arg_shape = plan.schema, arg_len = plan.lengths }
    var slots = plan.slots
    if !tasks.dispatch f s imports.start boot id sig plan.widths slots then return false
    if plan.child > input.CHILD_NAMED && imports.rootread != 0 then {
      if !read_roots f s imports tree boot plan.reads then return false
    } else {
      let _ = take s
    }
  }
  true
}

fn spawn_child f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int, step Step, n parse.Node -> str = {
  let target = int targets[int step.node]
  if target <= 1 || target >= imports.plans.len then return "unsupported child target"
  let plan = imports.plans[target]
  if plan.child == 0 then return "missing child shape"
  var supplied = u32 0
  var binding = n.b
  while binding != 0 {
    let mask = namespace_mask tree imports.spaces tree.nodes[int binding].token
    if mask == 0 || supplied & mask != 0 then return "invalid child binding"
    supplied = supplied | mask
    binding = tree.nodes[int binding].next
  }
  if supplied != plan.reads & 0xfffffffe then return "missing child binding"
  if step.phase == 0 then {
    let call = resolve.invocation tree.nodes n
    let original = tree.nodes[int n.a]
    let explicit = original.kind == parse.Call && original.b != call.b
    if plan.child > input.CHILD_NAMED then {
      let def = tree.definitions[int plan.member]
      var word = tree.input.source[def.name..def.end]
      if explicit then {
        let given = types.spelling tree tree.nodes[int original.b]
        if given.len < 3 then return "empty cell name"
        word = given[1..given.len - 1]
      } else {
        var end = word.len
        while end > 0 && word[end - 1] != 46 { end = end - 1 }
        if end == 0 then return "missing child namespace"
        end = end - 1
        var first = end
        while first > 0 && word[first - 1] != 46 { first = first - 1 }
        word = word[first..end]
      }
      if word.len == 0 || word.len >= 64 || !fits pool 64 then return "child name capacity"
      extend pool 64
      std.blit pool.bytes[pool.n..pool.n + word.len] word
      for i in word.len..64 { pool.bytes[pool.n + i] = 0 }
      putwide s (emit f s { op = DATA, ty = PTR, imm = pool.n }) (aggregate.literal f s 64)
      pool.n = pool.n + 64
    } else if explicit then return "unexpected child name"
    var args = arr 8 u32
    let count = (plan.child - 1) % 16
    var arg = call.b
    var kinds = (plan.child - 1) / 16
    var checks = arr 8 int
    var records = 0
    for i in 0..count {
      if kinds % 16 == 15 then {
        checks[i] = 2 + records
        records = records + 1
      }
      kinds = kinds / 16
      args[i] = arg
      arg = tree.nodes[int arg].next
    }
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    for i in 0..count {
      let index = count - 1 - i
      mark_owner s t (copy depth) inferred[int args[index]]
      if checks[index] != 0 then depth = instance.save stack (copy depth) Step { step.node, checks[index] }
      depth = instance.save stack (copy depth) Step { args[index], 0 }
    }
    return ""
  }
  if step.phase >= 2 then {
    let value = s.stack[s.count - 1]
    let row = t.layouts[int plan.payloads[step.phase - 2]]
    let issue = schema_literal f s pool tree t plan.payloads[step.phase - 2] (row.flags & placement.HANDLE != 0)
    if issue.len != 0 then return issue
    put s (aggregate.literal f s (int row.size))
    if !invoke f s imports.builtin[input.CHECK_LINKS] 3 BOOL then return "child argument check capacity"
    guard f s (take s) true 104
    put s value
    return ""
  }
  let dst = aggregate.slot f s 16
  var sig = input.Signature { child_name = plan.name, reads = plan.reads }
  var slots = plan.slots
  if !tasks.fork f s imports.forkcell { id = target, imm = plan.child - 1 } dst sig plan.widths slots then return "cell spawn capacity"
  ""
}

-- A coroutine's result with a stack of its own and no descriptor. The
-- elements of a buffer that hold handles would need one to be dropped.
fn task_sequence t ref types.Table, item types.Type -> bool = sequence_payload t item && !handle_buffer t item

-- Spawn arguments are evaluated left to right before starting the task.
-- The scheduler takes one word directly or receives the saved arguments
-- in reverse order. A moved endpoint is owned by the new frame.
-- A view tied to its Memory travels in the same fixed header.
-- The coroutine receives the owner and the existing mapping.
fn spawn_task f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int, step Step, n parse.Node -> str = {
  let target = int targets[int step.node]
  if n.flags != 1 || target <= 1 || target > imports.signatures.len || imports.newtask == 0 then return "unsupported spawn target"
  let call = resolve.invocation tree.nodes n
  let signature = imports.signatures[target - 1].ty
  let result = instance.outer t (instance.result t signature)
  var width = 0
  var descriptor = 0
  let parts = result.kind == types.Tuple && t.layouts[int result.plain].parts != 0
  if parts then {
    width = inline_size imports tree t result
    if width == 0 || width > 64 then return "unsupported task tuple"
  } else if stack_record t result then {
    descriptor = int imports.descriptors[int result.plain]
    if descriptor < layout.FIRST then return "missing task result descriptor"
  } else if optional_record t result || optional_handle t result then {
    width = option_size t result
    if width == 0 then return "unsupported coroutine option"
  } else if result.kind != types.Unit && !task_sequence t result && handle_role result == 0 && !input.scalar (scalar result.kind) then {
    let bytes, _ = payload_layout t result
    if bytes == 0 then return "unsupported coroutine result"
    width = bytes
  }
  let count = int (boot.count tree call.b)
  if count > 8 then return "coroutine argument capacity"
  var args = arr 8 u32
  var widths = arr 8 int
  var records = arr 8 int
  var arg = call.b
  var p = t.items[int signature].a
  var slots = count
  for i in 0..count {
    let formal = t.items[int p]
    let ty = representation t formal.a
    if ty == input.STR && tree.nodes[int arg].kind == parse.String then {
      slots = slots + 1
    } else if (instance.outer t formal.a).kind == types.Array then {
      let element = stride_of t (instance.outer t formal.a)
      if element == 0 then return "unsupported coroutine array"
      widths[i] = element
    } else if stack_record t (instance.outer t formal.a) then {
      records[i] = int imports.descriptors[int (instance.outer t formal.a).plain]
      if records[i] < layout.FIRST then return "missing task record"
    } else if owns_fields t (instance.outer t formal.a) || optional_handle t (instance.outer t formal.a) || optional_record t (instance.outer t formal.a) then {
      let size = inline_size imports tree t (instance.outer t formal.a)
      if size == 0 then return "unsupported coroutine owner"
      widths[i] = 0 - size
    } else if !input.wordvalue ty then {
      let bytes, _ = payload_layout t (instance.outer t formal.a)
      if bytes == 0 then return "unsupported coroutine argument"
      widths[i] = 0 - bytes
    }
    args[i] = arg
    p = formal.b
    arg = tree.nodes[int arg].next
  }
  if slots > 8 || width > 0 && slots == 8 then return "coroutine argument capacity"
  if step.phase == 0 then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    for i in 0..count {
      let id = args[count - 1 - i]
      mark_owner s t (copy depth) inferred[int id]
      depth = instance.save stack (copy depth) Step { id, 0 }
    }
    return ""
  }
  let direct = count == 1 && slots == 1 && widths[0] == 0 && records[0] == 0
  let stride = if task_sequence t result then stride_of t result else if width == 0 then 0 else -1 - slots
  let owners = tasks.drops f s imports.plans[target].drops
  let first = if direct then take s else aggregate.literal f s 0
  let task = tasks.launch f s imports.newtask target first owners stride width imports.plans[target].stack_size
  if task == 0 then return "coroutine capacity"
  if parts then {
    let tuple = t.items[int result.plain]
    for i in 0..int tuple.count {
      let part = instance.outer t imports.fields[int tuple.first + i]
      let row = t.layouts[int part.plain]
      if row.parts != 0 then return "unsupported nested task tuple"
      if row.shape == placement.FIXED then continue
      let _, offset, _ = field_layout imports tree t tuple (u32 i + 1)
      if !instance.stack_sequence part.kind || stride_of t part == 0 then return "unsupported task component"
      put s task
      put s (aggregate.literal f s (offset / 8))
      put s (aggregate.literal f s (stride_of t part))
      if !invoke f s imports.taskpart 3 input.UNIT then return "task part capacity"
    }
  }
  if descriptor != 0 then {
    put s task
    put s (emit f s { op = DATA, ty = PTR, imm = imports.desc })
    put s (aggregate.literal f s descriptor)
    if !invoke f s imports.taskholder 3 input.UNIT then return "task result capacity"
  }
  if !direct then for i in 0..count {
    let value = take s
    let size = widths[count - 1 - i]
    if size == 0 && s.extra[s.count] != 0 then {
      slots = slots - 1
      if !tasks.bind_word f s imports.taskarg task slots s.extra[s.count] 0 then return "coroutine argument capacity"
    }
    slots = slots - 1
    let j = count - 1 - i
    if records[j] != 0 then {
      if !tasks.bind_record f s imports.taskrecord task slots value imports.desc records[j] then return "coroutine record capacity"
    } else if !tasks.bind_word f s imports.taskarg task slots value size then return "coroutine argument capacity"
  }
  put s task
  ""
}

-- The await of one task whose result has a stack of its own, used where
-- the option does not outlive the test: under try, if let or match. It
-- yields the result's address, 0 for None, and the await's home takes the
-- stack over. Any other await copies the result behind the option's tag.
fn takes_result tree ref types.Source, t ref types.Table, inferred slice u32, user u32 -> bool = {
  let n = tree.nodes[int user]
  if n.kind != parse.IfLet && n.kind != parse.Match && !(n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Try) then return false
  let wait = tree.nodes[int n.a]
  let option = instance.outer t inferred[int n.a]
  wait.kind == parse.Await && tree.nodes[int wait.a].next == 0 && (optional_array t option || optional_record_stack t option)
}

-- The first home of one task's result in an await of several. The parts of
-- the results before it come first.
fn task_home imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, id u32, task u32 -> int = {
  var start = int targets[int id]
  var part = int t.items[int (instance.outer t inferred[int id]).plain].first
  var cursor = tree.nodes[int id].a
  while cursor != task {
    let row = t.layouts[int (instance.outer t imports.fields[part]).plain]
    start = start + (if row.shape == placement.FIXED then int row.parts else 1)
    part = part + 1
    cursor = tree.nodes[int cursor].next
  }
  start
}

-- Await borrows a task and takes only the result. A second await
-- observes an empty result. Scope cleanup still drops the task.
fn wait_tasks f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int, step Step, n parse.Node, home int -> str = {
  var arg = n.a
  if step.phase != 0 then {
    let task = instance.outer t inferred[step.phase]
    if memory_handle task || task.kind == types.Cap && task.a == types.capability "Display" then {
      if !invoke f s imports.builtin[input.WAIT_LOAN] 1 input.UNIT then return "loan wait capacity"
    } else if task.kind == types.Cell then {
      if !tasks.word_result f s imports.builtin[input.WAIT_CELL] input.WAIT_CELL 1 0 8 then return "cell wait capacity"
    } else {
      if task.kind != types.Task then return "expected task"
      let result = instance.outer t task.a
      let symbol = imports.builtin[input.WAIT_TASK]
      if copy depth != 0 && takes_result tree t inferred stack[copy depth - 1].node then {
        if home == 0 then return "missing task result storage"
        put s (aggregate.home f s (imports.base + home - 1))
        put s (aggregate.literal f s (if task_sequence t result then stride_of t result else -64 - int imports.descriptors[int result.plain]))
        if !invoke f s imports.awaittake 3 PTR then return "await capacity"
      } else if result.kind == types.Unit then {
        put s (aggregate.literal f s 0)
        put s (aggregate.literal f s 0)
        if !invoke f s symbol 3 BOOL then return "await capacity"
      } else if result.kind == types.Tuple && t.layouts[int result.plain].parts != 0 then {
        let width = inline_size imports tree t result
        let count = int t.layouts[int result.plain].parts
        let start = task_home imports tree t inferred targets step.node (u32 step.phase)
        if targets[int step.node] == 0 || width == 0 || width > 64 || count > 8 then return "unsupported await tuple"
        let dst = aggregate.slot f s (8 + width)
        if !aggregate.transfer_bytes f s dst 0 (8 + width) imports.clear imports.move then return "tuple clear capacity"
        put s (aggregate.address f s dst 8)
        put s (aggregate.literal f s (0 - width))
        put s (aggregate.literal f s (int ((u64 1 << u64 count) - 1)))
        put s (aggregate.home f s (imports.base + start - 1))
        s.filled = s.filled | place_run start count
        if !invoke f s imports.awaitparts 5 BOOL then return "await tuple capacity"
        aggregate.store_value f s dst (take s)
        put s dst
      } else if task_sequence t result then {
        let several = tree.nodes[int n.a].next != 0
        let start = if several then task_home imports tree t inferred targets step.node (u32 step.phase) else home
        if start == 0 then return "missing task array stack"
        put s (aggregate.home f s (imports.base + start - 1))
        if !aggregate.claim f s imports.stack 1 layout.FIRST then return "task stack capacity"
        let dst = take s
        aggregate.store_value f s (aggregate.address f s dst 8) (aggregate.literal f s 0)
        put s (aggregate.address f s dst 8)
        put s (aggregate.literal f s (stride_of t result))
        if !invoke f s symbol 3 BOOL then return "array wait capacity"
        aggregate.store_value f s dst (take s)
        put s dst
      } else if stack_record t result then {
        let option = instance.outer t inferred[int step.node]
        if option.kind != types.Optional || !place_record f s imports option home 0 then return "missing task result storage"
        let dst = take s
        let descriptor = int imports.descriptors[int result.plain]
        if descriptor < layout.FIRST then return "missing task result descriptor"
        put s (aggregate.address f s dst 8)
        put s (aggregate.literal f s (-64 - descriptor))
        if !invoke f s symbol 3 BOOL then return "await capacity"
        aggregate.store_value f s dst (take s)
        put s dst
      } else if optional_record t result || optional_handle t result then {
        let width = option_size t result
        if width == 0 || !tasks.wait_record f s symbol (width + 8) 8 imports.clear imports.move then return "await capacity"
      } else {
        let width, offset = some_layout t result
        if width == 0 then return "unsupported await payload"
        let word = handle_role result != 0 || input.scalar (scalar result.kind)
        let ok = if word then tasks.word_result f s symbol input.WAIT_TASK 1 0 offset else tasks.wait_record f s symbol (width + offset) offset imports.clear imports.move
        if !ok then return "await capacity"
      }
    }
    arg = tree.nodes[step.phase].next
  }
  if arg != 0 then {
    depth = instance.save stack (copy depth) Step { step.node, int arg }
    depth = instance.save stack (copy depth) Step { arg, 0 }
  } else if tree.nodes[int n.a].next != 0 then {
    let item = instance.outer t inferred[int step.node]
    return construct f s imports tree t item targets n 0 0
  }
  ""
}

-- A try leaves a received record in its data stack, where the record's
-- slices are relative to it. Other owners move to this function's frame.
-- The step of a ref parts its place from the operands that wait, or
-- inline_result would copy the place and lose what is written to it.
-- An array is not copied, and its reader has to see who uses it.
-- A borrowed option is read where it lies, so a handle that is taken out
-- leaves the option itself.
fn lower_prefix f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int, step Step, n parse.Node, ty int, writes slice u32 -> str = {
  let flags = writes[int step.node]
  let token = tree.input.tokens[int n.token]
  let phase = step.phase
  if n.kind == parse.Await then return wait_tasks f s imports tree t inferred targets stack depth step n (int flags)
  if token.kind == lex.Spawn && targets[int step.node] == 0 && (n.flags == 1 || n.flags == 2) then {
    let call = resolve.invocation tree.nodes n
    return schedule_arguments s tree t inferred stack depth step call.b true writes[int call.a]
  }
  if token.kind == lex.Spawn && n.flags == 3 then return start_program f s imports pool tree t inferred stack depth step n
  if token.kind == lex.Spawn && n.flags == 2 then return spawn_child f s imports pool tree t inferred targets stack depth step n
  if token.kind == lex.Spawn then return spawn_task f s imports tree t inferred targets stack depth step n
  if token.kind == lex.Ref && (supported_ref imports tree t (instance.outer t inferred[int step.node]) || sequence_ref t (instance.outer t inferred[int step.node])) then {
    if phase == 1 then {
      let data, length = aggregate.counted f s (take s)
      putwide s data length
    }
    if phase != 0 then return ""
    let target = instance.outer t inferred[int n.a]
    if flags == SEQUENCE_DATA then depth = instance.save stack (copy depth) Step { step.node, 1 } else if inline_value t target && !inline_array target.kind then depth = instance.save stack (copy depth) Step { step.node, 2 }
    depth = instance.save stack (copy depth) Step { n.a, 0 }
    return ""
  }
  if token.kind == lex.Copy && supported_ref imports tree t (instance.outer t inferred[int n.a]) then {
    if phase == 0 then {
      depth = instance.save stack (copy depth) Step { step.node, 1 }
      depth = instance.save stack (copy depth) Step { n.a, 0 }
    } else {
      let item = instance.outer t inferred[int step.node]
      if input.scalar ty then {
        put s (aggregate.read f s (take s) ty)
        return ""
      }
      if stack_record t item then return ""
      let why = inline_result f s imports targets tree stack[0..copy depth] t item (take s) false
      if why.len != 0 then return why
    }
    return ""
  }
  if token.kind == lex.Copy && targets[int step.node] == TEMPORARY then return "expected local array reference"
  let temporary = token.kind == lex.Copy && targets[int step.node] != 0
  if !temporary && token.kind != lex.Try then return "unsupported application prefix"
  if phase == 0 then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    depth = instance.save stack (copy depth) Step { n.a, 0 }
  } else if temporary then {
    let item = instance.outer t inferred[int step.node]
    let from_view = representation t inferred[int n.a] == input.STR
    if (instance.through t inferred[int n.a]).kind == types.Slice && !holder.unpack_with f s imports.unpack (s.count - 1) then return "copy slice capacity"
    let data = take s
    if split_buffer t item then {
      if from_view || !place_record f s imports item (int targets[int step.node]) data then return "record buffer copy capacity"
    } else {
      let length = if from_view then s.extra[s.count] else aggregate.read f s data INT
      let why = fill_stack f s imports (imports.base + int targets[int step.node]) (stride_of t item) data length from_view
      if why.len != 0 then return why
    }
    if flags == SEQUENCE_DATA then {
      let base, nbytes = aggregate.counted f s (take s)
      putwide s base nbytes
    }
  } else {
    let item = instance.outer t inferred[int n.a]
    if item.kind == types.Optional && !stack_record t (instance.outer t item.a) && (owns_fields t (instance.outer t item.a) || message_role (instance.outer t item.a) != 0 || optional_message t (instance.outer t item.a)) && receive_port tree tree.nodes[int n.a] != 0 then {
      let size = int t.layouts[int (instance.outer t item.a).plain].size + 8
      let dst = aggregate.slot f s size
      if !aggregate.transfer_bytes f s dst (take s) size imports.clear imports.move then return "receive capacity"
      guard f s (aggregate.read f s dst BOOL) true input.TRY_RECV
      let addr = aggregate.address f s dst 8
      put s (if message_role (instance.outer t item.a) != 0 then aggregate.read f s addr input.CAP else addr)
      return ""
    }
    let taken = takes_result tree t inferred step.node
    let base, length = if taken then take_present f s else test_value f s imports t item (flags != BORROW_HANDLE)
    if base < 0 then return "unsupported option"
    let call = tree.nodes[int n.a]
    let op = if call.kind == parse.Call && tree.refs[int tree.nodes[int call.a].token] == 0 then service (types.spelling tree tree.nodes[int call.a]) else 0
    let reason = if op == input.SEND_WORD then input.TRY_SEND else if op == input.RECV_WORD then input.TRY_RECV else if op == input.MEM_CREATE then input.TRY_CREATE else if op == input.MEM_MAP then 46 else 10
    guard f s (take s) true reason
    if base != 0 then {
      let part = instance.outer t item.a
      if optional_record_stack t item then {
        put s (if taken then base else aggregate.address f s base 8)
        if flags != BORROW_HANDLE && owns_fields t part then consume_owner f s tree call
        return ""
      }
      if optional_array t item then {
        let value = if taken then base else aggregate.address f s base 8
        if flags & ADDRESS != 0 || copy depth > 0 && (tree.nodes[int stack[copy depth - 1].node].kind == parse.Let || tree.nodes[int stack[copy depth - 1].node].kind == parse.Assign) then put s value else {
          let data, count = aggregate.counted f s value
          putwide s data count
        }
        return ""
      }
      let value = payload f s t item base
      if flags != BORROW_HANDLE && owning_option t item then consume_owner f s tree call
      if inline_array part.kind then return inline_result f s imports targets tree stack[0..copy depth] t part value false
      putwide s value length
    }
  }
  ""
}

fn read_field f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack slice Step, id u32, ty int, writes slice u32 -> str = {
  let use_flags = writes[int id]
  let address = use_flags & ADDRESS != 0
  let item = instance.through t inferred[int tree.nodes[int id].a]
  let bytes, offset, _ = field_layout imports tree t item targets[int id]
  if bytes == 0 || targets[int id] == 0 then return "unsupported field"
  let original = if s.count > 0 then s.origin[s.count - 1] else 0
  let addr = aggregate.address f s (take s) offset
  let part = instance.outer t inferred[int id]
  let field = t.items[int imports.fields[int (t.items[int item.plain].first + targets[int id] - 1)]]
  if field.kind == types.Object then {
    put s addr
    return ""
  }
  if relative_link t field then {
    if !aggregate.link f s addr { op = input.LINK_LOAD } then return "link load capacity"
    return ""
  }
  if instance.stack_sequence part.kind then {
    let header = if optional_array t field then aggregate.address f s addr 8 else addr
    if address then put s header else {
      let data, length = aggregate.counted f s header
      putwide s data length
    }
  } else if part.kind == types.Fixed && t.layouts[int part.plain].shape == placement.HELD then {
    if stack.len == 0 then return "unsupported array field"
    let parent = tree.nodes[int stack[stack.len - 1].node]
    if parent.kind != parse.Index && parent.kind != parse.Field && parent.kind != parse.Assign then return "unsupported array field"
    putwide s addr (aggregate.literal f s (int part.b))
  } else if stack_record t part then {
    put s addr
  } else if part.kind == types.Ref then {
    let ptr = aggregate.read f s addr PTR
    if !address && sequence_ref t part then return read_sequence f s tree t id stack writes ptr
    put s ptr
  } else if use_flags == BORROW_HANDLE && part.kind == types.Optional then put s addr else if owning_option t field && part.kind != types.Task then {
    if use_flags == BORROW_HANDLE && handle_role part != 0 then {
      put s (aggregate.read f s (aggregate.address f s addr 8) input.CAP)
      return ""
    }
    if part.kind != types.Optional then return "unsupported option field"
    let parent = if stack.len == 0 then parse.Node { kind = parse.Return } else tree.nodes[int stack[stack.len - 1].node]
    if use_flags == BORROW_HANDLE || (parent.kind == parse.If || parent.kind == parse.Assert || parent.kind == parse.Match && !binds_payload tree parent) && parent.a == id then put s addr else {
      var next = stack.len
      while next > 1 && (stack[next - 1].phase == 0 || stack[next - 1].node == 0 && stack[next - 1].phase < -2) {
        next = next - 1
      }
      let pending = if next == 0 then parent else tree.nodes[int stack[next - 1].node]
      let assigning = pending.kind == parse.Assign && pending.b == id
      if parent.kind != parse.IfLet && parent.kind != parse.Match && parent.kind != parse.Let && pending.kind != parse.Multi && pending.kind != parse.Construct && pending.kind != parse.Call && pending.kind != parse.Select && pending.kind != parse.Case && pending.kind != parse.Missing && pending.kind != parse.Return && !(pending.kind == parse.Prefix && pending.flags == 1) && !assigning && (parent.kind != parse.Prefix || tree.input.tokens[int parent.token].kind != lex.Try) then return "unsupported option field"
      let extent = if optional_handle t field then 16 else option_size t field
      if extent == 0 then return "option field size"
      let saved = aggregate.slot f s extent
      if !aggregate.transfer_bytes f s saved addr extent imports.clear imports.move then return "option field capacity"
      let empty = aggregate.slot f s extent
      if !aggregate.transfer_bytes f s empty 0 extent imports.clear imports.move || !aggregate.transfer_bytes f s addr empty extent imports.clear imports.move then return "option field capacity"
      if assigning && tree.nodes[int pending.a].kind == parse.Field || pending.kind == parse.Construct && next != stack.len || pending.kind == parse.Call && tree.refs[int tree.nodes[int pending.a].token] != 0 then {
        let rhs = aggregate.slot f s extent
        if !aggregate.transfer_bytes f s rhs saved extent imports.clear imports.move then return "option field capacity"
        put s rhs
      } else put s saved
    }
  } else if endpoint part || cap_handle part then {
    if address && (endpoint part || cap_handle part) then {
      put s addr
      return ""
    }
    if use_flags != BORROW_HANDLE then return "unsupported handle transfer"
    put s (aggregate.read f s addr input.CAP)
  } else if part.kind == types.Slice && item.kind == types.Named then {
    put s addr
    if !address && !invoke f s imports.borrow 1 input.STR then return "slice field capacity"
  } else if (storage_type t part.plain).kind == types.View && !address then {
    let data = aggregate.read f s addr PTR
    putwide s data (aggregate.read f s (aggregate.address f s addr 8) INT)
  } else if field.kind == types.Optional && part.kind != types.Optional then {
    put s (payload f s t field addr)
  } else if inline_array part.kind && address then put s addr else if inline_value t part then {
    let why = inline_result f s imports targets tree stack t part addr false
    if why.len != 0 then return why
    return projected f s imports tree t part stack original
  } else put s (if address then addr else aggregate.read f s addr ty)
  ""
}

-- Zero the fields that a construction leaves out, neighbours at once. The
-- place can be the one that it reads from, so a field that it gives keeps
-- its old value until the new one is stored (docs/lang.md 2, "The order of
-- evaluation").
fn clear_omitted f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, targets slice u32, head u32, dst int -> bool = {
  let plain = t.items[int item.plain]
  if head != 0 && tree.nodes[int head].kind != parse.Named then return true
  var start = -1
  for i in 0..int plain.count + 1 {
    let last = i == int plain.count
    var arg = head
    while arg != 0 && targets[int arg] != u32 (i + 1) { arg = tree.nodes[int arg].next }
    if (last || arg != 0) == (start < 0) then continue
    var offset = int t.layouts[int item.plain].size
    if !last then {
      let bytes, begin, _ = field_layout imports tree t item (u32 (i + 1))
      if bytes == 0 then return false
      offset = begin
    }
    if start < 0 then start = offset else {
      if !aggregate.transfer_bytes f s (aggregate.address f s dst start) 0 (offset - start) imports.clear imports.move then return false
      start = -1
    }
  }
  true
}

-- A nested holder is constructed inside its parent. At the parent
-- address keep the first saved operand, the next one to consume and
-- the next field. The fixed operands are saved before any store. A field
-- that holds slices is evaluated in its turn, above these slots, and may
-- read what the fields before it have stored. A construction there builds
-- in place and leaves its parent's address on top. Any other value is on
-- top when the step resumes past the field count, and is copied. An
-- assignment has dropped the handles of the record that it replaces. That
-- record is cleared whole, since nothing can read it any more. A place
-- without an owner of its own belongs to the construction (release).
fn nested f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int, step Step, home int -> str = {
  let resume = tree.nodes.len + 2
  let child = targets[int step.node] == TEMPORARY
  let plain = t.items[int item.plain]
  let head = tree.nodes[int step.node].a
  var ordinal = u32 0
  var ready = false
  if step.phase == 1 then {
    var first = s.count
    var arg = head
    while arg != 0 {
      let field = tree.nodes[int arg]
      ordinal = if field.kind == parse.Named then targets[int arg] else ordinal + 1
      if ordinal == 0 || ordinal > plain.count then return "missing nested field"
      if !stack_record t (instance.outer t imports.fields[int (plain.first + ordinal - 1)]) then first = first - 1
      arg = field.next
    }
    ordinal = 0
    if first < 0 then return "missing field operands"
    if child then {
      if first == 0 || copy depth == 0 then return "missing parent address"
      let parent = stack[copy depth - 1]
      if parent.phase == 2 && tree.nodes[int parent.node].kind == parse.Call then {
        let seq = instance.through t inferred[int tree.nodes[int parent.node].b]
        let element = instance.outer t seq.a
        let slot = s.stack[first - 1]
        if element.kind == types.Optional && item.kind != types.Optional then {
          aggregate.store_value f s slot (emit f s { op = CONST, ty = BOOL, imm = 1 })
          put s (aggregate.address f s slot 8)
        } else put s slot
        if owns_fields t item then s.owner[s.count - 1] = item.plain
      } else {
        let base = instance.outer t inferred[int parent.node]
        let size, offset, _ = field_layout imports tree t base (u32 (parent.phase - resume))
        if size == 0 then return "missing parent field"
        put s (aggregate.address f s s.stack[first - 1] offset)
        if !owns_fields t item && !clear_omitted f s imports tree t item targets head s.stack[s.count - 1] then return "nested reset capacity"
      }
    } else if home >= int ADDRESS then {
      let dst = if home == int ADDRESS then take s else s.path.slots[home - int ADDRESS]
      if home == int ADDRESS then first = first - 1
      if first < 0 then return "missing record address"
      if owns_fields t item then {
        if !aggregate.transfer_bytes f s dst 0 (int t.layouts[int item.plain].size) imports.clear imports.move then return "record reset capacity"
      } else if !clear_omitted f s imports tree t item targets head dst then return "record reset capacity"
      put s dst
    } else {
      if !place_record f s imports item home 0 then return "nested placement capacity"
      if owns_fields t item then s.owner[s.count - 1] = item.plain
    }
    if s.failed != 0 then return "nested operand capacity"
    s.pending[s.count - 1] = first
    s.ordinals[s.count - 1] = first
    s.origin[s.count - 1] = int head
  } else {
    ordinal = u32 (step.phase - resume)
    ready = ordinal > plain.count
    if ready then ordinal = ordinal - plain.count
  }
  let slot = s.count - (if ready then 2 else 1)
  if slot < 0 then return "missing nested address"
  let dst = s.stack[slot]
  while s.origin[slot] != 0 {
    let arg = u32 s.origin[slot]
    let field = tree.nodes[int arg]
    if !ready then ordinal = if field.kind == parse.Named then targets[int arg] else ordinal + 1
    let size, offset, _ = field_layout imports tree t item ordinal
    if ordinal == 0 || size == 0 then return "missing nested value"
    let want = imports.fields[int (plain.first + ordinal - 1)]
    let late = stack_record t (instance.outer t want)
    if late && !ready then {
      let operand = if field.kind == parse.Named then field.a else arg
      if tree.nodes[int operand].kind == parse.Construct && targets[int operand] == TEMPORARY then {
        s.origin[slot] = int field.next
        depth = instance.save stack (copy depth) Step { step.node, resume + int ordinal }
        depth = instance.save stack (copy depth) Step { operand, 0 }
      } else {
        depth = instance.save stack (copy depth) Step { step.node, resume + int (plain.count + ordinal) }
        depth = schedule_field tree t inferred stack (copy depth) operand want
      }
      return ""
    }
    let i = if late then slot + 1 else s.ordinals[slot]
    if !late && i >= slot then return "missing nested value"
    let why = store_part f s imports tree t item dst offset ordinal arg i true
    if why.len != 0 then return why
    if late then s.count = slot + 1 else {
      s.owner[i] = 0
      s.ordinals[slot] = i + 1
    }
    s.origin[slot] = int field.next
    ready = false
  }
  s.count = s.pending[slot]
  if !child && home != int ADDRESS then put s dst
  ""
}

-- A record with a counted tail has three phases. Capture the
-- fixed operands, place the record, then copy the tail into it.
-- The old handles go once, before the first store. A record that
-- holds slices comes back here for each field that it builds in place.
-- An assignment empties the record that the tail can read, so it
-- takes the tail's address and count before it places the new one.
-- A record that takes handles is placed first there too. It owns
-- them while the tail runs, and the old record is gone.
fn lower_constructor f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, writes slice u32, stack ref buffer Step, depth ref int, step Step, fields ref buffer u32, output_type u32, homes slice byte -> str = {
  let n = tree.nodes[int step.node]
  let phase = step.phase
  let item = result_type tree t stack[0..copy depth] inferred step.node output_type
  if phase == 0 then {
    var start = u32 0
    if stack_record t item && enum_tag tree item != 0 then {
      let _, skip = variant tree n
      start = skip
    } else start = begin_variant f s tree item n
    let resume = if n.kind == parse.Multi then item.plain else if stack_record t item then u32 0 else start
    depth = instance.save stack (copy depth) Step { step.node, int resume + 1 }
    let why = schedule_fields s imports tree t inferred targets stack depth fields item n start
    if why.len != 0 then return why
  } else {
    let dynamic = stack_record t item
    var home = if dynamic then int writes[int step.node] else 0
    let held = dynamic && t.layouts[int item.plain].shape == placement.HELD
    if dynamic && targets[int step.node] == TEMPORARY then return nested f s imports tree t item inferred targets stack depth step home
    let resume = tree.nodes.len + 1
    let ready = dynamic && !held && phase > resume
    let source = if ready then phase - resume else phase - 1
    let tail = tree.nodes[if dynamic && !held then source else 0]
    let empty = !dynamic || held || source == 0 || tail.kind == parse.Call && tree.refs[int tree.nodes[int tail.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int tail.a]) "buffer"
    let data = if ready then take s else 0
    let length = if ready then s.extra[s.count] else 0
    let replacing = home > int ADDRESS || home == 0 && copy depth != 0 && tree.nodes[int stack[copy depth - 1].node].kind == parse.Assign
    let placing = if empty || !replacing || owns_fields t item then !ready else ready
    let dropping = owns_fields t item && (!held || phase == 1)
    if placing then {
      if held && home > int ADDRESS && dropping && !release_value f s imports tree t item s.path.slots[home - int ADDRESS] then return "owner release capacity"
      if dynamic && home == 0 then {
        if copy depth == 0 then return "missing record destination"
        let outer = stack[copy depth - 1]
        let parent = tree.nodes[int outer.node]
        if parent.kind != parse.Assign && parent.kind != parse.Global || parent.b != step.node then return "missing record destination"
        let place = types.operand tree parent.a
        let slot = if parent.kind == parse.Global then u32 0 else tree.refs[int place.token]
        if slot <= ADDRESS then {
          let member = if parent.kind == parse.Global then outer.phase - 1 else compiler.fold.declaration tree place
          if member < 0 || imports.offsets[member].stack == 0 then return "missing record global"
          home = 0 - int imports.offsets[member].stack
          if held && parent.kind == parse.Assign then {
            home = int ADDRESS
            if phase == 1 then {
              let base, _ = global_place f s imports.offsets[member] false
              put s (aggregate.read f s base PTR)
            }
          }
        } else {
          if slot >= ADDRESS + u32 homes.len then return "missing record local"
          let local = int (slot - ADDRESS)
          if dropping then {
            if !release_fields f s imports tree t local s.path.slots[local] s.path.slots[local + input.LOCALS] then return "owner release capacity"
            retain f s imports local item.plain
          }
          home = if held then int slot else int homes[local]
        }
      }
      if held then return nested f s imports tree t item inferred targets stack depth step home
      let why = construct f s imports tree t item targets n (if n.kind == parse.Multi then 0 else u32 source) home
      if why.len != 0 then return why
      if !ready && !empty && !replacing && owns_fields t item then s.owner[s.count - 1] = item.plain
    }
    if ready then {
      s.owner[s.count - 1] = 0
      let plain = t.items[int item.plain]
      var end = plain.count
      if enum_tag tree item != 0 then {
        let _, skip = variant tree n
        end = skip + boot.count tree n.a
      }
      let _, offset, _ = field_layout imports tree t item end
      let part = t.items[int imports.fields[int (plain.first + end - 1)]]
      let addr = aggregate.address f s s.stack[s.count - 1] offset
      putwide s data length
      if !holder.copy_tail f s imports.unpack imports.stackcopy addr (stride_of t part) then return "tail copy capacity"
    } else if !empty then {
      let copy_view = tail.kind == parse.Prefix && tree.input.tokens[int tail.token].kind == lex.Copy && representation t inferred[int tail.a] == input.STR
      if !copy_view && tail.kind != parse.Block && tail.kind != parse.Name && !returned_sequence tree t inferred (u32 source) then return "unsupported tail source"
      depth = instance.save stack (copy depth) Step { step.node, resume + source }
      if tail.kind == parse.Block then depth = instance.save stack (copy depth) Step { 0, -3 - int inferred[source] }
      depth = instance.save stack (copy depth) Step { (if copy_view then tail.a else u32 source), 0 }
    }
  }
  ""
}

fn store_field f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int, step Step, place parse.Node, fields ref buffer u32 -> str = {
  let n = tree.nodes[int step.node]
  let phase = step.phase
  if phase == 0 then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    depth = instance.save stack (copy depth) Step { place.a, 0 }
    let target = instance.outer t inferred[int n.a]
    if stack_record t target && tree.nodes[int n.b].kind == parse.Construct then {
      return schedule_fields s imports tree t inferred targets stack depth fields target tree.nodes[int n.b] 0
    }
    if instance.stack_sequence target.kind then {
      let rhs = tree.nodes[int n.b]
      let port = receive tree rhs
      if port != 0 && array_message t (instance.outer t inferred[int port]) && (instance.outer t target.a).kind == types.Byte then {
        depth = instance.save stack (copy depth) Step { port, 0 }
      } else if target.kind == types.Buffer && rhs.kind == parse.Call && tree.refs[int tree.nodes[int rhs.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int rhs.a]) "buffer" then {
        return ""
      } else if rhs.kind == parse.Name && !owned_array t target && (instance.outer t inferred[int n.b]).plain == target.plain then {
        depth = instance.save stack (copy depth) Step { n.b, 0 }
      } else {
        if rhs.kind != parse.Prefix || tree.input.tokens[int rhs.token].kind != lex.Copy || representation t inferred[int rhs.a] != input.STR then return "unsupported tail assignment"
        depth = instance.save stack (copy depth) Step { rhs.a, 0 }
      }
    } else {
      mark_owner s t (copy depth) inferred[int n.a]
      depth = schedule_field tree t inferred stack (copy depth) n.b inferred[int n.a]
    }
  } else {
    let item = instance.through t inferred[int place.a]
    let bytes, offset, _ = field_layout imports tree t item targets[int n.a]
    if bytes == 0 || targets[int n.a] == 0 then return "unsupported field assignment"
    let part = instance.outer t inferred[int n.a]
    if optional_handle t part && !move_field f s tree n.b then return "expected option owner"
    let addr = aggregate.address f s (take s) offset
    let field = t.items[int imports.fields[int (t.items[int item.plain].first + targets[int n.a] - 1)]]
    if relative_link t field then {
      if !aggregate.link f s addr { op = input.LINK_STORE } then return "link store capacity"
      return ""
    }
    if optional_record t part || owns_fields t part && !stack_record t part then {
      let extent = inline_size imports tree t part
      if extent == 0 then return "owner field size"
      let old = aggregate.slot f s extent
      if !aggregate.transfer_bytes f s old addr extent imports.clear imports.move || !release_value f s imports tree t part old then return "record field release capacity"
      if !aggregate.transfer_bytes f s addr (take s) extent imports.clear imports.move then return "record field capacity"
      return ""
    }
    if optional_handle t part || part.kind == types.Optional && (instance.outer t part.a).kind == types.Task then {
      if !release_previous f s imports t part addr then return "field handle release capacity"
      if !aggregate.transfer_bytes f s addr (take s) 16 imports.clear imports.move then return "field handle store capacity"
      return ""
    }
    if endpoint part || cap_handle part then {
      if !release_value f s imports tree t part addr then return "handle release capacity"
      aggregate.store_value f s addr (take s)
      return ""
    }
    if owns_fields t part && !release_value f s imports tree t part addr then return "field release capacity"
    if owned_array t part then return "unsupported handle assignment"
    if instance.stack_sequence part.kind then {
      if receive tree tree.nodes[int n.b] != 0 then {
        put s addr
        if !tasks.receive_bytes f s imports.builtin[input.RECV_BYTES] imports.stack 0 0 then return "receive capacity"
        let _ = take s
      } else if tree.nodes[int n.b].kind == parse.Call then {
        if handle_buffer t part && !release_value f s imports tree t part addr then return "buffer release capacity"
        put s addr
        put s (aggregate.literal f s 1)
        if !invoke f s (if split_buffer t part then imports.reset else imports.trim) 2 input.UNIT then return "tail reset capacity"
      } else if tree.nodes[int n.b].kind == parse.Name then {
        let ty = int imports.descriptors[int part.plain]
        if ty < layout.FIRST || !holder.assign_with f s imports.desc imports.assign ty addr (take s) then return "array field capacity"
      } else if !holder.copy_tail f s imports.unpack imports.stackcopy addr (stride_of t part) then return "tail assignment capacity"
    } else if part.kind == types.Slice then {
      let value = take s
      if !holder.keep_slice f s imports.keep addr value s.extra[s.count] (stride_of t part) then return "slice field capacity"
    } else if stack_record t part then {
      if tree.nodes[int n.b].kind == parse.Construct then {
        if t.layouts[int part.plain].shape != placement.HELD then return "unsupported nested assignment"
        put s addr
        return nested f s imports tree t part inferred targets stack depth Step { n.b, 1 } (int ADDRESS)
      }
      let ty = int imports.descriptors[int part.plain]
      if ty < layout.FIRST || !holder.assign_with f s imports.desc imports.assign ty addr (take s) then return "record assignment capacity"
    } else if inline_value t part then {
      let length = inline_size imports tree t part
      if length == 0 || !aggregate.transfer_bytes f s addr (take s) length imports.clear imports.move then return "nested field capacity"
    } else {
      aggregate.store_value f s addr (take s)
      if (storage_type t part.plain).kind == types.View then {
        if s.extra[s.count] == 0 then return "missing view length"
        aggregate.store_value f s (aggregate.address f s addr 8) s.extra[s.count]
      }
    }
  }
  ""
}

-- An expanded call borrows an array passed to a view parameter.
-- Keep the original storage and its length through the synthetic let.
fn binding_type t ref types.Table, inferred slice u32, n parse.Node -> u32 = {
  if n.kind == parse.Let && n.c == n.a then {
    let formal = instance.outer t inferred[int n.a]
    if formal.kind == types.View || formal.kind == types.Slice then return inferred[int n.a]
  }
  inferred[int n.b]
}

-- A queue deeper than the Bedrock limit stays local even
-- when a message can carry grants to other cells.
-- A channel that carries a task, or an end of a channel that does, always
-- has its queue in the cell. Bedrock could not carry the task.
fn lower_binding f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, writes slice u32, stack ref buffer Step, depth ref int, step Step, count ref int, homes view byte, lastset ref arr input.BINDINGS int -> str = {
  let limit = homes.len - 1
  let n = types.operand tree step.node
  let phase = step.phase
  var locals = copy count
  let init = tree.nodes[int n.b]
  let port = instance.split_port tree init
  let binding = binding_type t inferred n
  let item = instance.outer t binding
  if nested_owner t item then return "unsupported nested option"
  let channel = init.kind == parse.Call && tree.refs[int tree.nodes[int init.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int init.a]) "channel"
  if port != 0 || channel then {
    var op = input.SPLIT_MAILBOX
    var width = 0
    if channel then {
      let plain = t.items[int item.plain]
      if plain.kind != types.Tuple || plain.count != 2 then return "expected channel pair"
      let tx = instance.outer t imports.fields[int plain.first]
      if tx.kind != types.Send then return "expected sender"
      let capacity = tree.refs[tree.input.tokens.len + int tree.nodes[int init.a].token]
      let size = if capacity == 0 then 0 else int (compiler.fold.count t tree capacity 0)
      if imports.channels.len == 0 then return "missing channel placement"
      let payload = instance.outer t tx.a
      let shared = !instance.contains t tree tx.a instance.Tasks && (imports.channels[int n.b] == 0 || message_role payload == 3)
      if size > 16 && memory_handle payload then {
        if size > 8192 then return "channel capacity"
        op = input.CHANNEL_PAIR
      } else if sized_message t payload then {
        if imports.channels[int n.b] == 0 || size > 64 then return "invalid sized channel"
        op = input.SIZED_CHANNEL
      } else if size <= 16 && shared && !((payload.kind == types.Named || payload.kind == types.Fixed) && t.layouts[int payload.plain].size > 4000) then {
        op = input.WIRE_CHANNEL
      } else if array_message t tx then op = input.ARRAY_CHANNEL else if payload.kind == types.Named && t.layouts[int payload.plain].shape == placement.HELD && !owns_fields t payload then {
        op = input.PACKED_CHANNEL
      } else if payload.kind == types.Int || message_role payload != 0 then op = input.CHANNEL_PAIR else if owns_fields t payload then {
        let row = t.layouts[int payload.plain]
        var slots = arr input.MESSAGE_FIELDS int
        var checked = false
        if row.shape != placement.FIXED || row.size > 65536 - 8 || attachments imports tree t payload.plain slots false checked == 0 then return "unsupported private message"
        width = int row.size
        op = input.FIXED_CHANNEL
      } else {
        let bytes, _ = payload_layout t payload
        width = if optional_message t payload && message_role (instance.outer t payload.a) != 3 then 16 else bytes
        if width == 0 || width > 65536 - 8 then return "unsupported channel pair"
        op = input.FIXED_CHANNEL
      }
      put s (aggregate.literal f s size)
    } else {
      if lex.same (types.spelling tree tree.nodes[int init.a]) "packets" then {
        let pair = t.items[int item.plain]
        if pair.kind != types.Tuple || pair.count != 2 then return "expected mailbox pair"
        let reader = instance.outer t imports.fields[int pair.first + 1]
        if reader.kind != types.Receive || !mailbox_packet tree t imports.fields (instance.outer t reader.a) then return "unsupported mailbox packet"
      }
      if phase == 0 then {
        depth = instance.save stack (copy depth) Step { step.node, 1 }
        depth = instance.save stack (copy depth) Step { port, 0 }
        return ""
      }
    }
    let why = pair_binding f s imports tree op width n.a locals limit
    if why.len != 0 then return why
    count = locals + 2
    lastset[locals + 1] = 0
    lastset[locals + 2] = 0
    return ""
  }
  if n.flags == lending.LENT && instance.stack_sequence item.kind then {
    if phase == 0 then {
      depth = instance.save stack (copy depth) Step { step.node, 1 }
      depth = instance.save stack (copy depth) Step { n.b, 0 }
      return ""
    }
    if locals == limit then return "local capacity"
    locals = locals + 1
    homes[locals] = 0
    lastset[locals] = 0
    s.path.slots[locals] = take s
    if handle_buffer t item then {
      if init.kind == parse.Name && !take_owner f s tree init then return "expected local buffer"
      retain f s imports locals item.plain
    }
  } else if stack_record t item && item.kind == types.Fixed && init.kind == parse.Call && tree.refs[int tree.nodes[int init.a].token] == 0 then {
    let home = int targets[int step.node]
    if locals == limit || !place_record f s imports item home 0 then return "array placement capacity"
    locals = locals + 1
    homes[locals] = byte home
    lastset[locals] = 0
    s.path.slots[locals] = take s
  } else if stack_record t item then {
    let reader = receive tree init
    if phase == 0 then {
      depth = instance.save stack (copy depth) Step { step.node, 1 }
      depth = instance.save stack (copy depth) Step { (if reader == 0 then n.b else reader), 0 }
      return ""
    }
    if locals == limit || tree.nodes[int n.a].next != 0 || int item.plain >= imports.descriptors.len then return "record binding capacity"
    let kind = tree.nodes[int n.b].kind
    if reader != 0 then {
      let home = int targets[int step.node]
      let why = if sized_message t item then receive_sized f s imports tree t item home 0 else receive_packed f s pool imports tree t item input.RECV_PACKED home false
      if why.len != 0 then return why
    } else if n.flags != lending.LENT && !makes_record tree init && receive_port tree init == 0 && writes[int step.node] == 0 then {
      if !place_record f s imports item (int targets[int step.node]) (take s) then return "record copy capacity"
    }
    locals = locals + 1
    homes[locals] = if n.flags == lending.LENT then byte 0 else byte targets[int step.node]
    lastset[locals] = 0
    s.path.slots[locals] = take s
    if owns_fields t item || optional_record t item then {
      lastset[locals] = 0 - int (writes[int n.a] & ADDRESS - 1)
      if kind == parse.Name && !take_owner f s tree init then return "expected local record"
      retain f s imports locals item.plain
    }
  } else if instance.stack_sequence item.kind then {
    if phase == 0 then {
      let operand, error = sequence_operand tree t inferred targets n.b item.kind
      if error.len != 0 then return error
      if operand != 0 then {
        depth = instance.save stack (copy depth) Step { step.node, 1 }
        depth = instance.save stack (copy depth) Step { operand, 0 }
        return ""
      }
    }
    if locals == limit then return "local capacity"
    if handle_buffer t item && init.kind == parse.Name && !take_owner f s tree init then return "expected local buffer"
    let why = place_sequence f s pool imports tree t inferred n item (imports.base + int targets[int step.node]) locals 0
    if why.len != 0 then return why
    locals = locals + 1
    homes[locals] = byte targets[int step.node]
    lastset[locals] = int (writes[int n.a] & ADDRESS - 1)
    s.path.slots[locals] = take s
    if handle_buffer t item then retain f s imports locals item.plain
  } else if phase == 0 then {
    if handle_buffer t item && (init.kind != parse.Call || tree.refs[int tree.nodes[int init.a].token] != 0 || !lex.same (types.spelling tree tree.nodes[int init.a]) "buffer") then return "expected handle buffer initializer"
    if if inline_value t item then !optional_handle t item && inline_size imports tree t item == 0 else representation t binding <= input.UNIT && !supported_ref imports tree t item && !sequence_ref t item && !nullable t item then return "unsupported local"
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    if n.c == n.a && (item.kind == types.View || item.kind == types.Slice) then {
      depth = schedule_field tree t inferred stack (copy depth) n.b inferred[int n.a]
    } else depth = instance.save stack (copy depth) Step { n.b, 0 }
  } else {
    if optional_handle t item && writes[int (raw_operand tree n.b)] == BORROW_HANDLE && !move_field f s tree n.b then return "expected option owner"
    if n.c == n.a && inline_value t item && item.kind != types.Tuple then {
      let size = inline_size imports tree t item
      if size == 0 then return "unsupported callback argument"
      let snapshot = aggregate.slot f s size
      if !aggregate.transfer_bytes f s snapshot (take s) size imports.clear imports.move then return "callback argument capacity"
      put s snapshot
    }
    if tree.nodes[int n.a].next == 0 && int item.plain < t.layouts.len && t.layouts[int item.plain].parts != 0 then {
      let start = int targets[int step.node]
      let desc = int imports.descriptors[int item.plain]
      if start == 0 || desc < layout.FIRST || !aggregate.copy_parts f s imports.table imports.tuple_part imports.clear imports.move (imports.base + start - 1) desc 0xffffffffffffffff 0 then return "tuple copy capacity"
    }
    let why = bind_value f s imports tree t item n.a locals limit lastset writes targets homes
    if why.len != 0 then return why
    locals = locals + int (boot.count tree n.a)
  }
  count = locals
  ""
}

-- A data stack goes back when the value on it is dead. marks holds the
-- places that were filled where a statement, a block or a condition began,
-- at the index of the step that ends it. SETTLED releases none.
const SETTLED u64 = 0xffffffffffffffff

fn note_filled marks ref buffer u64, index int, filled u64 = {
  while marks.len <= index { push marks SETTLED }
  marks[index] = filled
}

fn filled_before marks ref buffer u64, index int -> u64 = {
  if index >= marks.len then return SETTLED
  let filled = marks[index]
  marks[index] = SETTLED
  filled
}

-- The adjacent places from start, which counts from one.
fn place_run start int, count int -> u64 = (if count == input.STACKS then SETTLED else (u64 1 << u64 count) - 1) << u64 (start - 1)

-- An expanded call binds its arguments. One that borrows can lie on a
-- temporary, which then lasts through the statement of the call, whose
-- result can still read it.
fn lends_argument t ref types.Table, tree ref types.Source, inferred slice u32, n parse.Node -> bool = {
  if n.kind != parse.Let || n.c != n.a then return false
  n.flags == lending.LENT || instance.contains t tree (binding_type t inferred n) instance.StackResult
}

-- The places of a let. They outlive its statement. A lent one
-- names whatever its argument lies on.
fn let_places t ref types.Table, tree ref types.Source, fields slice u32, inferred slice u32, targets slice u32, id u32 -> u64 = {
  let n = types.operand tree id
  if n.kind != parse.Let then return 0
  if n.flags == lending.LENT || lends_argument t tree inferred n then return SETTLED
  let item = instance.outer t (binding_type t inferred n)
  let parts = if int item.plain < t.layouts.len then int t.layouts[int item.plain].parts else 0
  if tree.nodes[int n.a].next == 0 then {
    if parts != 0 then return place_run (int targets[int id]) parts
    return if instance.stack_sequence item.kind || stack_record t item then place_run (int targets[int id]) 1 else 0
  }
  if parts == 0 then return 0
  var places = u64 0
  var binding = n.a
  for i in 0..int t.items[int item.plain].count {
    let part = instance.outer t fields[int t.items[int item.plain].first + i]
    let row = t.layouts[int part.plain]
    let count = if row.shape >= placement.SIZED then 1 else int row.parts
    if count != 0 then places = places | place_run (int targets[int binding]) count
    binding = tree.nodes[int binding].next
  }
  places
}

-- The pending tuple supplies the declared field types to inline_result.
-- A later send expression may change the optional deadline.
-- The final expression of a unit callback may itself return a value.
-- Borrow the current reader after entering the loop. A
-- preceding iteration may have replaced a record field.
-- The return gives back those of the outermost block.
fn lower f ref Func, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, decl parse.Node, entry int, ready int, signature u32, targets slice u32, writes view u32 -> str = {
  f = Func { entry = entry, result = (if entry == 1 then INT else input.UNIT), move = imports.move }
  if entry == 0 then {
    let word = fault_name tree decl
    if !fits pool word.len then return "literal pool capacity"
    extend pool word.len
    f.name = pool.n
    f.length = word.len
    std.blit pool.bytes[pool.n..pool.n + word.len] word
    pool.n = pool.n + word.len
  }
  push f.values Value { }
  var s = Builder { site = 1 }
  let first = reserve f s 0 0
  enter f s first
  var size = 0
  var boot_arg = 0
  var peer = 0
  var message = 0
  var result_addr = 0
  var result_size = 0
  var locals = 0
  var limit = input.LOCALS
  var borrowed = 0
  if entry != 0 then {
    locals = 2
    size = runtime_args f s entry
  } else if ready != 0 then {
    boot_arg = emit f s { op = ARG, ty = PTR, imm = 0 }
  } else {
    let issue = function_result f imports tree t signature result_size
    if issue.len != 0 then return issue
    if decl.flags == 2 then borrowed = emit f s { op = ARG, ty = PTR, imm = 0 } else {
      let error = parameters f s imports tree t signature locals result_size result_addr
      if error.len != 0 then return error
    }
  }
  s.path.slots[0] = emit f s { op = INIT, ty = MEM }
  s.globals = input.STACKS
  if entry == 0 && imports.homes != 0 then aggregate.places f s imports.homes
  if borrowed != 0 then {
    var param = t.items[int signature].a
    while param != 0 {
      if locals == input.PARAMETERS then return "scrub parameter capacity"
      let ty = t.items[int param]
      let offset = locals * 16
      locals = locals + 1
      s.path.slots[locals] = aggregate.read f s (aggregate.address f s borrowed offset) PTR
      if (instance.outer t ty.a).kind != types.Ref then s.path.slots[locals + input.LOCALS] = aggregate.read f s (aggregate.address f s borrowed (offset + 8)) INT
      param = ty.b
    }
  }
  var captures = arr SLOTS bool
  var homes = arr input.BINDINGS byte
  if ready == 0 && entry == 0 then {
    let issue = copy_parameters f s imports tree t signature homes[0..homes.len]
    if issue.len != 0 then return issue
  }
  var lastset = arr input.BINDINGS int
  var stack = buffer Step
  var marks = buffer u64
  var choices = buffer Choice
  var fields = buffer u32
  var open = 0
  let output_type = if entry != 0 || ready != 0 || f.result == input.UNIT then u32 0 else instance.result t signature
  let output = int (instance.outer t output_type).plain
  imports.parts = output_type != 0 && output < t.layouts.len && t.layouts[output].parts != 0
  var depth = if decl.c == 0 then 0 else if output_type == 0 then schedule stack 0 decl.c 0 (f.result == input.UNIT) else schedule_value t inferred stack 0 decl.c output_type
  var first_initializer = f.nb
  var first_value = f.nv + 1
  if ready != 0 then {
    let startup = memory.startup f s imports.builtin
    if startup.len != 0 then return startup
    if imports.assets != 0 then {
      put s boot_arg
      put s (emit f s { op = DATA, ty = PTR, imm = 0 })
      put s (aggregate.literal f s imports.assets)
      if !invoke f s imports.builtin[input.REGISTER_BLOBS] 3 input.UNIT then return "asset registration"
    }
    if imports.start != 0 && !children f s imports tree boot_arg then return "child dispatch capacity"
    if imports.rootread != 0 then {
      put s boot_arg
      if !invoke f s imports.is_root 1 BOOL || !read_roots f s imports tree boot_arg imports.reads then return "root read capacity"
    }
    if imports.grants != 0 then {
      message = message_argument f s imports boot_arg
      if message == 0 then return "program value capacity"
    }
    if imports.argument != 0 then {
      put s boot_arg
      put s (aggregate.literal f s imports.direction)
      if !invoke f s imports.argument 2 input.CAP then return "program argument capacity"
      peer = take s
    }
    let issue = prepare_globals f s imports tree t inferred targets stack depth
    if issue.len != 0 then return issue
  }
  let arrived = s.filled
  while depth > 0 {
    depth = depth - 1
    let step = stack[depth]
    if s.marked != 0 && s.marks[s.marked - 1].depth > depth then {
      s.marked = s.marked - 1
      if s.path.current != 0 then s.owner[s.count - 1] = s.marks[s.marked].ty
    }
    let before = filled_before marks depth
    if step.node == 0 then {
      if step.phase <= -2 then {
        if s.path.current == 0 then continue
        let why = finish_argument f s imports t step.phase
        if why.len != 0 then return why
        continue
      }
      if step.phase == -1 then {
        if s.path.current == 0 then continue
        put s boot_arg
        if message != 0 then {
          locals = 1
          let param = t.items[int t.items[int signature].a]
          let ty = scalar (instance.outer t param.a).kind
          s.path.slots[1] = if input.scalar ty then aggregate.read f s message ty else message
          if imports.message_size == 0 || imports.message_type != 0 then homes[1] = 1
          if imports.owner != 0 then {
            if t.items[int imports.owner].kind == types.Program then s.path.slots[1] = aggregate.read f s message input.CAP else if imports.main == 0 then retain f s imports 1 imports.owner
          }
        }
        put s (aggregate.literal f s imports.direction)
        if !invoke f s ready 2 input.UNIT then return "entry call capacity"
        if peer != 0 then {
          locals = 1
          s.path.slots[1] = peer
        }
        if imports.main != 0 then {
          if locals != 0 then put s s.path.slots[1]
          if !invoke f s imports.main locals input.UNIT then return "entry body capacity"
          locals = 0
        }
        continue
      }
      let keep = step.phase % input.BINDINGS
      let save = capture_size t (u32 (step.phase / input.BINDINGS))
      if !release f s imports tree t s.count locals keep save captures then return "drop capacity"
      let result = u32 (step.phase / input.BINDINGS)
      let settled = depth < 2 || result == 0 || scalar (instance.outer t result).kind < 0
      if !settled && !aggregate.idle f s imports.idle (s.filled & (s.filled ^ before)) then return "stack release"
      while locals > keep {
        s.path.slots[locals] = 0
        s.path.slots[locals + input.LOCALS] = 0
        locals = locals - 1
      }
      continue
    }
    if int step.node < imports.statements.len && imports.statements[int step.node] != 0 then s.site = int imports.statements[int step.node]
    let n = types.operand tree step.node
    let phase = step.phase
    let token = tree.input.tokens[int n.token]
    let ty = expression_type imports tree t n inferred[int step.node]
    if phase == tree.nodes.len + 1 && n.kind == parse.Block then continue
    if entry == 0 && writes[int step.node] & SETTLED_VALUE != 0 then {
      if phase == 0 then depth = instance.save stack depth Step { step.node, tree.nodes.len + 2 } else if phase == tree.nodes.len + 2 then {
        if s.path.current == 0 then continue
        let why = settle_value f s imports tree t (instance.outer t inferred[int step.node]) writes[int step.node]
        if why.len != 0 then return why
        continue
      }
    }
    if phase == tree.nodes.len && n.kind == parse.Block then {
      if s.top == 0 then return "missing inline scope"
      s.top = s.top - 1
      let frame = ref s.frames[s.top]
      if !frame.inlined || frame.index != int step.node then return "invalid inline scope"
      join_form f s t (instance.outer t inferred[int step.node]) writes[int step.node]
      inlinepath f s frame
      s.filled = s.filled | frame.filled
      if s.path.current != 0 && frame.ty != input.UNIT then putwide s frame.result frame.second
      continue
    }
    if phase < 0 then {
      if s.path.current == 0 then s.count = -1 - phase else {
        if ty == input.CAP && writes[int step.node] & ADDRESS == 0 || entry == 0 && owns_fields t (instance.outer t inferred[int step.node]) then return "discarded owner"
        if ty != input.UNIT then { let _ = take s }
        if s.failed != 0 || s.count != -1 - phase then return "invalid runtime statement result"
      }
      let kept = before | let_places t tree imports.fields inferred targets step.node
      if entry == 0 && !aggregate.idle f s imports.idle (s.filled & (s.filled ^ kept)) then return "stack release"
      continue
    }
    if entry == 0 && s.path.current == 0 && n.kind != parse.Global && (phase < 2 || n.kind == parse.Block || n.kind == parse.Construct) then continue
    if entry != 0 && s.path.current == 0 && n.kind != parse.Block && n.kind != parse.Return && phase < 2 then return "unreachable runtime expression"
    match n.kind {
      parse.Block => {
        let child = if phase == 0 then n.b else tree.nodes[phase].next
        if child != 0 then {
          if s.path.current == 0 then return "unreachable runtime statement"
          if phase == 0 && entry == 0 then {
            if n.c == step.node && imports.statements.len != 0 then depth = instance.save stack depth Step { step.node, tree.nodes.len + 1 }
            if n.d == step.node && imports.statements.len != 0 then {
              s.top = instance.save s.frames s.top Frame { inlined = true, index = int step.node, exit = locals, saved = s.path, depth = s.count, ty = ty }
              depth = instance.save stack depth Step { step.node, tree.nodes.len }
            }
            note_filled marks depth s.filled
            depth = instance.save stack depth (restore locals inferred[int step.node])
          }
          if entry == 0 && step.node == decl.c && phase != 0 then s.site = s.site + 1
          let discarded = entry == 0 && ty == INT && depth > 1 && stack[depth - 2].node == step.node && stack[depth - 2].phase < 0
          var last = child
          var pushed = false
          if entry == 0 && tree.nodes[int child].kind == parse.Call then {
            let end, why = batch f s pool tree imports child (ty == INT && !discarded) (step.node == decl.c)
            if why.len != 0 then return why
            if end != 0 then {
              last = end
              pushed = true
            }
          }
          let more = tree.nodes[int last].next != 0
          if more then depth = instance.save stack depth Step { step.node, int last } else if discarded then {
            if s.count != -1 - stack[depth - 2].phase then return "invalid block result"
            stack[depth - 2] = stack[depth - 1]
            depth = depth - 1
            note_filled marks (depth - 1) (filled_before marks depth)
          }
          let ignored = more || discarded || n.c == step.node && imports.statements.len != 0 && ty == input.UNIT
          if !pushed then {
            if ignored then note_filled marks depth s.filled
            depth = if ignored || inferred[int child] == inferred[int step.node] then schedule stack depth child s.count ignored else schedule_tail tree t inferred stack depth child inferred[int step.node]
          }
        }
      }
      parse.Global => {
        if s.path.current != 0 then {
          let issue = initialize_global f s pool imports tree t inferred step n locals
          if issue.len != 0 then return issue
          if !aggregate.idle f s imports.idle (s.filled & (s.filled ^ arrived)) then return "stack release"
        }
        let name = int imports.offsets[phase - 1].name
        let length = (fault_name tree n).len
        for block in first_initializer..f.nb + 1 {
          if f.reasons[block] != 0 then f.origins[block] = name * 256 + length
        }
        claims f first_value (name * 256 + length)
        first_initializer = f.nb + 1
        first_value = f.nv + 1
      }
      parse.String => {
        if entry != 0 then return "unsupported runtime expression"
        let why = text f s pool tree step.node false
        if why.len != 0 then return why
      }
      parse.Prefix | parse.Await => {
        if entry != 0 then return "unsupported application prefix"
        let why = lower_prefix f s imports pool tree t inferred targets stack depth step n ty writes
        if why.len != 0 then return why
      }
      parse.Name => {
        let why = read_name f s imports pool tree t step.node inferred[int step.node] locals stack[0..depth] targets writes
        if why.len != 0 then return why
      }
      parse.Integer | parse.Decimal | parse.Unary => {
        let why = number f s t tree stack depth step n ty
        if why.len != 0 then return why
      }
      parse.Call => {
        if entry != 0 then return "unsupported runtime expression"
        let why = lower_call f s imports pool tree t inferred targets stack depth step locals writes output_type
        if why.len != 0 then return why
      }
      parse.Panic => {
        if entry != 0 then return "unsupported runtime expression"
        if phase == 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          depth = schedule_value t inferred stack depth n.a 0
        } else {
          if !holder.unpack_with f s imports.unpack (s.count - 1) then return "panic slice capacity"
          if !invoke f s imports.builtin[input.OUT] 1 input.UNIT then return "call capacity"
          finish f s TRAP 0 0 0
          s.path.current = 0
        }
      }
      parse.Boolean => put s (emit f s { op = CONST, ty = BOOL, imm = (if token.kind == lex.True then 1 else 0) })
      parse.Construct | parse.Multi => {
        if entry != 0 then return "unsupported runtime expression"
        let why = lower_constructor f s imports tree t inferred targets writes stack depth step fields output_type homes[0..homes.len]
        if why.len != 0 then return why
      }
      parse.Field => {
        if phase == 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else if entry == 0 && targets[int step.node] != instance.LENGTH then {
          let why = read_field f s imports tree t inferred targets stack[0..depth] step.node ty writes
          if why.len != 0 then return why
        } else {
          if !lex.same (types.spelling tree n) "len" then return "unsupported runtime field"
          let seq = instance.through t inferred[int n.a]
          if entry == 0 && seq.kind == types.Slice && !holder.unpack_with f s imports.unpack (s.count - 1) then return "slice length capacity"
          let _ = take s
          if entry == 0 && seq.kind == types.Fixed && (instance.outer t inferred[int n.a]).kind == types.Ref then {
            put s (aggregate.literal f s (int seq.b))
          } else put s (if entry == 0 then s.extra[s.count] else size)
        }
      }
      parse.Let => {
        if entry != 0 then return "unsupported runtime expression"
        let why = lower_binding f s pool imports tree t inferred targets writes stack depth step locals homes[0..limit + 1] lastset
        if why.len != 0 then return why
      }
      parse.Index | parse.Assign => {
        let storing = n.kind == parse.Assign
        let place = if storing then types.operand tree n.a else n
        if entry == 0 && storing && place.kind == parse.Name then {
          let why = assign_name f s pool imports tree t inferred targets writes stack depth step locals homes[0..homes.len]
          if why.len != 0 then return why
        } else if entry == 0 && storing && place.kind == parse.Field then {
          let why = store_field f s imports tree t inferred targets stack depth step place fields
          if why.len != 0 then return why
        } else {
          let why = lower_index f s imports targets tree t inferred writes stack depth step place storing entry size
          if why.len != 0 then return why
        }
      }
      parse.Case => {
        let why = select_operand f s imports tree t inferred targets writes step n
        if why.len != 0 then return why
      }
      parse.Select => {
        if entry != 0 then return "unsupported runtime select"
        let why = lower_select f s pool imports tree t inferred targets writes stack depth step choices open locals lastset[0..limit + 1]
        if why.len != 0 then return why
      }
      parse.Match => {
        let matched = instance.through t inferred[int n.a]
        let subject = if matched.kind == types.Packed then instance.outer t matched.a else matched
        let taken = takes_result tree t inferred step.node
        let tag = if taken || nullable t subject then PTR else if subject.kind == types.Optional then BOOL else enum_tag tree subject
        if phase == 0 then {
          if tag == 0 && !input.integer (representation t inferred[int n.a]) || ty < 0 && !inline_value t (instance.outer t inferred[int step.node]) then return "unsupported match type"
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.a, 0 }
          continue
        }
        if phase == 1 && tag != 0 && tag != PTR && matched.kind != types.Packed && !stack_record t subject then {
          let bytes = inline_size imports tree t subject
          if bytes == 0 then return "unsupported match subject"
          let base = aggregate.slot f s bytes
          if !aggregate.transfer_bytes f s base (take s) bytes imports.clear imports.move then return "match capacity"
          put s base
        }
        let body, why = match_arm f s tree t choices open limit lastset locals inferred[int step.node] n tag (phase == 1)
        if why.len != 0 then return why
        if body != 0 then {
          depth = instance.save stack depth Step { step.node, 2 }
          depth = instance.save stack depth (restore locals inferred[int step.node])
          let choice = choices[open - 1]
          let arm = tree.nodes[int choice.arm]
          if arm.a != 0 then {
            if subject.kind == types.Optional then {
              if owning_option t (instance.outer t inferred[int n.a]) then consume_owner f s tree tree.nodes[int n.a]
              if nested_owner t (instance.outer t subject.a) then return "unsupported nested option"
              if locals == limit then return "option binding capacity"
              locals = locals + 1
              lastset[locals] = 0
              if taken then bind_taken f s imports t subject choice.subject locals else if !bind_payload f s imports t subject choice.subject choice.length locals homes[0..homes.len] (int targets[int choice.arm]) then return "option binding capacity"
            } else {
              let issue = bind_variant f s imports tree t subject choice.subject arm locals limit lastset (int targets[int choice.arm])
              if issue.len != 0 then return issue
            }
          }
          if ty < 0 || ty == input.STR then depth = schedule_value t inferred stack depth body inferred[int step.node] else depth = schedule stack depth body s.count (ty == input.UNIT)
        } else if s.path.current != 0 && ty < 0 then {
          let joined = instance.outer t inferred[int step.node]
          if stack_record t joined && joined.kind != types.Fixed then continue
          let base = take s
          let issue = inline_result f s imports targets tree stack[0..depth] t (result_type tree t stack[0..depth] inferred step.node output_type) base true
          if issue.len != 0 then return issue
        }
      }
      parse.Binary | parse.If | parse.IfLet => {
        let logical = token.kind == lex.And || token.kind == lex.Or
        if phase == 0 then {
          if n.kind == parse.If && (instance.outer t inferred[int n.a]).kind == types.Bool then note_filled marks depth s.filled
          depth = instance.save stack depth Step { step.node, 1 }
          if n.kind == parse.Binary && !logical && enum_tag tree (instance.outer t inferred[int n.a]) == 0 then depth = instance.save stack depth Step { n.b, 0 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else if n.kind == parse.Binary && !logical then {
          let tag = enum_tag tree (instance.outer t inferred[int n.a])
          if tag != 0 then {
            put s (aggregate.read f s (take s) tag)
            if phase == 1 then {
              depth = instance.save stack depth Step { step.node, 2 }
              depth = instance.save stack depth Step { n.b, 0 }
              continue
            }
          }
          let why = binary f s token.kind ty
          if why.len != 0 then return why
        } else if phase == 1 then {
          let fixed = entry == 0 && inline_value t (instance.outer t inferred[int step.node])
          if ty < 0 && !fixed then return "unsupported runtime branch result"
          if !aggregate.idle f s imports.idle (s.filled & (s.filled ^ before)) then return "stack release"
          let condition = instance.outer t inferred[int n.a]
          let taken = takes_result tree t inferred step.node
          let subject, length = if taken then take_present f s else test_value f s imports t condition (n.kind == parse.IfLet)
          if subject < 0 then return "unsupported option"
          s.top = instance.save s.frames s.top Frame { }
          branch f s s.frames[s.top - 1] (if fixed then layout.FIRST else ty)
          depth = instance.save stack depth Step { step.node, 2 }
          if entry == 0 && !logical then depth = instance.save stack depth (restore locals inferred[int step.node])
          if n.kind == parse.IfLet then {
            if owning_option t condition then consume_owner f s tree tree.nodes[int n.a]
            if nested_owner t (instance.outer t condition.a) then return "unsupported nested option"
            if locals == limit || subject == 0 then return "option binding capacity"
            locals = locals + 1
            lastset[locals] = 0
            if taken then bind_taken f s imports t condition subject locals else if !bind_payload f s imports t condition subject length locals homes[0..homes.len] (int writes[int step.node]) then return "option binding capacity"
          }
          if token.kind == lex.Or then put s (emit f s { op = CONST, ty = BOOL, imm = 1 }) else if fixed || ty == input.STR then depth = schedule_value t inferred stack depth n.b inferred[int step.node] else depth = schedule stack depth n.b s.count (ty == input.UNIT)
        } else if phase == 2 then {
          if s.frames[s.top - 1].ty == layout.FIRST then end_arm s
          other f s s.frames[s.top - 1]
          depth = instance.save stack depth Step { step.node, 3 }
          if entry == 0 && !logical then depth = instance.save stack depth (restore locals inferred[int step.node])
          if token.kind == lex.And then put s (emit f s { op = CONST, ty = BOOL }) else {
            let arm = if logical then n.b else n.c
            if arm != 0 then {
              if ty < 0 || ty == input.STR then depth = schedule_value t inferred stack depth arm inferred[int step.node] else depth = schedule stack depth arm s.count (ty == input.UNIT)
            }
          }
        } else {
          s.top = s.top - 1
          if s.frames[s.top].ty == layout.FIRST then end_arm s
          join f s s.frames[s.top]
          if s.path.current != 0 && s.frames[s.top].ty == layout.FIRST then {
            let joined = instance.outer t inferred[int step.node]
            if stack_record t joined && joined.kind != types.Fixed then continue
            let base = take s
            let why = inline_result f s imports targets tree stack[0..depth] t (result_type tree t stack[0..depth] inferred step.node output_type) base true
            if why.len != 0 then return why
          }
        }
      }
      parse.Break | parse.Continue => {
        if entry != 0 then return "unsupported runtime expression"
        for i in 0..s.top {
          let frame = ref s.frames[s.top - 1 - i]
          if frame.header == 0 then continue
          var keep = locals
          while keep > 0 && frame.saved.slots[keep] == 0 { keep = keep - 1 }
          if !retire_offers f s imports tree t inferred stack[0..depth] writes true then return "offer cleanup capacity"
          if !release f s imports tree t frame.depth locals keep 0 captures then return "drop capacity"
          let filled = s.filled
          if !aggregate.idle f s imports.idle (filled & (filled ^ frame.filled)) then return "stack release"
          s.filled = filled
          break
        }
        if !escape f s (if n.kind == parse.Break then input.BREAK else input.CONTINUE) then return "missing loop"
      }
      parse.Loop | parse.While => {
        if entry != 0 then return "unsupported runtime expression"
        if phase == 0 then {
          s.top = instance.save s.frames s.top Frame { }
          loophead f s s.frames[s.top - 1] 0 lastset (int writes[int step.node])
          depth = instance.save stack depth Step { step.node, 3 }
          note_filled marks depth s.filled
          depth = instance.save stack depth Step { step.node, 2 }
          if n.kind == parse.Loop then put s (emit f s { op = CONST, ty = BOOL, imm = 1 }) else depth = instance.save stack depth Step { n.a, 0 }
        } else if phase == 2 then {
          if !aggregate.idle f s imports.idle (s.filled & (s.filled ^ before)) then return "stack release"
          if s.path.current != 0 then {
            let cond = take s
            looptest f s s.frames[s.top - 1] cond
          }
          depth = loop_body f s tree imports (if n.kind == parse.Loop then n.a else n.b) stack depth
          if depth < 0 then return "call capacity"
        } else {
          s.top = s.top - 1
          endfor f s s.frames[s.top]
          if phase == 4 && s.path.current != 0 && !invoke f s imports.builtin[input.FLUSH] 0 input.UNIT then return "call capacity"
        }
      }
      parse.For => {
        let range = types.operand tree n.a
        if phase == 5 then {
          s.top = s.top - 1
          endfor f s s.frames[s.top]
          continue
        }
        if entry == 0 && (instance.outer t inferred[int n.a]).kind == types.Receive then {
          if locals == limit then return "local capacity"
          if phase == 0 then {
            if range.kind != parse.Name && range.kind != parse.Field then return "expected channel binding"
            s.top = instance.save s.frames s.top Frame { }
            loophead f s s.frames[s.top - 1] 0 lastset (int writes[int step.node])
            depth = instance.save stack depth Step { step.node, 1 }
            depth = instance.save stack depth Step { n.a, 0 }
            continue
          }
          let why = receive_loop f s pool imports tree t (instance.outer t inferred[int n.a]) (locals + 1) (int targets[int step.node]) lastset
          if why.len != 0 then return why
          depth = instance.save stack depth Step { step.node, 5 }
          depth = instance.save stack depth (restore locals 0)
          locals = locals + 1
          depth = schedule stack depth n.b s.count true
          continue
        }
        var global_slot = 0
        if entry == 0 && range.kind == parse.Name && (instance.outer t inferred[int n.a]).kind == types.Slice then {
          let member = compiler.fold.declaration tree range
          if member >= 0 && tree.nodes[int tree.definitions[member].node].kind == parse.Global then {
            global_slot = int imports.offsets[member].offset
          }
        }
        if phase == 0 then {
          if locals == limit then return "local capacity"
          depth = instance.save stack depth Step { step.node, 1 }
          if range.kind == parse.Range then {
            depth = instance.save stack depth Step { range.b, 0 }
            depth = instance.save stack depth Step { range.a, 0 }
          } else {
            if entry != 0 then return "unsupported runtime loop"
            let seq = instance.through t inferred[int n.a]
            if !instance.stack_sequence seq.kind && !inline_array seq.kind && representation t inferred[int n.a] != input.STR then return "expected scalar iterable"
            if global_slot == 0 then depth = instance.save stack depth Step { n.a, 0 }
          }
        } else if phase == 1 then {
          locals = locals + 1
          lastset[locals] = 0
          s.top = instance.save s.frames s.top Frame { }
          let start = if entry == 0 then int writes[int step.node] else int tree.nodes[int n.b].token
          if tree.nodes[int n.a].kind == parse.Range then {
            let hi = take s
            s.path.slots[locals] = take s
            loophead f s s.frames[s.top - 1] locals lastset start
            let cond = emit f s { op = LT, ty = BOOL, a = s.path.slots[locals], b = hi }
            looptest f s s.frames[s.top - 1] cond
          } else {
            let seq = instance.through t inferred[int n.a]
            let slot = tree.refs[int tree.nodes[int n.a].token]
            let local = if tree.nodes[int n.a].kind == parse.Name && slot > 0x80000000 && !((instance.outer t inferred[int n.a]).kind == types.Ref && seq.kind == types.Fixed) then int (slot - 0x80000000) else 0
            if locals == limit then return "local capacity"
            lastset[limit] = 0
            if !iterate f s imports seq (instance.outer t seq.a) (int targets[int step.node]) (representation t seq.a) (stride_of t seq) local global_slot locals limit lastset start then return "invalid iterable"
            limit = limit - 1
          }
          depth = instance.save stack depth Step { step.node, 2 }
          depth = loop_body f s tree imports n.b stack depth
          if depth < 0 then return "call capacity"
        } else {
          s.top = s.top - 1
          endfor f s s.frames[s.top]
          if phase == 4 && s.path.current != 0 && !invoke f s imports.builtin[input.FLUSH] 0 input.UNIT then return "call capacity"
          if tree.nodes[int n.a].kind != parse.Range then limit = limit + 1
          locals = locals - 1
        }
      }
      parse.Assert => {
        if entry != 0 then return "unsupported runtime expression"
        if phase == 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else {
          let base, _ = test_value f s imports t (instance.outer t inferred[int n.a]) false
          if base < 0 then return "unsupported option"
          let condition = take s
          guard f s condition true 3
        }
      }
      parse.Return => {
        if phase == 0 && n.a != 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          let want = if n.d == 0 then output_type else inferred[int n.d]
          if representation t want == input.STR && instance.stack_sequence (instance.outer t inferred[int n.a]).kind then depth = instance.save stack depth Step { 0, -3 - int inferred[int n.a] }
          depth = schedule_value t inferred stack depth n.a want
        } else if n.d != 0 && s.path.current != 0 then {
          let why = leave_inline f s imports tree t stack[0..depth] writes n.d inferred locals captures
          if why.len != 0 then return why
        } else if s.path.current != 0 then {
          if !retire_offers f s imports tree t inferred stack[0..depth] writes false then return "offer cleanup capacity"
          if !return_value f s imports tree t result_addr result_size locals (return_capture tree t n.a output_type) captures then return "return capacity"
          s.path.current = 0
        }
      }
      _ => return if entry == 0 then "unsupported application expression" else "unsupported runtime expression"
    }
    if s.failed != 0 then return "runtime SSA capacity"
    if s.top > f.depth then f.depth = s.top
    if s.count > f.operands then f.operands = s.count
  }
  if s.path.current != 0 then {
    if !return_value f s imports tree t result_addr result_size locals (return_capture tree t decl.c output_type) captures then return "return capacity"
  }
  if s.top != 0 || s.path.current != 0 && s.count != 0 || s.failed != 0 then return "invalid runtime result"
  f.peak = f.nv
  if f.storage > 0 then aggregate.copies f imports.move imports.clear (ref captures) result_addr result_size
  simplify f
  follow.sends f imports.builtin imports.clear
  verify f
}

-- Resolve the three C entry points by name. Their two parameters are
-- the only borrowed values in this leaf subset. No imports or calls.
fn runtime target input.Target, tree ref types.Source, t ref types.Table, b ref bind.Bindings, snapshot_data ref snapshot.Snapshot, dst view byte -> int, str = {
  let octet = types.intern t types.Byte 0 0
  let readable = types.intern t types.Slice octet 0
  let writable = types.intern t types.View octet 0
  let integer = types.intern t types.Int 0 0
  var inferred = buffer u32
  for _ in tree.nodes { push inferred 0 }
  var graph = buffer instance.Vertex
  var q = instance.Queue { clock = instance.clock_type t tree b snapshot_data }
  var entries = arr 3 u32
  var sites = buffer instance.Call
  var calls = buffer u32
  var pins = buffer arr 32 byte
  for entry in 1..4 {
    let name = if entry == 1 then "sys.runtime.memcmp" else if entry == 2 then "sys.runtime.memcpy" else "sys.runtime.memset"
    let sym = bind.lookup b snapshot_data tree.input name
    if sym.owner == 0 then return 0, "missing runtime function"
    let member = sym.owner - 1
    let decl = tree.nodes[int tree.definitions[int member].node]
    if decl.kind != parse.Function || decl.c == 0 || decl.flags != 0 then return 0, "expected runtime function"
    let first = if entry == 1 then readable else writable
    let second = if entry == 3 then octet else readable
    let tail = types.intern t types.List second 0
    let params = types.intern t types.List first tail
    let results = if entry == 1 then types.intern t types.List integer 0 else u32 0
    let sig = types.declared t tree decl
    if t.error.len != 0 || t.variables.len != 0 || t.items[int sig].plain != types.intern t types.Function params results then return 0, "invalid runtime signature"
    let fnc = instance.Function { member = member, signature = sig }
    instance.body q graph t tree fnc b snapshot_data sites calls pins inferred[0..inferred.len]
    if t.error.len != 0 then return 0, "invalid runtime body"
    if q.functions.len != 0 then return 0, "runtime needs a leaf"
    entries[entry - 1] = tree.definitions[int member].node
  }
  var globals = buffer instance.Body
  instance.constants q graph t tree b snapshot_data sites calls pins globals[0..0]
  if t.error.len != 0 then return 0, "invalid runtime constant"
  var page = arm64.Buffer { bytes = dst }
  if !arm64.begin page target then return 0, "invalid runtime target"
  var f = Func { }
  var pool = Pool { }
  var imports = Imports { }
  for entry in 1..4 {
    let decl = tree.nodes[int entries[entry - 1]]
    let why = lower f pool imports tree t inferred[0..inferred.len] decl entry 0 0 calls[0..0] calls[0..0]
    if why.len != 0 then return 0, why
    let err = optimize f 3
    if err.len != 0 then return 0, err
    if !arm64.emit page f true then return 0, "runtime encoding failed"
  }
  if !linker.runtime target dst[0..page.size] then return 0, "invalid standalone runtime"
  return page.size, ""
}

fn reverse items view T = {
  for j in 0..items.len / 2 {
    let tmp = items[j]
    items[j] = items[items.len - 1 - j]
    items[items.len - 1 - j] = tmp
  }
}

fn select_port t ref types.Table, ty u32 -> types.Type = {
  let item = instance.outer t ty
  if item.kind == types.Optional then instance.outer t item.a else item
}

-- Calls and explicit copies already own a temporary. Snapshot
-- other sends here before a later arm can mutate the value.
fn select_heads catalog ref Catalog, tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, stack ref buffer int, depth ref int, n parse.Node -> str = {
  let first = copy depth
  var id_case = n.a
  while id_case != 0 {
    let arm = tree.nodes[int id_case]
    if arm.a != 0 then {
      let head = select_port t inferred[int arm.a]
      if arm.d != 0 then {
        if head.kind != types.Cell then {
          if !endpoint head then return "unsupported select handle"
          let payload = instance.outer t head.a
          if array_message t head || payload.kind == types.Buffer && sized_message t payload then {
            if arm.b != 0 then {
              if !sequence_source tree t inferred targets writes arm.b then return "expected select array copy"
            }
          } else if sized_message t payload then {
            if arm.b != 0 && optional_array t payload && (instance.outer t inferred[int arm.b]).kind == types.Array then {
              if !sequence_source tree t inferred targets writes arm.b then return "expected optional byte array"
            }
          } else if owns_fields t payload || stack_record t payload || optional_message t payload then {
            let shape = t.layouts[int payload.plain].shape
            if shape > placement.SIZED then return "unsupported select record"
            if arm.b != 0 && tree.nodes[int arm.b].kind == parse.Name then push writes Write { arm.b, BORROW_HANDLE }
          } else if message_role payload == 0 then {
            let width, _ = payload_layout t payload
            if width == 0 || width > 65536 - 8 then return "unsupported select payload"
          }
          if arm.b != 0 && !input.scalar (scalar payload.kind) then {
            let _ = remember catalog t head.a
          }
        }
        if tree.nodes[int arm.a].kind != parse.Name && tree.nodes[int arm.a].kind != parse.Field && tree.nodes[int arm.a].kind != parse.Index then return "expected select handle"
        push writes Write { arm.a, BORROW_HANDLE }
      }
      let _ = remember catalog t inferred[int arm.a]
      depth = instance.save stack (copy depth) (int arm.a)
      if arm.b != 0 then {
        depth = instance.save stack (copy depth) (int arm.b)
        let arg = tree.nodes[int arm.b]
        let copied = arg.kind == parse.Prefix && tree.input.tokens[int arg.token].kind == lex.Copy
        if (stack_record t (instance.outer t head.a) || (array_message t head || (instance.outer t head.a).kind == types.Buffer) && !copied) && arg.kind != parse.Call && (arg.kind != parse.Construct || sized_message t (instance.outer t head.a)) then depth = instance.save stack (copy depth) (tree.nodes.len + int id_case)
      }
    }
    id_case = arm.next
  }
  reverse stack[first..copy depth]
  ""
}

-- All heads are evaluated before registration. Keep the values on
-- the operand stack until the last one is ready, including sends.
-- Case nodes have no write flags. Reuse those slots for the SSA
-- handles that typed receives need again inside their chosen arm.
fn register_select f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, first u32, readers view u32 -> int, str = {
  var count = 0
  var start = s.count
  var fallback = false
  var id = first
  while id != 0 {
    let arm = tree.nodes[int id]
    if arm.a == 0 then fallback = true else {
      if count == input.tasks.SELECT_LIMIT then return 0, "select capacity"
      count = count + 1
      start = start - (if arm.b == 0 then 1 else 2)
    }
    id = arm.next
  }
  if start < 0 then return 0, "select operands"
  let only = tree.nodes[int first]
  if only.next == 0 && only.a != 0 && only.d == 0 && imports.newtask == 0 && (instance.outer t inferred[int only.a]).kind != types.Optional then {
    if !invoke f s imports.builtin[input.WAIT_UNTIL] 1 input.UNIT then return 0, "deadline capacity"
    return 0, ""
  }
  put s (aggregate.literal f s count)
  put s (emit f s { op = CONST, ty = BOOL, imm = (if fallback then 1 else 0) })
  if !invoke f s imports.builtin[input.SELECT_START] 2 input.UNIT then return 0, "select capacity"
  id = first
  var index = start
  while id != 0 {
    let node = id
    let arm = tree.nodes[int id]
    id = arm.next
    if arm.a == 0 then continue
    let item = instance.outer t inferred[int arm.a]
    let head = select_port t inferred[int arm.a]
    var op = input.SELECT_RECV
    let value = s.stack[index]
    index = index + 1
    if arm.d == 0 then {
      op = input.SELECT_UNTIL
      if item.kind == types.Optional then {
        put s (aggregate.read f s value BOOL)
        put s (aggregate.read f s (aggregate.address f s value 8) INT)
      } else {
        put s (emit f s { op = CONST, ty = BOOL, imm = 1 })
        put s value
      }
    } else {
      if item.kind == types.Optional then {
        put s (aggregate.read f s value BOOL)
        s.top = instance.save s.frames s.top Frame { }
        branch f s s.frames[s.top - 1] input.CAP
        put s (aggregate.read f s (aggregate.address f s value 8) input.CAP)
        other f s s.frames[s.top - 1]
        put s (emit f s { op = CONST, ty = input.CAP })
        join f s s.frames[s.top - 1]
        s.top = s.top - 1
      } else put s value
      if arm.b != 0 then {
        op = input.SELECT_SEND
        put s s.stack[index]
        index = index + 1
      } else if head.kind == types.Cell then op = input.SELECT_CELL
      if head.kind != types.Cell && (instance.outer t head.a).kind != types.Int then {
        if arm.b != 0 then {
          let role = message_role (instance.outer t head.a)
          if role != 0 then {
            readers[int node] = 0
            put s (aggregate.literal f s role)
            if !invoke f s imports.builtin[input.SELECT_END] 3 input.UNIT then return 0, "select capacity"
            continue
          }
          readers[int node] = 0
          let why = if array_message t head then offer_array f s pool imports tree t head true else record_message f s pool imports tree t (instance.outer t head.a) input.SELECT_RECORD
          if why.len != 0 then return 0, why
          continue
        }
        readers[int node] = u32 value
        if message_role (instance.outer t head.a) != 0 then op = input.SELECT_CAP else {
          let payload = instance.outer t head.a
          let slot = if sized_message t payload || array_message t head then aggregate.home f s (imports.base + int targets[int node] - 1) else aggregate.literal f s (-1)
          put s slot
          op = input.SELECT_TYPED
        }
      }
    }
    if op == input.SELECT_TYPED then {
      if !aggregate.claim f s imports.builtin[op] 2 input.UNIT then return 0, "select capacity"
    } else if !invoke f s imports.builtin[op] (if op == input.SELECT_RECV || op == input.SELECT_CELL || op == input.SELECT_CAP then 1 else 2) input.UNIT then return 0, "select capacity"
    if op == input.SELECT_TYPED || op == input.SELECT_CAP then {
      let why = expect_message f s pool imports tree t head
      if why.len != 0 then return 0, why
    }
  }
  s.count = start
  if !invoke f s imports.builtin[input.SELECT_WAIT] 0 INT then return 0, "select capacity"
  take s, ""
}

-- The runtime returns a one-based index or zero for the default.
-- Only the chosen arm reads a completion and introduces a binding.
fn lower_select f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, readers view u32, stack ref buffer Step, depth ref int, step Step, choices ref buffer Choice, open ref int, locals ref int, lastset view int -> str = {
  let result = instance.outer t inferred[int step.node]
  let record = (result.kind == types.Named || result.kind == types.Optional && !optional_handle t result) && inline_size imports tree t result != 0
  let ty = if record || stack_record t result then layout.FIRST else if instance.stack_sequence result.kind then PTR else representation t inferred[int step.node]
  if ty < 0 || ty == input.CAP then return "unsupported select result"
  let first = tree.nodes[int step.node].a
  if step.phase == 0 then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    let mark = copy depth
    var id = first
    while id != 0 {
      let arm = tree.nodes[int id]
      if arm.a != 0 then depth = instance.save stack (copy depth) Step { arm.a, 0 }
      let optional = arm.a != 0 && (instance.outer t inferred[int arm.a]).kind == types.Optional
      if optional then depth = instance.save stack (copy depth) Step { id, 1 }
      if arm.b != 0 then {
        depth = instance.save stack (copy depth) Step { arm.b, 0 }
        let port = select_port t inferred[int arm.a]
        if array_message t port && targets[int id] != 0 then depth = instance.save stack (copy depth) Step { id, 0 }
        if optional then depth = instance.save stack (copy depth) Step { id, 2 }
        if !array_message t port && !input.scalar (scalar (instance.outer t port.a).kind) then depth = instance.save stack (copy depth) Step { id, 0 }
      }
      id = arm.next
    }
    reverse stack[mark..copy depth]
    return ""
  }
  if step.phase == 1 then {
    let pick, why = register_select f s pool imports tree t inferred targets first readers
    if why.len != 0 then return why
    open = instance.save choices (copy open) Choice { subject = pick, arm = first, mark = s.top }
  } else {
    let index = copy open - 1
    let prev = tree.nodes[int choices[index].arm]
    let result_type = instance.outer t inferred[int step.node]
    if s.path.current != 0 && optional_array t result_type && (instance.outer t inferred[int prev.c]).kind == types.Array then {
      let value = take s
      if !place_record f s imports result_type (int targets[int step.node]) 0 then return "choice option placement"
      let dst = s.stack[s.count - 1]
      aggregate.store_value f s dst (emit f s { op = CONST, ty = BOOL, imm = 1 })
      let stride = stride_of t (instance.outer t result_type.a)
      if !aggregate.replace_buffer f s imports.stackcopy (aggregate.address f s dst 8) value (aggregate.read f s value INT) stride false then return "choice option copy capacity"
    }
    if prev.next == 0 then {
      open = index
      close_arms f s choices[index]
      return ""
    }
    other f s s.frames[s.top - 1]
    choices[index].arm = prev.next
  }
  let choice = ref choices[copy open - 1]
  let arm = tree.nodes[int choice.arm]
  if arm.a != 0 then choice.pending = choice.pending + 1
  if arm.next != 0 then {
    let id = aggregate.literal f s (if arm.a == 0 then 0 else choice.pending)
    put s (emit f s { op = EQ, ty = BOOL, a = choice.subject, b = id })
    s.top = instance.save s.frames s.top Frame { }
    branch f s s.frames[s.top - 1] ty
  }
  depth = instance.save stack (copy depth) Step { step.node, 2 }
  depth = instance.save stack (copy depth) (restore (copy locals) inferred[int step.node])
  if arm.d != 0 then {
    if copy locals + 1 == lastset.len then return "local capacity"
    locals = copy locals + 1
    lastset[copy locals] = 0
    if arm.b != 0 then {
      put s (aggregate.literal f s 0)
      if !invoke f s imports.builtin[input.SELECT_SENT] 1 BOOL then return "select capacity"
      s.path.slots[copy locals] = take s
    } else {
      let reader = int readers[int choice.arm]
      readers[int choice.arm] = 0
      let head = select_port t inferred[int arm.a]
      if reader != 0 then {
        if (instance.outer t inferred[int arm.a]).kind == types.Optional then put s (aggregate.read f s (aggregate.address f s reader 8) input.CAP) else put s reader
      }
      if reader != 0 && stack_record t (instance.outer t head.a) then {
        let item = instance.outer t head.a
        let home = int targets[int choice.arm]
        let why = if sized_message t item then receive_sized f s imports tree t item home 8 else receive_packed f s pool imports tree t item input.RECV_PACKED home true
        if owns_fields t item then retain f s imports (copy locals) (types.intern t types.Optional head.a 0)
        if why.len != 0 then return why
        s.path.slots[copy locals] = take s
      } else if reader != 0 && array_message t head then {
        let home = int targets[int choice.arm]
        if home == 0 then return "missing receive destination"
        let issue = receive_array f s pool imports tree t (instance.outer t head.a) (imports.base + home) 8
        if issue.len != 0 then return issue
        s.path.slots[copy locals] = take s
      } else {
        var size = 16
        if reader != 0 then {
          let item = instance.outer t head.a
          let why = record_message f s pool imports tree t item input.RECV_RECORD
          if why.len != 0 then return why
          if message_owner t item then {
            size = 8 + int t.layouts[int item.plain].size
          } else if message_role item == 0 then {
            let width, alignment = payload_layout t item
            size = width + alignment
          }
        } else if !tasks.word_result f s imports.builtin[input.SELECT_RECEIVED] input.SELECT_RECEIVED 0 0 8 then return "select capacity"
        let dst = aggregate.slot f s size
        if !aggregate.transfer_bytes f s dst (take s) size imports.clear imports.move then return "select capacity"
        s.path.slots[copy locals] = dst
        if reader != 0 then {
          let item = instance.outer t head.a
          if message_role item != 0 || message_owner t item then retain f s imports (copy locals) (types.intern t types.Optional head.a 0)
        }
      }
    }
  }
  if ty == input.STR then depth = schedule_value t inferred stack (copy depth) arm.c inferred[int step.node] else depth = schedule stack (copy depth) arm.c s.count (ty == input.UNIT)
  ""
}

-- An offer captures the message before a later operand can mutate
-- it. The binding is independent even for a single case.
fn capture_offer f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, n parse.Node -> str = {
  let head = select_port t inferred[int n.a]
  let extent = int t.layouts[int (instance.outer t head.a).plain].size
  if (instance.outer t inferred[int n.a]).kind != types.Optional && n.b != 0 && tree.nodes[int n.b].kind != parse.Construct then {
    let held = aggregate.slot f s extent
    if !aggregate.transfer_bytes f s held (take s) extent imports.clear imports.move then return "select capacity"
    if message_owner t (instance.outer t head.a) then consume_owner f s tree tree.nodes[int n.b]
    put s held
  }
  let dst = aggregate.slot f s extent
  if !aggregate.transfer_bytes f s dst (take s) extent imports.clear imports.move then return "select capacity"
  put s dst
  ""
}

fn offer_array f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, head types.Type, selecting bool -> str = {
  let why = schema_literal f s pool tree t (instance.outer t head.a).plain false
  if why.len != 0 then return why
  let symbol = imports.builtin[if selecting then input.SELECT_ARRAY else input.SEND_ARRAY]
  if !tasks.offer_array f s symbol (stride_of t (instance.outer t head.a)) selecting then return "array offer capacity"
  ""
}

-- For a mapped object the runtime installs its value pointer at
-- this address and divides the mapping among all object roots.
fn persistent_root f ref Func, s ref Builder, imports ref Imports, g Global, left int, symbol int -> bool = {
  let base, _ = global_place f s g false
  var place = base
  if g.stack != 0 then {
    if symbol == imports.rootread then {
      if !holder.local f s imports.desc imports.place g.descriptor (int g.stack - 1) 0 then return false
      place = take s
      aggregate.store_value f s base place
    } else place = aggregate.read f s base PTR
  }
  let info = input.Global { slot = (if g.mapped then -1 else int g.stack), name = int g.name, length = int g.length, schema = int g.name + int g.length + 1, schema_len = int g.schema_len }
  aggregate.root_call f s info place (if g.mapped then imports.objects else int g.size) left symbol
}

-- A zero countdown ends the transaction. Load in declaration order
-- before initializers run, commit in the order written by the caller.
fn read_roots f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, boot int, reads u32 -> bool = {
  var frame = Frame { }
  branch f s (ref frame) input.UNIT
  var left = imports.roots
  for member in tree.program {
    let g = imports.offsets[int member]
    if g.schema_len == 0 || g.space != 0 then continue
    left = left - 1
    if !persistent_root f s imports g (if left == 0 && reads > 1 then -1 else left) imports.rootread then return false
  }
  if left != 0 then return false
  if reads > 1 then {
    for g in imports.offsets { if g.space & reads != 0 then left = left + 1 }
    if left == 0 then return false
    put s boot
    if !invoke f s imports.snapshot 1 input.UNIT then return false
    for member in tree.program {
      let g = imports.offsets[int member]
      if g.space & reads == 0 then continue
      left = left - 1
      if !persistent_root f s imports g left imports.rootread then return false
    }
    if !invoke f s imports.snapshot_end 0 input.UNIT then return false
  }
  other f s (ref frame)
  join f s (ref frame)
  left == 0
}

fn commit_roots f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, first u32 -> str = {
  var id = first
  var left = 0
  while id != 0 {
    left = left + 1
    id = tree.nodes[int id].next
  }
  id = first
  while id != 0 {
    let arg = tree.nodes[int id]
    let member = compiler.fold.declaration tree arg
    if member < 0 || imports.offsets[member].schema_len == 0 then return "missing persistent root"
    left = left - 1
    if imports.offsets[member].space != 0 then return "cannot commit a bound root"
    let g = imports.offsets[member]
    if !persistent_root f s imports g (g.document * input.TYPE_RADIX + left) imports.commit then return "root commit capacity"
    id = arg.next
  }
  ""
}

-- A gift expression may resize the message buffer. Evaluate the
-- port and gift before borrowing the bytes, even for an empty gift.
fn raw_send f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, stack ref buffer Step, depth ref int, step Step, n parse.Node -> str = {
  let msg = tree.nodes[int n.b].next
  let gift = tree.nodes[int msg].next
  let node = tree.nodes[int gift]
  let writer = (instance.outer t inferred[int gift]).kind == types.Send
  let absent = node.kind == parse.Name && tree.refs[int node.token] == 0 && lex.same (types.spelling tree node) "None"
  let id = raw_operand tree gift
  let value = tree.nodes[int id]
  let actual = instance.outer t inferred[int id]
  let returned = value.kind == parse.Call && tree.refs[int tree.nodes[int value.a].token] != 0 && actual.kind == types.Optional && memory_handle (instance.outer t actual.a)
  let cloned = value.kind == parse.Call && tree.refs[int tree.nodes[int value.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int value.a]) "clone"
  if step.phase == 0 then {
    if !writer && !absent && !returned && !memory_handle actual then return "unsupported raw gift"
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    if !absent then {
      depth = instance.save stack (copy depth) Step { id, 0 }
      if !writer && !returned then depth = instance.save stack (copy depth) Step { 0, -2 }
    }
    depth = instance.save stack (copy depth) Step { n.b, 0 }
  } else if step.phase == 1 then {
    if !writer && !returned then {
      let slot = aggregate.slot f s 16
      if !aggregate.transfer_bytes f s slot 0 16 imports.clear imports.move then return "gift capacity"
      if !absent then {
        let handle = take s
        aggregate.store_value f s slot (take s)
        aggregate.store_value f s (aggregate.address f s slot 8) handle
        if !move_field f s tree id then return "expected gift binding"
      }
      put s slot
    }
    if !absent then s.owner[s.count - 1] = if writer || returned then inferred[int id] else types.intern t types.Optional inferred[int id] 0
    depth = instance.save stack (copy depth) Step { step.node, 2 }
    depth = schedule_value t inferred stack (copy depth) msg 0
  } else if !tasks.send_raw f s imports.builtin[input.SEND_RAW] imports.unpack (if writer then 2 else if cloned then 1 else 0) then return "sendraw capacity"
  ""
}

fn raw_operand tree ref types.Source, gift u32 -> u32 = {
  let node = tree.nodes[int gift]
  if node.kind == parse.Call && tree.refs[int tree.nodes[int node.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int node.a]) "Some" then return node.b
  gift
}

-- A try on a named optional owner may lend the unwrapped handle
-- to one operation. The enclosing binding keeps cleanup responsibility.
fn handle_place tree ref types.Source, t ref types.Table, inferred slice u32, id u32 -> bool = {
  let n = tree.nodes[int id]
  if n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Try then return (tree.nodes[int n.a].kind == parse.Name || tree.nodes[int n.a].kind == parse.Field || tree.nodes[int n.a].kind == parse.Index) && optional_handle t (instance.outer t inferred[int n.a])
  n.kind == parse.Name || n.kind == parse.Field || n.kind == parse.Index
}

-- These calls borrow their channel or mapping. A named Memory
-- gift moves only once its optional payload has been constructed.
fn handle_operands tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, op int, n parse.Node -> str = {
  if op == input.SEND_RAW || op == input.SEND_WORD || op == input.RECV_WORD || op == input.CAP_CLONE || op == input.MEM_MAP || op == input.MEM_SIZE || op == input.LEND then {
    var handle = n.b
    if op == input.MEM_MAP then {
      while tree.nodes[int handle].next != 0 { handle = tree.nodes[int handle].next }
    }
    if !handle_place tree t inferred handle then return "expected handle binding"
    push writes Write { handle, BORROW_HANDLE }
    if tree.nodes[int handle].kind == parse.Prefix then push writes Write { tree.nodes[int handle].a, BORROW_HANDLE }
    if op == input.SEND_RAW then {
      let gift = raw_operand tree tree.nodes[int tree.nodes[int handle].next].next
      if tree.nodes[int gift].kind == parse.Name && memory_handle (instance.outer t inferred[int gift]) then push writes Write { gift, BORROW_HANDLE }
    }
    if op == input.SEND_WORD && optional_message t (instance.outer t (instance.outer t inferred[int handle]).a) then {
      let part = raw_operand tree tree.nodes[int handle].next
      if tree.nodes[int part].kind == parse.Name && message_role (instance.outer t inferred[int part]) != 0 then push writes Write { part, BORROW_HANDLE }
    }
    if op == input.SEND_WORD && (array_message t (instance.outer t inferred[int handle]) || (instance.outer t (instance.outer t inferred[int handle]).a).kind == types.Buffer) then {
      let message = tree.nodes[int handle].next
      if !sequence_source tree t inferred targets writes message then return "unsupported array message"
    }
  }
  ""
}

-- Put a record into an option that is kept in a data stack.
fn wrap_record f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, home int, value int -> bool = {
  if !place_record f s imports item home 0 then return false
  let dst = s.stack[s.count - 1]
  aggregate.store_value f s dst (emit f s { op = CONST, ty = BOOL, imm = 1 })
  let desc = int imports.descriptors[int (instance.outer t item.a).plain]
  desc >= layout.FIRST && holder.assign_with f s imports.desc imports.assign desc (aggregate.address f s dst 8) value
}

-- Replace a whole array of owners. The new value can come from the array it
-- replaces, so it is captured before the old elements are dropped.
fn replace_array f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, through bool, place parse.Node, locals int -> str = {
  let slot = tree.refs[int place.token]
  let size = inline_size imports tree t item
  if size == 0 then return "unsupported owner array assignment"
  let saved = aggregate.slot f s size
  if !aggregate.transfer_bytes f s saved (take s) size imports.clear imports.move then return "owner array capacity"
  if slot > ADDRESS then {
    let local = int (slot - ADDRESS)
    if local > locals then return "expected local array"
    let base = s.path.slots[local]
    if !(if through then release_value f s imports tree t item base else release_fields f s imports tree t local base s.path.slots[local + input.LOCALS]) then return "owner array release capacity"
    if !aggregate.transfer_bytes f s base saved size imports.clear imports.move then return "owner array capacity"
    if !through then retain f s imports local item.plain
    return ""
  }
  let member = compiler.fold.declaration tree place
  if member < 0 || imports.offsets[member].offset == 0 then return "missing array global"
  let old, _ = global_place f s imports.offsets[member] false
  if !release_value f s imports tree t item old then return "owner array release capacity"
  let base, _ = global_place f s imports.offsets[member] false
  if !aggregate.transfer_bytes f s base saved size imports.clear imports.move then return "owner array capacity"
  ""
}

-- Assign through a named place. A local sequence keeps its assigned
-- stack when a receive replaces the previous value in a loop.
-- The RHS can read or replace this global. Drop the current
-- owners only after the entire replacement has been captured.
-- An option on a data stack is built in its place, so its old owner
-- is dropped first, and it is None if the value leaves.
-- A constructor built in a local record drops them itself.
fn assign_name f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, writes slice u32, stack ref buffer Step, depth ref int, step Step, locals int, homes slice byte -> str = {
  let n = tree.nodes[int step.node]
  let place = types.operand tree n.a
  let phase = step.phase
  let lhs = instance.outer t inferred[int n.a]
  let whole = instance.through t inferred[int n.a]
  if owned_array t whole && (instance.outer t inferred[int n.b]).kind != types.Ref then {
    if phase == 0 then {
      depth = instance.save stack (copy depth) Step { step.node, 1 }
      depth = instance.save stack (copy depth) Step { n.b, 0 }
      return ""
    }
    return replace_array f s imports tree t whole (lhs.kind == types.Ref) place locals
  }
  if stack_record t lhs then {
    let held = t.layouts[int lhs.plain].shape == placement.HELD
    let wraps = optional_record_stack t lhs && (instance.outer t inferred[int n.b]).plain == (instance.outer t lhs.a).plain
    let slot = tree.refs[int place.token]
    if slot <= ADDRESS then {
      let member = compiler.fold.declaration tree place
      if member < 0 || imports.offsets[member].stack == 0 && !imports.offsets[member].mapped then return "expected global record"
      if phase == 0 then {
        depth = instance.save stack (copy depth) Step { step.node, 1 }
        depth = instance.save stack (copy depth) Step { n.b, 0 }
      } else {
        let g = imports.offsets[member]
        if g.mapped then {
          let base, _ = global_place f s g false
          let desc = int imports.descriptors[int lhs.plain]
          if desc < layout.FIRST || !holder.assign_with f s imports.desc imports.assign desc (aggregate.read f s base PTR) (take s) then return "mapped record capacity"
          return ""
        }
        let owned = owns_fields t lhs || owning_option t lhs
        if owned then {
          let previous, _ = global_place f s g false
          if !release_value f s imports tree t lhs (aggregate.read f s previous PTR) then return "global release capacity"
        }
        if held then {
          if !wraps && built_there tree t n.b lhs then return ""
          let base, _ = global_place f s g false
          return if replace_holder f s imports t lhs wraps (aggregate.read f s base PTR) (take s) then "" else "global record copy capacity"
        }
        if wraps then {
          if !wrap_record f s imports t lhs (0 - int g.stack) (take s) then return "option payload capacity"
        } else if !built_there tree t n.b lhs && !place_record f s imports lhs (0 - int g.stack) (take s) then return "global record copy capacity"
        let base, _ = global_place f s g false
        aggregate.store_value f s base (take s)
      }
      return ""
    }
    if slot > ADDRESS + u32 locals then return "expected local record"
    let local = int (slot - ADDRESS)
    let port = receive_port tree tree.nodes[int n.b]
    let owned = owns_fields t lhs || owning_option t lhs
    if phase == 0 then {
      if owning_option t lhs then {
        if !release_fields f s imports tree t local s.path.slots[local] s.path.slots[local + input.LOCALS] then return "owner release capacity"
        aggregate.store_value f s s.path.slots[local] (emit f s { op = CONST, ty = BOOL })
      }
      depth = instance.save stack (copy depth) Step { step.node, 1 }
      depth = instance.save stack (copy depth) Step { (if port != 0 then port else n.b), 0 }
      return ""
    }
    let built = tree.nodes[int n.b].kind == parse.Construct && !wraps
    if owned && !built && !release_fields f s imports tree t local s.path.slots[local] s.path.slots[local + input.LOCALS] then return "owner release capacity"
    if port != 0 then {
      if !optional_array t lhs || homes[local] == 0 then return "unsupported receive destination"
      let issue = receive_array f s pool imports tree t (instance.outer t lhs.a) (imports.base + int homes[local]) 8
      if issue.len != 0 then return issue
      s.path.slots[local] = take s
    } else if held then {
      if built then s.path.slots[local] = take s else if !replace_holder f s imports t lhs wraps s.path.slots[local] (take s) then return "record assignment capacity"
    } else if wraps then {
      if !wrap_record f s imports t lhs (int homes[local]) (take s) then return "option payload capacity"
      s.path.slots[local] = take s
    } else {
      if !built && !place_record f s imports lhs (int homes[local]) (take s) then return "record assignment capacity"
      s.path.slots[local] = take s
    }
    if owned then retain f s imports local lhs.plain
    return ""
  }
  let sequence = (instance.through t inferred[int n.a]).kind
  if sequence == types.Array then {
    let rhs = tree.nodes[int n.b]
    let copying = rhs.kind == parse.Prefix && tree.input.tokens[int rhs.token].kind == lex.Copy
    let unwrapped = rhs.kind == parse.Prefix && tree.input.tokens[int rhs.token].kind == lex.Try && optional_array t (instance.outer t inferred[int rhs.a])
    if lhs.kind == types.Ref || rhs.kind != parse.Name && !copying && !unwrapped && !encoding tree rhs && receive tree rhs == 0 && !returned_sequence tree t inferred n.b then return "unsupported array assignment"
  }
  if instance.stack_sequence sequence && (instance.outer t inferred[int n.b]).kind == sequence then {
    if phase == 0 then {
      let operand, error = sequence_operand tree t inferred targets n.b sequence
      if error.len != 0 then return error
      if operand != 0 then {
        depth = instance.save stack (copy depth) Step { step.node, 1 }
        depth = instance.save stack (copy depth) Step { operand, 0 }
        return ""
      }
    }
    let why = assign_sequence f s pool imports tree t inferred n place locals homes
    if why.len != 0 then return why
    return ""
  }
  if phase == 0 then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    let target = instance.outer t inferred[int n.a]
    let through_ref = target.kind == types.Ref && (instance.outer t target.a).kind == types.Optional && (instance.outer t inferred[int n.b]).kind != types.Ref
    let slot = tree.refs[int place.token]
    if through_ref && slot > ADDRESS && slot <= ADDRESS + u32 locals && !(targets[int n.a] > instance.NARROWED && targets[int n.a] < ADDRESS) then {
      let item = instance.outer t target.a
      if owning_option t item && optional_record_stack t item then {
        let addr = s.path.slots[int (slot - ADDRESS)]
        if !release_value f s imports tree t item addr then return "owner release capacity"
        aggregate.store_value f s addr (emit f s { op = CONST, ty = BOOL })
      }
    }
    if target.kind == types.Slice then depth = schedule_field tree t inferred stack (copy depth) n.b inferred[int n.a] else depth = schedule_value t inferred stack (copy depth) n.b (if through_ref then target.a else inferred[int n.a])
  } else {
    let why = store_name f s imports tree t inferred targets writes n place locals
    if why.len != 0 then return why
  }
  ""
}

fn handle_role item types.Type -> int = {
  if item.kind == types.Send then return 1
  if item.kind == types.Receive then return 2
  if item.kind == types.Cell || cap_handle item || item.kind == types.Cap && item.a == types.capability "Any" then return 3
  0
}

-- An option owns its handle until the successful edge of try or
-- if let. A tag test alone leaves the owner responsible for cleanup.
fn consume_owner f ref Func, s ref Builder, tree ref types.Source, n parse.Node = {
  if n.kind != parse.Name then return
  let slot = tree.refs[int n.token]
  if slot <= 0x80000000 || slot >= 0x80000000 + u32 input.BINDINGS then return
  s.path.slots[int (slot - 0x80000000) + input.LOCALS] = emit f s { op = CONST, ty = BOOL }
}

fn optional_handle t ref types.Table, item types.Type -> bool = item.kind == types.Optional && handle_role (instance.outer t item.a) != 0

-- A record or optional handle travels by address. Its live flag moves
-- to the offer when captured, before any later select operand can exit.
-- The low two bits of a message's attachment: 1 writer, 2 reader, 3
-- capability. A task never leaves its cell. Like a writer that has a private
-- reader, it is an index into the cell's own table, so it travels as one.
fn message_role item types.Type -> int = if item.kind == types.Task then 1 else handle_role item

fn optional_message t ref types.Table, item types.Type -> bool = item.kind == types.Optional && message_role (instance.outer t item.a) != 0
fn message_owner t ref types.Table, item types.Type -> bool = owns_fields t item || optional_message t item

fn release_option f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, base int -> bool = {
  put s (aggregate.read f s base BOOL)
  s.top = instance.save s.frames s.top Frame { }
  branch f s s.frames[s.top - 1] input.UNIT
  put s (payload f s t item base)
  if !memory.drop_handle f s imports.builtin[input.CAP_DROP] then return false
  other f s s.frames[s.top - 1]
  join f s s.frames[s.top - 1]
  s.top = s.top - 1
  true
}

-- Registration takes ownership of the offers. Until then a return
-- or loop escape from a later operand must retire the earlier ones.
-- An escape inside a nested loop keeps the outer select alive.
fn retire_offers f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, stack slice Step, prepared slice u32, loop_exit bool -> bool = {
  for i in 0..stack.len {
    let step = stack[stack.len - i - 1]
    if step.node == 0 || step.phase <= 0 then continue
    let n = tree.nodes[int step.node]
    if loop_exit && (n.kind == parse.Loop || n.kind == parse.While || n.kind == parse.For && step.phase != 1) then break
    if n.kind != parse.Select || step.phase != 1 then continue
    var id = n.a
    var pending = arr input.PARAMETERS int
    var count = 0
    while id != 0 {
      if prepared[int id] != 0 then {
        if count == pending.len then return false
        pending[count] = int id
        count = count + 1
      }
      id = tree.nodes[int id].next
    }
    for j in 0..count {
      let arm = pending[count - j - 1]
      let payload = instance.outer t (select_port t inferred[int tree.nodes[arm].a]).a
      let value = int prepared[arm]
      if message_owner t payload then {
        if !release_value f s imports tree t payload value then return false
      } else {
        put s value
        if !memory.drop_handle f s imports.builtin[input.CAP_DROP] then return false
      }
    }
  }
  true
}

-- A plain return leaves the innermost expansion. A named return
-- can cross several expansions to reach the enclosing function.
fn leave_inline f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, stack slice Step, writes slice u32, id u32, inferred slice u32, locals int, captures ref arr SLOTS bool -> str = {
  var limit = stack.len
  while limit > 0 && stack[limit - 1].node != id { limit = limit - 1 }
  if limit == 0 || !retire_offers f s imports tree t inferred stack[limit..stack.len] writes false then return "inline offer cleanup"
  for i in 0..s.top {
    let frame = ref s.frames[s.top - i - 1]
    if !frame.inlined || frame.index != int id then continue
    join_form f s t (instance.outer t inferred[int id]) writes[int id]
    if !release f s imports tree t frame.depth locals frame.exit (capture_size t inferred[int id]) captures then return "inline cleanup"
    inlinepath f s frame
    finish f s JUMP 0 0 0
    frame.breaks = s.path
    frame.filled = frame.filled | s.filled
    s.path.current = 0
    return ""
  }
  "missing inline target"
}

-- A growable buffer stays on the stack its expression filled, since a copy into the
-- frame would hold only its length.
fn select_operand f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, writes view u32, step Step, n parse.Node -> str = {
  let payload = if n.b == 0 then types.Type { } else instance.outer t (select_port t inferred[int n.a]).a
  if step.phase != 0 then {
    var home = 0
    if n.b != 0 && (payload.kind == types.Array || payload.kind == types.Buffer || stack_record t payload) then {
      let arg = tree.nodes[int n.b]
      home = int targets[int step.node]
      if home == 0 then home = int (if arg.kind == parse.Prefix then targets[int n.b] else writes[int n.b] & ADDRESS - 1)
      if home == 0 || home > input.STACKS then return "missing optional array slot"
    }
    var operand = tree.nodes[int n.b]
    while operand.kind == parse.Block && operand.b != 0 {
      operand = tree.nodes[int operand.b]
      while operand.next != 0 { operand = tree.nodes[int operand.next] }
    }
    let member = if operand.kind == parse.Name then compiler.fold.declaration tree operand else -1
    let fresh = operand.kind == parse.Construct || member >= 0 && tree.nodes[int tree.definitions[member].node].kind == parse.Type
    let copy_value = n.b != 0 && !fresh
    if step.phase == 2 && optional_array t payload && (instance.outer t inferred[int n.b]).kind == types.Array && s.path.current != 0 then {
      let source = take s
      if !place_record f s imports payload home 0 then return "offer option placement"
      let dst = s.stack[s.count - 1]
      aggregate.store_value f s dst (emit f s { op = CONST, ty = BOOL, imm = 1 })
      let desc = int imports.descriptors[int (instance.outer t payload.a).plain]
      if desc < layout.FIRST || !holder.assign_with f s imports.desc imports.assign desc (aggregate.address f s dst 8) source then return "offer option capacity"
    }
    if !optional_head f s imports tree n step.phase t payload home copy_value then return "optional select capacity"
  } else {
    if payload.kind == types.Array then {
      let header = take s
      return fill_stack f s imports (imports.base + int targets[int step.node]) (stride_of t payload) header (aggregate.read f s header INT) false
    }
    if stack_record t payload then {
      let home = int targets[int step.node]
      if home != 0 && (instance.outer t inferred[int n.a]).kind != types.Optional && !place_record f s imports payload home (take s) then return "record offer placement"
      if owns_fields t payload && (instance.outer t inferred[int n.a]).kind != types.Optional then consume_owner f s tree tree.nodes[int n.b]
    } else if payload.kind == types.Buffer then {
      let home = int targets[int step.node]
      if home != 0 then {
        let header = take s
        return fill_stack f s imports (imports.base + home) (stride_of t payload) header (aggregate.read f s header INT) false
      }
    } else if message_role payload == 0 then {
      let issue = capture_offer f s imports tree t inferred n
      if issue.len != 0 then return issue
    }
    if message_role payload != 0 || message_owner t payload then writes[int step.node] = u32 s.stack[s.count - 1]
  }
  ""
}

-- Save the tag and payload together while later heads run. A
-- disabled send must skip all effects of computing its message.
-- Retire the owner on the enabled path after copying the payload.
fn optional_head f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, n parse.Node, phase int, t ref types.Table, payload types.Type, home int, copy_value bool -> bool = {
  let word = scalar payload.kind
  let ty = if message_role payload != 0 then input.CAP else if input.scalar word then word else PTR
  if phase == 1 then {
    let dst = aggregate.slot f s 16
    if !aggregate.transfer_bytes f s dst (take s) 16 imports.clear imports.move then return false
    put s dst
    if n.b != 0 then {
      put s (aggregate.read f s dst BOOL)
      s.top = instance.save s.frames s.top Frame { }
      branch f s s.frames[s.top - 1] ty
    }
  } else {
    let size = int t.layouts[int payload.plain].size
    if home != 0 && stack_record t payload && !optional_array t payload && s.path.current != 0 then {
      if !place_record f s imports payload home (take s) then return false
    } else if copy_value && ty == PTR && home == 0 && s.path.current != 0 then {
      let held = aggregate.slot f s size
      if !aggregate.transfer_bytes f s held (take s) size imports.clear imports.move then return false
      put s held
    }
    if message_owner t payload && s.path.current != 0 then consume_owner f s tree tree.nodes[int n.b]
    other f s s.frames[s.top - 1]
    if home != 0 then {
      put s (aggregate.home f s (imports.base + home - 1))
      if !aggregate.claim f s imports.stack 1 layout.FIRST then return false
      aggregate.store_value f s s.stack[s.count - 1] (aggregate.literal f s 0)
    } else if ty == PTR then {
      let empty = aggregate.slot f s size
      if !aggregate.transfer_bytes f s empty 0 size imports.clear imports.move then return false
      put s empty
    } else put s (emit f s { op = CONST, ty = ty })
    join f s s.frames[s.top - 1]
    s.top = s.top - 1
  }
  true
}

-- Synthetic steps below -2 carry a type index. The second range
-- captures fixed operands for a record with its own data stack.
fn finish_argument f ref Func, s ref Builder, imports ref Imports, t ref types.Table, phase int -> str = {
  let id = -3 - phase
  if phase == -2 then put s (emit f s { op = CONST, ty = BOOL, imm = 1 }) else if id >= t.items.len then {
    let field = instance.outer t (u32 (id - t.items.len))
    let size = int t.layouts[int field.plain].size
    if size <= 0 || size > 4080 then return "unsupported field capture"
    let dst = aggregate.slot f s size
    if !aggregate.transfer_bytes f s dst (take s) size imports.clear imports.move then return "field capture capacity"
    put s dst
  } else {
    let item = instance.outer t (u32 id)
    if instance.stack_sequence item.kind || sequence_ref t item then {
      let data, length = aggregate.counted f s (take s)
      putwide s data length
    } else if item.kind == types.Ref then {
      let base = take s
      putwide s base (aggregate.literal f s (int (instance.outer t item.a).b))
    } else if item.kind == types.View || item.kind == types.Slice then {
      if s.count == 0 || s.extra[s.count - 1] == 0 then return "missing view length"
    } else if !some f s imports t item then return "unsupported option"
  }
  ""
}

-- A direct try-receive writes into the binding's stack. Only a
-- successful decode transfers the attachments to the new local.
-- SELECT_EXPECT describes the receive to the select before it.
fn receive_packed f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, op int, home int, optional bool -> str = {
  let row = t.layouts[int item.plain]
  if item.kind != types.Named || row.shape != placement.HELD && !(row.shape == placement.SIZED && owns_fields t item) || row.flags & (placement.REFERENCE | placement.OBJECT | placement.LINK) != 0 then return "unsupported packed receive"
  var slots = arr input.MESSAGE_FIELDS int
  var checked = false
  if owns_fields t item && attachments imports tree t item.plain slots false checked == 0 then return "unsupported packed attachments"
  let why = schema_literal f s pool tree t item.plain (owns_fields t item)
  if why.len != 0 then return why
  let schema = take s
  let length = s.extra[s.count]
  if op == input.SELECT_EXPECT then {
    let table = emit f s { op = DATA, ty = PTR, imm = imports.desc }
    if !tasks.expect f s imports.builtin[op] 0 slots schema length table (int imports.descriptors[int item.plain]) then return "select capacity"
    return ""
  }
  let result = if optional then instance.outer t (types.intern t types.Optional item.plain 0) else item
  if !place_record f s imports result home 0 then return "packed destination capacity"
  let dst = take s
  put s (if optional then aggregate.address f s dst 8 else dst)
  tasks.attachments f s slots
  putwide s schema length
  put s (emit f s { op = DATA, ty = PTR, imm = imports.desc })
  put s (aggregate.literal f s (int imports.descriptors[int item.plain]))
  if !invoke f s imports.builtin[op] 7 BOOL then return "packed receive capacity"
  if optional then aggregate.store_value f s dst (take s) else guard f s (take s) true input.TRY_RECV
  put s dst
  ""
}

-- Byte channels use the runtime's short path. Other arrays carry
-- an element count and a checked schema for the entire message.
fn receive_array f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, home int, offset int -> str = {
  if item.kind != types.Array || home == 0 then return "expected array channel"
  if (instance.outer t item.a).kind == types.Byte then {
    if !tasks.receive_bytes f s imports.builtin[input.RECV_BYTES] imports.stack home offset then return "receive capacity"
    return ""
  }
  let stride = stride_of t item
  if stride == 0 then return "unsupported array element"
  let issue = schema_literal f s pool tree t item.plain false
  if issue.len != 0 then return issue
  let schema = take s
  let length = s.extra[s.count]
  put s (aggregate.home f s (home - 1))
  if !aggregate.claim f s imports.stack 1 layout.FIRST then return "array stack capacity"
  let dst = take s
  put s (aggregate.address f s dst offset)
  put s (aggregate.literal f s stride)
  putwide s schema length
  if !invoke f s imports.builtin[input.RECV_ARRAY] 4 BOOL then return "array receive capacity"
  if offset == 0 then guard f s (take s) true input.TRY_RECV else aggregate.store_value f s dst (take s)
  put s dst
  ""
}

-- Keep the old tag and handle together while the drop changes
-- control flow. The new value has already been evaluated.
fn release_previous f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, addr int -> bool = {
  let old = aggregate.slot f s 16
  if !aggregate.transfer_bytes f s old addr 16 imports.clear imports.move then return false
  release_option f s imports t item old
}

-- A message from another cell must satisfy the arm's receive before
-- it can choose the arm. A sized channel is always private.
fn expect_message f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, head types.Type -> str = {
  let item = instance.outer t head.a
  if sized_message t item then return ""
  if !array_message t head then {
    if stack_record t item then return receive_packed f s pool imports tree t item input.SELECT_EXPECT 0 true
    return record_message f s pool imports tree t item input.SELECT_EXPECT
  }
  var schema = 0
  var length = 0
  if (instance.outer t item.a).kind != types.Byte then {
    let why = schema_literal f s pool tree t item.plain false
    if why.len != 0 then return why
    schema = take s
    length = s.extra[s.count]
  }
  var slots = arr input.MESSAGE_FIELDS int
  if !tasks.expect f s imports.builtin[input.SELECT_EXPECT] 0 slots schema length 0 (stride_of t item) then return "select capacity"
  ""
}

-- A private queue can copy a record's fixed prefix and counted tail
-- without imposing the Bedrock packet size on the complete message.
fn sized_message t ref types.Table, item types.Type -> bool = {
  if optional_array t item then return true
  if item.kind == types.Buffer then return int item.plain < t.layouts.len && stride_of t item != 0 && !split_buffer t item && t.layouts[int item.plain].flags & (placement.REFERENCE | placement.LINK | placement.OBJECT | placement.SLICE | placement.HANDLE) == 0
  if item.kind != types.Named || int item.plain >= t.layouts.len then return false
  let row = t.layouts[int item.plain]
  row.shape == placement.SIZED && row.flags & (placement.REFERENCE | placement.OBJECT | placement.HANDLE | placement.SLICE | placement.LINK) == 0
}

fn receive_sized f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, home int, offset int -> str = {
  let width, _, _ = field_layout imports tree t item t.items[int item.plain].count
  let bytes = if optional_array t item then 16 else if item.kind == types.Buffer then 8 else width
  if home <= 0 || bytes == 0 then return "missing sized receive layout"
  put s (aggregate.home f s (imports.base + home - 1))
  if !aggregate.claim f s imports.stack 1 layout.FIRST then return "receive capacity"
  let dst = take s
  put s (aggregate.address f s dst offset)
  put s (aggregate.literal f s bytes)
  if !invoke f s imports.builtin[input.RECV_SIZED] 3 BOOL then return "receive capacity"
  if offset == 0 then guard f s (take s) true input.TRY_RECV else aggregate.store_value f s dst (take s)
  put s dst
  ""
}

fn optional_record_stack t ref types.Table, item types.Type -> bool = {
  if item.kind != types.Optional then return false
  let part = instance.outer t item.a
  optional_array t part || part.kind == types.Named && int part.plain < t.layouts.len && t.layouts[int part.plain].shape >= placement.HELD
}

-- Copy a value to a global's own stack from the one it was built on.
fn copy_global f ref Func, s ref Builder, imports ref Imports, t ref types.Table, item types.Type, stack int, header int -> str = {
  if split_buffer t item then return if place_record f s imports item (0 - stack) header then "" else "global buffer capacity"
  fill_stack f s imports stack (stride_of t item) header (aggregate.read f s header INT) false
}

fn initialize_global f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, step Step, n parse.Node, locals int -> str = {
  let g = imports.offsets[step.phase - 1]
  let item = instance.outer t inferred[int step.node]
  if stack_record t item then {
    if tree.nodes[int n.b].kind != parse.Construct && !place_record f s imports item (0 - int g.stack) (take s) then return "global record capacity"
  } else if g.stack != 0 then {
    let why = if branches tree n.b then copy_global f s imports t item (int g.stack) (take s) else place_sequence f s pool imports tree t inferred n item (int g.stack) locals 0
    if why.len != 0 then return why
  }
  let base, flag = global_place f s g true
  let value = take s
  if item.kind == types.Slice then {
    if (instance.outer t inferred[int n.b]).kind != types.Slice || !store_string f s tree n.b base value then return "unsupported global string initializer"
  } else if inline_value t item && !stack_record t item then {
    if !aggregate.transfer_bytes f s base value (inline_size imports tree t item) imports.clear imports.move then return "array initializer capacity"
  } else aggregate.store_value f s base value
  if flag != 0 then aggregate.store_value f s flag (emit f s { op = CONST, ty = BOOL, imm = 1 })
  ""
}

fn discover_print t ref types.Table, tree ref types.Source, call parse.Node, inferred slice u32, printers slice int, symbols view u32, order ref buffer int, callees ref buffer Edge -> str = {
  var arg = call.b
  loop {
    let index = printer t (if arg == 0 then u32 0 else inferred[int arg])
    if index < 0 then return "unsupported print argument"
    let target = printers[index]
    if target == 0 then return "unsupported prelude printer"
    if symbols[target] == 0 then {
      push order target
      symbols[target] = u32 order.len
    }
    push callees Edge { 0, u16 symbols[target] }
    if arg == 0 then break
    arg = tree.nodes[int arg].next
  }
  ""
}

-- A sized enum starts each payload on a word boundary. Its zero
-- value must cover the largest prefix, including an empty tail.
fn sized_variant imports ref Imports, tree ref types.Source, t ref types.Table, item types.Type, position u32 -> int, int, int = {
  if position == 0 then return 0, 0, 0
  var arm = tree.nodes[int tree.nodes[int item.a].a].a
  var extent = 8
  var offset = 0
  var index = u32 0
  while arm != 0 {
    var field = tree.nodes[int arm].a
    var cursor = 8
    while field != 0 {
      let part = instance.outer t imports.fields[int (item.first + index)]
      index = index + 1
      field = tree.nodes[int field].next
      if instance.stack_sequence part.kind then {
        if field != 0 || stride_of t part == 0 then return 0, 0, 0
        cursor = placement.aligned cursor 8
        if position == index then offset = cursor
        cursor = cursor + 8
      } else if part.kind == types.View then {
        cursor = placement.aligned cursor 8
        if position == index then offset = cursor
        cursor = cursor + 16
      } else {
        let size, alignment = payload_layout t part
        if size == 0 then return 0, 0, 0
        cursor = layout.round cursor alignment
        if position == index then offset = cursor
        cursor = cursor + size
      }
    }
    if cursor > extent then extent = cursor
    arm = tree.nodes[int arm].next
  }
  layout.round extent 8, offset, 8
}

fn bind_variant f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, subject types.Type, base int, arm parse.Node, locals ref int, limit int, lastset ref arr input.BINDINGS int, home int -> str = {
  let _, start = variant tree arm
  let plain = t.items[int subject.plain]
  for i in 0..int (boot.count tree arm.a) {
    if copy locals == limit then return "enum binding capacity"
    let item = instance.outer t imports.fields[int (plain.first + start) + i]
    let size, offset, _ = field_layout imports tree t subject (start + u32 i + 1)
    if size == 0 then return "unsupported variant field"
    locals = copy locals + 1
    let local = copy locals
    lastset[local] = 0
    let addr = aggregate.address f s base offset
    if instance.stack_sequence item.kind then {
      if home == 0 then return "missing pattern stack"
      let why = fill_stack f s imports (imports.base + home) (stride_of t item) addr (aggregate.read f s addr INT) false
      if why.len != 0 then return why
      s.path.slots[local] = take s
    } else if item.kind == types.View then {
      s.path.slots[local] = aggregate.read f s addr PTR
      s.path.slots[local + input.LOCALS] = aggregate.read f s (aggregate.address f s addr 8) INT
    } else if inline_value t item then {
      let bytes = inline_size imports tree t item
      if bytes == 0 then return "unsupported variant field"
      let dst = aggregate.slot f s bytes
      if !aggregate.transfer_bytes f s dst addr bytes imports.clear imports.move then return "enum binding capacity"
      s.path.slots[local] = dst
    } else s.path.slots[local] = aggregate.read f s addr (scalar item.kind)
  }
  ""
}

fn mark_tails tree ref types.Source, t ref types.Table, fields slice u32, item types.Type, head u32, targets view u32 = {
  if !stack_record t item then return
  if optional_record_stack t item || optional_array t item then {
    var id = head
    while id != 0 {
      let arm = tree.nodes[int id]
      if arm.a != 0 then targets[int id] = TEMPORARY
      id = arm.next
    }
    return
  }
  if enum_tag tree item == 0 then return
  let plain = t.items[int item.plain]
  var id = head
  while id != 0 {
    let arm = tree.nodes[int id]
    if arm.a != 0 then {
      let _, start = variant tree arm
      let last = plain.first + start + boot.count tree arm.a - 1
      if instance.stack_sequence (instance.outer t fields[int last]).kind then targets[int id] = TEMPORARY
    }
    id = arm.next
  }
}

fn arm_storage catalog ref Catalog, t ref types.Table, inferred slice u32, targets view u32, scopes view Scope, active ref u64, need ref int, n parse.Node, id int -> bool = {
  if n.kind == parse.Arm && targets[id] == TEMPORARY then {
    targets[id] = take_stack scopes TEMPORARY active need
    if targets[id] == 0 then return false
  }
  if n.kind == parse.Case && n.d != 0 && n.b == 0 then {
    let head = select_port t inferred[int n.a]
    let payload = if head.kind == types.Cell then types.intern t types.Int 0 0 else head.a
    let _ = remember catalog t (types.intern t types.Optional payload 0)
    if head.kind == types.Receive && (array_message t head || stack_record t (instance.outer t head.a)) then {
      targets[id] = take_stack scopes TEMPORARY active need
      if targets[id] == 0 then return false
    }
  }
  true
}

-- An enum case without fields is a constructor spelled as a name.
fn makes_record tree ref types.Source, n parse.Node -> bool = {
  if n.kind != parse.Name then return n.kind == parse.Construct
  let member = compiler.fold.declaration tree n
  member >= 0 && tree.nodes[int tree.definitions[member].node].kind == parse.Type
}

fn optional_record t ref types.Table, item types.Type -> bool = item.kind == types.Optional && owns_fields t (instance.outer t item.a)

-- A match takes its subject only when an arm names the payload.
fn binds_payload tree ref types.Source, n parse.Node -> bool = {
  var arm = n.b
  while arm != 0 {
    if tree.nodes[int arm].a != 0 then return true
    arm = tree.nodes[int arm].next
  }
  false
}

-- An option whose handle, task or record must be released once. Every
-- binding of one retains it and every move out clears its live flag.
fn owning_option t ref types.Table, item types.Type -> bool = optional_handle t item || optional_record t item || item.kind == types.Optional && (instance.outer t item.a).kind == types.Task

-- Tell each inlined call whose result node is that its returns give a header,
-- as its last expression does, and on which stack. Zero leaves that open.
-- Without the mark both give data and length.
fn lend_home tree ref types.Source, targets view u32, node u32, home u32 -> u32 = {
  let tail = instance.sequence_tail tree node
  var id = node
  while id != tail {
    let n = tree.nodes[int id]
    if n.d == id then targets[int id] = home | ADDRESS
    id = n.b
    while tree.nodes[int id].next != 0 { id = tree.nodes[int id].next }
  }
  tail
}

-- An option that owns something in any other form, as opt opt R. Its scope
-- would not release it, so it cannot have a name.
fn nested_owner t ref types.Table, item types.Type -> bool = item.kind == types.Optional && int item.plain < t.layouts.len && t.layouts[int item.plain].flags & placement.HANDLE != 0 && !owning_option t item

-- Mark every expression that can supply a sequence: through blocks, the arms
-- of choices and inlined calls. Without a home it is a function's result, and
-- each arm leaves its value where it lies. The return keeps the stack of the
-- one that was chosen, and an inlined call keeps them all.
-- Otherwise home is the stack of the binding that gets the value. A call, a
-- copy or a buffer is built there. Any other value is copied there once it
-- is evaluated (settle_value).
-- The calls are saved in reverse evaluation order. Each copies its result
-- there before leaving its arm, so a later call cannot overwrite it.
-- An arm that leaves control flow never initializes the binding.
-- An inlined call can end at a return, which then initializes it.
fn sequence_arms tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, arms ref buffer Write, before int, id u32, home u32 -> int = {
  var rest = buffer u32
  var waiting = instance.save rest 0 id
  var pending = before
  while waiting > 0 {
    waiting = waiting - 1
    let node = lend_home tree targets rest[waiting] home
    let next = instance.save_arms tree rest waiting node
    if next != waiting then {
      waiting = next
      continue
    }
    if (instance.outer t inferred[int node]).kind == types.Never then continue
    if home == 0 then {
      if !sequence_source tree t inferred targets writes node then return -1
      continue
    }
    let leaf = types.operand tree node
    if leaf.kind == parse.Prefix && tree.input.tokens[int leaf.token].kind == lex.Copy then {
      targets[int node] = home
      continue
    }
    if leaf.kind != parse.Call then {
      if !sequence_source tree t inferred targets writes node then return -1
      push writes Write { node, home | SETTLED_VALUE }
      continue
    }
    let head = tree.nodes[int leaf.a]
    if tree.refs[int head.token] != 0 then pending = instance.save arms pending Write { node, home } else if encoding tree leaf || lex.same (types.spelling tree head) "buffer" then targets[int node] = home else return -1
  }
  pending
}

-- A conditional can initialize its binding directly. Both arms
-- own the same destination, including a copy from another local.
fn record_arms tree ref types.Source, t ref types.Table, inferred slice u32, writes ref buffer Write, arms ref buffer Write, pending int, binding u32, id u32, home u32 -> int = {
  let n = tree.nodes[int id]
  var nodes = arr 2 u32
  nodes[0] = n.c
  nodes[1] = n.b
  for node in nodes {
    let expr = tree.nodes[int node]
    if node == 0 || inferred[int node] != inferred[int id] then return pending
    if expr.kind == parse.Name then {
      if tree.refs[int expr.token] <= ADDRESS || owns_fields t (instance.outer t inferred[int node]) then return pending
    } else if expr.kind != parse.Construct && expr.kind != parse.Call then return pending
  }
  var depth = pending
  for node in nodes {
    if tree.nodes[int node].kind == parse.Name then push writes Write { node, home } else depth = instance.save arms depth Write { node, home }
  }
  push writes Write { binding, home }
  depth
}

-- Both sides of a choice must keep the selected range alive
-- even after the function assigning it returns.
fn global_view tree ref types.Source, t ref types.Table, inferred slice u32, node u32 -> bool = {
  var pending = buffer u32
  push pending node
  var index = 0
  while index < pending.len {
    let id = pending[index]
    index = index + 1
    let n = tree.nodes[int id]
    if n.kind == parse.If then {
      push pending n.b
      push pending n.c
    } else {
      if n.kind != parse.Index || tree.nodes[int n.b].kind != parse.Range then return false
      let base = types.operand tree n.a
      let member = compiler.fold.declaration tree base
      if (instance.outer t inferred[int n.a]).kind != types.Fixed || base.kind != parse.Name || member < 0 || tree.nodes[int tree.definitions[member].node].kind != parse.Global then return false
    }
  }
  true
}

-- The header and records grow from one end of this stack,
-- their owned slice bytes from the other.
fn split_buffer t ref types.Table, item types.Type -> bool = {
  if item.kind != types.Buffer then return false
  let child = instance.outer t item.a
  child.kind == types.Slice && plain_stride t (instance.outer t child.a) != 0 || (child.kind == types.Named || child.kind == types.Optional) && int child.plain < t.layouts.len && t.layouts[int child.plain].shape == placement.HELD
}

fn push_record f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, seq types.Type, stack ref buffer Step, depth ref int, step Step, base u32, value u32 -> str = {
  if step.phase == 0 then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    depth = instance.save stack (copy depth) Step { base, 0 }
  } else if step.phase == 1 then {
    let stride = stride_of t seq
    if stride == 0 || !holder.begin_push f s imports.split imports.clear stride stride then return "holder push capacity"
    depth = instance.save stack (copy depth) Step { step.node, 2 }
    depth = instance.save stack (copy depth) Step { value, 0 }
  } else {
    let src = if tree.nodes[int value].kind == parse.Construct then 0 else take s
    let length = s.extra[s.count]
    let slot = take s
    let header = take s
    let old = s.extra[s.count]
    let part = instance.outer t seq.a
    if part.kind == types.Slice then {
      if !holder.keep_slice f s imports.keep slot src length (stride_of t part) then return "slice push capacity"
    } else {
      let ty = int imports.descriptors[int part.plain]
      if ty < layout.FIRST || src != 0 && !holder.assign_with f s imports.desc imports.assign ty slot src then return "holder push capacity"
    }
    holder.end_push f s header slot old
  }
  ""
}

-- Direct call operands are visited in source order from the top of
-- the work stack. Preserve a returned sequence until the call consumes
-- its data and length, even when a later argument calls the same function.
fn call_operands catalog ref Catalog, tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, stack view int, first u32, stop u32, signature u32 -> str = {
  var formal = t.items[int signature].a
  var arg = first
  var unsupported = false
  var index = stack.len
  while arg != stop && formal != 0 {
    index = index - 1
    let param = t.items[int formal]
    let formal_type = storage_type t param.a
    let kind = if formal_type.kind == types.Optional && nullable t (instance.outer t formal_type.a) then (storage_type t formal_type.a).kind else formal_type.kind
    if kind == types.Slice || kind == types.View then {
      let actual = (instance.through t inferred[int arg]).kind
      if actual == types.Fixed || counted actual then { let _ = remember catalog t param.a }
      if instance.stack_sequence actual || actual == types.Bound && sequence_ref t (instance.outer t inferred[int arg]) then {
        let operand = types.operand tree arg
        let lent = operand.kind == parse.Prefix && tree.input.tokens[int operand.token].kind == lex.Ref
        if operand.kind == parse.Block then {
          if !block_source tree t inferred targets writes arg then unsupported = true
        } else if lent || operand.kind == parse.Name then push writes Write { arg, SEQUENCE_DATA } else if returned_sequence tree t inferred arg then {
          stack[index] = 0 - tree.nodes.len - int arg
        } else if operand.kind == parse.Call && tree.refs[int tree.nodes[int operand.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int operand.a]) "buffer" then {
          targets[int arg] = TEMPORARY
          push writes Write { arg, SEQUENCE_DATA }
        } else if operand.kind == parse.Prefix && tree.input.tokens[int operand.token].kind == lex.Copy then {
          if !sequence_source tree t inferred targets writes arg then return "unsupported copied argument"
          push writes Write { arg, SEQUENCE_DATA }
        }
      }
    } else if instance.stack_sequence kind then {
      if (types.operand tree arg).kind == parse.Block then {
        if !block_source tree t inferred targets writes arg then unsupported = true
      } else if !sequence_source tree t inferred targets writes arg then unsupported = true
    } else if kind == types.Ref then {
      let place = (types.operand tree arg).kind
      if place == parse.Field || place == parse.Index then {
        let _ = remember catalog t inferred[int arg]
      }
      let _ = remember catalog t param.a
      let why = address_use tree t inferred targets writes arg
      if why.len != 0 then return why
    }
    formal = param.b
    arg = tree.nodes[int arg].next
  }
  if unsupported then return "unsupported sequence argument"
  ""
}

fn variable t ref types.Table, item types.Type -> bool = stack_record t item || instance.stack_sequence item.kind

-- Whether a value is the address of its bytes, which a later operand can
-- change. A fixed array's is too, but inline_result captures it.
fn addressed t ref types.Table, item types.Type -> bool = variable t item || inline_value t item && !inline_array item.kind

-- Ask an inlined call's last expression for a header, and give a new value
-- there its stack. A choice leaves an address and count instead, which can
-- copy anything but a buffer of records with stacks of their own.
fn block_source tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, arg u32 -> bool = {
  sequence_source tree t inferred targets writes arg || !split_buffer t (instance.outer t inferred[int arg])
}

-- The paths of an inlined call join in one form. A return's value is a header.
-- So is the last expression's where lend_home marked the call. Otherwise all
-- of them give an address and a count.
fn join_form f ref Func, s ref Builder, t ref types.Table, ty types.Type, use_flags u32 = {
  if use_flags & ADDRESS != 0 || !instance.stack_sequence ty.kind || s.path.current == 0 || s.extra[s.count - 1] != 0 then return
  let data, length = aggregate.counted f s (take s)
  putwide s data length
}

-- An explicit copy of a record or in a try lowers to the original's address.
-- An inlined call lowers to the place its body named, which can be a global or
-- a stack of the body's.
fn names_place tree ref types.Source, t ref types.Table, inferred slice u32, id u32 -> bool = {
  let item = instance.outer t inferred[int id]
  let sized = variable t item || item.kind == types.Optional && variable t (instance.outer t item.a)
  let n = tree.nodes[int id]
  if n.kind == parse.Block then return n.c == id && addressed t item
  n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Copy && sized && !instance.stack_sequence item.kind
}

-- An argument can take an owner's record from a local, or from an option in
-- one, that a later argument gives a new record in the same place. Copy it
-- aside then. The alternatives of a choice share a stack.
fn settle_owners tree ref types.Source, t ref types.Table, inferred slice u32, writes ref buffer Write, active ref u64, need ref int, arg u32 -> bool = {
  let item = instance.outer t inferred[int arg]
  let part = if item.kind == types.Optional then instance.outer t item.a else item
  if tree.nodes[int arg].next == 0 || !stack_record t item || !owns_fields t part then return true
  var stack = u32 0
  var room = true
  lending.places tree lending.Place { arg, false } { place =>
    let choice = holds_choice tree place.node
    if !choice && replaced tree t inferred place.node part.plain then {
      if stack == 0 then stack = stack_run 1 active need
      if stack == 0 then room = false else push writes Write { place.node, stack | SETTLED_VALUE }
    }
    choice
  }
  room
}

-- Whether a value may lie in a local that is given such a record.
fn replaced tree ref types.Source, t ref types.Table, inferred slice u32, node u32, record u32 -> bool = {
  var found = false
  lending.places tree lending.Place { node, false } { place =>
    let n = tree.nodes[int place.node]
    if n.kind == parse.Name && assigned tree t inferred tree.refs[int n.token] record then found = true
    !found
  }
  found
}

-- Whether any assignment gives a local in this slot such a record. It can be
-- in another function, or before the use: a needless copy does no harm.
fn assigned tree ref types.Source, t ref types.Table, inferred slice u32, slot u32, record u32 -> bool = {
  for n in tree.nodes {
    if n.kind != parse.Assign then continue
    let to = types.operand tree n.a
    if to.kind != parse.Name || tree.refs[int to.token] != slot then continue
    let item = instance.outer t inferred[int n.a]
    if (if item.kind == types.Optional then instance.outer t item.a else item).plain == record then return true
  }
  false
}

-- A buffer of records with stacks of their own is copied from its header, so
-- ask each choice of the call's last expression for one. When all give it, the
-- paths of the calls among them join as headers too.
fn ask_header tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, node u32 = {
  var headers = true
  lending.places tree lending.Place { node, false } { place =>
    let choice = holds_choice tree place.node
    let leaves = (instance.outer t inferred[int place.node]).kind == types.Never
    if !choice && !leaves && !sequence_source tree t inferred targets writes place.node then headers = false
    choice
  }
  if headers then lending.places tree lending.Place { node, false } { place =>
    if tree.nodes[int place.node].kind == parse.Block then {
      let _ = lend_home tree targets place.node 0
    }
    holds_choice tree place.node
  }
}

fn holds_choice tree ref types.Source, node u32 -> bool = match tree.nodes[int node].kind {
  parse.Block | parse.If | parse.IfLet | parse.Match | parse.Select | parse.Arm | parse.Case => true
  _ => false
}

-- Give a stack to such a value that arg is, or that its value lies in. The
-- alternatives of a choice share it. A value of a fixed size takes a slot of
-- the frame, and its home is 0.
-- Lowering copies the value there as soon as its expression ends.
fn settle_values catalog ref Catalog, tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, writes ref buffer Write, active ref u64, need ref int, arg u32, elements bool -> bool = {
  var stack = u32 0
  var room = true
  lending.places tree lending.Place { arg, elements } { place =>
    let settled = names_place tree t inferred place.node
    if settled then {
      let ty = instance.outer t inferred[int place.node]
      let sized = variable t ty || ty.kind == types.Optional && variable t (instance.outer t ty.a)
      if sized && stack == 0 then {
        stack = stack_run 1 active need
        room = stack != 0
      }
      let home = if sized then stack else 0
      let _ = remember catalog t inferred[int place.node]
      if split_buffer t ty then ask_header tree t inferred targets writes place.node
      push writes Write { place.node, home | SETTLED_VALUE | (if place.elements then SEQUENCE_DATA else 0) }
    }
    !settled
  }
  room
}

-- The value on top is a header, or the address and count of its elements.
-- Leave the copy's in the form that the parameter takes.
fn settle_value f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, ty types.Type, use_flags u32 -> str = {
  let i = s.count - 1
  let home = int (use_flags & SETTLED_VALUE - 1)
  if home == 0 then {
    let bytes = inline_size imports tree t ty
    let copied = aggregate.slot f s bytes
    if bytes == 0 || !aggregate.transfer_bytes f s copied s.stack[i] bytes imports.clear imports.move then return "argument copy capacity"
    s.stack[i] = copied
    return ""
  }
  let wide = s.extra[i] != 0
  if wide then {
    if !instance.stack_sequence ty.kind || split_buffer t ty then return "unsupported argument value"
    let why = fill_stack f s imports (imports.base + home) (stride_of t ty) s.stack[i] s.extra[i] true
    if why.len != 0 then return why
  } else {
    let record = ty.kind == types.Optional || stack_record t ty
    if record && !place_record f s imports ty home s.stack[i] then return "argument copy capacity"
    let why = if record then "" else copy_choice f s imports t ty home s.stack[i]
    if why.len != 0 then return why
  }
  s.stack[i] = take s
  s.extra[i] = 0
  if use_flags & SEQUENCE_DATA != 0 then {
    if ty.kind == types.Fixed then s.extra[i] = aggregate.literal f s (int ty.b) else {
      let data, length = aggregate.counted f s s.stack[i]
      s.stack[i] = data
      s.extra[i] = length
    }
  }
  ""
}

-- What a try takes its value from.
fn tried tree ref types.Source, node u32 -> u32 = {
  var id = node
  while tree.nodes[int id].kind == parse.Prefix && tree.input.tokens[int tree.nodes[int id].token].kind == lex.Try {
    id = tree.nodes[int id].a
  }
  id
}

-- A bit for each argument that its caller copies once every operand has run,
-- and how many there are. One that borrows keeps its address.
fn copied_arguments tree ref types.Source, t ref types.Table, inferred slice u32, first u32, callee Signature -> u32, int = {
  var mask = u32 0
  var count = 0
  var bit = u32 1
  var arg = first
  var formal = callee.formals
  var param = t.items[int callee.ty].a
  while arg != 0 {
    if !instance.borrows t t.items[int param].a && !names_place tree t inferred (tried tree arg) && variable t (instance.outer t inferred[int arg]) && (lending.copied tree arg || lending.kept tree formal && !lending.fresh tree arg) then {
      mask = mask | bit
      count = count + 1
    }
    bit = bit << 1
    arg = tree.nodes[int arg].next
    formal = tree.nodes[int formal].next
    param = t.items[int param].b
  }
  mask, count
}

-- Every operand has run. Replace the arguments that the call could change
-- where they lie, or its callee writes, by copies on the stacks from first.
fn copy_arguments f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, n parse.Node, target int, first int -> str = {
  if first == 0 then return ""
  var mask, _ = copied_arguments tree t inferred n.b imports.signatures[target - 1]
  var arg = n.b
  var home = first
  var i = s.count - int (boot.count tree arg)
  while mask != 0 {
    if mask & 1 != 0 then {
      let why = copy_whole f s imports t (instance.outer t inferred[int arg]) home s.stack[i]
      if why.len != 0 then return why
      s.stack[i] = take s
      home = home + 1
    }
    mask = mask >> 1
    i = i + 1
    arg = tree.nodes[int arg].next
  }
  ""
}

fn returned_sequence tree ref types.Source, t ref types.Table, inferred slice u32, id u32 -> bool = {
  let node = tree.nodes[int id]
  node.kind == parse.Call && tree.refs[int tree.nodes[int node.a].token] != 0 && instance.stack_sequence (instance.outer t inferred[int id]).kind
}

-- Preserve a borrow of the element itself. Moving its optional
-- contents clears the exact slot whose address was just checked.
-- A condition only reads whether the slot is full.
-- A ref prefix or the base of a field store has already left
-- the work list. Its element stays in the array.
-- The last value of a function has no consumer and is its result. Only an
-- element behind a reference can leave the array there.
fn owner_element f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, id u32, part types.Type, stack slice Step, ptr int, stride int, storing bool, address bool -> str = {
  if owned_array t part then {
    if storing || !address then return "expected owner array reference"
    put s ptr
    return ""
  }
  if storing then {
    let old = aggregate.slot f s stride
    if !aggregate.transfer_bytes f s old ptr stride imports.clear imports.move || !release_value f s imports tree t part old then return "element cleanup capacity"
    if !aggregate.transfer_bytes f s ptr (take s) stride imports.clear imports.move then return "element store capacity"
    return ""
  }
  if address then {
    put s ptr
    return ""
  }
  var next = stack.len
  while next > 0 && stack[next - 1].node == 0 { next = next - 1 }
  let parent = if next == 0 then parse.Node { kind = parse.Return } else tree.nodes[int stack[next - 1].node]
  if parent.kind == parse.Return && (instance.outer t inferred[int tree.nodes[int id].a]).kind != types.Ref then return "moved a part of a value"
  if parent.kind == parse.Field then {
    put s ptr
    return ""
  }
  if part.kind == types.Optional && parent.kind == parse.If && parent.a == id then {
    put s ptr
    return ""
  }
  if !optional_record t part && !optional_handle t part && !(part.kind == types.Optional && (instance.outer t part.a).kind == types.Task) || parent.kind != parse.IfLet && parent.kind != parse.If && parent.kind != parse.Let && parent.kind != parse.Return then return "unsupported owning element"
  let kept = aggregate.slot f s stride
  if !aggregate.transfer_bytes f s kept ptr stride imports.clear imports.move then return "element move capacity"
  let empty = aggregate.slot f s stride
  if !aggregate.transfer_bytes f s empty 0 stride imports.clear imports.move || !aggregate.transfer_bytes f s ptr empty stride imports.clear imports.move then return "element clear capacity"
  put s kept
  ""
}

-- An object slot contains a persistent id. Use the same transaction
-- number for every projection of a root, including indexed fields.
fn document imports ref Imports, tree ref types.Source, arg u32 -> int = {
  var node = types.operand tree arg
  while node.kind == parse.Index || node.kind == parse.Field || node.kind == parse.Prefix && tree.input.tokens[int node.token].kind == lex.Ref {
    node = types.operand tree node.a
  }
  let member = compiler.fold.declaration tree node
  if member < 0 then 0 else imports.offsets[member].document
}

fn object_call f ref Func, s ref Builder, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, stack ref buffer Step, depth ref int, step Step, n parse.Node, word str -> str = {
  let id = if lex.same word "objref" then input.OBJ_REF else if lex.same word "openobj" then input.OBJ_OPEN else if lex.same word "moveobj" then input.OBJ_MOVE else input.OBJ_NEW
  let arg = tree.nodes[int n.b].next
  if step.phase == 0 then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    if arg != 0 then depth = instance.save stack (copy depth) Step { arg, 0 }
    depth = instance.save stack (copy depth) Step { n.b, 0 }
    return ""
  }
  var op = input.Op { id = id, ty = layout.FIRST }
  var stride = 0
  if id != input.OBJ_REF then {
    let root = document imports tree n.b
    if root == 0 then return "missing object owner"
    op.imm = root * input.TYPE_RADIX
    if id == input.OBJ_MOVE then {
      let dst = document imports tree arg
      if dst == 0 then return "missing move destination"
      op.imm = op.imm + dst
    } else {
      let field = instance.outer t inferred[int n.b]
      let part = instance.outer t field.a
      let row = t.layouts[int part.plain]
      if row.flags & (placement.LINK | placement.SLICE) != 0 || row.state & placement.NESTED_LINKS != 0 || row.shape == placement.FIXED && row.flags & placement.NONPLAIN != 0 then return "unsupported object payload"
      let desc = if input.scalar (scalar part.kind) then scalar part.kind else int imports.descriptors[int part.plain]
      if desc == 0 then return "missing object descriptor"
      op.imm = op.imm + desc
      if row.shape >= placement.SIZED then {
        let seq = if optional_array t part then instance.outer t part.a else part
        stride = stride_of t seq
        if stride == 0 then return "unsupported object tail"
        if id == input.OBJ_NEW && seq.plain != part.plain && (instance.outer t inferred[int arg]).plain == seq.plain then {
          let src = take s
          if !place_record f s imports part (int targets[int step.node]) 0 then return "object option capacity"
          let dst = s.stack[s.count - 1]
          aggregate.store_value f s dst (emit f s { op = CONST, ty = BOOL, imm = 1 })
          if !aggregate.replace_buffer f s imports.stackcopy (aggregate.address f s dst 8) src (aggregate.read f s src INT) stride false then return "object copy capacity"
        }
      }
      let why = schema_literal f s pool tree t part.plain false
      if why.len != 0 then return why
    }
  }
  if !memory.child_with f s imports.builtin[id] op stride then return "object call capacity"
  if id == input.OBJ_REF && copy depth != 0 && instance.stack_sequence (instance.through t inferred[int step.node]).kind then {
    let parent = tree.nodes[int stack[copy depth - 1].node]
    if parent.kind == parse.Index || parent.kind == parse.Field then {
      let data, count = aggregate.counted f s (take s)
      putwide s data count
    }
  }
  ""
}
