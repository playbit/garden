-- ELF64 little-endian AArch64 relocatable object for the first app.
-- One text section, its relocations, global symbols and a shared string
-- table. Reserve the five section headers before writing the text so
-- no instruction moves. Publish size only after every reference resolves.
const TEXT int = 64 + 5 * 64

const NAMES str = "\0.text\0.rela.text\0.symtab\0.strtab\0$x\0$d\0"
const LIMIT int = 16384
const CALL26 u64 = 283

type Symbol = rec name int, offset int, size int

type File = rec
  bytes arr LIMIT byte,
  size int,
  text int,
  names arr 1024 byte,
  used int,
  symbols arr 65 Symbol,
  count int,
  refs arr 256 Relocation,
  nr int,
  trap int,
  slots int,
  saved u64,
  failed bool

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

fn add obj ref File, f ref ssa.Func, id int -> bool = {
  if obj.failed || obj.size > 0 || id <= 0 || id > obj.count || obj.symbols[id].size != 0 then return reject obj
  var p = Page { }
  var l = Layout { trap = obj.trap }
  if !app p f l || p.size > LIMIT - TEXT - obj.text || l.nr > obj.refs.len - obj.nr then return reject obj
  if l.plan.slots > obj.slots then obj.slots = l.plan.slots
  obj.saved = obj.saved | l.saved
  for i in 0..l.nr {
    let r = l.refs[i]
    if r.symbol < 0 || r.symbol > obj.count then return reject obj
    obj.refs[obj.nr] = r
    obj.refs[obj.nr].pos = obj.text + r.pos
    obj.nr = obj.nr + 1
  }
  obj.symbols[id].offset = obj.text
  obj.symbols[id].size = p.size
  let offset = TEXT + obj.text
  std.blit obj.bytes[offset..offset + p.size] p.bytes[0..p.size]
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
-- literal pool with STB_LOCAL/STT_NOTYPE symbols before the globals.
fn finish obj ref File, literals str -> bool = {
  if obj.failed || obj.text == 0 || obj.size > 0 || literals.len > LIMIT - TEXT - obj.text then return reject obj
  let pool = TEXT + obj.text
  std.blit obj.bytes[pool..pool + literals.len] literals
  let maps = if literals.len == 0 then 1 else 2
  let rel = (pool + literals.len + 7) / 8 * 8
  var sym = rel
  for i in 0..obj.nr {
    let r = obj.refs[i]
    if r.symbol == 0 then {
      if r.offset < 0 || r.offset >= literals.len then return reject obj
      let ins = adr r.dst (obj.text + r.offset - r.pos)
      if ins == 0 then return reject obj
      store obj.bytes (TEXT + r.pos) ins
    } else {
      if sym > LIMIT - 24 then return reject obj
      store obj.bytes sym (u64 r.pos)
      store obj.bytes (sym + 8) (u64 (r.symbol + maps) << 32 | CALL26)
      sym = sym + 24
    }
  }
  let strings = sym + (obj.count + maps + 1) * 24
  if strings > LIMIT - obj.used then return reject obj
  store obj.bytes (sym + 24) (u32 34)
  obj.bytes[sym + 24 + 6] = 1
  if maps == 2 then {
    store obj.bytes (sym + 48) (u32 37)
    obj.bytes[sym + 48 + 6] = 1
    store obj.bytes (sym + 48 + 8) (u64 obj.text)
  }
  for i in 1..obj.count + 1 {
    let s = obj.symbols[i]
    let pos = sym + (i + maps) * 24
    store obj.bytes pos (u32 s.name)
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
  store obj.bytes 60 (u16 5)
  store obj.bytes 62 (u16 4)
  header obj 1 1 1 6 TEXT (obj.text + literals.len) 0 0 0 4
  header obj 2 7 4 0 rel (sym - rel) 24 3 1 8
  header obj 3 18 2 0 sym (strings - sym) 24 4 (1 + maps) 8
  header obj 4 26 3 0 strings obj.used 0 0 0 1
  obj.size = strings + obj.used
  true
}
