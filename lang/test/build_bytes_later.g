-- expect: ok
-- build: E029 f:1 Actor a variable-size message, Doc (A7)
-- build: E029 g:1 Actor a capability in a message, Gift (A7)
-- build: E029 h:1 Actor decode of a variable-size type, Doc (A7)
-- build: E029 k:1 Actor a capability in a decoded message, Gift (A7)
-- What check accepts and build refuses until A7 (lang.md 5): a message
-- type on the boot channel is fixed-size or an arr of fixed-size elements,
-- since a variable-size value's bytes have no decode yet, and carries no
-- capability, since this ABI carries a message's one capability beside its
-- bytes (sendraw); decode likewise.
type Doc = rec items vec int;
type Gift = rec m cap Memory;
fn f = { let a, b = endpoint Doc; };
fn g = { let a, b = endpoint Gift; };
fn h b view byte = { let d = decode Doc b; };
fn k b view byte = { let g = decode Gift b; };
fn main = { f (); g (); h "x"; k "x"; exit 0; };
