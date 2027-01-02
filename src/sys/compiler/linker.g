-- AArch64 flat app linker. The installed SDK is deliberately out of
-- scope. Input is the pinned cell objects (including the selectable
-- start.S) and sections from the G encoder, in link order. Section and
-- symbol IDs are positive. A failed link publishes no byte count.
-- l.n names the last occupied slot. ELF section zero uses no slot.
-- The pinned native SDK plus support with loans occupies about
-- 1,530 section headers and 2,550 ELF symbols before G code and globals. A
-- function of the runtime takes two to four headers.
-- The seed's linker links the compiler against a checkout's runtime, so
-- advance its pin before the runtime needs more.
const SECTIONS int = 2048

const SYMBOLS int = 3072
const NAMES int = 1024
const START int = 1
const TEXT int = 2
const RODATA int = 3
const DATA int = 4
const ASSETS int = 5
const PROGRAM int = 6
const BSS int = 7
const ABS int = -1

-- Mirror cell/sys.h and cell/cell.ld. Check against an independent
-- layout and target in tests/compiler/linker.py.
const BASE int = 0x40000000

const BLOCK int = 0x200000
const PROGRAM_MAX int = 0x400000
const POOL int = 0x80000
const MAX int = 511 * BLOCK - POOL

-- Compact default writer declaration or extended access table,
-- followed by the optional asset manifest and program interface.
type Metadata = rec
  writer bool,
  spaces str,
  assets str,
  program str

type Section = rec
  kind int,
  pos int,
  size int,
  alignment int,
  rel int,
  count int,
  first int,
  output int,
  live bool

type Symbol = rec
  name str,
  secid int,
  value u64,
  weak bool

type Link = rec
  sections arr SECTIONS Section,
  n int,
  queue arr SECTIONS int,
  tail int,
  symbols arr SYMBOLS Symbol,
  used int,
  names arr NAMES int,
  ids arr SYMBOLS int,
  count int,
  app int,
  globals int,
  shared int,
  bss int,
  blocks int,
  size int,
  oversized bool

fn equal a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

fn prefix s str, name str -> bool = s.len >= name.len && equal s[0..name.len] name

fn cstr table str, pos int -> str = {
  if pos < 0 || pos >= table.len then return ""
  var end = pos
  while end < table.len && table[end] != 0 {
    if end - pos == 255 then return ""
    end = end + 1
  }
  if end == table.len then return ""
  table[pos..end]
}

-- A local gets its own slot. References and definitions of a global
-- all map to a single slot, resolved before following the first edge.
fn intern l ref Link, name str -> int = {
  if name.len == 0 || name.len > 255 then return 0
  var h = 0
  for c in name { h = (h * 31 + int c) % NAMES }
  for _ in 0..NAMES {
    let id = l.names[h]
    if id == 0 then {
      if l.used == SYMBOLS - 1 then return 0
      l.used = l.used + 1
      l.symbols[l.used].name = name
      l.names[h] = l.used
      return l.used
    }
    if equal l.symbols[id].name name then return id
    h = (h + 1) % NAMES
  }
  0
}

fn define l ref Link, id int, secid int, value u64, weak bool -> bool = {
  if id == 0 then return false
  let s = ref l.symbols[id]
  if s.secid != 0 then {
    if weak then return true
    if !s.weak then return false
  }
  s.secid = secid
  s.value = value
  s.weak = weak
  true
}

fn absolute l ref Link, name str, value u64 -> bool = {
  let id = intern l name
  id != 0 && l.symbols[id].secid == 0 && define l id ABS value false
}

-- ELF64 gABI 4.1, 4.7 and 4.15. Read no program headers, extended
-- section indices, compressed sections or implicit-addend relocations.
type File = rec
  start int,
  base int,
  table int,
  count int,
  strings int,
  sym int,
  ns int,
  first int

fn header f File, index int -> int = f.table + index * 64

fn sections l ref Link, f ref File, b str -> bool = {
  if b.len < 64 || load u64 b 0 != 0x00010102464c457f || load u64 b 8 != 0 then return false
  if load u64 b 16 != 0x0000000100b70001 || load u64 b 24 != 0 || load u64 b 32 != 0 then return false
  if load u64 b 48 != 0x4000000000 || load u32 b 56 != 0x400000 then return false
  f.table = load int b 40
  f.count = int (load u16 b 60)
  f.strings = int (load u16 b 62)
  if f.table < 64 || f.table % 8 != 0 || f.count < 4 || f.count > SECTIONS - l.n then return false
  if f.strings <= 0 || f.strings >= f.count || f.table != b.len - f.count * 64 then return false
  for i in f.table..f.table + 64 { if b[i] != 0 then return false }
  f.base = l.n
  l.n = l.n + f.count - 1
  for i in 1..f.count {
    let p = header (copy f) i
    let kind = load u32 b (p + 4)
    let s = ref l.sections[f.base + i]
    let offset = load int b (p + 24)
    let n = load int b (p + 32)
    let a = load int b (p + 48)
    if a <= 0 || a > 65536 || u64 a & u64 a - 1 != 0 || load u64 b (p + 16) != 0 then return false
    if offset < 64 || offset > f.table || offset % a != 0 || n < 0 || n > MAX then return false
    if kind != 8 then {
      if n > f.table - offset then return false
      for j in 1..i {
        let prev = ref l.sections[f.base + j]
        if n != 0 && prev.size != 0 && load u32 b (header (copy f) j + 4) != 8 && prev.pos < f.start + offset + n && f.start + offset < prev.pos + prev.size then return false
      }
    }
    s.pos = f.start + offset
    s.size = n
    s.alignment = a
    if kind == 2 then {
      if f.sym != 0 || n < 24 || n % 24 != 0 || n / 24 > SYMBOLS - l.count then return false
      f.sym = i
      f.first = l.count
      f.ns = n / 24
      l.count = l.count + f.ns
    }
    if i == f.strings != (kind == 3) then return false
  }
  f.sym != 0
}

fn classify l ref Link, f File, b str, strings str -> bool = {
  if strings.len < 2 || strings[0] != 0 || strings[strings.len - 1] != 0 then return false
  for i in 1..f.count {
    let p = header f i
    let name = cstr strings (int (load u32 b p))
    let kind = load u32 b (p + 4)
    let flags = load u64 b (p + 8)
    let linkid = int (load u32 b (p + 40))
    let info = int (load u32 b (p + 44))
    let stride = load int b (p + 56)
    let s = ref l.sections[f.base + i]
    let a = s.alignment
    if kind == 4 then {
      if !prefix name ".rela." || flags != 64 || linkid != f.sym || info <= 0 || info >= f.count then return false
      if stride != 24 || s.size % 24 != 0 || s.size == 0 || a != 8 then return false
      let dest = ref l.sections[f.base + info]
      if dest.rel != 0 || load u32 b (header f info + 4) != 1 then return false
      if !equal name[5..name.len] (cstr strings (int (load u32 b (header f info)))) then return false
      dest.rel = s.pos
      dest.count = s.size / 24
      dest.first = f.first
    } else if kind == 2 then {
      if !equal name ".symtab" || flags != 0 || linkid != f.strings || info < 1 || info > f.ns || stride != 24 || a != 8 then return false
    } else if kind == 0x6fff4c03 then {
      if !equal name ".llvm_addrsig" || flags != 0x80000000 || linkid != f.sym || info != 0 || stride != 0 || a != 1 then return false
    } else {
      if linkid != 0 || info != 0 then return false
      if kind == 3 then {
        if !equal name ".strtab" || flags != 0 || stride != 0 || a != 1 then return false
      } else if kind == 8 && (prefix name ".bss." || equal name ".bss") then {
        if flags != 3 || stride != 0 then return false
        s.kind = BSS
      } else if kind != 1 then return false else if equal name ".comment" then {
        if flags != 48 || stride != 1 || a != 1 then return false
      } else if equal name ".note.GNU-stack" then {
        if flags != 0 || stride != 0 || s.size != 0 then return false
      } else if prefix name ".text." || equal name ".text" then {
        if flags != 6 || stride != 0 || a != 4 || s.size % 4 != 0 then return false
        s.kind = if equal name ".text._start" then START else TEXT
      } else if prefix name ".rodata." || equal name ".rodata" then {
        if !(flags == 2 && stride == 0 || flags == 50 && stride == 1 && a == 1 || flags == 18 && (stride == 16 || stride == 8 && equal name ".rodata.cst8") && a == stride && s.size % stride == 0) then return false
        if flags == 50 && (s.size == 0 || b[s.pos - f.start + s.size - 1] != 0) then return false
        s.kind = RODATA
      } else if prefix name ".data." || equal name ".data" then {
        if flags != 3 || stride != 0 then return false
        s.kind = DATA
      } else return false
    }
  }
  true
}

-- LLVM emits a data mapping symbol even for .comment.
fn symbols l ref Link, f File, b str, strings str -> bool = {
  let pos = l.sections[f.base + f.sym].pos - f.start
  let first = int (load u32 b (header f f.sym + 44))
  for i in pos..pos + 24 { if b[i] != 0 then return false }
  for i in 1..f.ns {
    let p = pos + i * 24
    let off = int (load u32 b p)
    let name = cstr strings off
    let bind = b[p + 4] >> 4
    let ty = b[p + 4] & 15
    let secid = int (load u16 b (p + 6))
    let value = load int b (p + 8)
    let size = load int b (p + 16)
    if b[p + 5] != 0 || bind > 2 || bind == 0 != (i < first) then return false
    if ty == 4 then {
      if bind != 0 || secid != 0xfff1 || size != 0 || value != 0 || name.len == 0 then return false
      continue
    }
    if ty > 3 || ty == 3 != (name.len == 0) || ty == 3 && (off != 0 || bind != 0 || value != 0 || size != 0) then return false
    if secid >= f.count || value < 0 || size < 0 then return false
    var id = 0
    if bind == 0 then {
      if l.used == SYMBOLS - 1 then return false
      l.used = l.used + 1
      id = l.used
    } else {
      id = intern l name
      if id == 0 then return false
    }
    l.ids[f.first + i] = id
    if secid == 0 then {
      if bind == 0 || ty != 0 || value != 0 || size != 0 then return false
      if bind == 2 && !equal name "cell_binary_flags" then return false
    } else {
      let sec = f.base + secid
      let s = ref l.sections[sec]
      if s.kind == 0 && bind == 0 && ty == 0 && equal name "$d" && value == 0 && size == 0 then {
        l.ids[f.first + i] = 0
        continue
      }
      if s.kind == 0 || value > s.size || size > s.size - value then return false
      if ty == 2 && (s.kind > TEXT || value % 4 != 0 || size % 4 != 0) then return false
      if !define l id sec (u64 value) (bind == 2) then return false
    }
  }
  true
}

-- AAELF64 static relocations used by the SDK. Check both kind and
-- instruction shape, including that the immediate field is empty.
const ABS64 int = 257

const ABS32 int = 258
const PAGE int = 275
const ADD int = 277
const JUMP int = 282
const CALL int = 283

-- The print helper loads binary64 constants with LDR Dt.
fn scale kind int, word u32 -> int = {
  let op = word >> 22
  if word & 0x003ffc00 != 0 then return 0
  if kind == 278 && (op == 0xe4 || op == 0xe5) then return 1
  if kind == 285 && op >= 0x2e4 && op <= 0x2e6 then return 4
  if kind == 286 && (op == 0x3e4 || op == 0x3e5 || op == 0x3f5) then return 8
  if kind == 299 && op == 0xf7 then return 16
  0
}

fn template kind int, word u32 -> bool = {
  if kind == JUMP then return word == 0x14000000
  if kind == CALL then return word == 0x94000000
  if kind == PAGE then return word & 0xffffffe0 == 0x90000000
  if kind == ADD then return word & 0xfffffc00 == 0x91000000
  scale kind word != 0
}

fn relas l ref Link, f File, b str -> bool = {
  for i in 1..f.count {
    let s = ref l.sections[f.base + i]
    if s.count == 0 then continue
    if s.kind < START || s.kind > DATA then return false
    var end = 0
    for j in 0..s.count {
      let p = s.rel - f.start + j * 24
      let offset = load int b p
      let kind = int (load u32 b (p + 8))
      let sym = int (load u32 b (p + 12))
      let addend = load int b (p + 16)
      if sym <= 0 || sym >= f.ns || l.ids[f.first + sym] == 0 || addend < 0 || addend > MAX then return false
      let width = if kind == ABS64 then 8 else 4
      if offset < end || offset > s.size - width || offset % width != 0 then return false
      end = offset + width
      let dest = s.pos - f.start + offset
      if kind == ABS64 then {
        if s.alignment < 8 && s.kind != START || load u64 b dest != 0 then return false
      } else if kind == ABS32 then {
        if s.kind != START || offset != 4 || load u32 b dest != 0 then return false
      } else if s.kind > TEXT || !template kind (load u32 b dest) then return false
    }
  }
  true
}

fn read l ref Link, start int, b str -> str = {
  var f = File { start = start }
  if !sections l f b then return "bad ELF or section bounds"
  let tab = l.sections[f.base + f.strings]
  let table = b[tab.pos - start..tab.pos - start + tab.size]
  if !classify l f b table then return "unsupported ELF section"
  if !symbols l f b table then return "bad ELF symbol"
  if !relas l f b then return "bad ELF relocation"
  ""
}

-- No ELF round trip for G. The encoder produces one text section
-- with optional ADRP/ADD-addressed literals, and direct calls by symbol ID.
fn native l ref Link, obj ref arm64.object.File, literals str -> bool = {
  if obj.failed || obj.size != 0 || obj.text <= 0 || obj.text % 4 != 0 || obj.text > obj.bytes.len - arm64.object.TEXT then return false
  if obj.count <= 0 || obj.count >= obj.symbols.len || obj.used <= 0 || obj.used > obj.names.len then return false
  if obj.nr < 0 || obj.nr > obj.refs.len || l.n >= SECTIONS - 1 || l.app != 0 || literals.len > MAX - obj.text then return false
  l.n = l.n + 1
  l.app = l.n
  l.sections[l.n] = Section { kind = TEXT, size = obj.text + literals.len, alignment = 4, count = obj.nr }
  if obj.bss != 0 then {
    if obj.bss < 0 || obj.bss > MAX || l.n >= SECTIONS - 1 then return false
    l.n = l.n + 1
    l.globals = l.n
    l.sections[l.n] = Section { kind = BSS, size = obj.bss, alignment = 8 }
  }
  for i in 1..obj.count + 1 {
    let sym = obj.symbols[i]
    if sym.size < 0 || sym.offset < 0 || sym.size % 4 != 0 || sym.offset % 4 != 0 || sym.size > obj.text - sym.offset then return false
    if sym.binding < 0 then {
      if sym.size == 0 then return false
      continue
    }
    let id = intern l (cstr obj.names[0..obj.used] sym.name)
    if id == 0 || sym.size > 0 && !define l id l.app (u64 sym.offset) false then return false
    obj.symbols[i].binding = id
  }
  var end = 0
  for i in 0..obj.nr {
    let r = obj.refs[i]
    if int r.pos < end || int r.pos > obj.text - 4 || r.pos % 4 != 0 || int r.symbol > obj.count && int r.symbol != arm64.GLOBALS && int r.symbol != arm64.FUNCTION then return false
    end = int r.pos + 4
    let word = load u32 obj.bytes (arm64.object.TEXT + int r.pos)
    if r.symbol == 0 || int r.symbol == arm64.GLOBALS || int r.symbol == arm64.FUNCTION then {
      if int r.symbol == arm64.FUNCTION then {
        if r.offset < 2 || int r.offset > obj.count || obj.symbols[int r.offset].size == 0 then return false
      } else if int r.offset >= (if r.symbol == 0 then literals.len else obj.bss) then return false
      if !arm64.valid (int r.dst) || word != arm64.adrp (int r.dst) 0 then return false
      end = end + 4
      if end > obj.text || load u32 obj.bytes (arm64.object.TEXT + end - 4) != arm64.immediate 0x91000000 (int r.dst) (int r.dst) 0 then return false
    } else if !template CALL word || r.offset != 0 then return false
  }
  true
}

-- The caller passes a concatenation of length-prefixed cell objects.
-- A zero length inserts the direct G sections at this point.
fn inputs l ref Link, objects str, obj ref arm64.object.File, literals str -> str = {
  var pos = 0
  while pos < objects.len {
    if pos > objects.len - 4 then return "short object length"
    let n = int (load u32 objects pos)
    pos = pos + 4
    if n > objects.len - pos then return "short object"
    if n == 0 then {
      if !native l obj literals then return "invalid native sections"
    } else {
      let why = read l pos objects[pos..pos + n]
      if why.len > 0 then return why
      pos = pos + n
    }
  }
  if l.app == 0 then return "missing native sections"
  ""
}

fn targetid l ref Link, s Section, objects str, obj ref arm64.object.File, i int -> int = {
  if s.rel != 0 then return l.ids[s.first + int (load u32 objects (s.rel + i * 24 + 12))]
  let id = int obj.refs[i].symbol
  if id == 0 || id == arm64.GLOBALS || id == arm64.FUNCTION || obj.symbols[id].binding < 0 then return 0
  obj.symbols[id].binding
}

fn enqueue l ref Link, i int = {
  if !l.sections[i].live then {
    l.sections[i].live = true
    l.queue[l.tail] = i
    l.tail = l.tail + 1
  }
}

-- G emits a single .bss, even when all global reads were
-- eliminated. Like ELF section collection, keep it on use.
fn mark l ref Link, objects str, obj ref arm64.object.File -> bool = {
  let entry = intern l "_start"
  let root = l.symbols[entry]
  if root.secid <= 0 || l.sections[root.secid].kind != START || root.value != 0 || l.sections[root.secid].size < 68 then return false
  enqueue l root.secid
  var head = 0
  while head < l.tail {
    let s = l.sections[l.queue[head]]
    head = head + 1
    for i in 0..s.count {
      if s.rel == 0 && int obj.refs[i].symbol == arm64.GLOBALS then {
        enqueue l l.globals
        continue
      }
      let id = targetid l s objects obj i
      if id == 0 then continue
      let sym = l.symbols[id]
      if sym.secid == 0 then return false
      if sym.secid > 0 then enqueue l sym.secid
    }
  }
  l.sections[l.app].live
}

fn rounded n int, a int -> int = (n + a - 1) / a * a

-- cell.ld output section order. Keep mergeable strings unmerged and
-- skip optional linker relaxation. Neither changes an address contract.
fn layout l ref Link, capacity int, meta Metadata -> int = {
  var pos = 0
  var size = 0
  for kind in START..BSS + 1 {
    var a = 1
    for i in 1..l.n + 1 {
      let s = ref l.sections[i]
      if s.live && s.kind == kind && s.alignment > a then a = s.alignment
    }
    pos = rounded pos a
    if kind == BSS then pos = rounded pos 16
    for i in 1..l.n + 1 {
      let s = ref l.sections[i]
      if !s.live || s.kind != kind then continue
      pos = rounded pos s.alignment
      if s.size > MAX - pos then return 0
      s.output = pos
      pos = pos + s.size
    }
    if kind == RODATA then {
      if meta.spaces.len != 0 then pos = rounded pos 4 + meta.spaces.len
      l.shared = pos
    }
    if kind == ASSETS && meta.assets.len != 0 then pos = rounded pos 4 + meta.assets.len
    if kind == PROGRAM then {
      if meta.program.len != 0 then pos = rounded pos 2 + meta.program.len
      if pos > PROGRAM_MAX then {
        l.oversized = true
        return 0
      }
      if pos > capacity then return 0
      size = pos
    }
  }
  l.bss = rounded pos 16
  l.blocks = rounded (l.bss + POOL) BLOCK / BLOCK
  if l.bss > MAX || l.blocks < 1 || l.blocks > 511 then return 0
  size
}

-- Keep the runtime separate as in tests/compiler/control.ld.S. The
-- packed input has no external relocation or data sections. A leaf
-- can branch locally but cannot call the SDK or a memory primitive.
-- A64 instruction classes. There is no GOT or constant pool.
-- Reject PC-relative addresses and loads, calls and indirect
-- control transfers, including tail calls into another export.
fn descriptor target input.Target -> bool = {
  if target.base != BASE - 0x20000 || target.page != 4096 || target.header != 67 || target.isa <= 0 || target.isa > 0xffffffff then return false
  equal target.tag "garden-runtime-v3\0"
}

fn runtime target input.Target, r str -> bool = {
  if !descriptor target || r.len <= 67 || r.len > 67 + target.page || (r.len - 67) % 4 != 0 then return false
  if !equal r[0..18] target.tag || int (load u32 r 18) != target.isa then return false
  if !equal r[22..29] "memcmp\0" || !equal r[37..44] "memcpy\0" || !equal r[52..59] "memset\0" then return false
  var starts = arr 3 int
  let n = (r.len - 67) / 4
  for i in 0..3 {
    let addr = load int r (29 + i * 15)
    if addr < target.base || addr >= target.base + n * 4 || addr % 4 != 0 then return false
    starts[i] = (addr - target.base) / 4
    for j in 0..i { if starts[j] == starts[i] then return false }
  }
  if starts[0] != 0 && starts[1] != 0 && starts[2] != 0 then return false
  for i in 0..n {
    let w = load u32 r (67 + 4 * i)
    if w == 0xd65f03c0 || w & 0xffe0001f == 0xd4200000 then continue
    let group = w >> 25 & 15
    let jump = w & 0xfc000000 == 0x14000000
    let cond = w & 0xff000010 == 0x54000000 || w & 0x7e000000 == 0x34000000
    let bit = w & 0x7e000000 == 0x36000000
    if group == 10 || group == 11 then {
      if !jump && !cond && !bit then return false
    } else if group != 4 && group != 5 && group != 8 && group != 9 && group != 12 && group != 13 then return false
    if w & 0x1f000000 == 0x10000000 || w & 0x3b000000 == 0x18000000 then return false
    var lo = 0
    var hi = n
    for start in starts {
      if start <= i && start > lo then lo = start
      if start > i && start < hi then hi = start
    }
    if !jump && i + 1 == hi then return false
    var offset = 0
    if jump then {
      offset = int (w + 0x02000000 & 0x03ffffff) - 0x02000000
      if i + offset == lo then return false
    } else if cond then {
      offset = (int (w >> 5) + 0x40000) % 0x80000 - 0x40000
    } else if bit then {
      offset = (int (w >> 5) + 0x2000) % 0x4000 - 0x2000
    }
    if i + offset < lo || i + offset >= hi then return false
  }
  true
}

fn bind l ref Link, target input.Target, addrs str, digest str -> bool = {
  if addrs.len != 24 || digest.len != 32 then return false
  var first = false
  for i in 0..3 {
    let a = load int addrs (8 * i)
    if a < target.base || a >= target.base + target.page || a % 4 != 0 then return false
    for j in 0..i { if a == load int addrs (8 * j) then return false }
    if a == target.base then first = true
  }
  if !first then return false
  if !absolute l "memcmp" (load u64 addrs 0) then return false
  if !absolute l "memcpy" (load u64 addrs 8) then return false
  if !absolute l "memset" (load u64 addrs 16) then return false
  if !absolute l "garden_digest0" (load u64 digest 0) then return false
  if !absolute l "garden_digest1" (load u64 digest 8) then return false
  if !absolute l "garden_digest2" (load u64 digest 16) then return false
  if !absolute l "garden_digest3" (load u64 digest 24) then return false
  if !absolute l "cell_binary_flags" 0 then return false
  if !absolute l "__binary_start" (u64 BASE) then return false
  if !absolute l "__binary_shared" 0 then return false
  if !absolute l "__bss_end" 0 then return false
  absolute l "__ram_blocks" 0
}

fn instruction word u32, kind int, addr int, pc int -> u32 = {
  if kind == JUMP || kind == CALL then {
    let b = arm64.branch (addr - pc)
    if b == 0 then return 0
    return word | b
  }
  if kind == PAGE then { return arm64.adrp (int (word & 31)) (addr / 4096 - pc / 4096) }
  let factor = if kind == ADD then 1 else scale kind word
  if factor == 0 || addr % factor != 0 then return 0
  word | u32 (addr % 4096 / factor) << 10
}

-- Resolve each reference to an output offset, relocation kind and
-- target value. Kind zero means failure. In this layout G bodies
-- move together and literals follow them in the same section.
fn relocation l ref Link, objects str, obj ref arm64.object.File, s Section, i int -> int, int, u64 = {
  var pos = s.output
  var kind = CALL
  var addend = 0
  if s.rel == 0 then {
    let r = obj.refs[i]
    pos = pos + int r.pos
    let symbol = int r.symbol
    let offset = int r.offset
    if symbol == 0 then return pos, PAGE, u64 (BASE + s.output + obj.text + offset)
    if symbol == arm64.GLOBALS then return pos, PAGE, u64 (BASE + l.sections[l.globals].output + offset)
    if symbol == arm64.FUNCTION then return pos, PAGE, u64 (BASE + s.output + obj.symbols[offset].offset)
    let callee = obj.symbols[symbol]
    if callee.binding < 0 then return pos, CALL, u64 (BASE + s.output + callee.offset)
  } else {
    let p = s.rel + 24 * i
    pos = pos + load int objects p
    kind = int (load u32 objects (p + 8))
    addend = load int objects (p + 16)
  }
  let id = targetid l s objects obj i
  let sym = ref l.symbols[id]
  if sym.secid == ABS then {
    if addend != 0 then return 0, 0, u64 0
    return pos, kind, sym.value
  }
  let target = ref l.sections[sym.secid]
  if !target.live || addend > target.size - int sym.value then return 0, 0, u64 0
  if (kind == JUMP || kind == CALL) && (target.kind > TEXT || int sym.value + addend >= target.size) then return 0, 0, u64 0
  return pos, kind, sym.value + u64 (BASE + target.output + addend)
}

-- G has one reference for the pair. ELF supplies two relocations.
fn fix l ref Link, dst view byte, objects str, obj ref arm64.object.File, s Section -> bool = {
  for i in 0..s.count {
    let pos, kind, value = relocation l objects obj s i
    if kind == 0 then return false
    if kind == ABS64 then store dst pos value else if value > 0xffffffff then return false else if kind == ABS32 then store dst pos (u32 value) else {
      let word = instruction (load u32 dst pos) kind (int value) (BASE + pos)
      if word == 0 then return false
      if s.rel == 0 && kind == PAGE then {
        let lo = instruction (load u32 dst (pos + 4)) ADD (int value) (BASE + pos + 4)
        if lo == 0 then return false
        store dst (pos + 4) lo
      }
      store dst pos word
    }
  }
  true
}

fn write l ref Link, dst view byte, objects str, obj ref arm64.object.File, literals str, meta Metadata -> bool = {
  for i in 0..dst.len { dst[i] = 0 }
  for i in 1..l.n + 1 {
    let s = l.sections[i]
    if !s.live || s.kind == BSS then continue
    let end = s.output + s.size
    if i == l.app then {
      let p = arm64.object.TEXT
      std.blit dst[s.output..s.output + obj.text] obj.bytes[p..p + obj.text]
      std.blit dst[s.output + obj.text..end] literals
    } else std.blit dst[s.output..end] objects[s.pos..s.pos + s.size]
    if !fix l dst objects obj s then return false
  }
  std.blit dst[l.shared - meta.spaces.len..l.shared] meta.spaces
  let end = dst.len - meta.program.len
  std.blit dst[end..dst.len] meta.program
  std.blit dst[end - meta.assets.len..end] meta.assets
  true
}

-- cell/namespace.h checks one row when the entry starts. Validate
-- every row here, along with the canonical, NUL-padded slot names.
fn access spaces str -> bool = {
  if spaces.len < 8 || spaces.len > BLOCK then return false
  let count = int (load u32 spaces 0)
  let entries = int (load u32 spaces 4)
  let names = 8 + entries * 8
  let used = names + (count - 1) * 65
  if count < 2 || count > 32 || entries == 0 || rounded used 4 != spaces.len then return false
  let allowed = (u64 1 << u64 count) - 1
  for i in 0..entries {
    let reads = load u32 spaces (8 + i * 8)
    let writes = load u32 spaces (12 + i * 8)
    if u64 reads > allowed || writes & reads != writes then return false
  }
  for i in 0..count - 1 {
    let pos = names + i * 65
    let slot = spaces[pos..pos + 65]
    let name = cstr slot 0
    if name.len == 0 then return false
    for j in 0..name.len {
      let c = name[j]
      if c >= 97 && c <= 122 || c >= 65 && c <= 90 then continue
      if j == 0 || c != 95 && (c < 48 || c > 57) then return false
    }
    for j in name.len..slot.len { if slot[j] != 0 then return false }
    for j in 0..i {
      let other = names + j * 65
      if equal slot spaces[other..other + 65] then return false
    }
  }
  for i in used..spaces.len { if spaces[i] != 0 then return false }
  true
}

-- cell/assets.h and the sys_program trailer in cell/sys.h.
fn metadata meta Metadata -> bool = {
  if meta.spaces.len != 0 && (meta.writer || !access meta.spaces) then return false
  let program = meta.program
  let assets = meta.assets
  if program.len != 0 then {
    if program.len != 140 || !equal program[0..8] "GRNPRG4\0" || load u16 program 72 > 1 || program[139] != 0 then return false
    let direction = load u16 program 74
    if direction != 1 && direction & 0xfff3 != 0 then return false
  }
  if assets.len == 0 then return true
  let p = assets.len - 16
  if p < 32 || p > 60 * 32 || p % 32 != 0 || !equal assets[p..p + 8] "GRNAS02\0" || load u64 assets (p + 8) != u64 (p / 32) then return false
  for i in 1..p / 32 {
    var j = i * 32
    while j < i * 32 + 32 && assets[j - 32] == assets[j] { j = j + 1 }
    if j == i * 32 + 32 || assets[j - 32] > assets[j] then return false
  }
  true
}

fn valid l ref Link, b str, target input.Target, digest str, flags int -> bool = {
  let id = intern l "cell_handle_fault"
  let handler = ref l.symbols[id]
  if handler.secid <= 0 || !l.sections[handler.secid].live || l.sections[handler.secid].kind != TEXT then return false
  let fault = l.sections[handler.secid].output + int handler.value
  if b.len < 68 || l.shared < 68 || l.shared > b.len || fault < 64 || fault > l.shared - 4 then return false
  if load u32 b 0 != arm64.branch 64 || load u32 b 16 != arm64.branch (fault - 16) then return false
  if int (load u32 b 4) != flags || int (load u32 b 20) != target.isa || !equal b[24..56] digest then return false
  if load int b 56 != l.shared || load int b 8 != l.blocks || l.blocks < 1 || l.blocks > 511 then return false
  l.bss >= b.len && l.bss % 16 == 0 && l.blocks * BLOCK >= l.bss + POOL && (l.blocks - 1) * BLOCK < l.bss + POOL
}

-- Link into a private workspace. Only l.size bytes may be returned
-- to the client. Each job starts with a fresh, zeroed Link.
fn flat l ref Link, dst view byte, objects str, obj ref arm64.object.File, literals str, target input.Target, page str, meta Metadata -> str = {
  l.size = 0
  if l.n != 0 || !runtime target page then return "bad runtime"
  var addrs = arr 24 byte
  for i in 0..3 { store addrs (8 * i) (load u64 page (29 + i * 15)) }
  linked l dst objects obj literals target addrs (sha256 page) meta
}

-- Init sends the three addresses and the digest of the verified
-- runtime. The bytes stay with init and are mapped by Bedrock.
-- Checked rows follow the asset manifest in the app's literal pool.
fn linked l ref Link, dst view byte, objects str, obj ref arm64.object.File, literals str, target input.Target, addrs str, digest str, supplied Metadata -> str = {
  l.size = 0
  if l.n != 0 || !descriptor target then return "bad target"
  var meta = supplied
  if obj.catalog[0] != 0 then {
    let entry = obj.catalog[0..140]
    if supplied.program.len != 0 && !equal entry supplied.program then return "program mismatch"
    meta.program = entry
  }
  if obj.assets != 0 then {
    if obj.assets < 0 || obj.assets > literals.len || supplied.assets.len != 0 then return "bad asset manifest"
    meta.assets = literals[0..obj.assets]
  }
  if obj.spaces != 0 && (obj.spaces < 0 || obj.spaces > literals.len - obj.assets || meta.spaces.len != 0 || meta.writer || obj.writer) then return "bad namespace table"
  if !metadata meta || obj.writer && !meta.writer then return "bad metadata"
  let why = inputs l objects obj literals
  if why.len != 0 then return why
  if !bind l target addrs digest then return "conflicting definitions"
  if !mark l objects obj then return "unresolved entry or reference"
  let n = layout l dst.len meta
  if n == 0 then return "invalid image size"
  var flags = if meta.writer then 1 else 0
  if meta.spaces.len != 0 then flags = BASE + l.shared - meta.spaces.len
  if obj.spaces != 0 then flags = BASE + l.sections[l.app].output + obj.text + obj.assets
  if meta.assets.len != 0 then flags = flags + 2
  let declaration = intern l "cell_binary_flags"
  l.symbols[declaration].value = u64 flags
  let shared = intern l "__binary_shared"
  let bss = intern l "__bss_end"
  let ram = intern l "__ram_blocks"
  l.symbols[shared].value = u64 l.shared
  l.symbols[bss].value = u64 (BASE + l.bss)
  l.symbols[ram].value = u64 l.blocks
  if !write l dst[0..n] objects obj literals meta then return "invalid relocation"
  if !valid l dst[0..n] target digest flags then return "invalid image header"
  l.size = n
  ""
}
