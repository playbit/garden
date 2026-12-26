-- Shared code and relocation tables for flat linking and ELF64 output.
-- One text section, its relocations, global symbols and a shared string
-- table. Reserve space for section headers before writing the text so
-- no instruction moves. Publish size only after every reference resolves.
const TEXT int = 64 + 8 * 64

const NAMES str = "\0.text\0.rela.text\0.symtab\0.strtab\0$x\0$d\0.bss\0.garden.assets\0.garden.program\0"

-- CODE bounds the instruction buffer. ELF also packs the literals
-- into this buffer. The flat linker appends them directly to the image.
-- A program may take 4 MiB with its literals (linker.PROGRAM_MAX). With the
-- page for the headers a flat build takes the whole of two 2 MiB blocks.
const CODE int = 0x400000 - 4096

const REFS int = 131072
const SYMBOLS int = GLOBALS
const STRINGS int = 131072
const ADR_PREL_PG_HI21 u64 = 275
const ADD_ABS_LO12_NC u64 = 277
const CALL26 u64 = 283

-- A negative binding is private to this unit. The linker interns
-- only the public definitions and imports shared with the SDK.
type Symbol = rec
  name int,
  offset int,
  size int,
  binding int

-- pos indexes the unpatched text. A symbol ID names a call target.
-- FUNCTION uses offset as a function ID for a taken address. Zero
-- and GLOBALS use byte offsets in the literal pool and BSS respectively.
type Reference = rec
  pos u32,
  symbol u32,
  offset u32,
  dst u32

type File = rec
  code cap Memory,
  bytes view byte in code,
  size int,
  text int,
  bss int,
  frame int,
  writer bool,
  catalog arr 144 byte,
  assets int,
  spaces int,
  strings cap Memory,
  names view byte in strings,
  used int,
  table cap Memory,
  symbols view Symbol in table,
  count int,
  fixups cap Memory,
  refs view Reference in fixups,
  nr int,
  trap int,
  slots int,
  saved u64,
  failed bool

-- Typed mappings keep the whole-program tables off the native stack.
-- One extra page covers headers, alignment and the mapping symbols.
fn create elf bool -> File = {
  let n = CODE + 4096 + (if elf then 2 * 24 * REFS + 24 * SYMBOLS + STRINGS else 0)
  let code = try memcreate n
  let bytes = try map code
  let strings = try memcreate STRINGS
  let names = try map strings
  let table = try memcreate (32 * SYMBOLS)
  let symbols = try map Symbol table
  let fixups = try memcreate (16 * REFS)
  let refs = try map Reference fixups
  File { code = code, bytes = bytes, strings = strings, names = names, table = table, symbols = symbols, fixups = fixups, refs = refs }
}

fn reject obj ref File -> bool = {
  obj.size = 0
  obj.failed = true
  false
}

fn symbol obj ref File, name str -> int = {
  if obj.used == 0 then {
    std.blit obj.names[0..NAMES.len] NAMES
    obj.used = NAMES.len
  }
  if obj.failed || obj.size > 0 || name.len == 0 || obj.count == obj.symbols.len - 1 || name.len >= obj.names.len - obj.used then {
    let _ = reject obj
    return 0
  }
  for b in name {
    if b == 0 then {
      let _ = reject obj
      return 0
    }
  }
  obj.count = obj.count + 1
  obj.symbols[obj.count].name = obj.used
  std.blit obj.names[obj.used..obj.used + name.len] name
  obj.used = obj.used + name.len + 1
  obj.count
}

-- Pool offsets are checked against the completed literals by
-- both writers. Check the narrowing here, before saving the fixup.
fn add obj ref File, f ref ssa.Func, id int -> bool = {
  if obj.failed || obj.size > 0 || obj.text < 0 || obj.text >= CODE || id <= 0 || id > obj.count || obj.symbols[id].size != 0 then return reject obj
  let offset = TEXT + obj.text
  var p = Buffer { bytes = obj.bytes[offset..TEXT + CODE] }
  var l = Layout { trap = obj.trap }
  if !app p f l || l.refs.len > obj.refs.len - obj.nr then return reject obj
  if l.plan.slots > obj.slots then obj.slots = l.plan.slots
  obj.saved = obj.saved | l.saved
  obj.frame = l.frame
  for r in l.refs {
    if r.symbol < 0 || r.symbol > obj.count && r.symbol != GLOBALS && r.symbol != FUNCTION then return reject obj
    if r.pos < 0 || r.pos > p.size - 4 || r.dst < 0 || r.dst > 30 then return reject obj
    if r.offset < 0 || r.offset > 0xffffffff || r.symbol == GLOBALS && r.offset >= obj.bss then return reject obj
    obj.refs[obj.nr] = Reference { u32 (obj.text + r.pos), u32 r.symbol, u32 r.offset, u32 r.dst }
    obj.nr = obj.nr + 1
  }
  obj.symbols[id].offset = obj.text
  obj.symbols[id].size = p.size
  obj.text = obj.text + p.size
  true
}

-- ELF gABI 4.1 and 4.7. Unwritten fields remain zero.
fn header obj ref File, i int, name int, kind int, flags int, pos int, size int, stride int, linkid int, info int, alignment int = {
  let h = 64 + i * 64
  store obj.bytes h (u32 name)
  store obj.bytes (h + 4) (u32 kind)
  store obj.bytes (h + 8) (u64 flags)
  store obj.bytes (h + 24) (u64 pos)
  store obj.bytes (h + 32) (u64 size)
  store obj.bytes (h + 40) (u32 linkid)
  store obj.bytes (h + 44) (u32 info)
  store obj.bytes (h + 48) (u64 alignment)
  store obj.bytes (h + 56) (u64 stride)
}

-- AAELF64, Mapping symbols. Mark the A64 instructions and optional
-- literal pool with STB_LOCAL/STT_NOTYPE before the globals. Literal
-- ADRP/ADD pairs refer to the local STT_SECTION symbol for .text.
-- The startup object's weak absolute symbol carries the compact
-- writer declaration. The direct linker binds it from Metadata.
fn finish obj ref File, literals str -> bool = {
  if obj.failed || obj.text == 0 || obj.size > 0 || literals.len > CODE - obj.text then return reject obj
  if obj.assets < 0 || obj.assets > literals.len then return reject obj
  let bits = (if obj.writer then 1 else 0) + (if obj.assets != 0 then 2 else 0)
  if obj.spaces < 0 || obj.spaces > literals.len - obj.assets || obj.spaces != 0 && obj.writer then return reject obj
  let flags = if bits != 0 || obj.spaces != 0 then symbol obj "cell_binary_flags" else 0
  if obj.failed then return false
  let pool = TEXT + obj.text
  std.blit obj.bytes[pool..pool + literals.len] literals
  let local = if literals.len == 0 then 1 else 3
  let maps = local + (if obj.bss > 0 then 1 else 0)
  let rel = (pool + literals.len + 7) / 8 * 8
  var sym = rel
  for i in 0..obj.nr {
    let r = obj.refs[i]
    if r.symbol == 0 || r.symbol == u32 GLOBALS || r.symbol == u32 FUNCTION then {
      let data = r.symbol == u32 GLOBALS
      let entry = r.symbol == u32 FUNCTION
      if sym > obj.bytes.len - 48 then return reject obj
      if entry then {
        if r.offset < 2 || int r.offset > obj.count || obj.symbols[int r.offset].size == 0 then return reject obj
      } else if int r.offset >= (if data then obj.bss else literals.len) then return reject obj
      let sectionid = if entry then int r.offset + maps else if data then maps else local
      let addend = if entry then u64 0 else u64 ((if data then 0 else obj.text) + int r.offset)
      store obj.bytes sym (u64 r.pos)
      store obj.bytes (sym + 8) (u64 sectionid << 32 | ADR_PREL_PG_HI21)
      store obj.bytes (sym + 16) addend
      store obj.bytes (sym + 24) (u64 r.pos + 4)
      store obj.bytes (sym + 32) (u64 sectionid << 32 | ADD_ABS_LO12_NC)
      store obj.bytes (sym + 40) addend
      sym = sym + 48
    } else {
      if sym > obj.bytes.len - 24 then return reject obj
      store obj.bytes sym (u64 r.pos)
      store obj.bytes (sym + 8) (u64 (int r.symbol + maps) << 32 | CALL26)
      sym = sym + 24
    }
  }
  let strings = sym + (obj.count + maps + 1) * 24
  if strings > obj.bytes.len - obj.used then return reject obj
  store obj.bytes (sym + 24) (u32 34)
  obj.bytes[sym + 24 + 6] = 1
  if local == 3 then {
    store obj.bytes (sym + 48) (u32 37)
    obj.bytes[sym + 48 + 6] = 1
    store obj.bytes (sym + 48 + 8) (u64 obj.text)
    obj.bytes[sym + 72 + 4] = 3
    obj.bytes[sym + 72 + 6] = 1
  }
  if obj.bss != 0 then {
    let pos = sym + maps * 24
    obj.bytes[pos + 4] = 3
    obj.bytes[pos + 6] = 5
  }
  for i in 1..obj.count + 1 {
    let s = obj.symbols[i]
    let pos = sym + (i + maps) * 24
    store obj.bytes pos (u32 s.name)
    if i == flags then {
      obj.bytes[pos + 4] = 0x10
      if obj.spaces > 0 then {
        obj.bytes[pos + 6] = 1
        store obj.bytes (pos + 8) (u64 (obj.text + obj.assets + bits))
      } else {
        store obj.bytes (pos + 6) (u16 0xfff1)
        store obj.bytes (pos + 8) (u64 bits)
      }
      continue
    }
    obj.bytes[pos + 4] = 0x12
    if s.size > 0 then obj.bytes[pos + 6] = 1
    store obj.bytes (pos + 8) (u64 s.offset)
    store obj.bytes (pos + 16) (u64 s.size)
  }
  std.blit obj.bytes[strings..strings + obj.used] obj.names[0..obj.used]
  store obj.bytes 0 (u32 0x464c457f)
  store obj.bytes 4 (u32 0x010102)
  store obj.bytes 16 (u16 1)
  store obj.bytes 18 (u16 183)
  store obj.bytes 20 (u32 1)
  store obj.bytes 40 (u64 64)
  store obj.bytes 52 (u16 64)
  store obj.bytes 58 (u16 64)
  var sections = if obj.bss > 0 then 6 else 5
  store obj.bytes 62 (u16 4)
  header obj 1 1 1 6 TEXT (obj.text + literals.len) 0 0 0 4
  header obj 2 7 4 0 rel (sym - rel) 24 3 1 8
  header obj 3 18 2 0 sym (strings - sym) 24 4 (1 + maps) 8
  header obj 4 26 3 0 strings obj.used 0 0 0 1
  if obj.bss > 0 then header obj 5 40 8 3 rel obj.bss 0 0 0 8
  obj.size = strings + obj.used
  if obj.assets != 0 then {
    let start = (obj.size + 3) / 4 * 4
    if obj.assets > obj.bytes.len - start then return reject obj
    header obj sections 45 1 2 start obj.assets 0 0 0 4
    sections = sections + 1
    obj.size = start + obj.assets
    std.blit obj.bytes[start..obj.size] literals[0..obj.assets]
  }
  if obj.catalog[0] != 0 then {
    let start = (obj.size + 1) / 2 * 2
    if start > obj.bytes.len - 140 then return reject obj
    header obj sections 60 1 2 start 140 0 0 0 2
    sections = sections + 1
    obj.size = start + 140
    std.blit obj.bytes[start..obj.size] obj.catalog[0..140]
  }
  store obj.bytes 60 (u16 sections)
  true
}
