-- RFC 9000 tables 3 and 6. Exercise the client receive path and decrypt the
-- packets emitted at the boundaries between packet-number spaces.
global state std.quic.transport.State

fn setup = {
    use std.quic
    quic.streams.clear state.stream
    state = quic.transport.State { result = quic.Again, peersize = 12, probe = -1, idle = 30000000000 }
    quic.recovery.init state.loss 1200
    quic.streams.init state.stream
    var secret = arr 32 byte
    state.initialread = quic.crypto.traffic secret
    state.initialwrite = state.initialread
    state.hs.hsready = true
    state.hs.hsread = state.initialread
    state.hs.hswrite = state.hs.hsread
}

fn levels = {
    use std.quic
    for space in 0..2 {
        for kind in 0..31 {
            setup ()
            var body = arr 24 byte
            body[0] = byte kind
            var trigger = -1
            let err = quic.transport.frames state space body 1 0 trigger
            let allowed = kind <= 3 || kind == 6 || kind == 28
            if !allowed then {
                assert err == quic.errors.PROTOCOL_VIOLATION && trigger == kind
            } else if kind == 2 || kind == 3 then {
                -- ACK of packet 0 is legal once the client has sent it.
                assert quic.recovery.sent state.loss space 0 0 1200 true
                assert quic.transport.frames state space body 1 0 trigger == 0
            } else assert err == 0
        }
    }
    setup ()
    var trigger = -1
    assert quic.transport.frames state 2 "" 1 0 trigger == quic.errors.PROTOCOL_VIOLATION
}

fn coalesced = {
    use std.quic
    for invalid in 0..5 {
        setup ()
        let token = if invalid == 1 then "x" else ""
        var a = quic.packet.seal state.initialread quic.packet.Initial false 0 state.local state.local token (quic_handshake.decode "01") false
        let b = quic.packet.seal state.hs.hsread quic.packet.Handshake false 0 state.local state.local "" (quic_handshake.decode "01") false
        if invalid == 2 then a[a.len - 1] = a[a.len - 1] ^ 1
        if invalid == 3 then a[0] = a[0] & 0xbf
        -- The packet after the first valid Initial must have its source CID.
        state.firstpeer = invalid != 0
        state.initialpeersize = 12
        var wire = buffer byte
        if invalid == 4 then {
            -- A length-delimited Initial too short for a header-protection sample.
            for byte in a[0..32] { push wire byte }
            push wire 1
            push wire 0
        } else for byte in a { push wire byte }
        for byte in b { push wire byte }
        quic.transport.input state wire 1 0
        assert state.result == quic.Again
        assert state.receive[0].count == (if invalid == 0 then 1 else 0)
        assert state.receive[1].pending && state.receive[1].count == 1
        if invalid == 0 then assert (quic.transport.drive state 2).len == 1200
        let ack = quic.transport.drive state 2
        assert ack.len > 0 && ack[0] & 0xf0 == 0xe0
        assert (quic.transport.drive state 2).len == 0
    }
}

fn closeat bytes str, level std.quic.packet.Level, wirekind int, code int -> int = {
    use std.quic
    var packet = copy bytes
    var h = try quic.packet.header packet 12
    assert h.level == level
    var key = if level == quic.packet.Application then state.hs.app.write else if level == quic.packet.Handshake then state.hs.hswrite else state.initialwrite
    let opened = try quic.packet.unprotect packet h key 0
    let body = packet[opened.offset..opened.offset + opened.length]
    var p = 0
    assert quic.packet.number body p == wirekind && quic.packet.number body p == code
    if wirekind == 28 then { assert quic.packet.number body p == 0 }
    assert quic.packet.number body p == 0
    h.end
}

fn closing = {
    use std.quic
    for phase in 0..4 {
        setup ()
        state.hs.hsready = phase > 0
        state.hs.verified = phase >= 2
        state.loss.confirmed = phase == 3
        var secret = arr 32 byte
        quic.keys.install state.hs.app secret secret
        quic.transport.fail state 0x10e quic.transport.NO_TRIGGER
        let wire = quic.transport.drive state 1
        var p = 0
        if phase < 3 then {
            let level = if phase == 0 then quic.packet.Initial else quic.packet.Handshake
            p = closeat wire level 28 12
        }
        if phase >= 2 then p = p + closeat wire[p..wire.len] quic.packet.Application 29 0x10e
        assert p == wire.len && quic.transport.status state == quic.Lost
        quic.transport.input state wire 2 0
        quic.transport.close state
        assert (quic.transport.drive state 2).len == 0
    }
    setup ()
    let received = quic.packet.seal state.initialread quic.packet.Initial false 0 state.local state.local "" (quic_handshake.decode "1c000000") false
    quic.transport.input state received 1 0
    quic.transport.input state received 2 0
    quic.transport.close state
    assert quic.transport.status state == quic.Lost && (quic.transport.drive state 2).len == 0
}

fn numbers = {
    use std.quic
    setup ()
    state.loss.spaces[0].next = 0xffffffff
    assert quic.transport.numberfits state 0
    state.loss.spaces[0].next = 0x100000000
    assert !quic.transport.numberfits state 0
    state.loss.spaces[0].largest = 0x80000001
    assert quic.transport.numberfits state 0
    state.loss.spaces[0].largest = 0x80000000
    assert !quic.transport.numberfits state 0
    for space in 0..3 {
        setup ()
        state.loss.spaces[space].next = 0x3fffffffffffffff
        quic.transport.close state
        assert (quic.transport.drive state 1).len == 0 && state.result == quic.Lost
        assert (quic.transport.drive state 2).len == 0
    }
}

-- A 20-byte destination CID and 1100-byte Retry token leave 37 bytes for
-- frames. A five-byte ACK fits with 29 bytes of CRYPTO data; 30 needs a
-- second packet. Check the plaintext after authenticating each packet.
fn retryroom = {
    use std.quic
    for size in 29..31 {
        setup ()
        state.peersize = 20
        state.tokensize = 1100
        let data = "abcdefghijklmnopqrstuvwxyzABCD"
        assert quic.transport.queue state 0 (quic.transport.cryptoframe 0 data[0..size])
        assert quic.history.record state.receive[0] 0 1
        state.receive[0].pending = true
        let packets = if size == 29 then 1 else 2
        for pn in 0..packets {
            var wire = quic.transport.drive state 1
            assert wire.len == 1200
            var header = try quic.packet.header wire 12
            let opened = try quic.packet.unprotect wire header state.initialwrite pn
            let frames = wire[opened.offset..opened.offset + opened.length]
            assert opened.number == pn && frames.len == 37
            var p = 0
            if pn == 0 then {
                assert quic.packet.number frames p == 2
                for _ in 0..4 { assert quic.packet.number frames p == 0 }
            }
            if pn == packets - 1 then {
                assert quic.packet.number frames p == 6 && quic.packet.number frames p == 0
                assert quic.packet.number frames p == size && size <= frames.len - p
                assert quic_crypto.same frames[p..p + size] data[0..size]
                p = p + size
            }
            for b in frames[p..frames.len] { assert b == 0 }
        }
        assert (quic.transport.drive state 1).len == 0
    }
}

fn pathmtu = {
    use std.quic
    var conns = arr 4 sys.quic.Connection
    var lookup = sys.quic.Lookup { }
    for i in 0..3 {
        conns[i].live = true
        conns[i].peer.port = 443
        conns[i].peer.ip[0] = byte (if i == 2 then 127 else 192)
        sys.quic.states[i].result = quic.Ok
    }
    var error = quic.device.Datagram { kind = 4, port = 443 }
    error.ip[0] = 192
    sys.quic.incoming lookup conns (encode error)
    assert sys.quic.states[0].result == quic.Lost && sys.quic.states[1].result == quic.Lost
    assert sys.quic.states[2].result == quic.Ok && (quic.transport.drive sys.quic.states[0] 1).len == 0
}

fn main = {
    pathmtu ()
    levels ()
    coalesced ()
    closing ()
    numbers ()
    retryroom ()
    print "quic_wire: frame levels, coalescing, closing and packet-number limits passed\n"
}
