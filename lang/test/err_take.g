-- expect: E027 fromlet:3 Moved m.tx is part of m, which is no var
-- expect: E027 notopt:3 Moved p.tx is part of p
-- What a move may not take from a value (lang.md 4, "Handles are
-- single-owner"): an opt part of a let, which no move changes, and a part
-- that is no opt, which could not be left None.
type Msg = rec n int;
type Note = rec tx opt wchan Msg, n int;
type Pair = rec tx wchan Msg;
fn fromlet = {
  let tx, rx = channel Msg;
  let m = Note { tx = Some tx, n = 1 };
  let t = m.tx;
};
fn notopt = {
  let tx, rx = channel Msg;
  var p = Pair { tx = tx };
  let t = p.tx;
};
