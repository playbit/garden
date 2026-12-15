-- The private Home-to-account Channel. Solicited replies echo the request
-- generation. A BEGIN's body is the attempt's key slot and the email. Home
-- deposits the account key with the vault under that slot's name first, so
-- the key itself never crosses this Channel (docs/vault.md).
const BEGIN byte = 1

const CANCEL byte = 2
const CONFIRM byte = 3
const SIGNOUT byte = 4
const OFFER byte = 5
const STATUS byte = 6
const REFUSED byte = 7
const OFFLINE byte = 8
const UNCONFIRMED byte = 9
const INCOMPATIBLE byte = 10

-- Unsolicited replacement view, including up to 32 boot IDs.
const MEMBERS byte = 11

fn packet op byte, serial u64, body str -> arr byte = {
  var bytes = buffer 560 byte
  push bytes op
  for i in 0..8 { push bytes (byte (serial >> u64 (i * 8) & 255)) }
  for b in body { push bytes b }
  copy bytes[0..bytes.len]
}

fn serial packet str -> u64 = {
  var n = u64 0
  for i in 0..8 { n = n | u64 packet[1 + i] << u64 (8 * i) }
  n
}

-- Recovered credential v1 carries the account ID, classical secret and ML-DSA seed.
const DUAL_MAGIC str = "GAC1"

const DUAL_BYTES int = 68

fn dualkey encoded str -> bool = encoded.len == DUAL_BYTES && ap.equal encoded[0..4] DUAL_MAGIC && !ap.equal encoded[4..20] (arr 16 byte)

fn seed text str -> opt arr 16 byte = {
  if text.len != 23 || text[0] != 97 then return None
  let alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
  var value = arr 16 byte
  for b in text[1..23] {
    var d = 0
    while d < 58 && alphabet[d] != b { d = d + 1 }
    if d == 58 then return None
    for k in 0..16 {
      let v = int value[15 - k] * 58 + d
      value[15 - k] = byte (v % 256)
      d = v / 256
    }
    if d != 0 then return None
  }
  Some value
}

-- An attempt's two key items in the account's compartment: the deposited
-- account key and the signing seed expanded from it. Two slots, so that a
-- new attempt never names the pair in use and the AP client can forget
-- every pair its identity does not name.
const KEYSLOTS int = 2

fn keyname slot byte -> str = if slot == 1 then "account-key.1" else "account-key.2"
fn signername slot byte -> str = if slot == 1 then "signing-key.1" else "signing-key.2"

-- The selected account generation and logical KVT on the private owner-to-AP Channel.
type Selection = rec generation u64, logical arr 16 byte

fn storeid account str -> arr 16 byte = {
  assert account.len == 16
  var input = buffer 64 byte
  for b in "garden.store.v1\0" { push input b }
  for b in account { push input b }
  for b in "vault.account.v1" { push input b }
  let hash = sha256 input
  var id = arr 16 byte
  blit id hash[0..16]
  id
}
