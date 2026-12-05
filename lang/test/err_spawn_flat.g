-- expect: E024 f:2 NotFlat ref int is a reference
-- expect: E026 g:1 Stacks argument 1 of spawn cell is variable-size, Doc; a cell's first message is fixed-size
-- spawn's arguments are the new cell's first message (lang.md 4, "Actors"),
-- so each parameter's type is flat, as every message type is, and
-- fixed-size, since the message is one record of them.
type Doc = rec items buffer int
fn reads r ref int = { }
fn takes d Doc = { }
fn f = { var n = 1; let _ = try spawn cell reads n; }
fn g = { let _ = try spawn cell takes Doc { buffer int }; }
