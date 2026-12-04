-- Node Ed25519 and OpenSSL ML-DSA-65 generate the independent examples
-- in ap/testdata/account-proof-v1.json. A zero signing randomizer selects
-- the deterministic FIPS 204 example in this test.
fn main = {
  var seed = arr 16 byte
  var account = arr 16 byte
  var pq = arr 32 byte
  var nonce = arr 32 byte
  for i in 0..16 {
    seed[i] = byte i
    account[i] = byte (i + 16)
  }
  for i in 0..32 {
    pq[i] = byte (i + 128)
    nonce[i] = byte (i + 96)
  }
  let prk = sys.vault.mac "app.playbit.account-key.v1" "" seed
  var one = arr 1 byte
  one[0] = 1
  let ed = sys.vault.mac prk "app.playbit.account.signing.v1" one
  for op in 0..2 {
    use std.ap
    let message = if op == 0 then ap.transcript "localhost" "alice@example.invalid" ap.EmailLogin nonce else ap.transcript "localhost" account ap.BlobLogin nonce
    var reply = std.vault.AccountReply { }
    assert sys.vault.accountproof.signboth ed pq account message (arr 32 byte) reply
    assert ap.equal reply.account account && reply.data.len == 3374 && reply.data[0] == 1
    let digest = sha256 reply.data
    let want = if op == 0 then "31e4da6f026d9b7006aa88ce8b96bcf02afffa36ecedc417d71adf01c55df564" else "24311d01e7caa8c8e9a409e5d22f0d08177aba22bc64cd6cae983f84d8913032"
    assert vault.hexsame digest want
    var frame = buffer 3379 byte
    ap.proofframe reply.data frame
    assert frame.len == 3379 && frame[2] == 13 && frame[3] == 47 && frame[4] == ap.PROOF
  }
  print "accountproof: relay and blob proofs match OpenSSL and Node\n"
}
