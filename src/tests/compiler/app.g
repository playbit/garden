-- Host ABI bindings for tests/compiler/abi.g. Function IDs in the
-- checked stream match the order of the first six object symbols.
fn bindings -> sys.compiler.input.Program = {
  use sys.compiler.input
  var p = input.Program { count = 6 }
  for _ in 0..7 { push p.functions input.Signature { } }
  for id in 2..7 {
    let sig = ref p.functions[id]
    sig.result = if id == 5 then input.UNIT else input.INT
    sig.n = if id <= 3 then 10 else if id == 6 then 3 else 2
    for i in 0..sig.n { sig.params[i] = input.INT }
    if id <= 3 then {
      sig.params[2] = input.PAIR
      sig.params[8] = input.I32
      sig.params[9] = input.BYTE
    }
  }
  p.functions[3].imported = true
  p
}

-- The second call must see the first call's effects. A call cannot
-- read its own result, even if the argument type matches.
fn checkcalls f ref sys.compiler.ssa.Func = {
  var first = 0
  var last = 0
  for id in 1..f.nv + 1 {
    if f.values[id].op == sys.compiler.ssa.CALL then {
      if first == 0 then first = id
      last = id
    }
  }
  assert first > 0 && last > first
  let call = ref f.values[last]
  let mem = call.d
  call.d = f.values[first].d
  ssa.rejects f "call memory"
  call.d = mem
  let before = f.args[call.a]
  f.args[call.a] = last
  ssa.rejects f "call argument"
  f.args[call.a] = before
  assert (sys.compiler.ssa.verify f).len == 0
}

fn setup obj ref sys.compiler.arm64.object.File -> sys.compiler.input.Program = {
  use sys.compiler.arm64.object
  var p = bindings ()
  assert object.symbol obj "cell_main" == 1
  assert object.symbol obj "abi_mixed" == 2
  assert object.symbol obj "abi_foreign" == 3
  assert object.symbol obj "abi_sum" == 4
  assert object.symbol obj "abi_discard" == 5
  assert object.symbol obj "abi_rotate" == 6
  p.output = object.symbol obj "app_write"
  p.quit = object.symbol obj "app_exit"
  obj.trap = object.symbol obj "app_overflow"
  p
}

-- Both the ELF control and the flat linker receive the same sections.
fn encode data str, obj ref sys.compiler.arm64.object.File, pool ref sys.compiler.ssa.Pool -> str = {
  use sys.compiler.ssa
  var p = setup obj
  var f = ssa.Func { }
  for id in 1..p.count + 1 {
    if p.functions[id].imported then continue
    let why = ssa.lower f data p pool id false
    if why.len > 0 then return why
    if id == 2 then checkcalls f
    if !sys.compiler.arm64.object.add obj f id then return "app encoding failed"
  }
  ""
}

fn compile data str, dump bool, reply wchan arr byte = {
  use sys.compiler.ssa sys.compiler.arm64.object
  var obj = object.create (!dump)
  var pool = ssa.Pool { }
  if dump then {
    var p = setup obj
    var f = ssa.Func { }
    let error = ssa.lower f data p pool 4 false
    if error.len > 0 then {
      try send reply (copy error)
      return
    }
    var bytes = arr 32768 byte
    store bytes 0 f.nb
    store bytes 8 f.nv
    var pos = 16
    for i in 1..f.nb + 1 {
      store bytes pos f.blocks[i]
      pos = pos + 80
    }
    for i in 1..f.nv + 1 {
      store bytes pos f.values[i]
      pos = pos + 72
    }
    publish (clone reply) bytes[0..pos]
    return
  }
  let why = encode data obj pool
  if why.len > 0 then {
    try send reply (copy why)
    return
  }
  if !object.finish obj pool.bytes[0..pool.n] then {
    try send reply (copy "invalid object")
    return
  }
  print "app spill slots " obj.slots " saved mask " obj.saved "\n"
  publish (clone reply) obj.bytes[0..obj.size]
}
