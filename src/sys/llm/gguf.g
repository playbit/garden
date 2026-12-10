-- sys.llm.gguf: the header of the model's GGUF file, read where it lies
-- in sys.llm.MODEL (docs/llm_plan.md, steps 10 and 11; the format is the
-- one tools/qwen4/q4.c reads in gguf_open). parse reads the version, each
-- metadata key with the type of its value and where the value lies, and
-- each tensor's name, dims, GGML type and the place and size of its data
-- in the blob. Values are not copied but for a scalar's few bytes: a big
-- array such as tokenizer.ggml.tokens is read from the blob where it lies.
-- A cell has one model: the tables are globals, which parse fills, with
-- fixed limits that a larger header passes only to end the cell.

-- "GGUF", and the version this reads.
const MAGIC u32 = 0x46554747

const VERSION u32 = 3

-- The tables' limits: keys (the model has 70) and tensors (912), a key's
-- or a tensor's name in bytes (GGUF's limit for a tensor's), and a
-- tensor's dims (GGML_MAX_DIMS).
const KEYS int = 128

const TENSORS int = 1024
const NAME_MAX int = 64
const DIMS int = 4

-- The alignment of the tensors' data when general.alignment does not say.
const ALIGNMENT int = 32

-- The types of a metadata value, GGUF's gguf_type.
const UINT8 u32 = 0

const INT8 u32 = 1
const UINT16 u32 = 2
const INT16 u32 = 3
const UINT32 u32 = 4
const INT32 u32 = 5
const FLOAT32 u32 = 6
const BOOL u32 = 7
const STRING u32 = 8
const ARRAY u32 = 9
const UINT64 u32 = 10
const INT64 u32 = 11
const FLOAT64 u32 = 12

-- The GGML types of a tensor that this reads, ggml's ggml_type. A tensor
-- of another type ends parse.
const F32 u32 = 0

const F16 u32 = 1
const Q5_0 u32 = 6
const Q8_0 u32 = 8
const Q4_K u32 = 12
const Q5_K u32 = 13
const Q6_K u32 = 14
const IQ4_NL u32 = 20
const BF16 u32 = 30

-- The header's numbers: its version, its keys and tensors, the alignment
-- of the tensors' data and where the data starts in the blob.
type Header = rec
  version u32,
  keys int,
  tensors int,
  alignment int,
  data int

-- A metadata key: its name, the type of its value (kind) and where the
-- value lies in the blob (offset): a scalar's bytes, a string's text after
-- its length, an array's first element. count is a string's bytes or an
-- array's elements, elemkind the type of an array's elements, and value a
-- scalar's bytes, little-endian and zero-extended.
type Key = rec
  name buffer NAME_MAX byte,
  kind u32,
  elemkind u32,
  offset int,
  count int,
  value u64

-- A tensor: its name, its GGML type (kind), its dims (ggml's ne, 1 past
-- ndims), and where its data lies in the blob and its bytes.
type Tensor = rec
  name buffer NAME_MAX byte,
  kind u32,
  ndims int,
  dims arr DIMS int,
  offset int,
  size int

global header Header
global keys arr KEYS Key
global tensors arr TENSORS Tensor

-- Reads the header of the GGUF in sys.llm.MODEL into header, keys and
-- tensors. A file that is not a GGUF of version 3, passes a limit or has
-- a tensor of a type this does not read ends the cell with why; a read
-- past the blob's end ends it at that load's or slice's bounds check
-- (docs/lang.md). The Blob ID fixes the bytes, so either needs a MODEL
-- that names another blob.
fn parse = {
  if load u32 MODEL 0 != MAGIC then fail "not a GGUF" "" 0
  let version = load u32 MODEL 4
  if version != VERSION then fail "not a GGUF of version 3" "" 4
  let ntensors = load u64 MODEL 8
  let nkeys = load u64 MODEL 16
  if nkeys > u64 KEYS then fail "more keys than KEYS" "" 16
  if ntensors > u64 TENSORS then fail "more tensors than TENSORS" "" 8
  header = Header { version = version, keys = int nkeys, tensors = int ntensors, alignment = ALIGNMENT }
  var p = 24
  for i in 0..header.keys { p = parsekey i p }
  for i in 0..header.tensors { p = parsetensor i p }
  header.data = (p + header.alignment - 1) / header.alignment * header.alignment
  for i in 0..header.tensors { place i }
}

-- Reads the key at p into keys[i] and gives the offset after its value.
-- An array of strings is walked string by string to find its end.
fn parsekey i int, p int -> int = {
  var k = Key { }
  var q = readname (ref k.name) p
  k.kind = load u32 MODEL q
  q = q + 4
  if k.kind == ARRAY then {
    k.elemkind = load u32 MODEL q
    k.count = counted (load u64 MODEL (q + 4)) k.name q
    q = q + 12
    k.offset = q
    if k.elemkind == STRING then {
      for _ in 0..k.count { q = q + 8 + counted (load u64 MODEL q) k.name q }
    } else {
      let size = scalarsize k.elemkind
      if size == 0 then fail "an array of a type that is no scalar" k.name q
      if k.count > (MODEL.len - q) / size then fail "a value past the blob's end" k.name q
      q = q + k.count * size
    }
  } else if k.kind == STRING then {
    k.count = counted (load u64 MODEL q) k.name q
    k.offset = q + 8
    q = k.offset + k.count
  } else {
    let size = scalarsize k.kind
    if size == 0 then fail "a value of no type GGUF has" k.name q
    k.offset = q
    let b = MODEL[q..q + size]
    for j in 0..size { k.value = k.value | u64 b[j] << u64 (8 * j) }
    q = q + size
  }
  if q > MODEL.len then fail "a value past the blob's end" k.name q
  if same k.name "general.alignment" then {
    if k.kind != UINT32 || k.value == 0 || k.value & k.value - 1 != 0 then fail "an alignment that is no power of two" k.name q
    header.alignment = int k.value
  }
  keys[i] = k
  q
}

-- Reads the tensor info at p into tensors[i] and gives the offset after
-- it. Its offset is the file's, from the start of the data, until place.
fn parsetensor i int, p int -> int = {
  var t = Tensor { }
  var q = readname (ref t.name) p
  let nd = load u32 MODEL q
  if nd > u32 DIMS then fail "more dims than DIMS" t.name q
  t.ndims = int nd
  q = q + 4
  for d in 0..DIMS { t.dims[d] = 1 }
  for d in 0..t.ndims {
    t.dims[d] = int (load u64 MODEL q)
    q = q + 8
  }
  t.kind = load u32 MODEL q
  t.offset = counted (load u64 MODEL (q + 4)) t.name q
  tensors[i] = t
  q + 12
}

-- Puts tensors[i]'s data in the blob: its offset from the blob's start
-- and its bytes, ggml's whole blocks of its type, which must lie in the
-- blob.
fn place i int = {
  let t = ref tensors[i]
  let elements, bytes = block t.kind
  if elements == 0 then fail "a GGML type this does not read" t.name t.offset
  if t.dims[0] % elements != 0 then fail "rows that are not whole blocks" t.name t.offset
  if t.offset % header.alignment != 0 then fail "data that is not aligned" t.name t.offset
  var n = 1
  for d in 0..DIMS { n = n * t.dims[d] }
  t.size = n / elements * bytes
  t.offset = header.data + t.offset
  if t.offset > MODEL.len - t.size then fail "data past the blob's end" t.name t.offset
}

-- The elements of a block of a GGML type and its bytes, as ggml's type
-- traits have them; 0, 0 for a type this does not read.
fn block kind u32 -> int, int = {
  if kind == F32 then return 1, 4
  if kind == F16 || kind == BF16 then return 1, 2
  if kind == Q5_0 then return 32, 22
  if kind == Q8_0 then return 32, 34
  if kind == IQ4_NL then return 32, 18
  if kind == Q4_K then return 256, 144
  if kind == Q5_K then return 256, 176
  if kind == Q6_K then return 256, 210
  0, 0
}

-- The bytes of a scalar of a metadata type; 0 for a string, an array or
-- a type GGUF does not have.
fn scalarsize kind u32 -> int = {
  if kind == UINT8 || kind == INT8 || kind == BOOL then return 1
  if kind == UINT16 || kind == INT16 then return 2
  if kind == UINT32 || kind == INT32 || kind == FLOAT32 then return 4
  if kind == UINT64 || kind == INT64 || kind == FLOAT64 then return 8
  0
}

-- Reads the name at p, a string of at most NAME_MAX bytes, into dst and
-- gives the offset after it.
fn readname dst ref buffer NAME_MAX byte, p int -> int = {
  let n = load u64 MODEL p
  if n > u64 NAME_MAX then fail "a name longer than NAME_MAX" "" p
  for b in MODEL[p + 8..p + 8 + int n] { push dst b }
  p + 8 + int n
}

-- An array's elements where they lie, for a reader in whose namespace
-- load names its own function (sys.llm.tok): the i32 at offset, and the
-- string at p, after its u64 length, which parse has checked lies in the
-- blob.
fn i32at offset int -> i32 = load i32 MODEL offset

fn stringat p int -> str = MODEL[p + 8..p + 8 + int (load u64 MODEL p)]

-- A length or count read at p, which the rest of the blob can hold.
fn counted n u64, what str, p int -> int = {
  if n > u64 (MODEL.len - p) then fail "a length past the blob's end" what p
  int n
}

-- The key of a name; None when the header has none.
fn key name str -> opt ref Key = {
  for i in 0..header.keys { if same keys[i].name name then return Some (ref keys[i]) }
  None
}

-- A key's value of the type each says, as ggml's gguf_get_val_* reads
-- it; None when the key is missing or of another type. A string's and an
-- array's are the key, whose offset and count say where in the blob they
-- lie.
fn u32value name str -> opt u32 = {
  if let k = key name then if k.kind == UINT32 then return Some (u32 k.value)
  None
}

fn u64value name str -> opt u64 = {
  if let k = key name then if k.kind == UINT64 then return Some k.value
  None
}

fn f32value name str -> opt f32 = {
  if let k = key name then if k.kind == FLOAT32 then return Some (load f32 (encode (u32 k.value)) 0)
  None
}

fn string name str -> opt ref Key = {
  if let k = key name then if k.kind == STRING then return Some k
  None
}

fn array name str -> opt ref Key = {
  if let k = key name then if k.kind == ARRAY then return Some k
  None
}

-- The tensor of a name; None when the header has none.
fn tensor name str -> opt ref Tensor = {
  for i in 0..header.tensors { if same tensors[i].name name then return Some (ref tensors[i]) }
  None
}

-- Whether two strings are the same bytes.
fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- Ends the cell with why, what it is about (a key's or a tensor's name)
-- and the offset in the blob.
fn fail why str, what str, offset int = {
  print "sys.llm.gguf: " why ": " what " at " offset "\n"
  panic why
}
