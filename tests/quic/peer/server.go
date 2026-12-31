package main

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"slices"
	"sync/atomic"
	"time"

	quic "github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/qlog"
)

// Drop one Initial and one full-size application datagram on the receive
// path. Clear header-form bits distinguish the two without decrypting them.
type lossSocket struct {
	net.PacketConn
	initial, data atomic.Bool
}

func (s *lossSocket) ReadFrom(buf []byte) (int, net.Addr, error) {
	for {
		n, addr, err := s.PacketConn.ReadFrom(buf)
		if err != nil {
			return n, addr, err
		}
		if !s.initial.Load() && n >= 1200 && buf[0]&0xf0 == 0xc0 {
			s.initial.Store(true)
			continue
		}
		if !s.data.Load() && n >= 512 && buf[0]&0x80 == 0 {
			s.data.Store(true)
			continue
		}
		return n, addr, nil
	}
}

// Return the second application datagram before the first, then duplicate
// the delayed one. The sender must deliver the payload exactly once.
type reorderSocket struct {
	net.PacketConn
	held      []byte
	addr      net.Addr
	pending   int
	reordered atomic.Bool
}

func (s *reorderSocket) ReadFrom(b []byte) (int, net.Addr, error) {
	if s.pending > 0 {
		s.pending--
		return copy(b, s.held), s.addr, nil
	}
	for {
		n, addr, err := s.PacketConn.ReadFrom(b)
		if err != nil || s.reordered.Load() || n < 512 || b[0]&0x80 != 0 {
			return n, addr, err
		}
		if s.held != nil {
			s.reordered.Store(true)
			s.pending = 2
			return n, addr, nil
		}
		s.held = append([]byte(nil), b[:n]...)
		s.addr = addr
	}
}

// Remember the destination CID from the client's latest short header. The
// restart fixture uses the same reset key and HMAC construction as quic-go.
type restartSocket struct {
	net.PacketConn
	key quic.StatelessResetKey
	cid atomic.Pointer[[8]byte]
}

func (s *restartSocket) ReadFrom(b []byte) (int, net.Addr, error) {
	n, a, err := s.PacketConn.ReadFrom(b)
	if err == nil && n >= 9 && b[0]&0xc0 == 0x40 {
		id := [8]byte(b[1:9])
		s.cid.Store(&id)
	}
	return n, a, err
}

func (s *restartSocket) reset(addr net.Addr, long bool) error {
	id := s.cid.Load()
	if id == nil {
		return fmt.Errorf("no active destination connection ID")
	}
	var b [37]byte
	if _, err := rand.Read(b[:]); err != nil {
		return err
	}
	b[0] = 0x40 | b[0]&0x3f
	if long {
		// Receivers must check the token even for an unknown long header.
		// RFC 9000 section 10.3 reserves this for other QUIC versions.
		copy(b[:5], []byte{0xc0, 0x0a, 0x0a, 0x0a, 0x0a})
	}
	token := hmac.New(sha256.New, s.key[:])
	token.Write(id[:])
	copy(b[len(b)-16:], token.Sum(nil)[:16])
	_, err := s.WriteTo(b[:], addr)
	return err
}

func listen(sock net.PacketConn, cert []tls.Certificate, alpn string, mode string, offered chan<- bool, keys *bulkKeys) (*quic.Listener, error) {
	conf := &tls.Config{
		Certificates: cert, NextProtos: []string{alpn},
		MinVersion: tls.VersionTLS13, CurvePreferences: []tls.CurveID{tls.X25519, tls.CurveP256},
	}
	if mode == "p256" {
		conf.CurvePreferences = []tls.CurveID{tls.CurveP256}
		conf.ClientAuth = tls.RequestClientCert
	}
	if alpn == "garden-ap/3" {
		if mode == "classical" {
			conf.GetConfigForClient = func(hello *tls.ClientHelloInfo) (*tls.Config, error) {
				select {
				case offered <- slices.Contains(hello.SupportedCurves, tls.X25519MLKEM768) && slices.Contains(hello.SupportedProtos, alpn):
				default:
				}
				return nil, nil
			}
		} else {
			conf.CurvePreferences = []tls.CurveID{tls.X25519MLKEM768, tls.X25519, tls.CurveP256}
			conf.VerifyConnection = func(cs tls.ConnectionState) error {
				if cs.CurveID != tls.X25519MLKEM768 || cs.NegotiatedProtocol != alpn {
					return fmt.Errorf("negotiated %s and %q, expected X25519MLKEM768 and %q", cs.CurveID, cs.NegotiatedProtocol, alpn)
				}
				return nil
			}
		}
	}
	if len(cert) == 4 {
		conf.GetCertificate = func(hello *tls.ClientHelloInfo) (*tls.Certificate, error) {
			if mode == "p256" && hello.HelloRetryRequest {
				return nil, errors.New("P-256 key share missing from the first non-AP ClientHello")
			}
			switch hello.ServerName {
			case "expired.garden.test":
				return &cert[1], nil
			case "cn.garden.test":
				return &cert[2], nil
			case "wild.garden.test":
				return &cert[3], nil
			default:
				return &cert[0], nil
			}
		}
	}
	qconf := &quic.Config{
		Tracer:   qlog.DefaultConnectionTracer,
		Versions: []quic.Version{quic.Version1}, HandshakeIdleTimeout: 5 * time.Second,
		MaxIdleTimeout: 15 * time.Second, MaxIncomingStreams: 4, MaxIncomingUniStreams: -1,
		InitialStreamReceiveWindow: 4096, MaxStreamReceiveWindow: 4096,
		InitialConnectionReceiveWindow: 32768, MaxConnectionReceiveWindow: 32768,
	}
	if mode == "stream" || mode == "upload" || mode == "mixed" {
		qconf.InitialStreamReceiveWindow, qconf.MaxStreamReceiveWindow = 256<<10, 256<<10
		qconf.InitialConnectionReceiveWindow, qconf.MaxConnectionReceiveWindow = 512<<10, 512<<10
	}
	if mode == "bulk" || mode == "stream" {
		qconf.Tracer = keys.trace
	}
	if mode == "capacity" {
		qconf.MaxIncomingStreams = 128
		qconf.InitialConnectionReceiveWindow, qconf.MaxConnectionReceiveWindow = 1<<20, 1<<20
	}
	if mode == "drain" {
		qconf.MaxIncomingStreams = 1
		qconf.MaxIncomingUniStreams = 1
	}
	if s, ok := sock.(*restartSocket); ok {
		t := &quic.Transport{Conn: sock, ConnectionIDLength: 8, StatelessResetKey: &s.key}
		return t.Listen(conf, qconf)
	}
	if mode == "retry" {
		t := &quic.Transport{Conn: sock, VerifySourceAddress: func(net.Addr) bool { return true }}
		return t.Listen(conf, qconf)
	}
	return quic.Listen(sock, conf, qconf)
}

// Bound work even when a caller streams indefinitely. Reading one extra byte
// distinguishes a legal transfer at the limit from an unbounded transfer.
func echo(ctx context.Context, s *quic.Stream) error {
	deadline, _ := ctx.Deadline()
	if err := s.SetDeadline(deadline); err != nil {
		return err
	}
	const limit = 4 << 20
	n, err := io.Copy(s, io.LimitReader(s, limit+1))
	if err != nil {
		return err
	}
	if n > limit {
		return fmt.Errorf("echo exceeded %d bytes", limit)
	}
	return s.Close()
}

// Echo every stream. The caller sends 65 single bytes on its last one, and
// the last of them asks for the close.
func capacity(ctx context.Context, l *quic.Listener, c *quic.Conn) error {
	go func() {
		for range 3 {
			l.Accept(ctx)
		}
	}()
	const streams = 1 + 5 + 12 + 33 + 33 + 32
	for i := range streams {
		s, err := c.AcceptStream(ctx)
		if err != nil {
			return err
		}
		if i == streams-1 {
			if _, err := io.CopyN(s, s, 64); err != nil {
				return err
			}
			if _, err := io.ReadFull(s, make([]byte, 1)); err != nil {
				return err
			}
			if err := c.CloseWithError(42, "end of test"); err != nil {
				return err
			}
			break
		}
		go echo(ctx, s)
	}
	// The caller comes back while it still holds unread streams, then leaves.
	c, err := l.Accept(ctx)
	if err != nil {
		return err
	}
	for {
		s, err := c.AcceptStream(ctx)
		if c.Context().Err() != nil {
			return nil
		}
		if err != nil {
			return err
		}
		go echo(ctx, s)
	}
}

// The client issues no READ on first until the peer reports a blocked
// write over a separate stream. Reopen the window and verify the suffix.
func slowReader(ctx context.Context, c *quic.Conn, first *quic.Stream) error {
	// Cross the C receiver's 512 KiB ring twice and end in a partial read.
	data := make([]byte, (1<<20)+17)
	for i := range data {
		data[i] = byte((i * 13) ^ (i >> 8) ^ (i >> 13))
	}
	if err := first.SetWriteDeadline(time.Now().Add(250 * time.Millisecond)); err != nil {
		return err
	}
	n, err := first.Write(data)
	if !errors.Is(err, os.ErrDeadlineExceeded) || n <= 0 || n >= len(data) {
		return fmt.Errorf("expected partial blocked write, accepted %d bytes, err %v", n, err)
	}
	signal, err := c.AcceptStream(ctx)
	if err != nil {
		return err
	}
	if _, err := signal.Write([]byte{'b'}); err != nil {
		return err
	}
	if err := signal.Close(); err != nil {
		return err
	}
	deadline, _ := ctx.Deadline()
	if err := first.SetWriteDeadline(deadline); err != nil {
		return err
	}
	if _, err := first.Write(data[n:]); err != nil {
		return err
	}
	return first.Close()
}

// Opening a higher server-initiated bidirectional stream implicitly opens
// its lower siblings (RFC 9000 section 2.1). Only stream 5 is materialized
// on the wire before the guest writes to stream 1.
func implicit(ctx context.Context, c *quic.Conn) error {
	low, err := c.OpenStreamSync(ctx)
	if err != nil {
		return err
	}
	high, err := c.OpenStreamSync(ctx)
	if err != nil {
		return err
	}
	if low.StreamID() != 1 || high.StreamID() != 5 {
		return fmt.Errorf("expected server streams 1 and 5, got %d and %d", low.StreamID(), high.StreamID())
	}
	deadline, _ := ctx.Deadline()
	if err := low.SetDeadline(deadline); err != nil {
		return err
	}
	if err := high.SetDeadline(deadline); err != nil {
		return err
	}
	if _, err := high.Write([]byte{'H'}); err != nil {
		return err
	}
	if err := high.Close(); err != nil {
		return err
	}
	for _, s := range []*quic.Stream{low, high} {
		want := byte('l')
		if s == high {
			want = 'h'
		}
		got, err := io.ReadAll(io.LimitReader(s, 2))
		if err != nil {
			return err
		}
		if len(got) != 1 || got[0] != want {
			return fmt.Errorf("stream %d: expected %q and FIN, got %x", s.StreamID(), want, got)
		}
	}
	if _, err := low.Write([]byte{'L'}); err != nil {
		return err
	}
	return low.Close()
}

// Verify the offset pattern independently of the caller's write boundaries.
// A warmup receipt keeps setup out of the guest's measured interval.
func upload(ctx context.Context, c *quic.Conn, s *quic.Stream, mixed bool) error {
	deadline, _ := ctx.Deadline()
	if err := s.SetDeadline(deadline); err != nil {
		return err
	}
	var block [16384]byte
	const warm = 256 << 10
	const size = 32 << 20
	probes := make(chan error, 1)
	for pos := 0; pos < warm+size; pos += len(block) {
		if _, err := io.ReadFull(s, block[:]); err != nil {
			return err
		}
		for i, b := range block {
			n := pos + i
			if b != byte((n*13)^(n>>8)^(n>>13)) {
				return fmt.Errorf("upload mismatch at %d", n)
			}
		}
		if pos+len(block) == warm {
			if _, err := s.Write([]byte{'W'}); err != nil {
				return err
			}
			if mixed {
				p, err := c.AcceptStream(ctx)
				if err != nil {
					return err
				}
				if err := p.SetDeadline(deadline); err != nil {
					return err
				}
				go func() {
					_, err := io.CopyN(p, p, 2*(size/(64<<10)))
					probes <- err
				}()
			}
		}
	}
	if n, err := s.Read(block[:1]); n != 0 || err != io.EOF {
		return fmt.Errorf("expected upload FIN, read %d: %v", n, err)
	}
	if mixed {
		if err := <-probes; err != nil {
			return err
		}
	}
	if _, err := s.Write([]byte{'K'}); err != nil {
		return err
	}
	return s.Close()
}

func serve(ctx context.Context, l *quic.Listener, test string, restart *restartSocket) error {
	if test == "drain" {
		for range 5 {
			if err := serve(ctx, l, "drain-one", nil); err != nil {
				return err
			}
		}
		return nil
	}
	if test == "connections" {
		// Each goroutine owns one connection until it has sent the echoed FIN.
		done := make(chan error, 4)
		for range 4 {
			go func() { done <- serve(ctx, l, "echo", nil) }()
		}
		for range 4 {
			if err := <-done; err != nil {
				return err
			}
		}
		return nil
	}
	c, err := l.Accept(ctx)
	if err != nil {
		return err
	}
	cs := c.ConnectionState().TLS
	fmt.Printf("quic peer: %s group %#04x, resumed %t\n", cs.NegotiatedProtocol, uint16(cs.CurveID), cs.DidResume)
	if test == "p256" {
		if cs.DidResume || len(cs.PeerCertificates) != 0 {
			return errors.New("expected an empty client Certificate in a full TLS handshake")
		}
		fmt.Println("quic peer: verified anonymous client Certificate and Finished")
	}
	if test == "implicit" {
		return implicit(ctx, c)
	}
	if test == "capacity" {
		return capacity(ctx, l, c)
	}
	s, err := c.AcceptStream(ctx)
	if err != nil {
		return err
	}
	switch test {
	case "upload", "mixed":
		return upload(ctx, c, s, test == "mixed")
	case "drain-one":
		mode, err := io.ReadAll(io.LimitReader(s, 2))
		if err != nil || len(mode) != 1 || mode[0] > 2 {
			return fmt.Errorf("drain mode %x: %v", mode, err)
		}
		if mode[0] == 2 {
			s.CancelWrite(7)
			pending, err := c.OpenUniStreamSync(ctx)
			if err != nil {
				return err
			}
			if _, err := pending.Write([]byte{'u'}); err != nil {
				return err
			}
			if err := pending.Close(); err != nil {
				return err
			}
			control, err := c.AcceptUniStream(ctx)
			if err != nil {
				return err
			}
			control.CancelRead(13)
			// The second client uni stream needs the credit from the
			// first one's RESET in response to our STOP_SENDING.
			if _, err := c.AcceptUniStream(ctx); err != nil {
				return err
			}
		} else {
			size := 1
			if mode[0] == 1 {
				size = 4097
			}
			data := make([]byte, size)
			for i := range data {
				data[i] = byte((i * 13) ^ (i >> 8) ^ (i >> 13))
			}
			if _, err := s.Write(data); err != nil {
				return err
			}
			if err := s.Close(); err != nil {
				return err
			}
		}
		// With one stream of credit, quic-go advertises the second stream
		// only after Garden has acknowledged the first stream's FIN or reset.
		if _, err := c.AcceptStream(ctx); err != nil {
			return err
		}
		return c.CloseWithError(0, "drain")
	case "receive":
		return slowReader(ctx, c, s)
	case "restart", "restartlong":
		return restart.reset(c.RemoteAddr(), test == "restartlong")
	case "disconnect":
		return c.CloseWithError(42, "end of test")
	case "cleanup":
		// The client exits after reading a byte, leaving all caps open. The
		// provider must send CONNECTION_CLOSE before the idle timeout.
		if _, err := s.Write([]byte{'!'}); err != nil {
			return err
		}
		select {
		case <-c.Context().Done():
			cause := context.Cause(c.Context())
			var transport *quic.TransportError
			var application *quic.ApplicationError
			if !(errors.As(cause, &transport) && transport.Remote && transport.ErrorCode == quic.NoError) &&
				!(errors.As(cause, &application) && application.Remote && application.ErrorCode == 0) {
				return fmt.Errorf("expected peer close after caller exit: %w", cause)
			}
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	case "streams":
		// Keep the first stream's receive window closed until a second
		// stream has made progress on the same connection.
		second, err := c.AcceptStream(ctx)
		if err != nil {
			return err
		}
		if err := echo(ctx, second); err != nil {
			return err
		}
		if err := echo(ctx, s); err != nil {
			return err
		}
		reset, err := c.AcceptStream(ctx)
		if err != nil {
			return err
		}
		reset.CancelRead(7)
		reset.CancelWrite(7)
		incoming, err := c.OpenStreamSync(ctx)
		if err != nil {
			return err
		}
		if _, err := incoming.Write([]byte{'?'}); err != nil {
			return err
		}
		if err := echo(ctx, incoming); err != nil {
			return err
		}
		localReset, err := c.AcceptStream(ctx)
		if err != nil {
			return err
		}
		var marker [1]byte
		if _, err := io.ReadFull(localReset, marker[:]); err != nil {
			return err
		}
		if _, err := localReset.Write([]byte{'r'}); err != nil {
			return err
		}
		_, err = localReset.Read(marker[:])
		var resetErr *quic.StreamError
		if !errors.As(err, &resetErr) || !resetErr.Remote {
			return fmt.Errorf("expected client stream reset, got %v", err)
		}
		confirmed, err := c.OpenStreamSync(ctx)
		if err != nil {
			return err
		}
		if _, err := confirmed.Write([]byte{'!'}); err != nil {
			return err
		}
		return confirmed.Close()
	default:
		return echo(ctx, s)
	}
}
