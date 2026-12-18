-- run: codec: round trips and malformed data passed
type Target = rec n int
type List = rec items arr 2 Target, links arr 1 opt link Target
type Record = rec count u16, valid bool
type Choice = enum#u32 Flag#513 valid bool | Number#0 n int
type Note = rec first str, second str
fn main = {
  let r = Record { 400, true }
  let bytes = encode r
  assert bytes.len == 4 && (load u16 bytes 0) == 400
  assert (try decode Record bytes).valid
  let msg = encode (Flag { true })
  assert (load u32 msg 0) == 513
  let m = try memcreate 4096
  let b = try map m
  for i in 0..16 { b[i + 1] = msg[i] }
  if let item = decode Choice b[1..17] then assert match item { Flag ok => ok; Number _ => false } else assert false
  b[9] = 2
  if let _ = decode Choice b[1..17] then assert false
  store b 1 (u32 0)
  if let _ = decode Choice b[1..17] then {} else assert false
  if let _ = decode Choice b[1..16] then assert false
  let note = Note { "short", "longer than fifteen" }
  let wire = encode note
  let result = try decode Note wire
  assert result.first.len == 5 && result.second.len == 19
  var own = List { }
  own.items[1].n = 91
  own.links[0] = ref own.items[1]
  let snapshot = try decode List (encode own)
  own.links[0] = None
  assert (try snapshot.links[0]).n == 91
  print "codec: round trips and malformed data passed\n"
  exit 0
}
