"""Programs in which an operand leaves its form early (docs/lang.md, "Handles").

The owners that the operands before it gave close then, whether or not they
had a name. Only native G is checked. The C build leaks most of them, and is
retiring.

Q leaves in one of three ways or gives 5, and A always leaves. S and N do as Q
in a field that is built in its destination. Each form runs in a function of
its own and in one that its call expands. The main function reports every form
that gives the wrong value or leaves its channel open.
"""
import re

TYPES = """type Tap = rec n int, tx wchan int
type Two = rec a Tap, b Tap
type Box = rec n int, tx wchan int, xs buffer int
type Name = rec text str, n int
type Held = rec tx wchan int, name Name, n int
type Deep = rec held Held, n int
type Mix = rec tap Tap, name Name, n int
type May = rec tx opt wchan int, n int
global slot opt Tap
fn ints n int -> buffer int = { var xs = buffer int; for i in 0..n { push xs i }; xs }
fn name n int -> Name = Name { (if n == 0 then "none" else "a text past fifteen bytes"), n }
fn tap t ref Tap -> Tap = Tap { 2, clone t.tx }
fn held t ref Tap -> Held = Held { clone t.tx, (name 1), 3 }
fn held_at t ref Tap, n int -> Held = Held { clone t.tx, (name n), n }
fn box_at t ref Tap, n int -> Box = Box { n, clone t.tx, ints n }
fn may t ref Tap -> opt Tap = Some (tap t)
fn take t Tap, n int -> int = t.n + n
fn lent tx wchan int, n int -> int = n
fn whole t Held, n int -> int = t.name.n + n
fn given t opt Tap, n int -> int = if let v = t then v.n + n else n
fn maybe t opt Held, n int -> int = if let v = t then v.name.n + n else n
fn chosen t opt Tap, m int, n int -> int = given t (m + n)
fn see tx ref wchan int = { print "" }
fn seen tx ref wchan int, n int = { print n }
fn again t ref opt Tap, n int = { print n }
fn later_again t ref opt Tap, n int = { yield (); print n }
fn deep t opt opt Tap, n int -> int = { let _ = t; n }
fn halved t ref Tap -> arr 2 opt Tap = { var a = arr 2 opt Tap; a[1] = Some (tap t); a }
fn halves t arr 2 opt Tap, n int -> int = { let _ = t; n }
fn kept a Tap, m int, n int = { print a.n m n }
fn look t ref Held, n int = { print t.name.n n }
fn both a Tap, t ref Tap, b opt Tap, n int = { print a.n t.n n; if b then print "" }
fn later tx wchan int -> Tap = { yield (); Tap { 2, tx } }
fn hold t Tap, n int = { yield (); assert t.n == 2 && n == 5 }
fn closed rx rchan int -> bool = select {
  recv rx m => if let _ = m then false else true
  default => false
}
"""
CALLS = {
    "call": "let _ = take (tap t) Q",
    "handle": "let _ = lent (clone t.tx) Q",
    "record": "let _ = whole (held t) Q",
    "option": "let _ = given (may t) Q",
    "wrapped": "let _ = given (tap t) Q",
    "tried": "let _ = take (try may t) Q",
    "chosen": "let _ = take (if n > 9 then Tap { 7, clone t.tx } else tap t) Q",
    "named": "let c = tap t; let _ = take c Q",
    "inner": "let _ = take (tap t) (take (tap t) Q)",
    "element": "var a = arr 2 opt Tap; a[0] = Some (tap t); let _ = given a[0] Q",
    "pushed": "var b = buffer Mix; push b Mix { (tap t), N, 3 }; assert b[0].name.n == 5",
    "gift": "let o, _ = channel arr byte 8; let _ = sendraw o (encode Q) (clone t.tx)",
    "start": "let b = spawn coro hold (tap t) Q; let _ = await b",
    "awaited": "let b = spawn coro later (clone t.tx); let _ = take (try await b) Q",
}
# A later operand gives the variable a new value. The argument keeps the old one.
RENEWED = {
    "renewed": "var c = tap t; let _ = take c (if true then { c = tap t; Q } else 0)",
    "renewed_handle": "var c = clone t.tx; let _ = lent c (if true then { c = clone t.tx; Q } else 0)",
    "renewed_lent": "var c = clone t.tx; see (ref c); let _ = lent c (if true then { c = clone t.tx; Q } else 0)",
    "renewed_record": "var c = held t; let v = whole c (if true then { c = Held { clone t.tx, (name 7), 3 }; Q } else 0); assert v == 6",
    "renewed_tried": "var c = Some (held t); let v = whole (try c) (if true then { c = Some Held { clone t.tx, (name 7), 3 }; Q } else 0); assert v == 6",
    "renewed_choice": "var c = held t; let v = whole (if n > 9 then held t else c) (if true then { c = Held { clone t.tx, (name 7), 3 }; Q } else 0); assert v == 6",
    "renewed_either": "var c = Some (held t); let v = whole (try (if n > 9 then Some (held t) else c)) (if true then { c = Some Held { clone t.tx, (name 7), 3 }; Q } else 0); assert v == 6",
    "renewed_found": "var c = Some (held t); let v = whole (if let z = c then z else held t) (if true then { c = Some Held { clone t.tx, (name 7), 3 }; Q } else 0); assert v == 6",
    "renewed_maybe": "var c = Some (held t); let v = maybe c (if true then { c = Some Held { clone t.tx, (name 7), 3 }; Q } else 0); assert v == 6",
    "renewed_chosen": "var c = Some (held t); let v = maybe (if n > 9 then Some (held t) else c) (if true then { c = Some Held { clone t.tx, (name 7), 3 }; Q } else 0); assert v == 6",
    "renewed_option": "var c = may t; let _ = take (try c) (if true then { c = may t; Q } else 0)",
}
# An assignment drops the old value once the whole new one is there. An operand
# that leaves keeps it. A try leaves a received record in its data stack.
COMPUTED = {
    "choice": "var c = held t; c = if n > 9 then held t else held_at t Q; assert c.n == 5",
    "choice_sized": "var c = box_at t 1; c = if n > 9 then box_at t 2 else box_at t Q; assert c.n == 5 && c.xs[4] == 4",
    "called": "var c = held t; for i in 0..2 { c = held_at t i }; c = held_at t Q; assert c.name.n == 5",
    "called_sized": "var c = box_at t 1; for i in 0..2 { c = box_at t i }; c = box_at t Q; assert c.xs.len == 5",
    "named": "let d = held_at t Q; var c = held t; c = d; assert c.n == 5",
    "dropped": "var c = held t; drop c; c = held_at t Q; assert c.n == 5",
    "dropped_sized": "var c = box_at t 1; drop c; c = box_at t Q; assert c.xs.len == 5",
    "argument": "var c = held t; let v = whole c (if true then { c = held_at t 7; Q } else 0); assert v == 6",
    "referred": "let x, _ = channel int; var c = Some (held t); let u = ref c; u = Some Held { clone x, (name (if true then { c = Some (held_at t 7); Q } else 0)), 3 }; let v = maybe c 2; assert v == 7",
    "referred_call": "var c = Some (held t); let u = ref c; u = Some (held_at t (if true then { c = Some (held_at t 7); Q } else 0)); let v = maybe c 2; assert v == 7",
    "tried": "let a, b = channel Held 1; try send a (held t); let v = whole (try recv b) Q; assert v == 6",
    "tried_given": "let a, b = channel Held 1; try send a (held t); var c = held_at t 7; let v = whole c (if true then { c = try recv b; Q } else 0); assert v == 12",
}
# These calls never run. A borrowed operand stays with its variable then.
# A second channel tells a value that closes twice from one that never does.
UNREACHED = {
    "lent_record": "var c = tap t; both (tap t) c (tap t) A",
    "lent_handle": "var c = clone t.tx; seen c A",
    "lent_option": "var c = may t; again c A",
    "lent_text": "var c = held t; look c A",
    "lent_field": "var c = Two { (tap t), (tap t) }; both (tap t) c.b (tap t) A",
    "lent_global": "slot = may t; let b = spawn coro later_again slot A; let _ = await b",
    "option": "var c = may t; let _ = given c A",
    "nested": "let _ = deep (Some (Some (tap t))) A",
    "array": "let _ = halves (halved t) A",
    "renewed": "let x, _ = channel int; var c = tap t; kept c (if n < 9 then { c = Tap { 3, clone x }; 3 } else 4) A",
    "renewed_choice": "let x, _ = channel int; var c = may t; let _ = chosen (if n > 9 then may t else c) (if n < 9 then { c = Some Tap { 3, clone x }; 3 } else 4) A",
    "renewed_last": "let x, _ = channel int; var c = tap t; kept c 3 (if how == 1 then { c = Tap { 3, clone x }; return 1 } else if how == 2 then { c = Tap { 3, clone x }; break } else if how == 3 then continue else return 5)",
}
FIELDS = {
    "fixed": "let b = Tap { tx = clone t.tx, n = Q }; assert b.n == 5",
    "nested": "let b = Two { Tap { 1, clone t.tx }, Tap { Q, clone t.tx } }; assert b.b.n == 5",
    "optional": "let b = May { clone t.tx, Q }; assert b.n == 5",
    "sized": "let b = Box { n, clone t.tx, S }; assert b.xs.len == 5",
    "sized_named": "let c = clone t.tx; let b = Box { n, c, S }; assert b.xs.len == 5",
    "kept": "let b = Held { clone t.tx, (name 1), Q }; assert b.n == 5",
    "late": "let b = Held { clone t.tx, N, 2 }; assert b.name.n == 5",
    "deep": "let b = Deep { Held { clone t.tx, N, 2 }, 5 }; assert b.held.name.n == 5",
    "replaced": "var b = Box { n, clone t.tx, ints 1 }; b = Box { n, clone t.tx, S }; assert b.xs.len == 5",
    "replaced_late": "var b = held t; b = Held { clone t.tx, N, 2 }; assert b.name.n == 5",
    "dropped": "var b = Box { n, clone t.tx, ints 1 }; drop b; b = Box { n, clone t.tx, S }; assert b.xs.len == 5",
    "dropped_late": "var b = held t; drop b; b = Held { clone t.tx, N, 2 }; assert b.name.n == 5",
    "assigned": "var c = clone t.tx; var b = held t; b = Held { c, { c = clone t.tx; let k = Q; name k }, 2 }; assert b.name.n == 5",
    "stored": "var a = arr 6 opt Tap; a[Q] = Some (tap t)",
}


def program(forms):
    leave = "(if how == 1 then return 1 else if how == 2 then break else if how == 3 then continue else 5)"
    text, main = TYPES, ""
    for name, form in forms.items():
        form = re.sub(r"\bS\b", "{ let k = Q; ints k }", form)
        form = re.sub(r"\bN\b", "{ let k = Q; name k }", form)
        form = re.sub(r"\bQ\b", leave, form)
        form = re.sub(r"\bA\b", leave.replace("else 5", "else return 5"), form)
        text += f"fn f_{name} t ref Tap, n int, how int -> int = {{ for _ in 0..2 {{ {form}; return 5 }}; 6 }}\n"
        text += f"fn g_{name} t ref Tap, n int, how int, end (fn int -> int) -> int = {{ for _ in 0..2 {{ {form}; return end 4 }}; 6 }}\n"
        main += f"  for how in 0..8 {{\n    let tx, rx = channel int\n    var t = Tap {{ 1, tx }}\n"
        main += f"    let got = if how < 4 then f_{name} (ref t) 0 how else (g_{name} (ref t) 0 (how - 4) {{ it + 1 }})\n    drop t\n    slot = None\n"
        main += "    let want = if how % 4 == 0 then 5 else if how % 4 == 1 then 1 else 6\n"
        main += f"    if got != want || !(closed rx) then {{ print \"{name} \" how \" gave \" got \"\\n\"; bad = true }}\n  }}\n"
    return text + "fn main = {\n  var bad = false\n" + main + "  assert !bad\n}\n"
