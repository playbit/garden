-- NIST ACVP-Server c719d09ba78c58c8a2083f0967c23fafb2e088bc,
-- gen-val/json-files/ML-KEM-keyGen-FIPS203, tcId 26. Compare SHA3-256
-- over the entire published ek and dk to keep the fixture small.
fn main = {
    var seed = arr 64 byte
    quic_crypto.unhex "662f991d44c84d2580dd89393968ec2ddd33b905195c3596ec5293cd714f78cb" seed[0..32]
    quic_crypto.unhex "c843f5583d31b7593c28859da3a127764d124352b6a7cc5b87d74ffc22894e05" seed[32..64]
    var key = std.mlkem.Private { }
    var ek = arr 1184 byte
    assert !std.mlkem.generate seed[0..63] key ek
    assert std.mlkem.generate seed key ek
    var expected = arr 32 byte
    quic_crypto.unhex "fc9cb40f71a8c3d42287012fa224bba234ce4ca619b72a9a5641e610ebb871e5" expected
    assert quic_crypto.same (std.keccak.sha3_256 ek) expected
    var dk = arr 2400 byte
    for i in 0..3 { std.mlkem.encode key.s[i] 12 dk[384 * i..384 * (i + 1)] }
    for i in 0..1184 { dk[1152 + i] = ek[i] }
    for i in 0..32 {
        dk[2336 + i] = key.hash[i]
        dk[2368 + i] = key.z[i]
    }
    quic_crypto.unhex "9a9ad7b1d349aebd64272a4a9a7deca30d83b4be65ce0468f87295025bfb4def" expected
    assert quic_crypto.same (std.keccak.sha3_256 dk) expected

    -- Go 1.26 crypto/mlkem/mlkemtest.Encapsulate768(ek, m), m = 00..1f.
    -- Check the full ciphertext against the peer before decapsulating it.
    var input = arr 64 byte
    for i in 0..32 {
        input[i] = byte i
        input[32 + i] = key.hash[i]
    }
    let derived = std.keccak.sha3_512 input
    var ciphertext = arr 1088 byte
    std.mlkem.encrypt key input[0..32] derived[32..64] ciphertext
    quic_crypto.unhex "337c080ae6cc8de88f883843caaac46c2d08fda9822d8c5c645a53dffd30904a" expected
    assert quic_crypto.same (std.keccak.sha3_256 ciphertext) expected
    var secret = arr 32 byte
    assert std.mlkem.decapsulate key ciphertext secret
    quic_crypto.unhex "7fc6531ec8b6db43f65e0c8d4ff56e1fa1b45bcc2335c9e5ce4df0fd880adeef" expected
    assert quic_crypto.same secret expected

    -- Go's dk.Decapsulate on the same ciphertext with its last bit changed.
    ciphertext[1087] = ciphertext[1087] ^ 1
    assert std.mlkem.decapsulate key ciphertext secret
    quic_crypto.unhex "39be2ab2ad542170adc35de2fcc8cc3b3cc108b26dbfc3ee069c256a7216e41b" expected
    assert quic_crypto.same secret expected
    assert !std.mlkem.decapsulate key ciphertext[1..1088] secret
    assert quic_crypto.same secret expected
    print "quic_mlkem: ML-KEM-768 key generation, ciphertext, decapsulation and implicit rejection matched\n"
}
