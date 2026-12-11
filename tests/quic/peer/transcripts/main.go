// Regenerates the Go crypto/tls transcripts pinned in
// tests/quic/vectors/quic_handshake.g and quic_resumption.g after a change
// to Garden's ClientHello.
//
// The client side is computed here from Garden's ClientHello layout
// (std.quic.tls.hello) and the RFC 8446 key schedule. crypto/tls's
// QUICServer is the independent server: it must accept each client
// Finished, and its traffic secrets must match ours. Before generating,
// the program reproduces the committed client-side values from
// fixtureAlgs, so a mistake in this port shows up before anything is
// written. Set fixtureAlgs to the list the committed fixtures were made
// with and helloAlgs to the one std.quic.tls.hello now sends.
//
//	go -C tests/quic/peer run ./transcripts ../vectors [write]
package main

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/ed25519"
	"crypto/hmac"
	"crypto/mlkem"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var (
	xscalar     = unhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
	kemseed     = unhex("662f991d44c84d2580dd89393968ec2ddd33b905195c3596ec5293cd714f78cbc843f5583d31b7593c28859da3a127764d124352b6a7cc5b87d74ffc22894e05")
	transport   = unhex("0f086162636465666768")
	wall        = time.Unix(1800000000, 0)
	fixtureAlgs = []uint16{0x0403, 0x0503, 0x0807}
	helloAlgs   = []uint16{0x0403, 0x0503, 0x0807}
)

func unhex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func check(ok bool, what string) {
	if !ok {
		panic("mismatch: " + what)
	}
}

func must[T any](v T, err error) T {
	if err != nil {
		panic(err)
	}
	return v
}

// RFC 8446 7.1, as std.quic.crypto computes it.
func hmac256(key, msg []byte) []byte {
	m := hmac.New(sha256.New, key)
	m.Write(msg)
	return m.Sum(nil)
}

func expand(secret []byte, label string, context []byte) []byte {
	info := []byte{0, 32, byte(6 + len(label))}
	info = append(info, "tls13 "+label...)
	info = append(info, byte(len(context)))
	info = append(info, context...)
	return hmac256(secret, append(info, 1))
}

func hash(parts ...[]byte) []byte {
	h := sha256.New()
	for _, p := range parts {
		h.Write(p)
	}
	return h.Sum(nil)
}

func finished(secret, transcript []byte) []byte {
	return hmac256(expand(secret, "finished", nil), transcript)
}

type schedule struct{ hs, chs, shs, master, cap, sap []byte }

func keys(shared, psk []byte, hello, full []byte) schedule {
	zero := make([]byte, 32)
	if psk == nil {
		psk = zero
	}
	early := hmac256(zero, psk)
	hs := hmac256(expand(early, "derived", hash()), shared)
	master := hmac256(expand(hs, "derived", hash()), zero)
	return schedule{hs, expand(hs, "c hs traffic", hello), expand(hs, "s hs traffic", hello),
		master, expand(master, "c ap traffic", full), expand(master, "s ap traffic", full)}
}

// std.quic.tls.hello
func clientHello(name, alpn string, algs []uint16, ticket []byte, age uint32, psk []byte, early bool) []byte {
	hybrid := alpn == "garden-ap/3"
	xpriv := must(ecdh.X25519().NewPrivateKey(xscalar))
	xshare := xpriv.PublicKey().Bytes()
	var other []byte
	if hybrid {
		other = must(mlkem.NewDecapsulationKey768(kemseed)).EncapsulationKey().Bytes()
	} else {
		one := make([]byte, 32)
		one[31] = 1
		other = must(ecdh.P256().NewPrivateKey(one)).PublicKey().Bytes()
	}
	var b []byte
	u8 := func(v int) { b = append(b, byte(v)) }
	u16 := func(v int) { b = binary.BigEndian.AppendUint16(b, uint16(v)) }
	ext := func(kind, n int) { u16(kind); u16(n) }
	b = append(b, 1, 0, 0, 0)
	u16(0x0303)
	b = append(b, make([]byte, 32)...)
	u8(0)
	u16(2)
	u16(0x1301)
	u16(0x0100)
	exts := len(b)
	u16(0)
	ext(0, len(name)+5)
	u16(len(name) + 3)
	u8(0)
	u16(len(name))
	b = append(b, name...)
	if hybrid {
		ext(10, 4)
		u16(2)
		u16(0x11ec)
	} else {
		ext(10, 6)
		u16(4)
		u16(29)
		u16(23)
	}
	ext(13, 2+2*len(algs))
	u16(2 * len(algs))
	for _, a := range algs {
		u16(int(a))
	}
	ext(16, len(alpn)+3)
	u16(len(alpn) + 1)
	u8(len(alpn))
	b = append(b, alpn...)
	ext(43, 3)
	u8(2)
	u16(0x0304)
	if hybrid {
		ext(51, 1222)
		u16(1220)
		u16(0x11ec)
		u16(1216)
		b = append(b, other...)
		b = append(b, xshare...)
	} else {
		ext(51, 107)
		u16(105)
		u16(29)
		u16(32)
		b = append(b, xshare...)
		u16(23)
		u16(65)
		b = append(b, other...)
	}
	ext(57, len(transport))
	b = append(b, transport...)
	ext(45, 2)
	u16(0x0101)
	binder := 0
	if len(ticket) > 0 {
		if early {
			ext(42, 0)
		}
		ext(41, 43+len(ticket))
		u16(6 + len(ticket))
		u16(len(ticket))
		b = append(b, ticket...)
		b = binary.BigEndian.AppendUint32(b, age)
		binder = len(b)
		u16(33)
		u8(32)
		b = append(b, make([]byte, 32)...)
	}
	binary.BigEndian.PutUint16(b[exts:], uint16(len(b)-exts-2))
	b[1], b[2], b[3] = byte((len(b)-4)>>16), byte((len(b)-4)>>8), byte(len(b)-4)
	if binder != 0 {
		key := expand(hmac256(make([]byte, 32), psk), "res binder", hash())
		copy(b[binder+3:], finished(key, hash(b[:binder])))
	}
	return b
}

// The selected key share of a ServerHello: (group, key).
func serverShare(sh []byte) (int, []byte) {
	p := 4 + 2 + 32
	p += 1 + int(sh[p]) + 3
	end := p + 2 + int(binary.BigEndian.Uint16(sh[p:]))
	for p += 2; p < end; {
		kind := int(binary.BigEndian.Uint16(sh[p:]))
		n := int(binary.BigEndian.Uint16(sh[p+2:]))
		if kind == 51 {
			return int(binary.BigEndian.Uint16(sh[p+4:])), sh[p+8 : p+4+n]
		}
		p += 4 + n
	}
	panic("no key share")
}

func x25519(peer []byte) []byte {
	priv := must(ecdh.X25519().NewPrivateKey(xscalar))
	return must(priv.ECDH(must(ecdh.X25519().NewPublicKey(peer))))
}

// NewSessionTicket: (age_add, nonce, ticket).
func parseTicket(nst []byte) (uint32, []byte, []byte) {
	p := 4 + 4
	ageadd := binary.BigEndian.Uint32(nst[p:])
	p += 4
	nonce := nst[p+1 : p+1+int(nst[p])]
	p += 1 + len(nonce)
	n := int(binary.BigEndian.Uint16(nst[p:]))
	return ageadd, nonce, nst[p+2 : p+2+n]
}

func ticketPSK(s schedule, transcript, nst []byte) []byte {
	_, nonce, _ := parseTicket(nst)
	return expand(expand(s.master, "res master", transcript), "resumption", nonce)
}

// One client flight: the values a fixture set pins.
type flight struct {
	client, server, encrypted, fin []byte
	sched                          schedule
	psk                            []byte
}

func (f *flight) derive(resumed bool) {
	_, share := serverShare(f.server)
	var psk []byte
	if resumed {
		psk = f.psk
	}
	full := hash(f.client, f.server, f.encrypted)
	f.sched = keys(x25519(share), psk, hash(f.client, f.server), full)
	f.fin = append(unhex("14000020"), finished(f.sched.chs, full)...)
}

func (f *flight) transcript() []byte { return hash(f.client, f.server, f.encrypted, f.fin) }

func consts(path string) map[string]string {
	out := map[string]string{}
	re := regexp.MustCompile(`(?m)^const ([A-Z0-9_]+) str = "([0-9a-f]+)"$`)
	for _, m := range re.FindAllStringSubmatch(string(must(os.ReadFile(path))), -1) {
		out[m[1]] = m[2]
	}
	return out
}

func eq(a []byte, b string) bool { return hex.EncodeToString(a) == b }

// Reproduce every committed client-side value with the old list.
func validate(hs, rs map[string]string, hybridServer []byte, hybridHash, pinnedSecret string, hybridLen int) {
	ch := clientHello("localhost", "test", fixtureAlgs, nil, 0, nil, false)
	check(eq(ch, hs["CLIENT"]), "CLIENT")
	cold := flight{client: ch, server: unhex(hs["SERVER"]), encrypted: unhex(hs["FLIGHT"])}
	cold.derive(false)
	check(eq(cold.sched.chs, hs["HSC"]) && eq(cold.sched.shs, hs["HSS"]), "HSC/HSS")
	check(eq(cold.fin, hs["FINISHED"]), "FINISHED")
	check(eq(cold.sched.cap, hs["APC"]) && eq(cold.sched.sap, hs["APS"]), "APC/APS")
	nst := unhex(rs["NST"])
	psk := ticketPSK(cold.sched, cold.transcript(), nst)
	check(eq(psk, rs["TICKETPSK"]), "TICKETPSK")
	ageadd, _, ticket := parseTicket(nst)
	rch := clientHello("localhost", "test", fixtureAlgs, ticket, ageadd, psk, true)
	check(eq(rch, rs["RCLIENT"]), "RCLIENT")
	check(eq(expand(hmac256(make([]byte, 32), psk), "c e traffic", hash(rch)), rs["REARLY"]), "REARLY")
	for _, v := range []string{"R", "N", "D"} {
		f := flight{client: rch, server: unhex(rs[v+"SERVER"]), encrypted: unhex(rs[v+"FLIGHT"]), psk: psk}
		f.derive(v != "D")
		check(eq(f.sched.chs, rs[v+"HSC"]) && eq(f.sched.shs, rs[v+"HSS"]), v+"HSC/HSS")
		check(eq(f.fin, rs[v+"FINISHED"]), v+"FINISHED")
		check(eq(f.sched.cap, rs[v+"APC"]) && eq(f.sched.sap, rs[v+"APS"]), v+"APC/APS")
		if v == "R" {
			check(eq(ticketPSK(f.sched, f.transcript(), unhex(rs["RNST"])), rs["RTICKETPSK"]), "RTICKETPSK")
		}
	}
	hch := clientHello("localhost", "garden-ap/3", fixtureAlgs, nil, 0, nil, false)
	check(len(hch) == hybridLen && eq(hash(hch), hybridHash), "hybrid ClientHello")
	check(eq(hybridSecret(hch, hybridServer), pinnedSecret), "hybrid server secret")
}

// RFC 10024: the ML-KEM secret, then the X25519 secret.
func hybridSecret(ch, sh []byte) []byte {
	group, share := serverShare(sh)
	check(group == 0x11ec && len(share) == 1120, "hybrid share")
	dk := must(mlkem.NewDecapsulationKey768(kemseed))
	ss := must(dk.Decapsulate(share[:1088]))
	shared := append(ss, x25519(share[1088:])...)
	return keys(shared, nil, hash(ch, sh), nil).shs
}

type server struct {
	conn        *tls.QUICConn
	data        map[tls.QUICEncryptionLevel][]byte
	read, write map[tls.QUICEncryptionLevel][]byte
	rejectEarly bool
	done        bool
}

func newServer(conf *tls.Config, params []byte, rejectEarly bool) *server {
	s := &server{conn: tls.QUICServer(&tls.QUICConfig{TLSConfig: conf, EnableSessionEvents: true}),
		data: map[tls.QUICEncryptionLevel][]byte{}, read: map[tls.QUICEncryptionLevel][]byte{},
		write: map[tls.QUICEncryptionLevel][]byte{}, rejectEarly: rejectEarly}
	s.conn.SetTransportParameters(params)
	if err := s.conn.Start(context.Background()); err != nil {
		panic(err)
	}
	s.drain()
	return s
}

func (s *server) drain() {
	for {
		e := s.conn.NextEvent()
		switch e.Kind {
		case tls.QUICNoEvent:
			return
		case tls.QUICWriteData:
			s.data[e.Level] = append(s.data[e.Level], e.Data...)
		case tls.QUICSetReadSecret:
			s.read[e.Level] = bytes.Clone(e.Data)
		case tls.QUICSetWriteSecret:
			s.write[e.Level] = bytes.Clone(e.Data)
		case tls.QUICResumeSession:
			if s.rejectEarly {
				e.SessionState.EarlyData = false
			}
		case tls.QUICStoreSession:
			if err := s.conn.StoreSession(e.SessionState); err != nil {
				panic(err)
			}
		case tls.QUICHandshakeDone:
			s.done = true
		}
	}
}

func (s *server) feed(level tls.QUICEncryptionLevel, b []byte) {
	if err := s.conn.HandleData(level, b); err != nil {
		panic(err)
	}
	s.drain()
}

func (s *server) ticket() []byte {
	before := len(s.data[tls.QUICEncryptionLevelApplication])
	if err := s.conn.SendSessionTicket(tls.QUICSessionTicketOptions{EarlyData: true}); err != nil {
		panic(err)
	}
	s.drain()
	return s.data[tls.QUICEncryptionLevelApplication][before:]
}

// Run one server flight and check crypto/tls's secrets against ours.
func run(conf *tls.Config, params, ch, psk []byte, resumed, rejectEarly bool, what string) (flight, *server) {
	s := newServer(conf, params, rejectEarly)
	s.feed(tls.QUICEncryptionLevelInitial, ch)
	f := flight{client: ch, server: s.data[tls.QUICEncryptionLevelInitial], encrypted: s.data[tls.QUICEncryptionLevelHandshake], psk: psk}
	f.derive(resumed)
	check(bytes.Equal(s.read[tls.QUICEncryptionLevelHandshake], f.sched.chs) && bytes.Equal(s.write[tls.QUICEncryptionLevelHandshake], f.sched.shs), what+" handshake secrets")
	check(bytes.Equal(s.write[tls.QUICEncryptionLevelApplication], f.sched.sap), what+" server application secret")
	s.feed(tls.QUICEncryptionLevelHandshake, f.fin)
	check(s.done && bytes.Equal(s.read[tls.QUICEncryptionLevelApplication], f.sched.cap), what+" client Finished accepted")
	return f, s
}

// The committed localhost leaf with a fresh Ed25519 key.
func leaf(old []byte) ([]byte, ed25519.PrivateKey) {
	t := must(x509.ParseCertificate(old))
	pub, priv := must2(ed25519.GenerateKey(rand.Reader))
	t.PublicKey = pub
	der := must(x509.CreateCertificate(rand.Reader, t, t, pub, priv))
	c := must(x509.ParseCertificate(der))
	check(c.NotBefore.Equal(t.NotBefore) && c.NotAfter.Equal(t.NotAfter) && strings.Join(c.DNSNames, ",") == "localhost", "leaf template")
	return der, priv
}

func must2[A, B any](a A, b B, err error) (A, B) {
	if err != nil {
		panic(err)
	}
	return a, b
}

// EncryptedExtensions in the committed flight: its quic_transport_parameters.
func serverParams(encrypted []byte) []byte {
	p := 4 + 2
	end := p + int(binary.BigEndian.Uint16(encrypted[4:]))
	for p < end {
		kind := int(binary.BigEndian.Uint16(encrypted[p:]))
		n := int(binary.BigEndian.Uint16(encrypted[p+2:]))
		if kind == 57 {
			return encrypted[p+4 : p+4+n]
		}
		p += 4 + n
	}
	panic("no transport parameters")
}

func main() {
	dir := os.Args[1]
	hpath, rpath := filepath.Join(dir, "quic_handshake.g"), filepath.Join(dir, "quic_resumption.g")
	hs, rs := consts(hpath), consts(rpath)
	htext := string(must(os.ReadFile(hpath)))
	var hybridServer []byte
	for _, m := range regexp.MustCompile(`tls\.append server p \(decode "([0-9a-f]+)"\)`).FindAllStringSubmatch(htext, -1) {
		hybridServer = append(hybridServer, unhex(m[1])...)
	}
	hm := regexp.MustCompile(`assert client\.len == (\d+) && quic_crypto\.same \(sha256 client\) \(decode "([0-9a-f]+)"\)`).FindStringSubmatch(htext)
	sm := regexp.MustCompile(`quic_crypto\.same s\.secrets\.server \(decode "([0-9a-f]+)"\)`).FindStringSubmatch(htext)
	var hybridLen int
	fmt.Sscan(hm[1], &hybridLen)
	validate(hs, rs, hybridServer, hm[2], sm[1], hybridLen)
	fmt.Println("validated the committed transcripts against this port")

	cert, key := leaf(unhex(hs["CA"]))
	conf := &tls.Config{
		Certificates: []tls.Certificate{{Certificate: [][]byte{cert}, PrivateKey: key}},
		NextProtos:   []string{"test"}, MinVersion: tls.VersionTLS13,
		Time: func() time.Time { return wall },
	}
	var ticketKey [32]byte
	rand.Read(ticketKey[:])
	conf.SetSessionTicketKeys([][32]byte{ticketKey})
	declined := conf.Clone()
	rand.Read(ticketKey[:])
	declined.SetSessionTicketKeys([][32]byte{ticketKey})
	params := serverParams(unhex(hs["FLIGHT"]))

	out := map[string][]byte{"CA": cert}
	ch := clientHello("localhost", "test", helloAlgs, nil, 0, nil, false)
	cold, s := run(conf, params, ch, nil, false, false, "cold")
	out["CLIENT"], out["SERVER"], out["FLIGHT"], out["FINISHED"] = ch, cold.server, cold.encrypted, cold.fin
	out["HSC"], out["HSS"], out["APC"], out["APS"] = cold.sched.chs, cold.sched.shs, cold.sched.cap, cold.sched.sap
	nst := s.ticket()
	psk := ticketPSK(cold.sched, cold.transcript(), nst)
	out["NST"], out["TICKETPSK"] = nst, psk
	ageadd, _, ticket := parseTicket(nst)
	rch := clientHello("localhost", "test", helloAlgs, ticket, ageadd, psk, true)
	out["RCLIENT"] = rch
	out["REARLY"] = expand(hmac256(make([]byte, 32), psk), "c e traffic", hash(rch))
	for _, v := range []string{"R", "N", "D"} {
		c := conf
		if v == "D" {
			c = declined
		}
		f, s := run(c, params, rch, psk, v != "D", v == "N", v)
		early, accepted := s.read[tls.QUICEncryptionLevelEarly]
		check(accepted == (v == "R"), v+" early data decision")
		if accepted {
			check(bytes.Equal(early, out["REARLY"]), "REARLY")
		}
		out[v+"SERVER"], out[v+"FLIGHT"], out[v+"FINISHED"] = f.server, f.encrypted, f.fin
		out[v+"HSC"], out[v+"HSS"], out[v+"APC"], out[v+"APS"] = f.sched.chs, f.sched.shs, f.sched.cap, f.sched.sap
		if v == "R" {
			out["RNST"] = s.ticket()
			out["RTICKETPSK"] = ticketPSK(f.sched, f.transcript(), out["RNST"])
		}
	}
	hch := clientHello("localhost", "garden-ap/3", helloAlgs, nil, 0, nil, false)
	hybrid := fmt.Sprintf("assert client.len == %d && quic_crypto.same (sha256 client) (decode \"%x\")", len(hch), hash(hch))
	secret := fmt.Sprintf("quic_crypto.same s.secrets.server (decode \"%x\")", hybridSecret(hch, hybridServer))

	for path, names := range map[string]map[string]string{hpath: hs, rpath: rs} {
		text := string(must(os.ReadFile(path)))
		for name := range names {
			if v, ok := out[name]; ok {
				text = regexp.MustCompile(`(?m)^const `+name+` str = "[0-9a-f]+"$`).ReplaceAllLiteralString(text, fmt.Sprintf("const %s str = \"%x\"", name, v))
				delete(out, name)
			}
		}
		if path == hpath {
			text = strings.Replace(text, hm[0], hybrid, 1)
			text = strings.Replace(text, sm[0], secret, 1)
		}
		if len(os.Args) > 2 && os.Args[2] == "write" {
			check(os.WriteFile(path, []byte(text), 0644) == nil, "write "+path)
		}
	}
	check(len(out) == 0, fmt.Sprintf("unplaced fixtures %v", out))
	fmt.Printf("generated: ClientHello %d bytes, hybrid %d bytes\n", len(ch), len(hch))
}
