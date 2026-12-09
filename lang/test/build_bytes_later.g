-- expect: ok
-- build: E025 m1:2 Schema task int stays in its cell
-- build: E029 p:2 Actor a variable-size message across cells, Doc
-- build: E029 f:1 Actor a variable-size message across cells, Doc
-- build: E025 g:1 Schema Held holds task int, which stays in its cell
-- build: E029 h:1 Actor decode of a variable-size type, Doc
-- build: E025 k:1 Schema Gift holds a handle, which bytes cannot carry
-- build: E025 w:3 Schema wchan Held holds task int, which stays in its cell
-- build: E029 v:3 Actor a variable-size message across cells, Doc
-- build: E008 r:1 Type endpoint bool: the boot channel's messages are int in this program
-- What check accepts and build refuses (lang.md 5): a message type on the
-- boot channel is fixed-size or an arr of fixed-size elements, since a
-- variable-size value's bytes have no check yet, and holds no handle that
-- stays in its cell, a task or a capability of no known kind; decode
-- likewise, and of no handle at all, since bytes carry none; and spawn's
-- arguments as the boot channel's messages, a channel's handle crossing
-- when its values do; and the sending handle that is sendraw's gift
-- likewise, since it leaves the cell. A program's boot channel has one
-- message type. m and p spawn, so they suspend and are inlined into
-- main, whose refusals come before those of the functions it calls.
type Doc = rec items buffer int
type Gift = rec m cap Memory
type Held = rec t task int
fn one -> int = 1
fn held t task int = { }
fn far docs rchan Doc = { }
fn f = { let _, _ = endpoint Doc }
fn g = { let _, _ = endpoint Held }
fn h b str = { let _ = decode Doc b }
fn k b str = { let _ = decode Gift b }
fn w = { let out, _ = channel arr byte; let tx, _ = channel Held; let _ = sendraw out "x" tx }
fn v = { let out, _ = channel arr byte; let tx, _ = channel Doc; let _ = sendraw out "x" tx }
fn m1 = { let t = spawn coro one; let _ = try spawn cell held t }
fn p = { let _, rx = channel Doc; let _ = try spawn cell far rx }
fn q = { let _, _ = endpoint int }
fn r = { let _, _ = endpoint bool }
fn main = { f (); g (); h "x"; k "x"; w (); v (); m1 (); p (); q (); r (); exit 0 }
