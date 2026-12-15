-- RFC 9000 §§5.1.1–2, 9, 10.3.1, 18.2 and 19.15–16.
global client std.quic.transport.State

fn preferred = {
    let s = ref client
    s = std.quic.transport.State { peersize = 1 }
    s.peer[0] = 42
    -- ODCID, initial SCID (42), IPv4 preferred address with CID 43 and token 44.
    var tp = arr 49 byte
    tp[2] = 15
    tp[3] = 1
    tp[4] = 42
    tp[5] = 13
    tp[6] = 42
    tp[7] = 192
    tp[10] = 1
    tp[11] = 1
    tp[12] = 187
    tp[31] = 1
    tp[32] = 43
    tp[33] = 44
    assert std.quic.handshake.transportparams s.hs tp "*"
    s.hs.verified = true
    assert std.quic.transport.installed s
    assert s.cids[1].valid && s.cids[1].seq == 1 && s.cids[1].size == 1
    assert s.cids[1].bytes[0] == 43 && s.cids[1].token[0] == 44 && s.currentseq == 0

    var announce = arr 20 byte
    announce[0] = 2
    announce[2] = 1
    announce[3] = 45
    announce[4] = 46
    var p = 0
    assert std.quic.transport.newcid s announce p == std.quic.errors.CONNECTION_ID_LIMIT
    -- A repeated sequence number with a larger Retire Prior To rotates the CID.
    announce[0] = 1
    announce[1] = 1
    announce[3] = 43
    announce[4] = 44
    p = 0
    assert std.quic.transport.newcid s announce p == 0 && s.currentseq == 1 && s.peer[0] == 43
    var reset = arr 21 byte
    reset[5] = 44
    assert !std.quic.transport.stateless s reset
    s.senttopeer = true
    assert std.quic.transport.stateless s reset
    -- Reordered announcements below the retirement watermark request one retirement.
    announce[0] = 0
    announce[1] = 0
    announce[3] = 42
    announce[4] = 0
    for _ in 0..150 {
        p = 0
        assert std.quic.transport.newcid s announce p == 0
    }
    var count = 0
    for i in 0..s.work.len {
        if s.work[i].live && s.work[i].frame[0] == 25 then {
            assert s.work[i].frame[1] == 0
            count = count + 1
        }
    }
    assert count == 1 && s.currentseq == 1

    -- The sender may retire all active IDs in one announcement; late arrivals
    -- below that watermark still require RETIRE and cannot reopen the old path.
    announce[0] = 8
    announce[1] = 8
    announce[3] = 50
    announce[4] = 51
    p = 0
    assert std.quic.transport.newcid s announce p == 0 && s.currentseq == 8
    assert !std.quic.transport.stateless s reset
    announce[1] = 0
    for seq in 2..5 {
        announce[0] = byte seq
        p = 0
        let code = std.quic.transport.newcid s announce p
        assert code == (if seq == 4 then std.quic.errors.CONNECTION_ID_LIMIT else 0)
    }
    assert s.retirebefore == 8
    announce[1] = 9
    p = 0
    assert std.quic.transport.newcid s announce p == std.quic.errors.FRAME_ENCODING

    tp[31] = 0
    assert !std.quic.handshake.transportparams s.hs tp "*"
    tp[31] = 1
    -- An empty server SCID forbids a preferred address, even with a nonempty CID.
    var empty = arr 48 byte
    empty[2] = 15
    for i in 4..48 { empty[i] = tp[i + 1] }
    assert !std.quic.handshake.transportparams s.hs empty ""
}

-- A delayed long-header packet still carries the first server Initial's SCID,
-- even after the peer has retired it as an outbound destination.
fn initialsource = {
    let s = ref client
    s = std.quic.transport.State { result = std.quic.Again }
    s.initialread = std.quic.crypto.initial "12345678" true
    var ping = arr 1 byte
    ping[0] = 1
    let first = std.quic.packet.seal s.initialread std.quic.packet.Initial false 0 s.local "A" "" ping false
    std.quic.transport.input s first 0 0
    assert s.firstpeer && s.peer[0] == 65
    s.cids[0].valid = true
    s.cids[0].size = 1
    s.cids[0].bytes[0] = 65
    var newid = arr 20 byte
    newid[0] = 1
    newid[1] = 1
    newid[2] = 1
    newid[3] = 66
    var p = 0
    assert std.quic.transport.newcid s newid p == 0 && s.peer[0] == 66
    let changed = std.quic.packet.seal s.initialread std.quic.packet.Initial false 1 s.local "B" "" ping false
    std.quic.transport.input s changed 1 0
    assert std.quic.history.expected s.receive[0] == 1
    let delayed = std.quic.packet.seal s.initialread std.quic.packet.Initial false 1 s.local "A" "" ping false
    std.quic.transport.input s delayed 2 0
    assert std.quic.history.expected s.receive[0] == 2 && s.peer[0] == 66
}

fn routing = {
    var conns = arr 4 sys.quic.Connection
    var lookup = sys.quic.Lookup { }
    var datagram = arr 58 byte
    var d = std.quic.device.Datagram { kind = 1, port = 443 }
    d.ip[3] = 7
    for i in 0..2 {
        conns[i].live = true
        conns[i].peer = std.quic.device.Address { d.port, d.ip }
        let s = ref sys.quic.states[i]
        -- These two provider slots start zeroed. Avoid a full State temporary.
        s.result = std.quic.Ok
        s.senttopeer = true
        s.local[0] = byte (i + 1)
        s.hs.params.hastoken = true
        s.cids[0].valid = true
        s.cids[0].token[0] = byte (90 + i)
    }
    -- First DCID identifies connection 0, but the reset token belongs to 1.
    datagram[8] = 64
    datagram[9] = 1
    datagram[42] = 91
    d.port = 444
    store datagram 0 d
    sys.quic.incoming lookup conns datagram
    assert sys.quic.states[0].result == std.quic.Ok && sys.quic.states[1].result == std.quic.Ok
    d.port = 443
    d.ip[3] = 8
    store datagram 0 d
    sys.quic.incoming lookup conns datagram
    assert sys.quic.states[0].result == std.quic.Ok && sys.quic.states[1].result == std.quic.Ok
    d.ip[3] = 7
    store datagram 0 d
    sys.quic.incoming lookup conns datagram
    assert sys.quic.states[0].result == std.quic.Ok && sys.quic.states[1].result == std.quic.Lost
    let reply = std.quic.transport.drive sys.quic.states[1] 1
    assert reply.len == 0
}

fn main = {
    preferred ()
    initialsource ()
    routing ()
    print "quic_cid: preferred CID, retirement, reset token and peer tuple matched\n"
}
