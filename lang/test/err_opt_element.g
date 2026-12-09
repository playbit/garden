-- expect: E008 caps:1 Type expected opt opt cap Any, got opt opt cap Memory
-- expect: E008 user:1 Type expected opt Admin, got opt User
-- expect: E008 main:6 Type expected opt view byte, got opt arr 4 byte
-- expect: E008 main:7 Type expected opt view byte, got opt arr 4 byte
-- expect: E008 main:8 Type expected opt view byte, got opt buffer byte
-- expect: E008 main:9 Type expected opt opt int, got opt int
-- expect: E008 main:10 Type expected opt packed E, got opt E
-- expect: E008 main:11 Type expected opt cap Any, got opt wchan int
-- expect: E008 main:12 Type expected opt cap Channel, got opt rchan int
-- An opt fits another opt only where its element keeps its bytes (lang.md
-- 2, "Types"): the same type, across a name or a capability as cap Any. An
-- opt goes over as its tag and payload, so no other conversion of the
-- element is made under the tag: an arr or a buffer is no view there, an
-- int no opt int, a variant no packed enum and a channel end no cap, and
-- under a further opt a capability is no cap Any either. A name is crossed
-- under further opts too, as deep does, and two names never meet, so an
-- opt User is no opt Admin though both are cap Any. The line before the
-- last has the two that fit at the top; a program unwraps the opt and
-- converts the value, as the last call does.
type E = enum A n int | B
type Msg = arr 4 byte
fn size v opt view byte -> int = if let w = v then w.len else 0
fn sb body (fn int -> opt view byte) -> int = size (body 1)
fn two v opt opt int -> int = if let w = v then if let x = w then x else 1 else 2
fn packs v opt packed E -> bool = if v then true else false
fn any a opt cap Any -> bool = if a then true else false
fn chan a opt cap Channel -> bool = if a then true else false
fn named v opt arr 4 byte -> int = if let b = v then b.len else 0
fn msg -> opt Msg = Some (arr 4 byte)
fn nested v opt opt arr 4 byte -> int = 1
fn deep v opt opt Msg -> int = nested v
fn anys v opt opt cap Any -> int = 1
fn caps v opt opt cap Memory -> int = anys v
type User = cap Any
type Admin = cap Any
fn admin a opt Admin -> bool = if a then true else false
fn user a opt User -> bool = admin a
fn memory a opt cap Memory -> bool = admin a
fn main = {
  var o = Some (arr 4 byte)
  var b = buffer byte
  push b 1
  var ob = Some b
  let w, r = channel int 4
  print (size o)
  print (sb { o })
  print (size ob)
  print (two (Some 3))
  print (packs (Some A { 3 }))
  print (any (Some w))
  print (chan (Some r))
  print (named (msg ())) (any (memcreate 4096))
  print (if let a = o then size a else size None)
}
