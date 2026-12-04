// A bounded independent transport peer for Garden's QUIC capability tests.
package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"syscall"
	"time"

	quic "github.com/quic-go/quic-go"
)

// Repeated boots in this checkout keep one DHCP lease. Each clone or
// worktree has its own locally administered unicast Ethernet address.
func fixtureMAC(dir, override string) (net.HardwareAddr, error) {
	if override != "" {
		mac, err := net.ParseMAC(override)
		if err != nil || len(mac) != 6 || mac[0]&3 != 2 {
			return nil, fmt.Errorf("expected a locally administered unicast Ethernet address, got %q", override)
		}
		return mac, nil
	}
	sum := sha256.Sum256([]byte("Garden QUIC echo VM\x00" + dir))
	mac := net.HardwareAddr(sum[:6])
	mac[0] = mac[0]&0xfc | 2
	return mac, nil
}

func run(test, alpn, provider, address, mac string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	ip := net.ParseIP(address).To4()
	if ip == nil || ip.IsUnspecified() {
		return fmt.Errorf("expected a host IPv4 address, got %q", address)
	}
	raw, err := net.ListenUDP("udp4", &net.UDPAddr{IP: ip})
	if err != nil {
		return err
	}
	defer raw.Close()
	var sock net.PacketConn = raw
	window := &sendWindowSocket{PacketConn: raw}
	if test == "sendwindow" {
		sock = window
	}
	loss := &lossSocket{PacketConn: raw}
	if test == "loss" {
		sock = loss
	}
	reorder := &reorderSocket{PacketConn: raw}
	if test == "reorder" {
		sock = reorder
	}
	var restart *restartSocket
	if test == "restart" || test == "restartlong" {
		restart = &restartSocket{PacketConn: raw}
		if _, err := rand.Read(restart.key[:]); err != nil {
			return err
		}
		sock = restart
	}
	cert, ca, err := identity(time.Now(), test)
	if test == "pin" || test == "pinca" {
		cert, ca, err = pinnedLeaf(time.Now(), test == "pinca")
	}
	if err != nil {
		return err
	}
	_, wrong, err := identity(time.Now(), "")
	if err != nil {
		return err
	}
	if alpn == "" {
		var nonce [8]byte
		if _, err := rand.Read(nonce[:]); err != nil {
			return err
		}
		alpn = fmt.Sprintf("garden-echo-%x", nonce)
	}
	offered := make(chan bool, 1)
	l, err := listen(sock, cert, alpn, test, offered)
	if err != nil {
		return err
	}
	defer l.Close()
	dir, err := os.MkdirTemp("_build", "quic-echo-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	if err := writeFixture(dir, test, alpn, raw.LocalAddr().(*net.UDPAddr), ca, wrong); err != nil {
		return err
	}
	build := exec.CommandContext(ctx, "gmake", "--no-print-directory", "quic-echo-client", "QUIC_TEST_DIR="+dir)
	build.Stdout, build.Stderr = os.Stdout, os.Stderr
	if err := build.Run(); err != nil {
		return err
	}
	peer := make(chan error, 1)
	go func() {
		if test == "sendwindow" {
			peer <- window.serve(ctx, l)
		} else {
			peer <- serve(ctx, l, test, restart)
		}
	}()
	cmd := exec.CommandContext(ctx, "./run.sh", "incognito=1", "quic=0", "quic_client=1", "mac="+mac, provider, filepath.Join(dir, "caller.bin"))
	log, err := os.CreateTemp("_build", "quic-"+test+"-*.log")
	if err != nil {
		return err
	}
	defer log.Close()
	fmt.Printf("quic %s: %s, %s, guest console %s\n", test, alpn, sock.LocalAddr(), log.Name())
	cmd.Stdout, cmd.Stderr = log, log
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("Garden: %w (console %s)", err, log.Name())
	}
	if _, err := log.Seek(0, 0); err != nil {
		return err
	}
	// vzrun returns zero when the kernel powers off, including a cell fault.
	out, err := io.ReadAll(io.LimitReader(log, 1<<20))
	if err != nil {
		return err
	}
	if !bytes.Contains(out, []byte("quic caller: PASS "+test+"\r\n")) || !bytes.Contains(out, []byte("sv: all cells exited")) {
		return fmt.Errorf("guest acceptance failed (console %s)", log.Name())
	}
	// The runner also powers off after a fault. A caller PASS can precede a
	// teardown failure, so check the exits of both roles and their init.
	init := regexp.MustCompile(`(?m)^sv: cell ([0-9]+) is init:`).FindSubmatch(out)
	if init == nil {
		return fmt.Errorf("missing init cell (console %s)", log.Name())
	}
	for _, id := range []string{"0", "1", string(init[1])} {
		exit := fmt.Sprintf("sv: cell %s: exit 0:", id)
		if !bytes.Contains(out, []byte(exit)) {
			return fmt.Errorf("missing clean exit for cell %s (console %s)", id, log.Name())
		}
	}
	if test == "classical" {
		select {
		case ok := <-offered:
			if !ok {
				return fmt.Errorf("expected hybrid ClientHello for %s", alpn)
			}
		default:
			return fmt.Errorf("server never received the ClientHello")
		}
		l.Close()
	}
	select {
	case err := <-peer:
		if test == "classical" {
			if !errors.Is(err, quic.ErrServerClosed) {
				return fmt.Errorf("classical-only %s accepted a connection or failed unexpectedly: %v", alpn, err)
			}
		} else if err != nil {
			return err
		}
	case <-ctx.Done():
		return ctx.Err()
	}
	if test == "reorder" && !reorder.reordered.Load() {
		return fmt.Errorf("application datagrams were not reordered")
	}
	if test == "loss" && !(loss.initial.Load() && loss.data.Load()) {
		return fmt.Errorf("loss case did not drop both datagrams")
	}
	return nil
}

func main() {
	test := flag.String("case", "all", "echo, gecho, p256, ed25519, pin, pinca, bulk, verify, loss, reorder, connections, streams, implicit, receive, disconnect, restart, restartlong, retry, cleanup, sendwindow, memorywrite, pqc or all")
	provider := flag.String("provider", "_build/apps/quic.bin", "Garden provider binary")
	address := flag.String("host", "", "local IPv4 address reachable by the VM")
	override := flag.String("mac", "", "locally administered MAC of this test VM")
	flag.Parse()
	dir, err := os.Getwd()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	dir, err = filepath.EvalSymlinks(dir)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	mac, err := fixtureMAC(dir, *override)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	// A concurrent harness in this checkout may pass a different MAC.
	lock, err := os.OpenFile(filepath.Join("_build", "quic-peer-"+mac.String()+".lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		fmt.Fprintf(os.Stderr, "QUIC echo VM %s: %v\n", mac, err)
		os.Exit(1)
	}
	if *test == "pqc" {
		for _, tc := range []struct{ test, alpn string }{
			{"bulk", "garden-ap/2"}, {"connections", "garden-ap/2"},
			{"retry", "garden-info/1"}, {"loss", "garden-blob/2"}, {"verify", "garden-ap/2"},
			{"classical", "garden-ap/2"}, {"classical", "garden-blob/2"}, {"classical", "garden-info/1"},
		} {
			if err := run(tc.test, tc.alpn, *provider, *address, mac.String()); err != nil {
				fmt.Fprintf(os.Stderr, "quic %s %s: %v\n", tc.test, tc.alpn, err)
				os.Exit(1)
			}
		}
		fmt.Println("quic pqc: PASS")
		return
	}
	tests := []string{"echo", "gecho", "p256", "ed25519", "pin", "pinca", "bulk", "verify", "loss", "reorder", "connections", "streams", "implicit", "receive", "disconnect", "restart", "restartlong", "retry", "cleanup"}
	// These cases require optional provider capabilities.
	if *test == "sendwindow" || *test == "memorywrite" {
		tests = []string{*test}
	}
	ran := false
	for _, name := range tests {
		if *test != "all" && *test != name {
			continue
		}
		ran = true
		if err := run(name, "", *provider, *address, mac.String()); err != nil {
			fmt.Fprintf(os.Stderr, "quic %s: %v\n", name, err)
			os.Exit(1)
		}
		fmt.Printf("quic %s: PASS\n", name)
	}
	if !ran {
		fmt.Fprintln(os.Stderr, "unknown case", *test)
		os.Exit(2)
	}
}
