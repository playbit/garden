-- expect: E013 call:1 Discarded Both, which no binding holds: bind it first
-- expect: E013 tried:1 Discarded opt Both, which no binding holds: bind it first
-- expect: E013 triedsome:1 Discarded opt Both, which no binding holds: bind it first
-- expect: E013 triedpick:1 Discarded opt Both, which no binding holds: bind it first
-- expect: E013 triedtext:1 Discarded opt Label, which no binding holds: bind it first
-- expect: E013 cons:1 Discarded Both, which no binding holds: bind it first
-- expect: E013 block:1 Discarded Both, which no binding holds: bind it first
-- expect: E013 own:3 Discarded Both, which no binding holds: bind it first
-- expect: E013 fresh:2 Discarded Both, which no binding holds: bind it first
-- expect: E013 chans:3 Discarded wchan int, which no binding holds: bind it first
-- expect: E013 mapped:1 Discarded opt cap Memory, which no binding holds: bind it first
-- expect: E021 mapped:1 RootEscapes a temporary -> _
-- expect: E013 cloned:1 Discarded opt cap Memory, which no binding holds: bind it first
-- expect: E013 received:1 Discarded rchan int, which no binding holds: bind it first
-- expect: E013 sent:1 Discarded wchan int, which no binding holds: bind it first
-- expect: E013 awaited:1 Discarded task int, which no binding holds: bind it first
-- expect: E013 looped:1 Discarded rchan int, which no binding holds: bind it first
-- A value holding a handle where its context does not take it, used in
-- place, lies in no binding the emitter drops (lang.md 4, "Handles are
-- single-owner"): a part read out of a call's result (call), of an option
-- that try takes apart (tried, triedsome, triedpick, triedtext), of a
-- construction (cons) or of a block's value that is its own binding
-- (block), a choice with a branch that yields its own binding (own) or a
-- new value (fresh), or one whose storage is not followed (chans), and a
-- capability mapped or cloned, a channel received or sent on and a task
-- awaited that no binding holds. A choice of places outside it lends the
-- place that ran, which keeps and drops its value (lent), and is clean;
-- so is a part read twice through try on a binding (triedplace);
-- so are a choice taken (taken) and a match on a call's result, whose arm
-- takes the handles (matched).
type Both = rec m cap Memory, n int
type E = enum A h cap Memory | B h cap Memory, n int
fn mk -> Both = Both { try memcreate 4096, 1 }
fn mke -> E = B { try memcreate 4096, 2 }
fn mkr -> rchan int = { let _, rx = channel int 1; rx; }
fn mkw -> wchan int = { let tx, _ = channel int 1; tx; }
fn seven -> int = 7
fn call = { print (mk ()).n "\n"; }
fn mko -> opt Both = Some (mk ())
fn tried = { print (try mko ()).n "\n"; }
fn triedsome = { print (try (Some (mk ()))).n "\n"; }
fn triedpick c bool = { print (try (if c then mko () else None)).n "\n"; }
type Label = rec m opt cap Memory, s str
fn triedtext = { print (try (Some (Label { memcreate 4096, "x" }))).s "\n"; }
fn triedplace = { let o = Some (Label { memcreate 4096, "x" }); print (try o).s " " (try o).s "\n"; }
fn cons = { print Both { try memcreate 4096, 1 }.n "\n"; }
fn block = { print { var z = mk (); z; }.n "\n"; }
fn own = { var o = Some (mk ()); let y = mk (); print (if let h = o then h else y).n "\n"; }
fn fresh c bool = { let x = mk (); print (if c then x else mk ()).n "\n"; }
fn chans c bool = { let w1 = mkw (); let w2 = mkw (); print (send (if c then w1 else w2) 1) "\n"; }
fn mapped = { let _ = try map (try memcreate 4096); }
fn cloned = { let _ = clone (try memcreate 4096); }
fn received = { print (try recv (mkr ())) "\n"; }
fn sent = { print (send (mkw ()) 1) "\n"; }
fn awaited = { print (try await spawn coro seven ()) "\n"; }
fn looped = { for v in mkr () { print v "\n"; }; }
fn lent c bool = {
  let x = mk ()
  let y = mk ()
  let v = try map (if c then x else y).m
  store v 0 (u32 1)
  print { if c then x else y; }.n "\n"
}
fn taken c bool = { let z = if c then mk () else mk (); print z.n "\n"; }
fn matched = { match mke () { A _ => print 1 "\n"; B _ n => print n "\n"; }; }
