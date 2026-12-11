-- NIST SHA-3 and SHAKE example values for 0-bit and 1600-bit messages.
-- https://csrc.nist.gov/projects/cryptographic-standards-and-guidelines/example-values
fn check got str, hex str = {
    assert hex.len == 2 * got.len
    let digits = "0123456789abcdef"
    for i in 0..got.len {
        assert hex[2 * i] == digits[int (got[i] >> 4)]
        assert hex[2 * i + 1] == digits[int (got[i] & 15)]
    }
}

fn main = {
    check (std.keccak.sha3_256 "") "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a"
    check (std.keccak.sha3_512 "") "a69f73cca23a9ac5c8b567dc185a756e97c982164fe25859e0d1dcc1475c80a615b2123af1f5f94c11e3e9402c3ac558f500199d95b6d3e301758586281dcd26"
    var message = arr 200 byte
    for i in 0..message.len { message[i] = 0xa3 }
    check (std.keccak.sha3_256 message) "79f38adec5c20307a98ef76e8324afbfd46cfd81b22e3973c65fa1bd9de31787"
    check (std.keccak.sha3_512 message) "e76dfad22084a8b1467fcf2ffa58361bec7628edf5f3fdc0e4805dc48caeeca81b7c13c30adf52a3659584739a2df46be589c51ca1a4a8416df6545a1ce8ba00"

    var state = std.keccak.shake128 message
    var out = arr 512 byte
    std.keccak.squeeze state out[0..167]
    std.keccak.squeeze state out[167..168]
    std.keccak.squeeze state out[168..168]
    std.keccak.squeeze state out[168..170]
    std.keccak.squeeze state out[170..512]
    check out[0..32] "131ab8d2b594946b9c81333f9bb6e0ce75c3b93104fa3469d3917457385da037"
    check out[152..184] "a000c1d08b98ef933f806445bf87f8b009ba9e94f7266122ed7ac24e5e266c42"
    check out[480..512] "44c9fb359fd56ac0a9a75a743cff6862f17d7259ab075216c0699511643b6439"
    std.keccak.shake256 message out
    check out[0..32] "cd8a920ed141aa0407a22d59288652e9d9f1a7ee0c1e7c1ca699424da84a904d"
    check out[480..512] "6a1a9d7846436e4dca5728b6f760eef0ca92bf0be5615e96959d767197a0beeb"

    -- OpenSSL SHA3-256 of zero bytes at both padding boundaries.
    let zeros = arr 136 byte
    check (std.keccak.sha3_256 zeros[0..135]) "7d080d7ba978a75c8a7d1f9be566c859084509c9c2b4928435c225d5777d98e3"
    check (std.keccak.sha3_256 zeros) "e772c9cf9eb9c991cdfcf125001b454fdbc0a95f188d1b4c844aa032ad6e075e"
    print "quic_keccak: FIPS 202 hashes, SHAKE output and rate boundaries matched\n"
}
