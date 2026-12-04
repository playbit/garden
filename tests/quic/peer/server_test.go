package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"io"
	"net"
	"testing"
	"time"

	quic "github.com/quic-go/quic-go"
)

// Exercise the host fixture independently while a guest provider is being
// brought up. Both deliberately lost UDP datagrams must be recovered.
func TestEchoPeer(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	cert, root, err := identity(time.Now(), "")
	if err != nil {
		t.Fatal(err)
	}
	ca, err := x509.ParseCertificate(root)
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	roots.AddCert(ca)
	raw, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	sock := &lossSocket{PacketConn: raw}
	l, err := listen(sock, cert, "test", "", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	peer := make(chan error, 1)
	go func() { peer <- serve(ctx, l, "loss", nil) }()
	cfg := &tls.Config{ServerName: dnsName, RootCAs: roots, NextProtos: []string{"test"}}
	c, err := quic.DialAddr(ctx, l.Addr().String(), cfg, &quic.Config{Versions: []quic.Version{quic.Version1}})
	if err != nil {
		t.Fatal(err)
	}
	defer c.CloseWithError(0, "test complete")
	s, err := c.OpenStreamSync(ctx)
	if err != nil {
		t.Fatal(err)
	}
	deadline, _ := ctx.Deadline()
	if err := s.SetDeadline(deadline); err != nil {
		t.Fatal(err)
	}
	want := bytes.Repeat([]byte{1, 2, 3}, 1024)
	if _, err := s.Write(want); err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(io.LimitReader(s, int64(len(want))+1))
	if err != nil || !bytes.Equal(got, want) {
		t.Fatalf("echo got %d bytes: %v", len(got), err)
	}
	if err := <-peer; err != nil {
		t.Fatal(err)
	}
	if !sock.initial.Load() || !sock.data.Load() {
		t.Fatal("both drops must be exercised")
	}
}

func TestFixtureMAC(t *testing.T) {
	a, err := fixtureMAC("/a/garden", "")
	if err != nil || len(a) != 6 || a[0]&3 != 2 {
		t.Fatal(a, err)
	}
	again, _ := fixtureMAC("/a/garden", "")
	other, _ := fixtureMAC("/b/garden", "")
	if a.String() != again.String() || a.String() == other.String() {
		t.Fatal(a, again, other)
	}
	override, err := fixtureMAC("/", "02:11:22:33:44:55")
	if err != nil || override.String() != "02:11:22:33:44:55" {
		t.Fatal(override, err)
	}
	for _, invalid := range []string{"bad", "01:11:22:33:44:55", "00:11:22:33:44:55", "02:11:22:33:44:55:66:77"} {
		if _, err := fixtureMAC("/", invalid); err == nil {
			t.Fatalf("accepted %s", invalid)
		}
	}
}
