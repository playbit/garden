-- Same grants and main loop as sys.ap, with an ordinary C fixture as KVR
-- and a local selection for the disposable Alice account.
fn main = {
  let _, input = endpoint sys.ap.Boot
  var boot = try recv input
  var compartment = try recv input
  let tx, inbox = channel arr byte 4
  let fixture = try decode prog arr byte (sha256 "garden.fixture.apstorekvr.v1")
  let _ = try spawn fixture inbox
  let selectstore, selections = channel arr byte 1
  let hold, idle = channel bool
  let _ = try spawn owner selectstore idle
  compartment.out = Some tx
  compartment.inbox = Some selections
  sys.ap.run boot compartment input
  let _ = send hold true
}

-- This fixture owner can be stopped independently while both QUIC and the
-- AP client stay up. Losing its writer withdraws the local store selection.
fn owner selectstore wchan arr byte, idle rchan bool = {
  var id = arr 16 byte
  for i in 0..16 { id[i] = byte (16 + i) }
  let choice = sys.ap.store.Selection { 1, sys.ap.store.logicalid id }
  assert send selectstore (encode choice)
  let _ = recv idle
}
