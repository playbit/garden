-- Run by tests/ui-gallery.py --text-selection after its drag and Cmd-C.
fn main startup std.start.Grants = {
  use std.clipboard
  var grants = startup
  var client = try clipboard.open (ref grants)
  let expected = "Follow the well-marked path—east of the gate."
  assert clipboard.paste (ref client.clipboard) 1 0
  var offer = u64 0
  loop {
    let p = try recv client.clipboard.inbox
    let h = clipboard.header p
    assert h.request == 1
    if h.op == clipboard.BEGIN then offer = h.offer else if h.op == clipboard.PUBLISH then break else {
      assert h.op == clipboard.FORMAT && h.item == 0 && h.format == 0
      assert ui_selection.same p[clipboard.HEADER + 1..p.len] (clipboard.textformat ())
    }
  }
  assert offer != 0 && clipboard.emit (ref client.clipboard) { op = clipboard.READ, request = 2, offer = offer } ""
  var pos = 0
  loop {
    let p = try recv client.clipboard.inbox
    let h = clipboard.header p
    assert h.request == 2 && h.offer == offer
    if h.op == clipboard.END_DATA then break
    assert h.op == clipboard.DATA
    for b in p[clipboard.HEADER..p.len] {
      assert pos < expected.len && expected[pos] == b
      pos = pos + 1
    }
  }
  assert pos == expected.len
  print "selection_clip: copied both rows with their original bytes\n"
}
