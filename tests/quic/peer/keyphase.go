// The bulk fixture uses one connection and crosses quic-go's first update.
// Observe decoded events so packet-number spaces and gaps in ACKs matter.
package main

import (
	"context"
	"fmt"
	"sync"

	"github.com/quic-go/quic-go/qlog"
	"github.com/quic-go/quic-go/qlogwriter"
)

type bulkKeys struct {
	mu                       sync.Mutex
	connections              int
	local, acked, wrongPhase bool
	sent                     []qlog.PacketNumber
	ackedPacket              qlog.PacketNumber
}

func (b *bulkKeys) trace(ctx context.Context, client bool, cid qlog.ConnectionID) qlogwriter.Trace {
	b.mu.Lock()
	b.connections++
	b.mu.Unlock()
	return phaseTrace{b, qlog.DefaultConnectionTracer(ctx, client, cid)}
}

type phaseTrace struct {
	keys *bulkKeys
	file qlogwriter.Trace
}

func (t phaseTrace) AddProducer() qlogwriter.Recorder {
	var file qlogwriter.Recorder
	if t.file != nil {
		file = t.file.AddProducer()
	}
	return phaseRecorder{t.keys, file}
}

type phaseRecorder struct {
	keys *bulkKeys
	file qlogwriter.Recorder
}

func (r phaseRecorder) Close() error {
	if r.file != nil {
		return r.file.Close()
	}
	return nil
}

func (r phaseRecorder) RecordEvent(event qlogwriter.Event) {
	if r.file != nil {
		r.file.RecordEvent(event)
	}
	b := r.keys
	b.mu.Lock()
	defer b.mu.Unlock()
	switch e := event.(type) {
	case qlog.KeyUpdated:
		if e.Trigger == qlog.KeyUpdateLocal && e.KeyType == qlog.KeyTypeServer1RTT && e.KeyPhase == 1 {
			b.local = true
		}
	case qlog.PacketSent:
		if e.Header.PacketType == qlog.PacketType1RTT && e.Header.KeyPhaseBit == qlog.KeyPhaseOne {
			b.sent = append(b.sent, e.Header.PacketNumber)
		}
	case qlog.PacketReceived:
		if e.Header.PacketType != qlog.PacketType1RTT {
			return
		}
		for _, f := range e.Frames {
			ack, ok := f.Frame.(*qlog.AckFrame)
			if !ok {
				continue
			}
			// RFC 9001 §6.2: the first packet received under new keys can
			// differ from the first sent. ACK ranges can have gaps.
			for _, pn := range b.sent {
				if !ack.AcksPacket(pn) {
					continue
				}
				if e.Header.KeyPhaseBit != qlog.KeyPhaseOne {
					b.wrongPhase = true
				} else if !b.acked {
					b.ackedPacket, b.acked = pn, true
				}
				break
			}
		}
	}
}

func (b *bulkKeys) check() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.connections != 1 || !b.local || !b.acked || b.wrongPhase {
		return fmt.Errorf("bulk key update: connections=%d local=%t sent=%d acked=%t wrong phase=%t", b.connections, b.local, len(b.sent), b.acked, b.wrongPhase)
	}
	fmt.Printf("bulk key update: Garden acknowledged server packet %d under phase 1\n", b.ackedPacket)
	return nil
}
