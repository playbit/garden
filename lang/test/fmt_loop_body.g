-- fmt: same
-- A bare construction is a type error here. Keep its field values when
-- formatting a draft so a subsequent edit can still use them.
fn repeat = loop { x = 1, y = 2 }
fn wait = while ready { x = 1, y = 2 }
fn visit = for i in xs { x = i, y = 2 }
fn single = {
  var x = 0
  while x < 1 { x = 1, }
}
