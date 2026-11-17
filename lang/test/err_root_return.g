-- expect: E021 f:3 RootEscapes xs -> the result
-- expect: E021 g:4 RootEscapes xs -> the result
-- expect: E021 h:2 RootEscapes t -> the result
-- expect: E021 k:1 RootEscapes x -> the result
-- A reference returned past its root (lang.md 2, "Binding and
-- references"): into a local buffer, through a let, a slice of a local
-- copy, and into a parameter copied in. first is fine: its result is
-- rooted in a reference parameter, which is the caller's.
type Item = rec id int, w float;
fn first xs ref buffer Item -> ref Item = ref xs[0];
fn f -> ref Item = { var xs = buffer Item; push xs Item { 1, 0 }; ref xs[0]; };
fn g -> ref Item = { var xs = buffer Item; push xs Item { 1, 0 }; let r = ref xs[0]; return r; };
fn h xs view Item -> view Item = { let t = copy xs; t[0..1]; };
fn k x arr Item -> view Item = x[0..1];
