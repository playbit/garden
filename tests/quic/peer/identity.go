// The CA and leaf keys live only in this host process. Only the public trust
// anchors and the peer's socket address go into the Garden test caller.
package main

import (
	"bytes"
	"crypto"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"time"
)

const dnsName = "echo.garden.test"

// The p384 case signs with P-384 and SHA-384 throughout, as an ACM
// EC_secp384r1 certificate under Amazon Root CA 4 does.
func signingKey(test string) (crypto.Signer, error) {
	switch test {
	case "ed25519":
		_, key, err := ed25519.GenerateKey(rand.Reader)
		return key, err
	case "p384":
		return ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	}
	return ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
}

func identity(now time.Time, test string) ([]tls.Certificate, []byte, error) {
	caKey, err := signingKey(test)
	if err != nil {
		return nil, nil, err
	}
	leafKey, err := signingKey(test)
	if err != nil {
		return nil, nil, err
	}
	ca := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "Garden echo test CA"},
		NotBefore: now.Add(-4 * time.Hour), NotAfter: now.Add(4 * time.Hour),
		IsCA: true, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageCertSign,
	}
	root, err := x509.CreateCertificate(rand.Reader, ca, ca, caKey.Public(), caKey)
	if err != nil {
		return nil, nil, err
	}
	leaf := &x509.Certificate{
		SerialNumber: big.NewInt(2), Subject: pkix.Name{CommonName: dnsName},
		NotBefore: now.Add(-time.Hour), NotAfter: now.Add(time.Hour),
		DNSNames: []string{dnsName}, KeyUsage: x509.KeyUsageDigitalSignature,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	cert, err := x509.CreateCertificate(rand.Reader, leaf, ca, leafKey.Public(), caKey)
	if err != nil {
		return nil, nil, err
	}
	leaf.SerialNumber = big.NewInt(3)
	leaf.DNSNames = []string{"expired.garden.test"}
	leaf.Subject.CommonName = leaf.DNSNames[0]
	leaf.NotBefore, leaf.NotAfter = now.Add(-2*time.Hour), now.Add(-time.Hour)
	expired, err := x509.CreateCertificate(rand.Reader, leaf, ca, leafKey.Public(), caKey)
	if err != nil {
		return nil, nil, err
	}
	certs := []tls.Certificate{
		{Certificate: [][]byte{cert}, PrivateKey: leafKey},
		{Certificate: [][]byte{expired}, PrivateKey: leafKey},
	}
	if test == "p256" {
		// Public CDNs may send an alternate issuer above the configured root.
		otherKey, err := signingKey("")
		if err != nil {
			return nil, nil, err
		}
		other := *ca
		other.Subject = pkix.Name{CommonName: "Alternative issuer"}
		cross, err := x509.CreateCertificate(rand.Reader, ca, &other, caKey.Public(), otherKey)
		if err != nil {
			return nil, nil, err
		}
		certs[0].Certificate = append(certs[0].Certificate, cross)
	}
	leaf.NotBefore, leaf.NotAfter = now.Add(-time.Hour), now.Add(time.Hour)
	for i, names := range [][]string{nil, {"w*.garden.test"}} {
		leaf.SerialNumber = big.NewInt(int64(4 + i))
		leaf.Subject.CommonName = "cn.garden.test"
		leaf.DNSNames = names
		der, err := x509.CreateCertificate(rand.Reader, leaf, ca, leafKey.Public(), caKey)
		if err != nil {
			return nil, nil, err
		}
		certs = append(certs, tls.Certificate{Certificate: [][]byte{der}, PrivateKey: leafKey})
	}
	return certs, root, nil
}

// The AP's local TLS fixture trusts this exact self-signed Ed25519 leaf.
func pinnedLeaf(now time.Time, caBit bool) ([]tls.Certificate, []byte, error) {
	pub, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return nil, nil, err
	}
	leaf := &x509.Certificate{SerialNumber: big.NewInt(1), DNSNames: []string{"localhost"},
		BasicConstraintsValid: caBit, IsCA: caBit,
		NotBefore: now.Add(-time.Hour), NotAfter: now.Add(time.Hour)}
	der, err := x509.CreateCertificate(rand.Reader, leaf, leaf, pub, key)
	if err != nil {
		return nil, nil, err
	}
	return []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}, der, nil
}

func writeFixture(dir, test, alpn string, addr *net.UDPAddr, ca, wrongCA []byte) error {
	name := dnsName
	if test == "pin" || test == "pinca" {
		name = "localhost"
	}
	if test == "gecho" {
		var g bytes.Buffer
		g.WriteString("fn main startup wchan std.quic.Request = {\n")
		array := func(name string, data []byte) {
			fmt.Fprintf(&g, "  var %s = arr %d byte\n", name, len(data))
			for i, b := range data {
				fmt.Fprintf(&g, "  %s[%d] = %d\n", name, i, b)
			}
		}
		array("ip", addr.IP.To4())
		array("ca", ca)
		fmt.Fprintf(&g, "  tests.quic_echo.run startup ip %d %q %q ca\n}\n", addr.Port, name, alpn)
		return os.WriteFile(filepath.Join(dir, "fixture.g"), g.Bytes(), 0600)
	}
	var header bytes.Buffer
	fmt.Fprintf(&header, "#define FIXTURE_CASE \"%s\"\n#define FIXTURE_NAME \"%s\"\n#define FIXTURE_ALPN \"%s\"\n#define FIXTURE_PORT %d\n", test, name, alpn, addr.Port)
	array := func(name string, values []byte) {
		fmt.Fprintf(&header, "static const uint8_t %s[] = {", name)
		for _, b := range values {
			fmt.Fprintf(&header, "0x%02x,", b)
		}
		header.WriteString("};\n")
	}
	ip := addr.IP.To4()
	if test == "latename" {
		ip = net.IPv4zero.To4() // the caller dials by name
	}
	array("fixture_ip", ip)
	array("fixture_ca", ca)
	array("fixture_wrong_ca", wrongCA)
	return os.WriteFile(filepath.Join(dir, "fixture.h"), header.Bytes(), 0600)
}
