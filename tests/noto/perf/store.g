-- Benchmark-only persistent tier. Store complete GPU upload records in pages.
-- At most one face, one preparation format, 64 records and 2 MiB per bank.
type Record = rec id int, first int, paints int, words int, end int
type Index = rec format int, face arr 32 byte, count int, allocated int, payload obj buffer std.wgpu.Page, entries buffer Record
persist index Index
const LIMIT int = 512
fn count bytes int -> int = (bytes + 4095) / 4096

fn loadbytes pages ref buffer std.wgpu.Page, first int, dst view byte = {
  for p in 0..count dst.len {
    let n = std.ui.min 4096 (dst.len - p * 4096)
    std.wgpu.blit dst (p * 4096) pages[first + p].b 0 n
  }
}

fn savebytes pages ref buffer std.wgpu.Page, bytes str = {
  for p in 0..count bytes.len {
    let n = std.ui.min 4096 (bytes.len - p * 4096)
    if n == 4096 then push pages (try decode std.wgpu.Page bytes[p * 4096..p * 4096 + 4096]) else {
      var page = std.wgpu.Page { }
      std.wgpu.blit page.b 0 bytes (p * 4096) n
      push pages page
    }
  }
}

fn restore id int -> bool = {
  use std.text.color
  if index.format != format || !std.scene.samename index.face face then return false
  for i in 0..index.count {
    let r = index.entries[i]
    if r.id == id then {
      let handle = try openobj index.payload
      let pages = objref handle
      loadbytes pages r.first color.paints[0..r.paints]
      loadbytes pages (r.first + count r.paints) color.words[0..r.words]
      color.used = r.paints / 4
      color.end = r.end
      readbytes = readbytes + r.paints + r.words
      hits = hits + 1
      if inspect == MAPPED && r.paints + r.words > 524288 then {
        -- Sample the live pool before the handle drops. The host halts this VM.
        let keep, wait = channel int
        print "resident payload open " (pages.len) "\n"
        let _ = try recv wait
        let _ = send keep pages.len
      }
      return true
    }
  }
  false
}

fn save id int, paints str, words str, end int = {
  let n = count paints.len + count words.len
  if n > LIMIT then return
  if index.format != format || !std.scene.samename index.face face || index.count == 64 || index.allocated + n > LIMIT then {
    if index.count > 0 then replaced = replaced + 1
    index.count = 0
    index.format = format
    index.face = face
    var empty = buffer std.wgpu.Page
    newobj index.payload empty
    index.allocated = 0
  }
  let handle = try openobj index.payload
  let pages = objref handle
  let record = Record { id, pages.len, paints.len, words.len, end }
  if index.count == index.entries.len then push index.entries record else index.entries[index.count] = record
  savebytes pages paints
  savebytes pages words
  index.allocated = pages.len
  index.count = index.count + 1
  putpages = putpages + n
  writtendata = writtendata + paints.len + words.len
}

fn flush -> int = {
  if putpages == 0 then return 0
  let start = cpuTicks ()
  commit index
  cpuTicks () - start
}
