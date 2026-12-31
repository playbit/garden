-- More possible channel fields than actual message attachments.
fn main output wchan sys.ap.Boot = {
  let service, _ = channel std.quic.Request
  let out, inbox = channel arr byte
  let _, profile = channel arr byte
  let tohome, home = channel arr byte
  let _, blobs = channel sys.fs.transfer.Open
  let expire, expired = channel arr byte
  let full = sys.ap.Boot { Some service, Some out, Some inbox, Some profile, Some tohome, Some home, Some blobs, Some expire, Some expired, None }
  assert !send output full
  let tx, rx = channel arr byte
  try send output sys.ap.Boot { vault = Some rx }
  try send tx (encode (int 42))
}
