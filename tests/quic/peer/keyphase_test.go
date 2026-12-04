package main

import (
	"testing"

	"github.com/quic-go/quic-go/qlog"
)

func TestBulkKeyUpdateACK(t *testing.T) {
	for _, tc := range []struct {
		name       string
		space      qlog.PacketType
		phase      qlog.KeyPhaseBit
		ranges     []qlog.AckRange
		confirms   bool
		wrongPhase bool
	}{
		{"first packet lost", qlog.PacketType1RTT, qlog.KeyPhaseOne, []qlog.AckRange{{Smallest: 65, Largest: 65}}, true, false},
		{"old keys acknowledge new packet", qlog.PacketType1RTT, qlog.KeyPhaseZero, []qlog.AckRange{{Smallest: 65, Largest: 65}}, false, true},
		{"new keys acknowledge old packet", qlog.PacketType1RTT, qlog.KeyPhaseOne, []qlog.AckRange{{Smallest: 63, Largest: 63}}, false, false},
		{"gap excludes sent packets", qlog.PacketType1RTT, qlog.KeyPhaseZero, []qlog.AckRange{{Smallest: 67, Largest: 67}, {Smallest: 62, Largest: 63}}, false, false},
		{"skipped packet number", qlog.PacketType1RTT, qlog.KeyPhaseOne, []qlog.AckRange{{Smallest: 67, Largest: 67}}, false, false},
		{"same number in Handshake space", qlog.PacketTypeHandshake, qlog.KeyPhaseZero, []qlog.AckRange{{Smallest: 65, Largest: 65}}, false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			keys := bulkKeys{connections: 1}
			r := phaseRecorder{keys: &keys}
			r.RecordEvent(qlog.PacketSent{Header: qlog.PacketHeader{
				PacketType: qlog.PacketType1RTT, KeyPhaseBit: qlog.KeyPhaseZero, PacketNumber: 63,
			}})
			r.RecordEvent(qlog.KeyUpdated{Trigger: qlog.KeyUpdateLocal, KeyType: qlog.KeyTypeServer1RTT, KeyPhase: 1})
			for _, pn := range []qlog.PacketNumber{64, 65, 68} {
				r.RecordEvent(qlog.PacketSent{Header: qlog.PacketHeader{
					PacketType: qlog.PacketType1RTT, KeyPhaseBit: qlog.KeyPhaseOne, PacketNumber: pn,
				}})
			}
			r.RecordEvent(qlog.PacketReceived{
				Header: qlog.PacketHeader{PacketType: tc.space, KeyPhaseBit: tc.phase},
				Frames: []qlog.Frame{{Frame: &qlog.AckFrame{AckRanges: tc.ranges}}},
			})
			err := keys.check()
			if (err == nil) != tc.confirms || keys.wrongPhase != tc.wrongPhase {
				t.Fatalf("check = %v, wrong phase = %t; want confirms = %t, wrong phase = %t", err, keys.wrongPhase, tc.confirms, tc.wrongPhase)
			}
			if tc.confirms && keys.ackedPacket != 65 {
				t.Fatalf("reported packet %d, want 65", keys.ackedPacket)
			}
		})
	}
}
