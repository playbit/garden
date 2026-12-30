package main

import (
	"bufio"
	"crypto/sha256"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
)

// An object is a slice of a payload file, so that a large public input
// needs no second copy on the disk that is being measured.
type rangeObject struct {
	path   string
	offset int64
	size   int64
	digest string
}

type rangeFill struct {
	done chan struct{}
	body []byte
	err  error
}

type rangeCache struct {
	sync.Mutex
	control string
	dir     string // empty serves every request from upstream
	objects map[string]rangeObject
	fills   map[string]*rangeFill
	log     *os.File
}

func (c *rangeCache) note(what, key string, n int) {
	c.Lock()
	defer c.Unlock()
	fmt.Fprintf(c.log, "%s %s %d\n", what, key, n)
}

func (c *rangeCache) flag(name, key string) bool {
	b, err := os.ReadFile(filepath.Join(c.control, name))
	return err == nil && (len(b) == 0 || string(b) == key)
}

func (c *rangeCache) upstream(key string) ([]byte, error) {
	for c.flag("hold", key) {
		time.Sleep(10 * time.Millisecond)
	}
	if c.flag("origin-down", key) {
		return nil, errors.New("origin unavailable")
	}
	o := c.objects[key]
	f, err := os.Open(o.path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	body := make([]byte, o.size)
	if _, err := io.ReadFull(io.NewSectionReader(f, o.offset, o.size), body); err != nil {
		return nil, err
	}
	c.note("upstream", key, len(body))
	if !o.matches(body) {
		return nil, errors.New("upstream object fails its digest")
	}
	return body, nil
}

func (o rangeObject) matches(body []byte) bool {
	return fmt.Sprintf("%x", sha256.Sum256(body)) == o.digest
}

// A cached object is checked each time it is served. One that fails is dropped.
func (c *rangeCache) cached(key string) []byte {
	path := filepath.Join(c.dir, key)
	body, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	if !c.objects[key].matches(body) {
		c.note("dropped", key, len(body))
		os.Remove(path)
		return nil
	}
	return body
}

// Requests that miss together share one fill.
func (c *rangeCache) object(key string) ([]byte, error) {
	if c.dir == "" {
		return c.upstream(key)
	}
	if body := c.cached(key); body != nil {
		return body, nil
	}
	c.Lock()
	fill := c.fills[key]
	if fill != nil {
		c.Unlock()
		<-fill.done
		return fill.body, fill.err
	}
	fill = &rangeFill{done: make(chan struct{})}
	c.fills[key] = fill
	c.Unlock()
	// Another fill can have ended between the miss above and the lock.
	if fill.body = c.cached(key); fill.body == nil {
		fill.body, fill.err = c.upstream(key)
		if fill.err == nil {
			path := filepath.Join(c.dir, key)
			if fill.err = os.WriteFile(path+".partial", fill.body, 0600); fill.err == nil {
				fill.err = os.Rename(path+".partial", path)
			}
		}
	}
	c.Lock()
	delete(c.fills, key)
	c.Unlock()
	close(fill.done)
	return fill.body, fill.err
}

func (c *rangeCache) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	key := strings.TrimPrefix(r.URL.Path, "/objects/")
	if _, ok := c.objects[key]; !ok {
		http.NotFound(w, r)
		return
	}
	c.note("asked", key, 0)
	body, err := c.object(key)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	if c.flag("damage", key) { // a cache that lies, for the guest to catch
		body = append([]byte(nil), body...)
		body[len(body)/2] ^= 1
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Length", fmt.Sprint(len(body)))
	n, _ := w.Write(body)
	c.note("served", key, n)
}

// tests/shared-storage.py supplies the payload, its index and the control
// directory. The index has a line an object: key, digest, offset and size, then a tab and the path.
func TestRangeCache(t *testing.T) {
	control := os.Getenv("GARDEN_TEST_CONTROL")
	if control == "" {
		t.Skip("tests/shared-storage.py supplies the fixture")
	}
	c := &rangeCache{control: control, dir: os.Getenv("GARDEN_TEST_CACHE"),
		objects: map[string]rangeObject{}, fills: map[string]*rangeFill{}}
	index, err := os.Open(os.Getenv("GARDEN_TEST_INDEX"))
	if err != nil {
		t.Fatal(err)
	}
	lines := bufio.NewScanner(index)
	for lines.Scan() {
		var key string
		var o rangeObject
		row, path, _ := strings.Cut(lines.Text(), "\t")
		if _, err := fmt.Sscan(row, &key, &o.digest, &o.offset, &o.size); err != nil {
			t.Fatal(err)
		}
		o.path = path
		c.objects[key] = o
	}
	index.Close()
	if err := lines.Err(); err != nil {
		t.Fatal(err)
	}
	if c.log, err = os.Create(filepath.Join(control, "transfers")); err != nil {
		t.Fatal(err)
	}
	cert, err := tls.LoadX509KeyPair(os.Getenv("GARDEN_TEST_CERT"), os.Getenv("GARDEN_TEST_KEY"))
	if err != nil {
		t.Fatal(err)
	}
	listener, err := net.ListenPacket("udp4", os.Getenv("GARDEN_TEST_LISTEN"))
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	server := http3.Server{
		TLSConfig:  &tls.Config{Certificates: []tls.Certificate{cert}},
		QUICConfig: &quic.Config{KeepAlivePeriod: 2 * time.Second},
		Handler:    c,
	}
	fmt.Println(listener.LocalAddr())
	t.Fatal(server.Serve(listener))
}
