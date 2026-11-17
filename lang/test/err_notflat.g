-- expect: E024 doc:0 NotFlat Doc holds ref Item
-- expect: E024 f:1 NotFlat Msg holds view byte
-- expect: E024 g:0 NotFlat Reply holds ref Item
-- expect: E021 g:1 RootEscapes doc -> Reply.item
-- Messages and persistent roots are flat (lang.md 3): a message type, the
-- T of a wchan T, an rchan T or of decode T, holds no ref or view at any depth;
-- a persistent root's type holds none either. Each type is reported once.
-- A reference into doc, a root that grows, goes into no value (lang.md 2).
type Item = rec id int, w float;
type Msg = enum Ping n int | Text t view byte;
type Reply = rec item ref Item;
type Doc = rec head ref Item, items buffer Item;
persist doc Doc;
fn f = { let tx, rx = channel Msg; let m = decode Msg "x"; };
fn g ch wchan Reply = { try send ch (Reply { ref doc.items[0] }); };
