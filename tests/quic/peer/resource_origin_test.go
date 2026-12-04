package main

import (
	"crypto/tls"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"github.com/quic-go/quic-go/http3"
)

// Serve the files published by the AP. A cut request keeps the object's
// true Content-Length and ends the HTTP/3 stream after one payload prefix.
func TestResourceOrigin(t *testing.T) {
	dir := os.Getenv("GARDEN_TEST_PROFILES")
	public := os.Getenv("GARDEN_TEST_PUBLIC_DIR")
	if dir == "" || public == "" {
		t.Skip("tools/sharing/test-resource-offline.py supplies the fixture")
	}
	cert, err := tls.LoadX509KeyPair(filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key"))
	if err != nil {
		t.Fatal(err)
	}
	listener, err := net.ListenPacket("udp4", os.Getenv("GARDEN_TEST_LISTEN"))
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	files := http.StripPrefix("/objects/", http.FileServer(http.Dir(public)))
	handle := func(w http.ResponseWriter, r *http.Request) {
		hold := filepath.Join(dir, "hold-body")
		if key, err := os.ReadFile(hold); err == nil && r.URL.Path == "/objects/"+string(key) {
			if err := os.WriteFile(filepath.Join(dir, "held-body"), key, 0600); err != nil {
				t.Error(err)
				return
			}
			defer func() {
				if err := os.WriteFile(filepath.Join(dir, "hold-done"), key, 0600); err != nil {
					t.Error(err)
				}
			}()
			ticker := time.NewTicker(10 * time.Millisecond)
			defer ticker.Stop()
			for {
				if _, err := os.Stat(hold); os.IsNotExist(err) {
					break
				} else if err != nil {
					t.Error(err)
					return
				}
				select {
				case <-r.Context().Done():
					return
				case <-ticker.C:
				}
			}
		}
		cut, err := os.ReadFile(filepath.Join(dir, "cut-body"))
		if os.IsNotExist(err) || err == nil && r.URL.Path != "/objects/"+string(cut) {
			files.ServeHTTP(w, r)
			return
		}
		if err != nil {
			t.Error(err)
			http.Error(w, "cut fixture unavailable", http.StatusInternalServerError)
			return
		}
		f, err := os.Open(filepath.Join(public, string(cut)))
		if err != nil {
			t.Error(err)
			return
		}
		defer f.Close()
		info, err := f.Stat()
		if err != nil {
			t.Error(err)
			return
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("Content-Length", strconv.FormatInt(info.Size(), 10))
		if _, err := io.CopyN(w, f, 16384); err != nil {
			t.Error(err)
			return
		}
		if err := http.NewResponseController(w).Flush(); err != nil {
			t.Error(err)
			return
		}
		if err := os.WriteFile(filepath.Join(dir, "cut-served"), cut, 0600); err != nil {
			t.Error(err)
		}
	}
	server := http3.Server{TLSConfig: &tls.Config{Certificates: []tls.Certificate{cert}}, Handler: http.HandlerFunc(handle)}
	fmt.Println(listener.LocalAddr())
	t.Fatal(server.Serve(listener))
}
