-- Load with the clipboard grant and no compositor grant. The process and
-- its provider counter retain their identity across a desktop restart.
fn main startup std.start.Grants = {
  var grants = startup
  var client = try std.clipboard.open (ref grants)
  clipboard.putlocal (ref client.clipboard)
  var reads = 0
  loop {
    let packet = try recv client.clipboard.inbox
    let h = std.clipboard.header packet
    if h.op == std.clipboard.DONE then {
      assert h.request == 51 && packet[std.clipboard.HEADER] == std.clipboard.OK
      print "clipboard-provider: ready\n"
    } else if h.op == std.clipboard.READ then {
      assert h.offer == 152 && h.item == 0 && h.format == 1
      assert std.clipboard.payload (ref client.clipboard) h "promised"
      reads = reads + 1
      print "clipboard-provider: reads " reads "\n"
    }
  }
}
