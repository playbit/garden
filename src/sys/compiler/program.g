-- Checked functions have dense IDs in reach order. Private names use
-- that order so two namespaces can both define the same bare name.
fn symbol obj ref arm64.object.File, id int -> int = {
  if id == 1 then return arm64.object.symbol obj "cell_main"
  var name = arr 16 byte
  var i = name.len
  var n = id
  while n > 0 {
    i = i - 1
    name[i] = byte (48 + n % 10)
    n = n / 10
  }
  name[i - 1] = 103
  let index = arm64.object.symbol obj name[i - 1..name.len]
  if index > 0 then obj.symbols[index].binding = -1
  index
}

fn inventory_symbols obj ref arm64.object.File, builtin view int = {
  use arm64.object
  if builtin[input.KVTS_RESET] != 0 then builtin[input.KVTS_RESET] = object.symbol obj "cell_kvts_reset"
  if builtin[input.KVTS_INSERT] != 0 then builtin[input.KVTS_INSERT] = object.symbol obj "cell_kvts_insert"
  if builtin[input.KVTS_BEGIN] != 0 then builtin[input.KVTS_BEGIN] = object.symbol obj "cell_kvts_begin"
  if builtin[input.KVTS_NEXT] != 0 then builtin[input.KVTS_NEXT] = object.symbol obj "cell_kvts_next"
  if builtin[input.KVTS_SELECTED] != 0 then builtin[input.KVTS_SELECTED] = object.symbol obj "cell_kvts_selected"
  if builtin[input.KVTS_PULL] != 0 then builtin[input.KVTS_PULL] = object.symbol obj "cell_kvts_pull"
  if builtin[input.KVTS_SNAPSHOT] != 0 then builtin[input.KVTS_SNAPSHOT] = object.symbol obj "cell_kvts_snapshot"
  if builtin[input.KVTS_FEED] != 0 then builtin[input.KVTS_FEED] = object.symbol obj "cell_kvts_feed"
  if builtin[input.KVTS_CANCEL] != 0 then builtin[input.KVTS_CANCEL] = object.symbol obj "cell_kvts_cancel"
}

fn record_symbols obj ref arm64.object.File, builtin view int = {
  use arm64.object
  builtin[input.RECORD_MOUNT] = object.symbol obj "cell_record_mount"
  builtin[input.RECORD_STAGE] = object.symbol obj "cell_record_stage"
  builtin[input.RECORD_EDIT] = object.symbol obj "cell_record_edit"
  builtin[input.RECORD_EDIT_READ] = object.symbol obj "cell_record_edit_read"
  builtin[input.RECORD_ADOPT] = object.symbol obj "cell_record_adopt"
  builtin[input.RECORD_WRITE] = object.symbol obj "cell_record_write"
  builtin[input.RECORD_READ] = object.symbol obj "cell_record_read"
  builtin[input.RECORD_HASH] = object.symbol obj "cell_record_hash"
  builtin[input.RECORD_HASH_STEP] = object.symbol obj "cell_record_hash_step"
  builtin[input.RECORD_FINISH] = object.symbol obj "cell_record_finish"
  builtin[input.RECORD_PUBLISH] = builtin[input.RECORD_FINISH]
  builtin[input.RECORD_RETRY] = object.symbol obj "cell_record_retry"
  builtin[input.RECORD_DROP] = object.symbol obj "cell_record_drop"
  builtin[input.RECORD_GRANT] = object.symbol obj "cell_record_grant"
  builtin[input.RECORD_MAP] = object.symbol obj "cell_record_map"
}

fn device_symbols obj ref arm64.object.File, builtin view int = {
  use arm64.object
  if builtin[input.REPLICA_ADAPT] != 0 then builtin[input.REPLICA_ADAPT] = object.symbol obj "app_replica_adapt"
  if builtin[input.REPLICA_IDENTIFY] != 0 then builtin[input.REPLICA_IDENTIFY] = object.symbol obj "cell_replica_identify"
  if builtin[input.REPLICA_RESTRICT] != 0 then builtin[input.REPLICA_RESTRICT] = object.symbol obj "app_replica_restrict"
  if builtin[input.REPLICA_SELECTED] != 0 then builtin[input.REPLICA_SELECTED] = object.symbol obj "cell_replica_selected"
  if builtin[input.REPLICA_UNWATCH] != 0 then builtin[input.REPLICA_UNWATCH] = object.symbol obj "cell_replica_unwatch"
  if builtin[input.REPLICA_LIMITS] != 0 then builtin[input.REPLICA_LIMITS] = object.symbol obj "cell_replica_limits"
  if builtin[input.REPLICA_RETIRE] != 0 then builtin[input.REPLICA_RETIRE] = object.symbol obj "cell_replica_retire"
  if builtin[input.REPLICA_OPEN] != 0 then builtin[input.REPLICA_OPEN] = object.symbol obj "cell_replica_open"
  if builtin[input.REPLICA_FLUSH] != 0 then builtin[input.REPLICA_FLUSH] = object.symbol obj "cell_replica_flush"
  if builtin[input.REPLICA_READ] != 0 then builtin[input.REPLICA_READ] = object.symbol obj "cell_replica_read"
  if builtin[input.REPLICA_WRITE] != 0 then builtin[input.REPLICA_WRITE] = object.symbol obj "cell_replica_write"
  if builtin[input.REPLICA_PUBLISH] != 0 then builtin[input.REPLICA_PUBLISH] = object.symbol obj "app_replica_publish"
  if builtin[input.REPLICA_USAGE] != 0 then builtin[input.REPLICA_USAGE] = object.symbol obj "cell_replica_usage"
  if builtin[input.REPLICA_ROOT] != 0 then builtin[input.REPLICA_ROOT] = object.symbol obj "cell_replica_root"
  if builtin[input.INPUT_WRITE] != 0 then builtin[input.INPUT_WRITE] = object.symbol obj "app_input_write"
  if builtin[input.INSTANCE_INSPECT] != 0 then builtin[input.INSTANCE_INSPECT] = object.symbol obj "app_inspect"
  if builtin[input.INSTANCE_IDENTITY] != 0 then builtin[input.INSTANCE_IDENTITY] = object.symbol obj "app_identity"
  if builtin[input.MAIL_OFFER] != 0 then builtin[input.MAIL_OFFER] = object.symbol obj "app_mail_offer"
  if builtin[input.CLIPBOARD_OPEN] != 0 then builtin[input.CLIPBOARD_OPEN] = object.symbol obj "app_clipboard_open"
  if builtin[input.INSTANCE_OPEN_BOOT] != 0 then builtin[input.INSTANCE_OPEN_BOOT] = object.symbol obj "app_instance_open_boot"
  if builtin[input.INSTANCE_START] != 0 then builtin[input.INSTANCE_START] = object.symbol obj "app_instance_start"
  if builtin[input.INSTANCE_START_PROGRAM] != 0 then builtin[input.INSTANCE_START_PROGRAM] = object.symbol obj "app_instance_start"
  if builtin[input.INSTANCE_STOP] != 0 then builtin[input.INSTANCE_STOP] = object.symbol obj "app_instance_stop"
  if builtin[input.INSTANCE_SPACES] != 0 then builtin[input.INSTANCE_SPACES] = object.symbol obj "app_instance_spaces"
  if builtin[input.INSTANCE_CHANGES] != 0 then builtin[input.INSTANCE_CHANGES] = object.symbol obj "app_instance_changes"
  if builtin[input.SPACE_READ] != 0 then builtin[input.SPACE_READ] = object.symbol obj "cell_space_read"
  if builtin[input.SPACE_WRITE] != 0 then builtin[input.SPACE_WRITE] = object.symbol obj "cell_space_write"
  if builtin[input.CACHE_ASSETS] != 0 then builtin[input.CACHE_ASSETS] = object.symbol obj "app_cached_assets"
  if builtin[input.CACHE_READ] != 0 then builtin[input.CACHE_READ] = object.symbol obj "cell_cached_program"
  if builtin[input.DISPLAY_INFO] != 0 then builtin[input.DISPLAY_INFO] = object.symbol obj "app_display_info"
  if builtin[input.DISPLAY_MAP] != 0 then builtin[input.DISPLAY_MAP] = object.symbol obj "app_display_map"
  if builtin[input.DISPLAY_PRESENT] != 0 then builtin[input.DISPLAY_PRESENT] = object.symbol obj "app_display_present"
  if builtin[input.DISPLAY_FRAMES] != 0 then builtin[input.DISPLAY_FRAMES] = object.symbol obj "app_display_frames"
  if builtin[input.INPUT_CARET] != 0 then builtin[input.INPUT_CARET] = object.symbol obj "app_input_caret"
  if builtin[input.INPUT_EVENTS] != 0 then builtin[input.INPUT_EVENTS] = object.symbol obj "app_input_events"
}

fn support obj ref arm64.object.File, p ref input.Program = {
  use arm64.object
  obj.trap = object.symbol obj "app_failure"
  p.quit = object.symbol obj "app_exit"
  if p.table.end > 0 then {
    p.move = object.symbol obj "memmove"
    p.clear = object.symbol obj "memset"
    for i in layout.FIRST..p.table.types.len {
      if layout.dynamic p.table i then {
        p.stack = object.symbol obj "app_stack"
        p.stackcopy = object.symbol obj "app_stack_copy"
        p.tuple_part = object.symbol obj "app_tuple_part"
        p.idle = object.symbol obj "app_stack_idle"
        p.trim = object.symbol obj "app_stack_trim"
        if p.tasks then p.claim = object.symbol obj "app_claim_push"
        break
      }
    }
  }
  device_symbols obj p.builtin[0..p.builtin.len]
  inventory_symbols obj p.builtin[0..p.builtin.len]
  if p.records then record_symbols obj p.builtin[0..p.builtin.len]
  p.builtin[input.WAIT_UNTIL] = object.symbol obj "app_wait_until"
  p.builtin[input.WALLTIME] = object.symbol obj "app_walltime"
  p.builtin[input.RANDOM] = object.symbol obj "app_random"
  p.builtin[input.ERASE] = object.symbol obj "cell_erase"
  for id in 1..p.count + 1 {
    if p.functions[id].scrub then {
      p.scrub_call = object.symbol obj (if p.tasks then "app_scrub_call" else "cell_scrub_call")
      break
    }
  }
  p.builtin[input.SHA] = object.symbol obj "sha256"
  p.builtin[input.AES] = object.symbol obj "aes_encrypt"
  p.builtin[input.GHASH] = object.symbol obj "ghash_multiply"
  p.builtin[input.ENCODE] = object.symbol obj "app_encode"
  p.builtin[input.DECODE] = object.symbol obj "app_decode"
  p.builtin[input.MEM_CREATE] = object.symbol obj "app_mem_create"
  p.builtin[input.MEM_SIZE] = object.symbol obj "app_mem_size"
  p.builtin[input.MEM_READ] = object.symbol obj "app_mem_read"
  p.builtin[input.MEM_WRITE] = object.symbol obj "app_mem_write"
  p.builtin[input.MEM_MAP] = object.symbol obj "app_mem_map"
  p.builtin[input.CAP_CLONE] = object.symbol obj "app_cap_clone"
  if p.builtin[input.OBJ_NEW] != 0 then p.builtin[input.OBJ_NEW] = object.symbol obj "app_object_new"
  if p.builtin[input.OBJ_OPEN] != 0 then p.builtin[input.OBJ_OPEN] = object.symbol obj "app_object_open"
  if p.builtin[input.OBJ_MOVE] != 0 then p.builtin[input.OBJ_MOVE] = object.symbol obj "cell_obj_move"
  if p.builtin[input.OBJ_REF] != 0 then p.builtin[input.OBJ_REF] = object.symbol obj "cell_obj_ref"
  p.builtin[input.CAP_DROP] = object.symbol obj (if p.children then "app_owner_drop" else "app_cap_drop")
  p.ready = object.symbol obj "app_root_ready"
  p.argument = object.symbol obj (if p.direction >= 4 then "app_grants" else "app_argument")
  p.start = object.symbol obj "app_child"
  p.is_root = object.symbol obj "app_is_root"
  p.forkcell = object.symbol obj "app_cell_spawn"
  p.spawnprog = object.symbol obj "app_program"
  p.builtin[input.WAIT_CELL] = object.symbol obj "app_wait_cell"
  p.newtask = object.symbol obj "app_coro_spawn"
  p.taskarg = object.symbol obj "app_coro_arg"
  p.taskrecord = object.symbol obj "app_task_record"
  p.taskholder = object.symbol obj "app_task_holder"
  p.taskpart = object.symbol obj "app_task_part"
  p.awaitparts = object.symbol obj "app_await_parts"
  p.builtin[input.YIELD_TASK] = object.symbol obj "app_yield"
  p.builtin[input.WAIT_TASK] = object.symbol obj "app_await"
  if p.builtin[input.PACKED_CHANNEL] != 0 then p.builtin[input.PACKED_CHANNEL] = object.symbol obj "app_packed_channel"
  if p.builtin[input.RECV_PACKED] != 0 then p.builtin[input.RECV_PACKED] = object.symbol obj "app_recv_packed"
  if p.builtin[input.SIZED_CHANNEL] != 0 then p.builtin[input.SIZED_CHANNEL] = object.symbol obj "app_sized_channel"
  if p.builtin[input.SEND_SIZED] != 0 then p.builtin[input.SEND_SIZED] = object.symbol obj "app_send_sized"
  if p.builtin[input.RECV_SIZED] != 0 then p.builtin[input.RECV_SIZED] = object.symbol obj "app_recv_sized"
  p.builtin[input.ARRAY_CHANNEL] = object.symbol obj "app_array_channel"
  p.builtin[input.FIXED_CHANNEL] = object.symbol obj "app_fixed_channel"
  p.builtin[input.WIRE_CHANNEL] = object.symbol obj "app_wire_channel"
  p.builtin[input.CHANNEL_PAIR] = object.symbol obj "app_channel"
  mail_symbols obj p.builtin[0..p.builtin.len]
  p.builtin[input.RECV_PACKET] = object.symbol obj "app_recv_packet"
  p.builtin[input.SPLIT_MAILBOX] = object.symbol obj "app_split"
  p.builtin[input.RECV_TYPED] = object.symbol obj "app_recv_typed"
  p.builtin[input.SEND_PACKED] = object.symbol obj "app_send_packed"
  if p.builtin[input.SEND_ARRAY] != 0 then p.builtin[input.SEND_ARRAY] = object.symbol obj "app_send_array"
  if p.builtin[input.RECV_ARRAY] != 0 then p.builtin[input.RECV_ARRAY] = object.symbol obj "app_recv_array"
  p.builtin[input.SEND_BYTES] = object.symbol obj "app_send_bytes"
  p.builtin[input.RECV_BYTES] = object.symbol obj "app_recv_bytes"
  p.builtin[input.LEND] = object.symbol obj "app_offer"
  p.builtin[input.WAIT_LOAN] = object.symbol obj "app_wait_loan"
  p.builtin[input.SEND_RAW] = object.symbol obj "app_sendraw"
  p.builtin[input.RECV_FLAT] = object.symbol obj "app_recv_flat"
  p.builtin[input.CHECK_LINKS] = object.symbol obj "app_check_links"
  if p.builtin[input.SELECT_SIZED] != 0 then p.builtin[input.SELECT_SIZED] = object.symbol obj "app_select_sized"
  p.builtin[input.SEND_RECORD] = object.symbol obj "app_send_record"
  p.builtin[input.RECV_RECORD] = object.symbol obj "app_recv_record"
  p.builtin[input.SEND_WORD] = object.symbol obj "app_send"
  p.builtin[input.RECV_WORD] = object.symbol obj "app_recv"
  select_symbols obj p.builtin[0..p.builtin.len]
  p.builtin[input.OUT] = object.symbol obj "app_write"
  p.builtin[input.HZ] = object.symbol obj "app_hz"
  p.builtin[input.TICKS] = object.symbol obj "app_ticks"
  p.builtin[input.CLOCK] = object.symbol obj "app_monotime"
  p.builtin[input.NOP] = object.symbol obj "app_nop"
  p.builtin[input.PUSH] = object.symbol obj "app_push_nop"
  p.builtin[input.FLUSH] = object.symbol obj "app_flush"
  p.builtin[input.PUSHWRITE] = object.symbol obj "app_push_write"
  p.builtin[input.ENDPRINT] = object.symbol obj "app_print_flush"
  p.printers[input.BOOL] = object.symbol obj "app_print_bool"
  p.printers[input.STR] = object.symbol obj "app_print_bytes"
  p.printers[input.F64] = object.symbol obj "app_print_float"
  p.printers[input.F32] = p.printers[input.F64]
  let signed = object.symbol obj "app_print_int"
  let unsigned = object.symbol obj "app_print_uint"
  for i in 1..p.printers.len {
    if input.signed i then p.printers[i] = signed
    if input.unsigned i then p.printers[i] = unsigned
  }
}

-- An explicit reference to a prelude printer shares its G buffer
-- with print. Even a dead tail counts. A custom prelude without a
-- buffer supplies its own printers too.
fn source_print tree ref types.Source -> bool = {
  var flush = false
  var storage = false
  for member in tree.program {
    let d = tree.definitions[int member]
    if d.ns != 1 then continue
    let name = tree.input.source[d.name..d.end]
    if lex.same name "printbuf" then storage = true
    if lex.same name "printflush" then flush = true
  }
  if flush && !storage then return true
  for member in tree.program {
    let d = tree.definitions[int member]
    if d.ns == 1 then continue
    let end = if int member + 1 < tree.definitions.len then tree.definitions[int member + 1].token else tree.input.tokens.len
    for i in d.token..end {
      let target = tree.refs[i]
      if target == 0 || target >= 0x80000000 then continue
      let refd = tree.definitions[types.member tree.definitions (target - 1)]
      if refd.ns != 1 then continue
      let word = tree.input.source[refd.name..refd.end]
      if word.len > 5 && lex.same word[0..5] "print" then return true
    }
  }
  false
}

-- Keep function indices until discovery has numbered every call.
-- Implicit calls cannot select a specialization by name.
fn printer_functions tree ref types.Source, functions slice instance.Function, printers view int = {
  for i in 1..functions.len {
    if functions[i].arity != 0 then continue
    let d = tree.definitions[int functions[i].member]
    if d.ns != 1 then continue
    let name = tree.input.source[d.name..d.end]
    for j in 0..printers.len { if lex.same name (resolve.printer_name j) then printers[j] = i }
  }
}

-- Room is the caller's to check.
fn text pool ref ssa.Pool, bytes str = {
  std.blit pool.bytes[pool.n..pool.n + bytes.len] bytes
  pool.n = pool.n + bytes.len + 1
  pool.bytes[pool.n - 1] = 0
}

-- Store a key and its full schema consecutively in the literal pool.
-- The schema digest alone cannot describe an earlier stored layout.
-- The type and the full name after them are for the warning of a
-- development start (lang/native/persist.c drop). A frozen closure has
-- no line of the source tree to give.
fn persistent pool ref ssa.Pool, tree ref types.Source, t ref types.Table, member u32, prefix str, ty u32, g ref ssa.source.Global -> str = {
  let space, key = placement.key tree prefix member
  if space.len != 0 && g.space == 0 then return "missing bound storage"
  let row = t.layouts[int ty]
  if row.flags & (placement.HANDLE | placement.REFERENCE) != 0 then return "unsupported persistent layout"
  var schema = shape.Writer { }
  shape.write schema t tree ty true
  if schema.failed || schema.invalid || t.error.len != 0 then return "invalid persistent schema"
  var named = describe.Text { }
  describe.write named t tree ty
  let d = tree.definitions[int member]
  let name = tree.input.source[d.name..d.end]
  let size = key.len + schema.bytes.len + named.bytes.len + name.len + 3
  if !ssa.fits pool size then return "literal pool capacity"
  g.name = u32 pool.n
  g.length = u16 key.len
  g.schema_len = u16 schema.bytes.len
  g.size = row.size
  ssa.extend pool size
  text pool key
  std.blit pool.bytes[pool.n..pool.n + schema.bytes.len] schema.bytes[0..schema.bytes.len]
  pool.n = pool.n + schema.bytes.len
  text pool named.bytes[0..named.bytes.len]
  text pool name
  ""
}

-- Bind SDK printers only when their prelude closures match.
-- The initializer can have the payload type of an option.
-- Keep its declared destination alongside the expression types.
fn globals obj ref arm64.object.File, pool ref ssa.Pool, tree ref types.Source, t ref types.Table, imports ref ssa.source.Imports, offsets ref buffer ssa.source.Global, inferred view u32, prefix str -> str = {
  var signed = 0
  var unsigned = 0
  var stacks = u32 0
  for member in tree.program {
    let d = tree.definitions[int member]
    let decl = tree.nodes[int d.node]
    let name = tree.input.source[d.name..d.end]
    if decl.kind == parse.Global || decl.kind == parse.Persist then {
      use ssa.source
      if !imports.source_print && d.ns == 1 && (lex.same name "printlen" || lex.same name "printbuf") then {
        if decl.b != 0 then return "unsupported application global"
        continue
      }
      inferred[int d.node] = instance.field_type t tree decl 0
      let item = instance.outer t inferred[int d.node]
      if t.error.len != 0 then return "unsupported application global"
      var alignment = 0
      var size = 0
      if decl.kind == parse.Persist && t.layouts[int item.plain].shape >= placement.SIZED then {
        if imports.objects == 32 then return "persistent object capacity"
        imports.objects = imports.objects + 1
        offsets[int member].mapped = true
        alignment = 8
        size = 8
      } else if decl.kind == parse.Persist && t.layouts[int item.plain].flags & placement.SLICE != 0 then {
        stacks = stacks + 1
        offsets[int member].stack = stacks
        offsets[int member].descriptor = if item.kind == types.Slice && (instance.outer t item.a).kind == types.Byte then input.STR else int imports.descriptors[int item.plain]
        if offsets[int member].descriptor == 0 then return "missing root descriptor"
        alignment = 8
        size = 8
      } else if item.kind == types.Buffer || source.stack_record t item && decl.kind == parse.Global && decl.b == 0 then {
        if item.kind == types.Buffer then {
          if source.stride_of t item == 0 then return "unsupported global buffer"
        }
        stacks = stacks + 1
        offsets[int member].stack = stacks
        alignment = 8
        size = 8
      } else if source.inline_array item.kind then {
        size = source.inline_size imports tree t item
        if size == 0 || int item.plain >= t.layouts.len then return "unsupported global array"
        alignment = int t.layouts[int item.plain].alignment
        if alignment == 0 then return "missing array layout"
      } else if source.optional_handle t item && decl.kind == parse.Global && decl.b == 0 then {
        alignment = 8
        size = 16
      } else if item.kind == types.Optional then {
        alignment = source.payload_offset t item
        size = source.option_size t item
      } else if item.kind == types.Named then {
        let bytes, _, width = source.field_layout imports tree t item 0
        alignment = width
        size = bytes
      } else if item.kind == types.Slice && (instance.outer t item.a).kind == types.Byte || item.kind == types.View && source.stride_of t item != 0 && decl.b == 0 && decl.kind == parse.Global then {
        alignment = 8
        size = 16
      } else {
        let ty = source.scalar item.kind
        if ty != input.BOOL && !input.numeric ty then return "unsupported application global"
        alignment = input.width ty / 8
        size = alignment
      }
      if size == 0 then return "unsupported application global"
      let global_slot = ref offsets[int member]
      if decl.kind == parse.Persist then {
        if decl.b != 0 then global_slot.space = source.namespace_mask tree imports.spaces decl.b
        let why = persistent pool tree t member prefix item.plain global_slot
        if why.len != 0 then return why
        if decl.b == 0 then {
          imports.roots = imports.roots + 1
          if imports.documents then global_slot.document = imports.roots
        }
      } else if decl.b != 0 then {
        global_slot.name = u32 pool.n
        let word = source.fault_name tree decl
        if !ssa.fits pool (word.len + 1) then return "literal pool capacity"
        ssa.extend pool word.len
        std.blit pool.bytes[pool.n..pool.n + word.len] word
        pool.bytes[pool.n + word.len] = 0
        pool.n = pool.n + word.len + 1
      }
      obj.bss = layout.round obj.bss alignment
      if size > linker.MAX - obj.bss then return "global storage capacity"
      global_slot.offset = u32 (obj.bss + 1)
      obj.bss = obj.bss + size
      if !instance.has_zero t tree inferred[int d.node] true then {
        if decl.b == 0 || t.error.len != 0 then return "missing global initializer"
        if obj.bss == linker.MAX then return "global storage capacity"
        global_slot.ready = u32 obj.bss
        obj.bss = obj.bss + 1
      }
    } else if decl.kind == parse.Constant && tree.nodes[int decl.b].kind == parse.Blob then {
      let word = types.spelling tree tree.nodes[int decl.b]
      if let digest = std.base58.decode32 word[1..word.len - 1] then {
        for slot in 0..imports.assets {
          if lex.same digest pool.bytes[slot * 32..(slot + 1) * 32] then {
            offsets[int member].offset = u32 (slot + 1)
            break
          }
        }
      }
      if offsets[int member].offset == 0 then return "missing asset ID"
    } else if !imports.source_print && d.ns == 1 && decl.kind == parse.Function then {
      use arm64.object
      if lex.same name "printflush" && lex.same d.hash (sourceof printflush) then imports.builtin[input.ENDPRINT] = object.symbol obj "app_print_flush"
      if lex.same name "printbytes" && lex.same d.hash (sourceof printbytes) then imports.printers[input.STR] = object.symbol obj "app_print_bytes"
      if lex.same name "printbool" && lex.same d.hash (sourceof printbool) then imports.printers[input.BOOL] = object.symbol obj "app_print_bool"
      if lex.same name "printfloat" && lex.same d.hash (sourceof printfloat) then imports.printers[input.F64] = object.symbol obj "app_print_float"
      if lex.same name "printint" && lex.same d.hash (sourceof printint) then signed = object.symbol obj "app_print_int"
      if lex.same name "printuint" && lex.same d.hash (sourceof printuint) then unsigned = object.symbol obj "app_print_uint"
    }
  }
  imports.printers[input.F32] = imports.printers[input.F64]
  for i in 1..imports.printers.len {
    if input.signed i then imports.printers[i] = signed
    if input.unsigned i then imports.printers[i] = unsigned
  }
  ""
}

-- G forbids recursion. The sum bounds every direct call chain.
-- Reserve 16 KiB of each 64 KiB task stack for the pinned helpers.
-- Keep the sorted IDs in one read-only table at the start of the
-- literal pool. The flat linker publishes these exact bytes.
type Usage = rec
  reads u32,
  first_write int,
  base int,
  need int,
  frame int,
  caller int,
  cursor int,
  peak int,
  task bool,
  home bool,
  on_task bool,
  child bool,
  named bool,
  original int,
  next int,
  relative int,
  height int,
  done bool

-- The checked call graph is acyclic. Walk it in postorder, recording
-- the largest callee path once per function. Spawn starts a fresh
-- stack and does not add the target's frame to its caller's peak.
-- Reserve 16 KiB for runtime calls within SYS_STACK_SIZE (1 MiB).
-- A selected child runs below cell_main's dispatcher. All spawned
-- tasks in a program reuse pool runs of the same whole-page size.
fn stacks data str, p ref input.Program, paths view Usage, pool ref ssa.Pool -> str = {
  for root in 1..paths.len {
    if paths[root].done then continue
    var id = root
    while id != 0 {
      let here = ref paths[id]
      if here.cursor == 0 then here.cursor = p.functions[id].start + 1
      let op = input.read data here.cursor
      if op.op == input.ENDFN then {
        here.peak = here.peak + here.frame
        here.done = true
        id = here.caller
        continue
      }
      if op.op == input.CALL then {
        let target = ref paths[op.id]
        if !target.done then {
          if target.cursor != 0 then return "recursive native call"
          target.caller = id
          id = op.id
          continue
        }
        if here.peak < target.peak then here.peak = target.peak
      } else if op.op == input.SPAWN then paths[op.id].task = true
      here.cursor = here.cursor + 1
    }
  }
  var bytes = 64 * 1024
  for i in 1..paths.len {
    let dispatcher = if p.functions[i].child != 0 then paths[1].frame else 0
    var need = paths[i].peak + 16 * 1024
    if paths[i].task then {
      let sig = ref p.functions[i]
      let result = p.table.types[sig.result]
      if layout.aggregate p.table sig.result && result.size > 64 then need = need + layout.round result.size 16
      for j in 0..sig.n {
        let ty = sig.params[j]
        if layout.aggregate p.table ty then need = need + layout.round p.table.types[ty].size 16
      }
    }
    if need + dispatcher > 1024 * 1024 then return "cell stack capacity"
    if paths[i].task && bytes < need then bytes = layout.round need 4096
  }
  if p.tasks then store pool.bytes p.task_bytes bytes
  ""
}

-- Both input paths put the sorted blob IDs at pool offset zero.
-- The linker publishes the table including its count and signature.
fn finish_assets obj ref arm64.object.File, pool ref ssa.Pool, count int -> bool = {
  let bytes = count * 32
  obj.assets = bytes + 16
  std.blit pool.bytes[bytes..bytes + 8] "GRNAS02\0"
  store pool.bytes (bytes + 8) count
  pool.n = obj.assets
  linker.metadata { assets = pool.bytes[0..pool.n] }
}

-- A scrub body also enters the C and assembly scrub wrappers.
-- Private records own the default store even when there are no roots.
-- The root's type and full name follow, as persistent stores them.
fn encode obj ref arm64.object.File, pool ref ssa.Pool, data str -> str = {
  use arm64.object
  var p = input.Program { }
  let error = input.discover data p
  if error.len != 0 then return error
  for i in 1..p.count + 1 { if symbol obj i != i then return "function symbol capacity" }
  obj.bss = p.bss
  if p.catalog > 0 then {
    for i in 0..18 { store obj.catalog (8 * i) (input.read data (p.catalog + i)).imm }
    if load u16 obj.catalog 74 != u16 (if p.direction >= 4 then 1 else 4 * p.direction) then return "wrong program direction"
    if !linker.metadata { program = obj.catalog[0..140] } then return "bad metadata"
  }
  if p.assets > 0 then {
    let bytes = 32 * p.assets
    if pool.n != 0 then return "nonempty literal pool"
    ssa.extend pool (bytes + 16)
    for i in 0..bytes / 8 {
      store pool.bytes (8 * i) (input.read data (p.table.end - bytes / 8 + i)).imm
    }
    if !finish_assets obj pool p.assets then return "bad metadata"
    p.builtin[input.REGISTER_BLOBS] = object.symbol obj "app_assets"
    p.builtin[input.GET_BLOB] = object.symbol obj "app_blob"
  }
  if p.spaces > 0 then {
    obj.spaces = p.space_len
    ssa.extend pool (obj.spaces + 7)
    for i in 0..(obj.spaces + 7) / 8 {
      store pool.bytes (pool.n + 8 * i) (input.read data (p.spaces + i)).imm
    }
    let spec = pool.bytes[pool.n..pool.n + obj.spaces]
    var entries = 1
    for i in 2..p.count + 1 { if p.functions[i].child != 0 then entries = i + 1 }
    if !linker.access spec || int (load u32 spec 4) != entries then return "bad namespace table"
    var reads = load u32 spec 8
    if reads & 1 == 0 || load u32 spec 12 != 1 then return "bad namespace access"
    p.functions[1].reads = reads
    for i in 1..entries {
      let row = load u32 spec (8 + i * 8)
      let writes = load u32 spec (12 + i * 8)
      if p.functions[i].child > input.CHILD_NAMED then {
        if row & 1 == 0 || writes != 1 then return "bad child access"
        p.functions[i].reads = row
        reads = reads | row
      } else if row != 0 || writes != 0 then return "bad child access"
    }
    for i in 1..p.ng + 1 {
      if reads & u32 1 << u32 p.globals[i].space == 0 then return "unbound root"
    }
    pool.n = pool.n + obj.spaces
    if p.last_bound > 0 then {
      p.snapshot = object.symbol obj "app_snapshot_begin"
      p.release_snapshot = object.symbol obj "app_snapshot_end"
    }
  }
  obj.writer = p.records && obj.spaces == 0
  for i in 1..p.ng + 1 {
    let g = ref p.globals[i]
    if g.name == 0 then continue
    if g.schema != 0 && p.rootread == 0 then {
      if p.records then return "private records and persistent roots need separate stores"
      p.rootread = object.symbol obj "app_root_read"
      p.commit = object.symbol obj (if p.children then "app_owner_commit" else "app_commit")
      obj.writer = obj.spaces == 0
    }
    let index = g.name
    let n = g.length
    ssa.extend pool n
    g.name = pool.n
    for j in 0..(n + 7) / 8 {
      store pool.bytes (pool.n + j * 8) (input.read data (index + 1 + j)).imm
    }
    pool.bytes[pool.n + n] = 0
    pool.n = pool.n + n + 1
    if g.schema != 0 then {
      let source = g.schema
      ssa.extend pool g.schema_len
      g.schema = pool.n
      for j in 0..(g.schema_len + 7) / 8 {
        store pool.bytes (pool.n + j * 8) (input.read data (source + 1 + j)).imm
      }
      pool.n = pool.n + g.schema_len
      var next = source + 1 + (g.schema_len + 7) / 8
      for _ in 0..2 {
        let len = (input.read data next).id
        ssa.extend pool len
        for j in 0..(len + 7) / 8 {
          store pool.bytes (pool.n + j * 8) (input.read data (next + 1 + j)).imm
        }
        pool.bytes[pool.n + len] = 0
        pool.n = pool.n + len + 1
        next = next + 1 + (len + 7) / 8
      }
    }
  }
  for i in 1..p.count + 1 {
    let sig = ref p.functions[i]
    if sig.arg_shape != 0 then {
      let index = sig.arg_shape
      sig.arg_len = (input.read data index).id
      ssa.extend pool sig.arg_len
      sig.arg_shape = pool.n
      for j in 0..(sig.arg_len + 7) / 8 {
        store pool.bytes (pool.n + j * 8) (input.read data (index + 1 + j)).imm
      }
      pool.n = pool.n + sig.arg_len
    }
    if sig.stacks == 0 && sig.child == 0 then continue
    let marker = sig.start + 1
    let n = (input.read data marker).id
    ssa.extend pool n
    sig.task_name = pool.n
    for j in 0..(n + 7) / 8 {
      store pool.bytes (pool.n + j * 8) (input.read data (marker + 1 + j)).imm
    }
    pool.bytes[pool.n + n] = 0
    pool.n = pool.n + n + 1
  }
  if p.tasks then {
    ssa.extend pool 8
    p.task_bytes = pool.n
    pool.n = pool.n + 8
  }
  support obj p
  if !holders.prepare obj p pool then return "holder layout capacity"
  if obj.failed then return "support symbol capacity"
  var paths = buffer Usage
  push paths Usage { }
  var f = ssa.Func { }
  for i in 1..p.count + 1 {
    let why = ssa.lower f data p pool i false
    if why.len > 0 then {
      print "native function " i " failed: " why "\n"
      return why
    }
    if !object.add obj f i then {
      print "native function " i " blocks " f.nb " values " f.nv " failed to encode\n"
      return "app encoding failed"
    }
    let wrapper = if p.functions[i].scrub then 64 else 0
    push paths Usage { frame = obj.frame + wrapper }
  }
  stacks data p paths pool
}

-- Install just the differing operand types for one walk.
-- A second swap restores the shared types for the next instance.
fn swap_operands t ref types.Table, f instance.Function, inferred view u32 = {
  for i in int f.first_operand..int f.end_operand {
    let operand = ref t.operands[i]
    let saved = inferred[int operand.node]
    inferred[int operand.node] = operand.ty
    operand.ty = saved
  }
}

-- Refill the same scratch slots before discovery and lowering.
-- A generic body can call a different instance at the same node.
-- As in code.digest, look up the target after nominal erasure.
fn specialize q ref instance.Queue, t ref types.Table, f instance.Function, sites slice instance.Call, inferred view u32, targets view u32, symbols slice u32 = {
  if f.arity == 0 then return
  swap_operands t f inferred
  for edge in sites[f.first..f.end] {
    if edge.node == 0 then continue
    let id = instance.structural_target q t f edge.target
    if id == 0 then return
    targets[int edge.node] = if symbols.len == 0 then id else symbols[int id - 1]
  }
}

-- A suspended call keeps the caller's data stacks live. Measure
-- each possible root from its callees before assigning any slots.
fn heights functions slice instance.Function, order slice int, postorder slice u16, paths view Usage, symbols slice u32, calls slice ssa.source.Edge = {
  for index in postorder {
    let id = int symbols[int index]
    if id == 0 then continue
    var above = 0
    for edge in calls[paths[id].cursor..paths[id + 1].cursor] {
      let child = int edge.target
      if child >= ssa.source.SPAWNED || !functions[order[child - 1]].suspends then continue
      if above < paths[child].height then above = paths[child].height
    }
    let own = functions[int index].stacks
    paths[id].height = above + (if own > paths[id].need then own else paths[id].need)
  }
}

-- Calls and tasks run in this cell. A child has its own table.
-- A named child also needs named ancestors. Propagate both facts
-- to a fixed point, including cycles through spawn.
fn child_names paths view Usage, calls slice ssa.source.Edge, initial u32, first_body_call int = {
  var startup = initial
  var changed = true
  while changed {
    changed = false
    for call in calls[0..first_body_call] { startup = startup | paths[int call.target].reads }
    for i in 1..paths.len - 1 {
      let id = paths.len - 1 - i
      var reads = paths[id].reads | startup
      var named = paths[id].named
      for edge in calls[paths[id].cursor..paths[id + 1].cursor] {
        let target = paths[int edge.target % ssa.source.SPAWNED]
        if int edge.target < ssa.source.CHILD then reads = reads | target.reads
        if target.named then named = true
      }
      if reads != 0 then named = true
      if reads != paths[id].reads || named != paths[id].named then changed = true
      paths[id].reads = reads
      paths[id].named = named
    }
  }
}

-- The same checked function can be called directly and on several
-- task stacks. Its stack addresses depend on the root's reservation
-- and the caller's offset. Share discovery and specialize only code
-- and relocations. Keep the original breadth-first symbol order.
fn bodies functions slice instance.Function, original slice int, templates view Usage, calls slice ssa.source.Edge, order ref buffer int, paths ref buffer Usage, edges ref buffer ssa.source.Edge -> str = {
  push paths Usage { }
  push paths Usage { original = 1, need = templates[1].need }
  push order 0
  templates[1].next = 1
  var index = 1
  while index < paths.len {
    let caller = paths[index]
    paths[index].cursor = edges.len
    let origin = caller.original
    let own = functions[order[index - 1]].stacks
    for edge in calls[templates[origin].cursor..templates[origin + 1].cursor] {
      let kind = int edge.target / ssa.source.SPAWNED * ssa.source.SPAWNED
      let target = int edge.target - kind
      let number = original[target - 1]
      var height = 0
      var relative = 0
      if kind != 0 then {
        height = templates[target].height
        if height > input.STACKS then return "coroutine stack capacity"
      } else if caller.height > 0 && functions[number].suspends then {
        height = caller.height
        relative = caller.relative + (if own > caller.need then own else caller.need)
      }
      var id = templates[target].next
      while id != 0 && (paths[id].height != height || paths[id].relative != relative) {
        id = paths[id].next
      }
      if id == 0 then {
        if order.len == input.FUNCTIONS then return "function capacity"
        id = paths.len
        push paths Usage { original = target, next = templates[target].next, need = templates[target].need, relative = relative, height = height }
        templates[target].next = id
        push order number
      }
      if kind == ssa.source.CHILD then paths[id].child = true else if kind == ssa.source.SPAWNED then paths[id].task = true
      push edges ssa.source.Edge { edge.node, u16 (id + kind) }
    }
    index = index + 1
  }
  push paths Usage { cursor = edges.len }
  ""
}

-- The end of the static stacks that main and its suspending calls can
-- hold while they wait. Only a suspending body calls another.
fn held_stacks functions slice instance.Function, order slice int, ordered slice int, paths view Usage, callees slice ssa.source.Edge, first_body_call int -> int = {
  var held = 0
  for i in 0..ordered.len {
    let id = ordered[ordered.len - 1 - i]
    if paths[id].height != 0 || !functions[order[id - 1]].suspends then continue
    let end = paths[id].base + paths[id].need
    if held < end then held = end
    let start = if id == 1 then first_body_call else paths[id].cursor
    for edge in callees[start..paths[id + 1].cursor] {
      let child = int edge.target
      if child >= ssa.source.SPAWNED || !functions[order[child - 1]].suspends then continue
      if paths[child].base < end then paths[child].base = end
    }
  }
  held
}

-- Static callers run below every private allocation. A task
-- still needs room for the static helpers it calls synchronously.
-- They can run whenever main waits, so they begin above all it can hold.
-- A spawned cell gets its own set of static stacks, and no main waits
-- there, so this holds only for the tasks that main's own cell starts.
fn stack_ranges globals int, message bool, functions slice instance.Function, order slice int, ordered slice int, paths view Usage, callees slice ssa.source.Edge, first_body_call int -> int, str = {
  var count = globals
  for call in callees[0..first_body_call] {
    if int call.target >= ssa.source.SPAWNED then return 0, "spawn in initializer"
    if message then paths[int call.target].base = 1
    paths[int call.target].home = true
  }
  paths[1].home = true
  let held = held_stacks functions order ordered paths callees first_body_call
  for i in 0..ordered.len {
    let id = ordered[ordered.len - 1 - i]
    let f = functions[order[id - 1]]
    if paths[id].base < f.base then paths[id].base = f.base
    let on_task = paths[id].on_task
    if on_task && paths[id].base < held then paths[id].base = held
    let end = paths[id].base + (if paths[id].height == 0 then paths[id].need else 0)
    if globals + end > input.STACKS then return 0, "data stack capacity"
    if count < globals + end then count = globals + end
    let start = if id == 1 then first_body_call else paths[id].cursor
    for edge in callees[start..paths[id + 1].cursor] {
      if int edge.target >= ssa.source.CHILD then continue
      let child = int edge.target % ssa.source.SPAWNED
      if paths[child].base < end then paths[child].base = end
      if paths[id].home then paths[child].home = true
      let spawned = int edge.target >= ssa.source.SPAWNED
      if if spawned then paths[id].home else on_task && functions[order[child - 1]].suspends then paths[child].on_task = true
    }
  }
  count, ""
}

-- Use placement's callee-first order to bound the stack. The
-- checked stack budget includes calls in dead suffixes, even when
-- SSA emits no instructions for them. An argument that always
-- returns stops discovery before the call and later arguments.
-- Offset zero is valid. Reserve zero in the index for definitions
-- without application storage, including the SDK printer globals.
-- The entry also calls the initializers' helpers. Placement can
-- visit those as independent roots, so finish the entry last.
-- Callers precede callees in reverse postorder. Every callee
-- needs disjoint data stacks above its deepest caller.
-- Initializers finish before main takes its local stacks.
-- A generic assignment can retarget a local in one instance
-- and write through a reference in another. Replay just this
-- instance's positions and address uses in the shared scratch.
-- An argument may return before its checked call emits a relocation.
-- The runtime table includes types used only by a signature.
-- Every outlined callee depends only on earlier entries in the
-- original postorder. Insert it immediately before its caller.
fn entry obj ref arm64.object.File, pool ref ssa.Pool, t ref types.Table, tree ref types.Source, nodes_data ref buffer parse.Node, tokens_data ref buffer lex.Token, root int, q ref instance.Queue, programs slice hash.Identity, sites slice instance.Call, postorder slice u16, targets view u32, inferred view u32, identity str, fields slice u32, assets slice arr 32 byte -> str = {
  if t.parents.len != 0 then routes.finish t tree fields
  for index in 0..q.functions.len {
    let item = q.functions[index]
    if !item.live || item.blocks[0] == 0 then continue
    var refs_data = buffer u32
    let original = q.functions.len
    var owners = arr input.FUNCTIONS u16
    let issue = blocks.pack q t tree sites inferred targets nodes_data tokens_data refs_data owners[0..owners.len]
    if issue == blocks.BodyLimit then return "expanded body capacity"
    if issue == blocks.LocalLimit then return "expanded local capacity"
    if issue == blocks.MissingBinding then return "missing captured binding"
    if issue == blocks.ExpectedBlock then return "expected literal callback"
    var ordered = arr input.FUNCTIONS u16
    var used = 0
    for number in postorder {
      for j in original..q.functions.len {
        if owners[j] == number then {
          ordered[used] = u16 j
          used = used + 1
        }
      }
      ordered[used] = number
      used = used + 1
    }
    let start = tokens_data.len * 2
    let types_start = start + nodes_data.len
    let bodies = types_start + nodes_data.len
    let sites_start = bodies + q.functions.len
    var expanded = types.Source { parse.Input { tree.input.source, tokens_data[0..tokens_data.len] }, nodes_data[0..nodes_data.len], tree.definitions, refs_data[0..start], tree.program }
    return emit_entry obj pool t expanded root q programs sites ordered[0..used] refs_data[start..types_start] refs_data[types_start..bodies] identity fields assets refs_data[bodies..sites_start] refs_data[sites_start..refs_data.len]
  }
  emit_entry obj pool t tree root q programs sites postorder targets inferred identity fields assets targets[0..0] targets[0..0]
}

-- The entry receives a checked first message before binding its
-- parameter. Describe its byte layout and the attached owners together.
fn entry_layout pool ref ssa.Pool, imports ref ssa.source.Imports, tree ref types.Source, t ref types.Table, catalog ref ssa.source.Catalog, payload u32 -> str = {
  let row = t.layouts[int payload]
  if row.state < placement.COMPLETE || row.shape > placement.HELD || row.size == 0 || row.size > 4000 then return "unsupported application entry"
  if row.flags & (placement.REFERENCE | placement.LINK | placement.OBJECT) != 0 then return "unsupported application entry"
  if row.shape == placement.HELD then {
    imports.message_type = ssa.source.remember catalog t payload
    if imports.message_type < layout.FIRST then return "missing entry descriptor"
  }
  if row.flags & placement.HANDLE != 0 then {
    var slots = arr input.MESSAGE_FIELDS int
    var checked = false
    let roles = ssa.source.attachments imports tree t payload slots true checked
    if roles == 0 then return "unsupported entry attachments"
    imports.slots = slots
    imports.direction = roles
    imports.owner = payload
  }
  var schema = shape.Writer { message = true }
  shape.write schema t tree payload false
  if schema.failed || schema.invalid || t.error.len != 0 then return "invalid entry schema"
  if !ssa.fits pool schema.bytes.len then return "literal pool capacity"
  imports.message_size = int row.size
  imports.schema = pool.n
  imports.schema_len = schema.bytes.len
  ssa.extend pool schema.bytes.len
  std.blit pool.bytes[pool.n..pool.n + schema.bytes.len] schema.bytes[0..schema.bytes.len]
  pool.n = pool.n + schema.bytes.len
  ""
}

-- A child can receive one inline aggregate in addition to its words.
-- Its schema and endpoint offsets must agree at spawn and dispatch.
fn child_layout obj ref arm64.object.File, pool ref ssa.Pool, imports ref ssa.source.Imports, tree ref types.Source, t ref types.Table, plan ref ssa.source.TaskPlan -> str = {
  let owned = t.layouts[int plan.payload].flags & placement.HANDLE != 0
  if owned then {
    var checked = false
    if ssa.source.attachments imports tree t plan.payload plan.slots false checked == 0 then return "unsupported child attachments"
    for j in 0..plan.slots.len { if plan.slots[j] % 4 == 3 then return "unsupported child handle" }
  }
  var schema = shape.Writer { message = owned }
  shape.write schema t tree plan.payload false
  if schema.failed || schema.invalid || t.error.len != 0 || schema.bytes.len == 0 then return "invalid child schema"
  if !ssa.fits pool schema.bytes.len then return "child schema capacity"
  if imports.builtin[input.CHECK_LINKS] == 0 then imports.builtin[input.CHECK_LINKS] = arm64.object.symbol obj "app_check_links"
  plan.schema = pool.n
  plan.length = schema.bytes.len
  ssa.extend pool plan.length
  std.blit pool.bytes[pool.n..pool.n + plan.length] schema.bytes[0..plan.length]
  pool.n = pool.n + plan.length
  ""
}

-- A global owns its storage before the first expression runs.
-- The binary carries one access row per entry tag. A child opens
-- only its own table and the snapshots named by its reachable reads.
fn access_table obj ref arm64.object.File, pool ref ssa.Pool, tree ref types.Source, names slice u32, paths slice Usage, templates slice Usage -> bool = {
  var entries = 1
  for i in 2..paths.len - 1 { if paths[i].child then entries = i + 1 }
  var pos = 8 + entries * 8
  let bytes = layout.round (pos + names.len * 65) 4
  if bytes > 4096 || !ssa.fits pool bytes then return false
  ssa.extend pool bytes
  let table = pool.bytes[pool.n..pool.n + bytes]
  for i in 0..bytes { table[i] = 0 }
  store table 0 (u32 (names.len + 1))
  store table 4 (u32 entries)
  for i in 0..entries {
    if i == 1 || i != 0 && !paths[i].child then continue
    let path = templates[paths[if i == 0 then 1 else i].original]
    if i != 0 && !path.named then continue
    store table (8 + i * 8) (path.reads | 1)
    store table (12 + i * 8) (u32 1)
  }
  for token in names {
    let name = parse.spelling tree.input (int token)
    if name.len > 64 then return false
    std.blit table[pos..pos + name.len] name
    pos = pos + 65
  }
  if !linker.access table then return false
  obj.spaces = bytes
  pool.n = pool.n + bytes
  true
}

-- A child needs a store name exactly when its reachable calls
-- use private records or start a program. Keep siblings separate.
-- A task may forward a synchronous helper's buffers. The scheduler
-- needs a private stack per result part until the awaiter copies it.
-- A namespace table needs a place in the parent chain even when
-- the program has no default writer grant.
fn emit_entry obj ref arm64.object.File, pool ref ssa.Pool, t ref types.Table, tree ref types.Source, root int, q ref instance.Queue, programs slice hash.Identity, sites slice instance.Call, postorder slice u16, targets view u32, inferred view u32, identity str, fields slice u32, assets slice arr 32 byte, roots slice u32, statements slice u32 -> str = {
  use arm64.object ssa.source
  let d = tree.definitions[root]
  let decl = tree.nodes[int d.node]
  let functions = q.functions[0..q.functions.len]
  if decl.flags != 0 || identity.len != 64 then return "unsupported application entry"
  let direction = instance.peer_direction t functions[0].signature
  let message = decl.a != 0 && direction == 0
  var payload = u32 0
  if message then {
    let signature = t.items[int t.items[int functions[0].signature].plain]
    let param = t.items[int signature.a]
    let arg = instance.outer t param.a
    if param.b != 0 then return "unsupported application entry"
    if input.scalar (source.scalar arg.kind) || arg.kind == types.Program || arg.kind == types.Optional && (instance.outer t arg.a).kind == types.Program || arg.kind == types.Named && tree.nodes[int tree.nodes[int arg.a].a].kind == parse.Record then {
      payload = arg.plain
    } else if arg.kind != types.Array || (instance.outer t arg.a).kind != types.Byte then return "unsupported application entry"
  }
  if functions.len > input.FUNCTIONS then return "function capacity"
  var printers = arr resolve.PRINTERS int
  let local_print = source_print tree
  if local_print then printer_functions tree functions printers[0..printers.len]
  var original = buffer int
  var changes = buffer source.Write
  var symbols = arr input.FUNCTIONS u32
  var templates = buffer Usage
  var calls = buffer source.Edge
  push templates Usage { }
  push original 0
  symbols[0] = 1
  var index = 0
  var first_body_call = 0
  var tasks = false
  var children = false
  var catalog = source.Catalog { count = layout.FIRST }
  for _ in t.items { push catalog.ids 0 }
  for member in tree.program {
    let global_decl = tree.nodes[int tree.definitions[int member].node]
    if global_decl.kind == parse.Persist then {
      catalog.persistent = true
      if source.namespace_mask tree catalog.spaces[0..catalog.spaces.len] global_decl.b == 0 then {
        if catalog.spaces.len == 31 then return "namespace capacity"
        push catalog.spaces global_decl.b
      }
      let id = instance.outer t (instance.field_type t tree global_decl 0)
      if t.layouts[int id.plain].flags & placement.OBJECT != 0 then catalog.documents = true
      if t.layouts[int id.plain].flags & placement.SLICE != 0 || source.stack_record t id then {
        catalog.needed = true
        let _ = source.remember catalog t id.plain
      }
    }
    if global_decl.kind != parse.Global || global_decl.b != 0 then continue
    let id = instance.field_type t tree global_decl 0
    if source.stack_record t (instance.outer t id) || source.split_buffer t (instance.outer t id) then {
      let _ = source.remember catalog t id
    }
  }
  while index < original.len {
    let item = functions[original[index]]
    specialize q t item sites inferred targets symbols[0..0]
    if t.error.len != 0 then return "missing specialized call"
    let member = item.member
    var body = tree.nodes[int tree.definitions[int member].node]
    if roots.len != 0 && roots[original[index]] != 0 then body.c = roots[original[index]]
    if body.flags != 0 && body.flags != 2 || body.c == 0 then return "unsupported application function"
    push templates Usage { cursor = calls.len, first_write = changes.len }
    let _ = source.remember catalog t (instance.result t item.signature)
    let copies = instance.copies_parameters q item
    var param = t.items[int item.signature].a
    var formal = body.a
    while param != 0 {
      let parameter = t.items[int param]
      let kept = copies || lending.kept tree formal
      formal = tree.nodes[int formal].next
      let _ = source.remember catalog t parameter.a
      let value = instance.outer t parameter.a
      if kept && (instance.stack_sequence value.kind || source.stack_record t value) then templates[index + 1].need = templates[index + 1].need + 1
      param = parameter.b
    }
    catalog.reads = 0
    let previous = catalog.records
    catalog.records = false
    let error = source.discover catalog fields tree t functions body.c index inferred targets original changes symbols[0..functions.len] calls printers[0..(if local_print then printers.len else 0)] templates[index + 1].need first_body_call
    let output = instance.outer t (instance.result t item.signature)
    if output.kind == types.Tuple && int output.plain < t.layouts.len then {
      let parts = int t.layouts[int output.plain].parts
      if parts > templates[index + 1].need then templates[index + 1].need = parts
    }
    templates[index + 1].reads = catalog.reads
    templates[index + 1].named = catalog.records || catalog.launcher == index + 1
    catalog.records = previous || catalog.records
    swap_operands t item inferred
    if error.len != 0 then return error
    index = index + 1
  }
  push templates Usage { cursor = calls.len, first_write = changes.len }
  heights functions original[0..original.len] postorder templates[0..templates.len] symbols[0..functions.len] calls[0..calls.len]
  var order = buffer int
  var paths = buffer Usage
  var callees = buffer source.Edge
  let expanded = bodies functions original[0..original.len] templates[0..templates.len] calls[0..calls.len] order paths callees
  if expanded.len != 0 then return expanded
  var ordered = buffer int
  for number in postorder {
    let symbol_id = int symbols[int number]
    if symbol_id <= 1 then continue
    var id = templates[symbol_id].next
    while id != 0 {
      push ordered id
      id = paths[id].next
    }
  }
  push ordered 1
  let count, issue_stacks = stack_ranges q.globals (message && (payload == 0 || t.layouts[int payload].shape == placement.HELD)) functions order[0..order.len] ordered[0..ordered.len] paths[0..paths.len] callees[0..callees.len] first_body_call
  if issue_stacks.len != 0 then return issue_stacks
  for path in paths {
    if path.task then tasks = true
    if path.child then children = true
  }
  for i in 1..order.len + 1 { if symbol obj i != i then return "function symbol capacity" }
  obj.trap = object.symbol obj "app_failure"
  let ready = object.symbol obj "app_root_ready"
  var offsets = buffer source.Global
  for _ in tree.definitions { push offsets source.Global { } }
  var imports = source.Imports { quit = object.symbol obj "app_exit", clear = object.symbol obj "memset", move = object.symbol obj "memmove" }
  imports.statements = statements
  imports.builtin = catalog.builtin
  imports.programs = programs
  if catalog.launcher != 0 then imports.spawnprog = object.symbol obj "app_program"
  device_symbols obj imports.builtin[0..imports.builtin.len]
  inventory_symbols obj imports.builtin[0..imports.builtin.len]
  if catalog.records then {
    record_symbols obj imports.builtin[0..imports.builtin.len]
    obj.writer = true
  }
  imports.builtin[input.SHA] = object.symbol obj "sha256"
  imports.builtin[input.AES] = object.symbol obj "aes_encrypt"
  imports.builtin[input.GHASH] = object.symbol obj "ghash_multiply"
  imports.builtin[input.ENCODE] = object.symbol obj "app_encode"
  imports.builtin[input.DECODE] = object.symbol obj "app_decode"
  imports.builtin[input.MEM_CREATE] = object.symbol obj "app_mem_create"
  imports.builtin[input.LEND] = object.symbol obj "app_offer"
  imports.builtin[input.WAIT_LOAN] = object.symbol obj "app_wait_loan"
  imports.builtin[input.MEM_SIZE] = object.symbol obj "app_mem_size"
  imports.builtin[input.MEM_READ] = object.symbol obj "app_mem_read"
  imports.builtin[input.MEM_WRITE] = object.symbol obj "app_mem_write"
  imports.builtin[input.MEM_MAP] = object.symbol obj "app_mem_map"
  imports.builtin[input.CAP_CLONE] = object.symbol obj "app_cap_clone"
  document_symbols obj imports catalog.documents
  imports.builtin[input.SEND_RAW] = object.symbol obj "app_sendraw"
  imports.builtin[input.SEND_ARRAY] = object.symbol obj "app_send_array"
  imports.builtin[input.RECV_ARRAY] = object.symbol obj "app_recv_array"
  imports.builtin[input.SEND_BYTES] = object.symbol obj "app_send_bytes"
  imports.builtin[input.RECV_BYTES] = object.symbol obj "app_recv_bytes"
  imports.builtin[input.SPLIT_MAILBOX] = object.symbol obj "app_split"
  mail_symbols obj imports.builtin[0..imports.builtin.len]
  imports.builtin[input.RECV_FLAT] = object.symbol obj "app_recv_flat"
  imports.builtin[input.FIXED_CHANNEL] = object.symbol obj "app_fixed_channel"
  if t.parents.len != 0 then { imports.channels = t.parents[0..t.parents.len] }
  imports.builtin[input.RECV_PACKET] = object.symbol obj "app_recv_packet"
  imports.builtin[input.WIRE_CHANNEL] = object.symbol obj "app_wire_channel"
  imports.builtin[input.CHANNEL_PAIR] = object.symbol obj "app_channel"
  imports.builtin[input.PACKED_CHANNEL] = object.symbol obj "app_packed_channel"
  imports.builtin[input.ARRAY_CHANNEL] = object.symbol obj "app_array_channel"
  imports.builtin[input.SEND_WORD] = object.symbol obj "app_send"
  imports.builtin[input.RECV_PACKED] = object.symbol obj "app_recv_packed"
  imports.builtin[input.SIZED_CHANNEL] = object.symbol obj "app_sized_channel"
  imports.builtin[input.SELECT_SIZED] = object.symbol obj "app_select_sized"
  imports.builtin[input.SEND_SIZED] = object.symbol obj "app_send_sized"
  imports.builtin[input.RECV_SIZED] = object.symbol obj "app_recv_sized"
  imports.builtin[input.SEND_PACKED] = object.symbol obj "app_send_packed"
  imports.builtin[input.SEND_RECORD] = object.symbol obj "app_send_record"
  imports.builtin[input.CHECK_LINKS] = object.symbol obj "app_check_links"
  imports.builtin[input.RECV_TYPED] = object.symbol obj "app_recv_typed"
  imports.builtin[input.RECV_RECORD] = object.symbol obj "app_recv_record"
  imports.builtin[input.RECV_WORD] = object.symbol obj "app_recv"
  select_symbols obj imports.builtin[0..imports.builtin.len]
  imports.builtin[input.WAIT_UNTIL] = object.symbol obj "app_wait_until"
  imports.builtin[input.YIELD_TASK] = object.symbol obj "app_yield"
  if message then {
    imports.grants = object.symbol obj "app_grants"
    imports.direction = 4
  }
  if direction != 0 then {
    imports.direction = direction
    imports.argument = object.symbol obj "app_argument"
  }
  imports.builtin[input.OUT] = object.symbol obj "app_write"
  imports.builtin[input.RANDOM] = object.symbol obj "app_random"
  imports.builtin[input.ERASE] = object.symbol obj "cell_erase"
  imports.builtin[input.HZ] = object.symbol obj "app_hz"
  imports.builtin[input.TICKS] = object.symbol obj "app_ticks"
  imports.builtin[input.CLOCK] = object.symbol obj "app_monotime"
  imports.builtin[input.WALLTIME] = object.symbol obj "app_walltime"
  imports.builtin[input.NOP] = object.symbol obj "app_nop"
  imports.builtin[input.PUSH] = object.symbol obj "app_push_nop"
  imports.builtin[input.FLUSH] = object.symbol obj "app_flush"
  imports.builtin[input.PUSHWRITE] = object.symbol obj "app_push_write"
  imports.fields = fields
  if assets.len != 0 then {
    ssa.extend pool (assets.len * 32 + 16)
    for i in 0..assets.len { std.blit pool.bytes[i * 32..(i + 1) * 32] assets[i] }
    if !finish_assets obj pool assets.len then return "bad metadata"
    imports.assets = assets.len
    imports.builtin[input.REGISTER_BLOBS] = object.symbol obj "app_assets"
    imports.builtin[input.GET_BLOB] = object.symbol obj "app_blob"
  }
  if local_print then {
    imports.source_print = true
    for i in 0..printers.len {
      if printers[i] != 0 then imports.local_printers[i] = templates[int symbols[printers[i]]].next
    }
  }
  if catalog.persistent || children && (catalog.records || catalog.launcher != 0) then {
    child_names templates[0..templates.len] calls[0..calls.len] catalog.initial first_body_call
    imports.reads = templates[1].reads
  }
  if catalog.spaces.len != 0 then {
    imports.spaces = catalog.spaces[0..catalog.spaces.len]
    if !access_table obj pool tree imports.spaces paths[0..paths.len] templates[0..templates.len] then return "invalid namespace table"
    imports.snapshot = object.symbol obj "app_snapshot_begin"
    imports.snapshot_end = object.symbol obj "app_snapshot_end"
  }
  let entry_name = tree.input.source[d.name..d.end]
  var end = entry_name.len
  while end > 0 && entry_name[end - 1] != 46 { end = end - 1 }
  imports.descriptors = catalog.ids[0..catalog.ids.len]
  let issue = globals obj pool tree t imports offsets inferred entry_name[0..end]
  if issue.len != 0 then return issue
  if catalog.persistent then {
    if catalog.records then return "private records and persistent roots need separate stores"
    obj.writer = obj.spaces == 0
    imports.is_root = object.symbol obj "app_is_root"
    imports.rootread = object.symbol obj "app_root_read"
    imports.commit = object.symbol obj (if imports.documents then "app_owner_commit" else "app_commit")
  }
  if payload != 0 then {
    let error = entry_layout pool imports tree t catalog payload
    if error.len != 0 then return error
  }
  var plans = buffer source.TaskPlan
  var task_owners = false
  if children then {
    imports.start = object.symbol obj "app_child"
    imports.forkcell = object.symbol obj "app_cell_spawn"
  }
  if children || catalog.launcher != 0 || imports.builtin[input.INSTANCE_START] != 0 || imports.builtin[input.INSTANCE_START_PROGRAM] != 0 then imports.builtin[input.WAIT_CELL] = object.symbol obj "app_wait_cell"
  if tasks || children then {
    push plans source.TaskPlan { }
    for i in 0..order.len {
      let height = paths[i + 1].height
      var plan = source.TaskPlan { }
      if paths[i + 1].task then {
        let result = instance.outer t (instance.result t functions[order[i]].signature)
        if source.stack_record t result then {
          if source.owns_fields t result || source.optional_record t result || source.remember catalog t result.plain == 0 then return "unsupported dynamic task result"
        } else if source.handle_role result != 0 || source.owns_fields t result || source.optional_handle t result || source.optional_record t result then {
          plan.owned_result = source.remember catalog t result.plain
          if plan.owned_result == 0 then return "unsupported task result"
          task_owners = true
        }
      }
      if paths[i + 1].child then {
        plan.child = source.child_shape t functions[order[i]].signature plan
        if plan.child == 0 then return "unsupported child parameters"
        if templates[paths[i + 1].original].named then {
          plan.child = plan.child + input.CHILD_NAMED
          plan.member = functions[order[i]].member
          plan.reads = templates[paths[i + 1].original].reads
        }
        if plan.payload != 0 then {
          let failure = child_layout obj pool imports tree t plan
          if failure.len != 0 then return failure
        }
      }
      if height != 0 || plan.child != 0 then {
        let def = tree.definitions[int functions[order[i]].member]
        let name = source.fault_name tree tree.nodes[int def.node]
        if !ssa.fits pool (name.len + 1) then return "literal pool capacity"
        ssa.extend pool (name.len + 1)
        std.blit pool.bytes[pool.n..pool.n + name.len] name
        pool.bytes[pool.n + name.len] = 0
        plan.name = pool.n
        pool.n = pool.n + name.len + 1
        if height != 0 then plan.stacks = height * 256 + count
      }
      push plans plan
    }
    imports.idle = object.symbol obj "app_stack_idle"
  }
  if tasks then {
    imports.claim = object.symbol obj "app_claim_push"
    imports.newtask = object.symbol obj "app_coro_spawn"
    imports.taskarg = object.symbol obj "app_coro_arg"
    imports.taskrecord = object.symbol obj "app_task_record"
    imports.taskholder = object.symbol obj "app_task_holder"
    imports.taskpart = object.symbol obj "app_task_part"
    imports.awaitparts = object.symbol obj "app_await_parts"
    imports.builtin[input.WAIT_TASK] = object.symbol obj "app_await"
    if !ssa.fits pool 8 then return "literal pool capacity"
    ssa.extend pool 8
    imports.task_bytes = pool.n
    pool.n = pool.n + 8
  }
  if catalog.needed || task_owners || catalog.tuples then {
    if !holders.from_source obj pool catalog t tree fields imports plans[0..plans.len] then return "unsupported record storage"
    imports.descriptors = catalog.ids[0..catalog.ids.len]
  }
  if plans.len != 0 then imports.plans = plans[0..plans.len]
  imports.offsets = offsets[0..offsets.len]
  var signatures = buffer source.Signature
  for id in order {
    let scrub = tree.nodes[int tree.definitions[int functions[id].member].node].flags == 2
    push signatures source.Signature { functions[id].signature, scrub }
    if scrub && imports.scrub_call == 0 then imports.scrub_call = object.symbol obj (if tasks then "app_scrub_call" else "cell_scrub_call")
  }
  imports.signatures = signatures[0..signatures.len]
  var writes = buffer u32
  for _ in tree.nodes { push writes 0 }
  var f = ssa.Func { }
  for i in 0..order.len {
    let item = functions[order[i]]
    specialize q t item sites inferred targets symbols[0..functions.len]
    if t.error.len != 0 then return "missing specialized call"
    var body = tree.nodes[int tree.definitions[int item.member].node]
    if roots.len != 0 && roots[order[i]] != 0 then body.c = roots[order[i]]
    let origin = paths[i + 1].original
    let notes = changes[templates[origin].first_write..templates[origin + 1].first_write]
    for note in notes {
      let slot = int note.node
      if note.value == source.ADDRESS then writes[slot] = writes[slot] | source.ADDRESS else writes[slot] = writes[slot] & source.ADDRESS | note.value
    }
    code.swap_slots item targets
    for edge in callees[paths[i + 1].cursor..paths[i + 2].cursor] {
      if edge.node != 0 then targets[int edge.node] = u32 (int edge.target % source.SPAWNED)
    }
    if (imports.objects != 0 || q.globals != 0 || paths[i + 1].need != 0) && imports.stack == 0 then {
      imports.stack = object.symbol obj "app_stack"
      imports.stackcopy = object.symbol obj "app_stack_copy"
      imports.trim = object.symbol obj "app_stack_trim"
    }
    imports.base = q.globals + paths[i + 1].base
    imports.lent = !instance.copies_parameters q item
    if paths[i + 1].height != 0 then imports.base = input.STACKS + paths[i + 1].relative
    let why = source.lower f pool imports tree t inferred body 0 (if i == 0 then ready else 0) item.signature targets writes[0..writes.len]
    code.swap_slots item targets
    for note in notes { writes[int note.node] = 0 }
    swap_operands t item inferred
    if why.len != 0 then return why
    if !object.add obj f (i + 1) then return "app encoding failed"
    paths[i + 1].frame = obj.frame + (if signatures[i].scrub then 64 else 0)
  }
  var task_bytes = 64 * 1024
  for id in ordered {
    var peak = 0
    for edge in callees[paths[id].cursor..paths[id + 1].cursor] {
      if int edge.target >= source.SPAWNED then continue
      let callee = int edge.target
      if !paths[callee].done then return "invalid call order"
      if peak < paths[callee].peak then peak = paths[callee].peak
    }
    paths[id].peak = paths[id].frame + peak
    paths[id].done = true
    let need = paths[id].peak + 16 * 1024
    if need > 1024 * 1024 then return "cell stack capacity"
    if paths[id].task then {
      let signature = functions[order[id - 1]].signature
      var total = need
      var param = t.items[int signature].a
      while param != 0 {
        let part = t.items[int param]
        let item = instance.outer t part.a
        if source.inline_value t item then total = total + layout.round (source.inline_size imports tree t item) 16
        param = part.b
      }
      let result = instance.outer t (instance.result t signature)
      if source.inline_value t result then {
        let width = source.inline_size imports tree t result
        if width > 64 then total = total + layout.round width 16
      }
      if total > 1024 * 1024 then return "cell stack capacity"
      if task_bytes < total then task_bytes = layout.round total 4096
    }
  }
  if children then for path in paths {
    if path.child && path.peak + paths[1].frame + 16 * 1024 > 1024 * 1024 then return "cell stack capacity"
  }
  if tasks then store pool.bytes imports.task_bytes task_bytes
  if !paths[1].done then return "missing entry frame"
  std.blit obj.catalog[0..8] "GRNPRG4\0"
  std.blit obj.catalog[8..72] identity
  if obj.spaces != 0 || obj.writer || catalog.launcher != 0 then store obj.catalog 72 (u16 1)
  store obj.catalog 74 (u16 (if message then 1 else 4 * direction))
  if end > 0 then {
    end = end - 1
    var start = end
    while start > 0 && entry_name[start - 1] != 46 { start = start - 1 }
    if end - start < 64 then std.blit obj.catalog[76..76 + end - start] entry_name[start..end]
  }
  ""
}

fn select_symbols obj ref arm64.object.File, builtin view int = {
  use arm64.object
  builtin[input.SELECT_END] = object.symbol obj "app_select_end"
  builtin[input.SELECT_CAP] = object.symbol obj "app_select_cap"
  builtin[input.SELECT_START] = object.symbol obj "app_select_start"
  builtin[input.SELECT_ARRAY] = object.symbol obj "app_select_array"
  builtin[input.SELECT_RECORD] = object.symbol obj "app_select_record"
  builtin[input.SELECT_TYPED] = object.symbol obj "app_select_typed"
  builtin[input.SELECT_RECV] = object.symbol obj "app_select_recv"
  builtin[input.SELECT_SEND] = object.symbol obj "app_select_send"
  builtin[input.SELECT_UNTIL] = object.symbol obj "app_select_until"
  builtin[input.SELECT_WAIT] = object.symbol obj "app_select_wait"
  builtin[input.SELECT_SENT] = object.symbol obj "app_select_result"
  builtin[input.SELECT_RECEIVED] = builtin[input.SELECT_SENT]
  builtin[input.SELECT_CELL] = object.symbol obj "app_select_cell"
}

fn mail_symbols obj ref arm64.object.File, builtin view int = {
  use arm64.object
  builtin[input.POST_RECORD] = object.symbol obj "app_post_record"
  builtin[input.MAIL_PREFETCH] = object.symbol obj "app_mail_prefetch"
  builtin[input.MAIL_SUBMIT] = object.symbol obj "app_mail_submit"
  builtin[input.MAIL_MANY] = object.symbol obj "app_mail_many"
  builtin[input.MAIL_SHARE] = object.symbol obj "app_mail_share"
  builtin[input.MAIL_VALID] = object.symbol obj "app_mail_valid"
}

fn document_symbols obj ref arm64.object.File, imports ref ssa.source.Imports, documents bool = {
  use arm64.object
  imports.documents = documents
  if imports.documents then {
    imports.builtin[input.OBJ_NEW] = object.symbol obj "app_object_new"
    imports.builtin[input.OBJ_OPEN] = object.symbol obj "app_object_open"
    imports.builtin[input.OBJ_MOVE] = object.symbol obj "cell_obj_move"
    imports.builtin[input.OBJ_REF] = object.symbol obj "cell_obj_ref"
  }
  imports.builtin[input.CAP_DROP] = object.symbol obj (if imports.documents then "app_owner_drop" else "app_cap_drop")
}
