-- tests.llmgguf: the model's GGUF header read from its blob in Garden's
-- filesystem with sys.llm.blob and sys.llm.gguf (docs/llm_plan.md, steps
-- 10 and 11). Init's payload grant, fsclient= with fspayload=<Blob ID>,
-- gives the session. This prints the header's numbers, every metadata key
-- and every tensor, and the values of a few lookups, as
-- tools/qwen4/gguf-dump.py prints them from the file on the Mac: the two
-- are the same but for the lines that start with "time:". Each scalar is
-- read twice, from the parsed key and from the blob at its offset, and
-- each tensor is looked up by its name.
-- _build/garden boot -n llmstore incognito=1 offscreen=1 service=0 fs=0 gateway=1 fsclient=2 fspayload=<Blob ID> _build/apps/fs.g.bin _build/apps/gateway.bin _build/tests/llmgguf.g.bin
-- python3 tools/qwen4/gguf-dump.py <model>.gguf
-- run: gguf: version 3, <n> keys, <n> tensors, alignment <n>, data at <offset>, blob <bytes> bytes
-- run: key <name> <type> @<offset> <value>
-- run: tensor <name> <GGML type> <ndims> <ne0> <ne1> <ne2> <ne3> @<offset> <bytes>
-- run: lookup <name>: <value>
-- run: time: first range <ms> ms, parse <ms> ms, <n> tensor lookups <us> us, tokens walked <ms> ms
fn main = {
  use sys.llm.gguf sys.llm.blob std.fs
  let _, boot = endpoint fs.Session
  let s = try recv boot
  let before = monotime ()
  let status = blob.open s
  let opened = monotime ()
  if status != fs.Ok then {
    print "llmgguf: the blob's first range: status " (u32 status) "\n"
    exit 1
  }
  gguf.parse ()
  let parsed = monotime ()
  let h = gguf.header
  print "gguf: version " h.version ", " h.keys " keys, " h.tensors " tensors, alignment " h.alignment ", data at " h.data ", blob " (blob.size ()) " bytes\n"
  for i in 0..h.keys { printkey (ref gguf.keys[i]) }
  for i in 0..h.tensors { printtensor (ref gguf.tensors[i]) }
  let looking = monotime ()
  for i in 0..h.tensors {
    if let t = gguf.tensor gguf.tensors[i].name then assert t.offset == gguf.tensors[i].offset else panic "a tensor not found by its name"
  }
  let looked = monotime ()
  lookups ()
  let walking = monotime ()
  walk "tokenizer.ggml.tokens"
  walk "tokenizer.ggml.merges"
  let walked = monotime ()
  print "time: first range " ((opened - before) / 1ms) " ms, parse " ((parsed - opened) / 1ms) " ms, " h.tensors " tensor lookups " ((looked - looking) / 1us) " us, tokens walked " ((walked - walking) / 1ms) " ms\n"
}

-- A key's line: its name, type and offset, then a scalar's value, a
-- string's length and first 80 bytes, or an array's type of element and
-- count. A scalar is read from the blob too, and from its typed lookup
-- where there is one, and each must be the parsed value.
fn printkey k ref sys.llm.gguf.Key = {
  use sys.llm.gguf sys.llm sys.llm.blob
  if k.kind == gguf.STRING then {
    var text = buffer 512 byte
    escape (ref text) (blob.read k.offset (if k.count < 80 then k.count else 80))
    print "key " k.name " string @" k.offset " " k.count " " text "\n"
    return
  }
  if k.kind == gguf.ARRAY then {
    print "key " k.name " array @" k.offset " " (typename k.elemkind) " " k.count "\n"
    return
  }
  let head = typename k.kind
  if k.kind == gguf.UINT32 then {
    let v = blob.u32at k.offset
    assert u64 v == k.value
    assert try gguf.u32value k.name == v
    print "key " k.name " " head " @" k.offset " " v "\n"
  } else if k.kind == gguf.INT32 then {
    let v = blob.i32at k.offset
    assert load u32 (encode v) 0 == u32 k.value
    print "key " k.name " " head " @" k.offset " " v "\n"
  } else if k.kind == gguf.FLOAT32 then {
    let v = blob.f32at k.offset
    let bits = blob.u32at k.offset
    assert u64 bits == k.value
    assert load u32 (encode (try gguf.f32value k.name)) 0 == bits
    var hex = buffer 8 byte
    for j in 0..8 { push hex (hexdigit (byte (bits >> u32 (28 - 4 * j) & 15))) }
    print "key " k.name " " head " @" k.offset " " v " 0x" hex "\n"
  } else if k.kind == gguf.UINT64 then {
    let v = blob.u64at k.offset
    assert v == k.value && try gguf.u64value k.name == v
    print "key " k.name " " head " @" k.offset " " v "\n"
  } else if k.kind == gguf.BOOL then {
    print "key " k.name " " head " @" k.offset " " (k.value != 0) "\n"
  } else if k.kind == gguf.INT8 || k.kind == gguf.INT16 then {
    let top = if k.kind == gguf.INT8 then 128 else 32768
    let v = int k.value
    print "key " k.name " " head " @" k.offset " " (if v >= top then v - 2 * top else v) "\n"
  } else if k.kind == gguf.INT64 then {
    print "key " k.name " " head " @" k.offset " " (load int (encode k.value) 0) "\n"
  } else if k.kind == gguf.FLOAT64 then {
    print "key " k.name " " head " @" k.offset " " (load float (encode k.value) 0) "\n"
  } else {
    print "key " k.name " " head " @" k.offset " " k.value "\n"
  }
}

-- A tensor's line: its name, GGML type, ndims and the four dims, and
-- where its data lies in the blob and its bytes.
fn printtensor t ref sys.llm.gguf.Tensor = {
  print "tensor " t.name " " (ggmlname t.kind) " " t.ndims " " t.dims[0] " " t.dims[1] " " t.dims[2] " " t.dims[3] " @" t.offset " " t.size "\n"
}

-- The typed lookups: a uint32, a float32, a string, a key missing and a
-- key of another type, and the first and last elements of the arrays of
-- numbers the engine and the tokenizer read.
fn lookups = {
  use sys.llm.gguf sys.llm sys.llm.blob
  print "lookup qwen4exp.block_count: " (try gguf.u32value "qwen4exp.block_count") "\n"
  print "lookup qwen4exp.rope.freq_base: " (try gguf.f32value "qwen4exp.rope.freq_base") "\n"
  if let pre = gguf.string "tokenizer.ggml.pre" then print "lookup tokenizer.ggml.pre: " (blob.read pre.offset pre.count) "\n"
  print "lookup general.alignment: " (if let _ = gguf.u32value "general.alignment" then "present" else "none") "\n"
  print "lookup tokenizer.ggml.eos_token_id as uint64: " (if let _ = gguf.u64value "tokenizer.ggml.eos_token_id" then "present" else "none") "\n"
  if let a = gguf.array "tokenizer.ggml.token_type" then {
    assert a.elemkind == gguf.INT32
    print "lookup tokenizer.ggml.token_type: " a.count ", first " (blob.i32at a.offset) ", last " (blob.i32at (a.offset + 4 * (a.count - 1))) "\n"
  }
  if let a = gguf.array "qwen4exp.ple.head_offsets" then {
    assert a.elemkind == gguf.UINT64
    print "lookup qwen4exp.ple.head_offsets: " a.count ", first " (blob.u64at a.offset) ", last " (blob.u64at (a.offset + 8 * (a.count - 1))) "\n"
  }
  if let t = gguf.tensor "output.weight" then print "lookup output.weight: " (ggmlname t.kind) " @" t.offset " " t.size "\n"
  print "lookup no.such.tensor: " (if let _ = gguf.tensor "no.such.tensor" then "present" else "none") "\n"
}

-- An array of strings walked as the tokenizer will walk it: its count,
-- the bytes of all its strings, and its first and last, cut to 80 bytes.
fn walk name str = {
  let a = try sys.llm.gguf.array name
  assert a.elemkind == sys.llm.gguf.STRING && a.count > 0
  var first = buffer 512 byte
  var last = buffer 512 byte
  var p = a.offset
  var total = 0
  for i in 0..a.count {
    use sys.llm.blob
    let n = int (blob.u64at p)
    if i == 0 then escape (ref first) (blob.read (p + 8) (if n < 80 then n else 80))
    if i == a.count - 1 then escape (ref last) (blob.read (p + 8) (if n < 80 then n else 80))
    total = total + n
    p = p + 8 + n
  }
  print "lookup " name ": " a.count " strings of " total " bytes, first " first ", last " last ", end @" p "\n"
}

-- Bytes on one line: printable ASCII as it is but the backslash, every
-- other byte as \xhh.
fn escape dst ref buffer 512 byte, s str = {
  for b in s {
    if b >= 32 && b < 127 && b != 92 then push dst b else {
      push dst 92
      push dst 120
      push dst (hexdigit (b >> 4))
      push dst (hexdigit (b & 15))
    }
  }
}

fn hexdigit n byte -> byte = "0123456789abcdef"[int n]

-- A metadata type's name, GGUF's own lowercased.
fn typename kind u32 -> str = {
  use sys.llm.gguf
  if kind == gguf.UINT8 then return "uint8"
  if kind == gguf.INT8 then return "int8"
  if kind == gguf.UINT16 then return "uint16"
  if kind == gguf.INT16 then return "int16"
  if kind == gguf.UINT32 then return "uint32"
  if kind == gguf.INT32 then return "int32"
  if kind == gguf.FLOAT32 then return "float32"
  if kind == gguf.BOOL then return "bool"
  if kind == gguf.STRING then return "string"
  if kind == gguf.ARRAY then return "array"
  if kind == gguf.UINT64 then return "uint64"
  if kind == gguf.INT64 then return "int64"
  if kind == gguf.FLOAT64 then return "float64"
  "unknown"
}

-- A GGML type's name, ggml's own.
fn ggmlname kind u32 -> str = {
  use sys.llm.gguf
  if kind == gguf.F32 then return "F32"
  if kind == gguf.F16 then return "F16"
  if kind == gguf.BF16 then return "BF16"
  if kind == gguf.Q5_0 then return "Q5_0"
  if kind == gguf.Q8_0 then return "Q8_0"
  if kind == gguf.Q4_K then return "Q4_K"
  if kind == gguf.Q5_K then return "Q5_K"
  if kind == gguf.Q6_K then return "Q6_K"
  if kind == gguf.IQ4_NL then return "IQ4_NL"
  "unknown"
}
