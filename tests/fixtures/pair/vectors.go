// An independent implementation of the pairing handshake, written from
// docs/pairing.md alone. It runs both ends with fixed random bytes, checks that
// tampered handshakes end, and prints test vectors, one `name value` per line.
//
//	GOTOOLCHAIN=local go run tests/fixtures/pair/vectors.go
//
// It needs Go 1.26 or later and nothing outside the standard library.
package main

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/hpke"
	"crypto/mlkem"
	"crypto/mlkem/mlkemtest"
	"crypto/sha256"
	"crypto/sha3"
	"encoding/binary"
	"errors"
	"fmt"
	"slices"
)

const (
	version = 1

	mlkemPublicSize = 1184
	publicSize      = mlkemPublicSize + 32
	nonceSize       = 32
	encSize         = 1088 + 32
	boxSize         = 1 + encSize + 32 + 16
	openingBodySize = 256 // MEET and PROOFS

	commitSize    = 1 + 32
	shownSize     = publicSize + nonceSize // what ANSWER and REVEAL begin with
	answerSize    = shownSize + 1
	revealSize    = shownSize + boxSize
	openingSize   = boxSize + 1 + openingBodySize + 16
	recordSizeMin = 1 + 16
	recordSizeMax = 16400
	recordsMax    = 1 << 24 // in one direction

	knownMax = 8
)

const (
	kindMeet    = 1
	kindProofs  = 2
	kindProof   = 3
	kindApprove = 4
	kindData    = 5
)

func must[T any](value T, err error) T {
	if err != nil {
		panic(err)
	}
	return value
}

func join(parts ...[]byte) []byte { return bytes.Join(parts, nil) }

func hash(parts ...[]byte) []byte {
	sum := sha256.Sum256(join(parts...))
	return sum[:]
}

func mac(key []byte, parts ...[]byte) []byte {
	h := hmac.New(sha256.New, key)
	h.Write(join(parts...))
	return h.Sum(nil)
}

func aesGCM(key []byte) cipher.AEAD {
	return must(cipher.NewGCM(must(aes.NewCipher(key))))
}

// X-Wing

type keyPair struct {
	seed   []byte
	mlkem  *mlkem.DecapsulationKey768
	x25519 *ecdh.PrivateKey
	public []byte
}

func newKeyPair(seed []byte) keyPair {
	expanded := sha3.SumSHAKE256(seed, 96)
	m := must(mlkem.NewDecapsulationKey768(expanded[:64]))
	x := must(ecdh.X25519().NewPrivateKey(expanded[64:]))
	public := join(m.EncapsulationKey().Bytes(), x.PublicKey().Bytes())
	return keyPair{seed, m, x, public}
}

func combine(sharedM, sharedX, cipherX, publicX []byte) []byte {
	sum := sha3.Sum256(join(sharedM, sharedX, cipherX, publicX, []byte(`\.//^\`)))
	return sum[:]
}

func encapsulate(public, random []byte) (shared, enc []byte, err error) {
	publicM, err := mlkem.NewEncapsulationKey768(public[:mlkemPublicSize])
	if err != nil {
		return nil, nil, err
	}
	publicX, err := ecdh.X25519().NewPublicKey(public[mlkemPublicSize:])
	if err != nil {
		return nil, nil, err
	}
	sharedM, cipherM, err := mlkemtest.Encapsulate768(publicM, random[:32])
	if err != nil {
		return nil, nil, err
	}
	ephemeral := must(ecdh.X25519().NewPrivateKey(random[32:64]))
	sharedX, err := ephemeral.ECDH(publicX)
	if err != nil {
		return nil, nil, err
	}
	cipherX := ephemeral.PublicKey().Bytes()
	return combine(sharedM, sharedX, cipherX, publicX.Bytes()), join(cipherM, cipherX), nil
}

func (k keyPair) decapsulate(enc []byte) ([]byte, error) {
	cipherM, cipherX := enc[:encSize-32], enc[encSize-32:]
	sharedM, err := k.mlkem.Decapsulate(cipherM)
	if err != nil {
		return nil, err
	}
	ephemeral, err := ecdh.X25519().NewPublicKey(cipherX)
	if err != nil {
		return nil, err
	}
	sharedX, err := k.x25519.ECDH(ephemeral)
	if err != nil {
		return nil, err
	}
	return combine(sharedM, sharedX, cipherX, k.x25519.PublicKey().Bytes()), nil
}

// HPKE, RFC 9180 sections 4 and 5.1, base mode

var suite = []byte("HPKE\x64\x7a\x00\x01\x00\x02")

func labeledExtract(salt []byte, label string, ikm []byte) []byte {
	return mac(salt, []byte("HPKE-v1"), suite, []byte(label), ikm)
}

// labeledExpand gives at most 32 bytes, which is one round of HKDF-Expand.
func labeledExpand(prk []byte, label string, info []byte, size int) []byte {
	length := binary.BigEndian.AppendUint16(nil, uint16(size))
	return mac(prk, length, []byte("HPKE-v1"), suite, []byte(label), info, []byte{1})[:size]
}

func keySchedule(shared, info []byte) (key, nonce []byte) {
	context := join([]byte{0},
		labeledExtract(nil, "psk_id_hash", nil),
		labeledExtract(nil, "info_hash", info))
	secret := labeledExtract(shared, "secret", nil)
	return labeledExpand(secret, "key", context, 32), labeledExpand(secret, "base_nonce", context, 12)
}

// Boxes

func boxInfo(transcript []byte) []byte {
	return join([]byte("garden.pair.v1 box\x00"), transcript)
}

func sealBox(public, random, info, secret []byte) ([]byte, error) {
	shared, enc, err := encapsulate(public, random)
	if err != nil {
		return nil, err
	}
	key, nonce := keySchedule(shared, info)
	return join([]byte{version}, enc, aesGCM(key).Seal(nil, nonce, secret, info)), nil
}

func openBox(k keyPair, box, info []byte) ([]byte, error) {
	if box[0] != version {
		return nil, errors.New("unknown box version")
	}
	enc, sealed := box[1:1+encSize], box[1+encSize:]
	secret, err := openByHand(k, enc, sealed, info)
	library, libraryErr := openWithLibrary(k, enc, sealed, info)
	if (err == nil) != (libraryErr == nil) || !bytes.Equal(secret, library) {
		panic("crypto/hpke disagrees about a box")
	}
	return secret, err
}

func openByHand(k keyPair, enc, sealed, info []byte) ([]byte, error) {
	shared, err := k.decapsulate(enc)
	if err != nil {
		return nil, err
	}
	key, nonce := keySchedule(shared, info)
	return aesGCM(key).Open(nil, nonce, sealed, info)
}

func openWithLibrary(k keyPair, enc, sealed, info []byte) ([]byte, error) {
	private := must(hpke.MLKEM768X25519().NewPrivateKey(k.seed))
	if !bytes.Equal(private.PublicKey().Bytes(), k.public) {
		panic("crypto/hpke disagrees about a public key")
	}
	recipient, err := hpke.NewRecipient(enc, private, hpke.HKDFSHA256(), hpke.AES256GCM(), info)
	if err != nil {
		return nil, err
	}
	return recipient.Open(info, sealed)
}

// Records in one direction

type direction struct {
	key   []byte
	count uint64
}

func (d *direction) nextNonce() []byte {
	if d.count == recordsMax {
		panic("the direction has ended")
	}
	d.count++
	return binary.BigEndian.AppendUint64(make([]byte, 4), d.count)
}

func (d *direction) seal(kind byte, body []byte) []byte {
	return aesGCM(d.key).Seal(nil, d.nextNonce(), join([]byte{kind}, body), nil)
}

func (d *direction) open(record []byte) (kind byte, body []byte, err error) {
	if len(record) < recordSizeMin || len(record) > recordSizeMax {
		return 0, nil, errors.New("record length")
	}
	if d.count == recordsMax {
		return 0, nil, errors.New("record after the last")
	}
	plain, err := aesGCM(d.key).Open(nil, d.nextNonce(), record, nil)
	if err != nil {
		return 0, nil, err
	}
	return plain[0], plain[1:], nil
}

// One end

type garden struct {
	secret []byte
	side   byte // this end's own: 1 if it was called when the two met, else 2
}

func usable(known []garden) bool {
	for _, g := range known {
		if g.side != 1 && g.side != 2 || bytes.Equal(g.secret, make([]byte, 32)) {
			return false
		}
	}
	return len(known) <= knownMax
}

type state int

const (
	stateEnded state = iota
	stateStart       // called: COMMIT not sent
	stateWaitCommit
	stateWaitAnswer
	stateWaitReveal
	stateWaitOpening
	stateApproving // meeting, not both APPROVEs yet
	stateWaitProof // known caller
	stateOpen
)

type end struct {
	state   state
	waits   bool // called: its person waits for a meeting
	meeting bool // what ANSWER asks: to meet, or to prove a pairing
	known   []garden

	keys        keyPair
	nonce       []byte
	secret      []byte // a or b
	boxRandom   []byte
	hidesRandom []byte

	commit      []byte // caller: as received
	otherPublic []byte // called: from ANSWER
	transcript  []byte // the latest T
	symbols     [4]int
	send, get   direction

	newSecret        []byte
	approved         bool
	otherApproved    bool
	matched          int // index in known, -1 for none
	text             string
	finalT, pairBoth []byte // for printing: T5 and the pair secret of a meeting
}

func newEnd(first state, random []byte, known []garden) *end {
	return &end{
		state: first, known: known, matched: -1,
		keys:        newKeyPair(random[0:32]),
		nonce:       random[32:64],
		secret:      random[64:96],
		boxRandom:   random[96:160],
		hidesRandom: random[160:192],
	}
}

func newCalled(random []byte, waits bool, known []garden) *end {
	e := newEnd(stateStart, random, known)
	e.waits = waits
	return e
}

func newCaller(random []byte, meeting bool, known []garden) *end {
	e := newEnd(stateWaitCommit, random, known)
	e.meeting = meeting
	return e
}

func commitHash(public, nonce []byte) []byte {
	return hash([]byte("garden.pair.v1 commit\x00"), public, nonce)
}

func symbolsOf(t3 []byte) (symbols [4]int) {
	sum := hash([]byte("garden.pair.v1 symbols\x00"), t3)
	bits := int(sum[0])<<16 | int(sum[1])<<8 | int(sum[2])
	for i := range symbols {
		symbols[i] = bits >> (18 - 6*i) & 63
	}
	return symbols
}

func (e *end) cover(parts ...[]byte) {
	e.transcript = hash(join(e.transcript, join(parts...)))
}

func (e *end) deriveKeys(a, b []byte) (called, caller direction) {
	e.finalT = e.transcript
	p := mac(e.transcript, a, b)
	e.newSecret = mac(p, []byte("garden.pair.v1 secret\x00\x01"))
	called.key = mac(p, []byte("garden.pair.v1 called\x00\x01"))
	caller.key = mac(p, []byte("garden.pair.v1 caller\x00\x01"))
	return called, caller
}

func (e *end) proof(secret []byte, side byte) []byte {
	return mac(secret, []byte("garden.pair.v1 proof\x00"), []byte{side}, e.transcript)
}

// match gives the last known Garden whose other side would make one of these
// proofs, or -1.
func (e *end) match(proofs []byte) int {
	matched := -1
	for i, g := range e.known {
		for proof := range slices.Chunk(proofs, 32) {
			if hmac.Equal(proof, e.proof(g.secret, 3-g.side)) {
				matched = i
			}
		}
	}
	return matched
}

// proofs is the body of PROOFS.
func (e *end) proofs() []byte {
	x := sha3.SumSHAKE256(e.hidesRandom, 320)
	slots := x[:256]
	order := [8]int{0, 1, 2, 3, 4, 5, 6, 7}
	for i := range order {
		w := binary.BigEndian.Uint64(x[256+8*i:])
		j := i + int(w%uint64(8-i))
		order[i], order[j] = order[j], order[i]
	}
	for n, g := range e.known {
		copy(slots[32*order[n]:], e.proof(g.secret, g.side))
	}
	return slots
}

// start gives COMMIT.
func (e *end) start() []byte {
	if e.state != stateStart {
		panic("COMMIT is out of turn")
	}
	commit := join([]byte{version}, commitHash(e.keys.public, e.nonce))
	e.transcript = hash([]byte("garden.pair.v1 transcript\x00"), commit)
	e.state = stateWaitAnswer
	return commit
}

// receive takes a message of the other end and gives the reply, if the
// handshake has one. An error ends the handshake and forgets everything.
func (e *end) receive(message []byte) (reply []byte, err error) {
	switch {
	case !usable(e.known):
		err = errors.New("unusable list of known Gardens")
	case e.state == stateWaitCommit:
		reply, err = e.onCommit(message)
	case e.state == stateWaitAnswer:
		reply, err = e.onAnswer(message)
	case e.state == stateWaitReveal:
		reply, err = e.onReveal(message)
	case e.state == stateWaitOpening:
		reply, err = e.onOpening(message)
	case e.state == stateApproving, e.state == stateWaitProof, e.state == stateOpen:
		err = e.onRecord(message)
	default:
		err = errors.New("message out of turn")
	}
	if err != nil {
		*e = end{state: stateEnded}
		return nil, err
	}
	return reply, nil
}

func (e *end) onCommit(message []byte) ([]byte, error) {
	if len(message) != commitSize || message[0] != version {
		return nil, errors.New("COMMIT length or version")
	}
	if !e.meeting && len(e.known) == 0 {
		return nil, errors.New("nobody to prove a pairing to")
	}
	e.commit = bytes.Clone(message)
	asks := byte(0)
	if e.meeting {
		asks = 1
	}
	answer := join(e.keys.public, e.nonce, []byte{asks})
	e.transcript = hash([]byte("garden.pair.v1 transcript\x00"), message)
	e.cover(answer)
	e.state = stateWaitReveal
	return answer, nil
}

func (e *end) onAnswer(message []byte) ([]byte, error) {
	if len(message) != answerSize {
		return nil, errors.New("ANSWER length")
	}
	switch message[shownSize] {
	case 0:
	case 1:
		if !e.waits {
			return nil, errors.New("nobody waits for a meeting")
		}
		e.meeting = true
	default:
		return nil, errors.New("ANSWER asks for something unknown")
	}
	e.otherPublic = bytes.Clone(message[:publicSize])
	e.cover(message)
	e.cover(e.keys.public, e.nonce)
	e.symbols = symbolsOf(e.transcript)
	box, err := sealBox(e.otherPublic, e.boxRandom, boxInfo(e.transcript), e.secret)
	if err != nil {
		return nil, err
	}
	e.cover(box)
	e.state = stateWaitOpening
	return join(e.keys.public, e.nonce, box), nil
}

func (e *end) onReveal(message []byte) ([]byte, error) {
	if len(message) != revealSize {
		return nil, errors.New("REVEAL length")
	}
	public := message[:publicSize]
	nonce := message[publicSize:shownSize]
	box := message[shownSize:]
	if !hmac.Equal(e.commit[1:], commitHash(public, nonce)) {
		return nil, errors.New("REVEAL does not match COMMIT")
	}
	e.cover(public, nonce)
	e.symbols = symbolsOf(e.transcript)
	a, err := openBox(e.keys, box, boxInfo(e.transcript))
	if err != nil {
		return nil, err
	}
	e.cover(box)
	myBox, err := sealBox(public, e.boxRandom, boxInfo(e.transcript), e.secret)
	if err != nil {
		return nil, err
	}
	e.cover(myBox)
	e.get, e.send = e.deriveKeys(a, e.secret)
	if e.meeting {
		e.state = stateApproving
		return join(myBox, e.send.seal(kindMeet, make([]byte, openingBodySize))), nil
	}
	e.state = stateWaitProof
	return join(myBox, e.send.seal(kindProofs, e.proofs())), nil
}

func (e *end) onOpening(message []byte) ([]byte, error) {
	if len(message) != openingSize {
		return nil, errors.New("OPENING length")
	}
	box, record := message[:boxSize], message[boxSize:]
	b, err := openBox(e.keys, box, boxInfo(e.transcript))
	if err != nil {
		return nil, err
	}
	e.cover(box)
	e.send, e.get = e.deriveKeys(e.secret, b)
	kind, body, err := e.get.open(record)
	if err != nil {
		return nil, err
	}
	switch {
	case kind == kindMeet && e.meeting:
		if !bytes.Equal(body, make([]byte, openingBodySize)) {
			return nil, errors.New("MEET is not zero")
		}
		e.state = stateApproving
		return nil, nil
	case kind == kindProofs && !e.meeting:
		e.matched = e.match(body)
		if e.matched < 0 {
			return nil, errors.New("unknown caller")
		}
		g := e.known[e.matched]
		e.state = stateOpen
		return e.send.seal(kindProof, e.proof(g.secret, g.side)), nil
	}
	return nil, errors.New("OPENING is not what ANSWER asked for")
}

func (e *end) onRecord(record []byte) error {
	kind, body, err := e.get.open(record)
	if err != nil {
		return err
	}
	switch {
	case kind == kindApprove && e.state == stateApproving && !e.otherApproved && len(body) == 0:
		e.otherApproved = true
		e.completeMeeting()
		return nil
	case kind == kindProof && e.state == stateWaitProof && len(body) == 32:
		e.matched = e.match(body)
		if e.matched < 0 {
			return errors.New("wrong PROOF")
		}
		e.state = stateOpen
		return nil
	case kind == kindData && e.state == stateOpen:
		e.text += string(body)
		return nil
	}
	return errors.New("record out of turn or of a wrong length")
}

func (e *end) completeMeeting() {
	if e.approved && e.otherApproved {
		e.pairBoth = e.newSecret
		e.state = stateOpen
	}
}

func (e *end) approve() []byte {
	if e.state != stateApproving || e.approved {
		panic("APPROVE is out of turn")
	}
	e.approved = true
	record := e.send.seal(kindApprove, nil)
	e.completeMeeting()
	return record
}

func (e *end) data(text string) []byte {
	if e.state != stateOpen {
		panic("DATA is out of turn")
	}
	return e.send.seal(kindData, []byte(text))
}

// The two conversations

type conversation struct {
	name                       string
	calledRandom, callerRandom func(i int) byte
	waits, meeting             bool
	calledKnown, callerKnown   []garden
}

func random(f func(i int) byte) []byte {
	r := make([]byte, 192)
	for i := range r {
		r[i] = f(i)
	}
	return r
}

func secretOf(b byte) []byte { return bytes.Repeat([]byte{b}, 32) }

func meetConversation() conversation {
	return conversation{
		name:         "meet",
		calledRandom: func(i int) byte { return byte(i) },
		callerRandom: func(i int) byte { return byte(255 - i) },
		waits:        true,
		meeting:      true,
	}
}

func knownConversation() conversation {
	return conversation{
		name:         "known",
		calledRandom: func(i int) byte { return byte(i + 7) },
		callerRandom: func(i int) byte { return byte(3*i + 1) },
		calledKnown:  []garden{{secretOf(0x44), 1}, {secretOf(0x22), 1}},
		callerKnown:  []garden{{secretOf(0x11), 1}, {secretOf(0x22), 2}, {secretOf(0x33), 2}},
	}
}

func (c conversation) ends() (called, caller *end) {
	return newCalled(random(c.calledRandom), c.waits, c.calledKnown),
		newCaller(random(c.callerRandom), c.meeting, c.callerKnown)
}

func check(ok bool, what string) {
	if !ok {
		panic("check failed: " + what)
	}
}

func run(c conversation) {
	print := func(name string, value any) { fmt.Printf("%s.%s %v\n", c.name, name, value) }
	hex := func(b []byte) string { return fmt.Sprintf("%x", b) }

	called, caller := c.ends()
	commit := called.start()
	answer := must(caller.receive(commit))
	reveal := must(called.receive(answer))
	opening := must(caller.receive(reveal))
	reply := must(called.receive(opening))
	print("commit.sha256", hex(hash(commit)))
	print("answer.sha256", hex(hash(answer)))
	print("reveal.sha256", hex(hash(reveal)))
	print("opening.sha256", hex(hash(opening)))

	if c.meeting {
		record := called.approve()
		print("called.approve", hex(record))
		must(caller.receive(record))
		check(called.pairBoth == nil && caller.pairBoth == nil, "no pair secret before both approve")
		record = caller.approve()
		print("caller.approve", hex(record))
		must(called.receive(record))
	} else {
		print("called.proof", hex(reply))
		must(caller.receive(reply))
	}

	record := called.data("hello from called")
	print("called.data", hex(record))
	must(caller.receive(record))
	record = caller.data("hello from caller")
	print("caller.data", hex(record))
	must(called.receive(record))
	check(caller.text == "hello from called" && called.text == "hello from caller", "DATA arrives")

	check(called.symbols == caller.symbols, "same symbols")
	check(bytes.Equal(called.finalT, caller.finalT), "same T5")
	s := called.symbols
	print("symbols", fmt.Sprintf("%d %d %d %d", s[0], s[1], s[2], s[3]))
	print("t5", hex(called.finalT))
	if c.meeting {
		check(len(called.pairBoth) == 32 && bytes.Equal(called.pairBoth, caller.pairBoth), "same pair secret")
		print("secret", hex(called.pairBoth))
	} else {
		print("called.matched", called.matched)
		print("caller.matched", caller.matched)
	}
}

// endsWhere runs the first four messages with bit 0 of one byte of one message
// flipped on its way, and says which end refused which message. Message 0 is
// COMMIT. It gives "" if nobody refused.
func endsWhere(c conversation, flipMessage, flipByte int) string {
	names := [4]string{"COMMIT", "ANSWER", "REVEAL", "OPENING"}
	called, caller := c.ends()
	message := called.start()
	for i, name := range names {
		message = bytes.Clone(message)
		if i == flipMessage {
			message[flipByte] ^= 1
		}
		receiver, who := caller, "caller"
		if i%2 == 1 {
			receiver, who = called, "called"
		}
		var err error
		if message, err = receiver.receive(message); err != nil {
			check(receiver.state == stateEnded && receiver.newSecret == nil, "an ended handshake forgets")
			return who + " refuses " + name
		}
	}
	return ""
}

func checkRefusals() {
	for _, c := range []conversation{meetConversation(), knownConversation()} {
		check(endsWhere(c, -1, 0) == "", "an untouched handshake goes on")
		for _, t := range []struct {
			message, byte int
			want          string
		}{
			{0, 0, "caller refuses COMMIT"},                // version
			{0, 20, "caller refuses REVEAL"},               // hash
			{1, mlkemPublicSize, "caller refuses REVEAL"},  // X25519 public key
			{1, publicSize, "caller refuses REVEAL"},       // nonce
			{2, 0, "caller refuses REVEAL"},                // public key
			{2, publicSize, "caller refuses REVEAL"},       // nonce
			{2, shownSize, "caller refuses REVEAL"},        // box version
			{2, shownSize + 1, "caller refuses REVEAL"},    // enc
			{2, revealSize - 1, "caller refuses REVEAL"},   // tag
			{3, 0, "called refuses OPENING"},               // box version
			{3, 1, "called refuses OPENING"},               // enc
			{3, boxSize - 1, "called refuses OPENING"},     // box tag
			{3, boxSize, "called refuses OPENING"},         // record kind
			{3, openingSize - 1, "called refuses OPENING"}, // record tag
		} {
			got := endsWhere(c, t.message, t.byte)
			check(got == t.want, fmt.Sprintf("%s message %d byte %d: %q, not %q", c.name, t.message, t.byte, got, t.want))
		}
	}

	checkAnswerAsks()
	checkLists()

	// A caller nobody knows, a proof from the side the called end is on itself,
	// and an OPENING that isn't what ANSWER asked for.
	c := knownConversation()
	c.calledKnown = c.calledKnown[:1]
	checkOpeningRefused(c, c.meeting, "an unknown caller")
	c = knownConversation()
	c.calledKnown[1].side = 2
	checkOpeningRefused(c, c.meeting, "a proof from its own side")
	c = knownConversation()
	c.waits = true
	checkOpeningRefused(c, true, "MEET after asking to prove")
	c.meeting = true
	checkOpeningRefused(c, false, "PROOFS after asking to meet")

	// A direction ends with record 2^24.
	from := direction{secretOf(1), recordsMax - 1}
	to := from
	_, _, err := to.open(from.seal(kindData, nil))
	check(err == nil, "record 2^24 arrives")
	_, _, err = to.open(make([]byte, recordSizeMin))
	check(err != nil && to.count == recordsMax, "no record after 2^24")
}

// checkAnswerAsks is about the last byte of ANSWER.
func checkAnswerAsks() {
	expect := func(c conversation, flipMessage int, want string) {
		got := endsWhere(c, flipMessage, shownSize)
		check(got == want, fmt.Sprintf("%s waits %v flip %d: %q, not %q", c.name, c.waits, flipMessage, got, want))
	}
	c := meetConversation()
	expect(c, 1, "caller refuses REVEAL")
	c.waits = false
	expect(c, -1, "called refuses ANSWER")

	c = knownConversation()
	expect(c, 1, "called refuses ANSWER")
	c.waits = true
	expect(c, -1, "")
	expect(c, 1, "caller refuses REVEAL")

	called, caller := c.ends()
	answer := must(caller.receive(called.start()))
	answer[shownSize] = 2
	_, err := called.receive(answer)
	check(err != nil && called.state == stateEnded, "ANSWER asks 2")
}

// checkLists is about the list of known Gardens at each end.
func checkLists() {
	fill := func(list []garden, size int) []garden {
		for len(list) < size {
			list = append(list, garden{secretOf(0x55), 1})
		}
		return list
	}
	c := knownConversation()
	c.calledKnown, c.callerKnown = fill(c.calledKnown, knownMax), fill(c.callerKnown, knownMax)
	check(endsWhere(c, -1, 0) == "", "eight known Gardens")

	for i, spoil := range []func([]garden) []garden{
		func(list []garden) []garden { return append(list, garden{secretOf(0x55), 0}) },
		func(list []garden) []garden { return append(list, garden{secretOf(0x55), 3}) },
		func(list []garden) []garden { return append(list, garden{secretOf(0), 1}) },
		func(list []garden) []garden { return fill(list, knownMax+1) },
	} {
		c = knownConversation()
		c.calledKnown = spoil(c.calledKnown)
		check(endsWhere(c, -1, 0) == "called refuses ANSWER", fmt.Sprint("called has unusable list ", i))
		c = knownConversation()
		c.callerKnown = spoil(c.callerKnown)
		check(endsWhere(c, -1, 0) == "caller refuses COMMIT", fmt.Sprint("caller has unusable list ", i))
	}

	c = knownConversation()
	c.callerKnown = nil
	check(endsWhere(c, -1, 0) == "caller refuses COMMIT", "a caller that knows nobody")

	// Of several that match, the last in the called end's list counts, in
	// whatever order the caller has them. The caller has that one twice.
	for _, last := range []byte{0x11, 0x22} {
		c = knownConversation()
		c.calledKnown = []garden{{secretOf(0x33 - last), 1}, {secretOf(last), 1}}
		c.callerKnown = []garden{{secretOf(0x11), 2}, {secretOf(0x22), 2}, {secretOf(last), 2}, {secretOf(0x44), 2}}
		called, caller := c.ends()
		opening := must(caller.receive(must(called.receive(must(caller.receive(called.start()))))))
		must(caller.receive(must(called.receive(opening))))
		check(called.matched == 1 && caller.matched == 2, "the last match counts")
	}
}

// checkOpeningRefused has the caller send MEET or PROOFS whatever it asked for.
func checkOpeningRefused(c conversation, meet bool, what string) {
	called, caller := c.ends()
	reveal := must(called.receive(must(caller.receive(called.start()))))
	caller.meeting = meet
	_, err := called.receive(must(caller.receive(reveal)))
	check(err != nil && called.state == stateEnded, what)
}

func main() {
	checkRefusals()
	run(meetConversation())
	run(knownConversation())
}
