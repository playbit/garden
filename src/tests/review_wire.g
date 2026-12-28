-- The shipping transport between a project that its own program mounted and
-- the port that Home was given.
type Wire = rec port std.gateway.Peer, asks wchan arr byte, answers rchan arr byte

fn main w Wire = sys.fs.transport.run sys.fs.transport.Link { clone w.port.out, clone w.port.inbox } sys.fs.transport.Link { clone w.asks, clone w.answers } (buffer sys.fs.transport.MARK byte)
