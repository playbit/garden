// Check the actual encrypted filesystem objects published by the Garden guest.
// Both fixture keys live at the test endpoints; the AP receives only ciphertext.
package main

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
)

func sequence(size int, start byte) []byte {
	out := make([]byte, size)
	for i := range out {
		out[i] = start + byte(i)
	}
	return out
}

func aead(base, header []byte) cipher.AEAD {
	mac := hmac.New(sha256.New, base)
	mac.Write(header)
	block, err := aes.NewCipher(mac.Sum(nil))
	if err != nil {
		panic(err)
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		panic(err)
	}
	return gcm
}

func check(meta, payload []byte) error {
	const size = 16503
	const chunk = 16384
	if len(meta) != 152 || string(meta[:8]) != "GRDNEBL1" || len(payload) != size+2*16 {
		return errors.New("invalid private blob extents or version")
	}
	header := append([]byte("GRDNEBL1"), sequence(16, 0)...)
	header = append(header, sequence(32, 32)...)
	header = append(header, meta[8:40]...)
	header = append(header, 1)
	nonce := make([]byte, 12)
	inner, err := aead(sequence(32, 64), header).Open(nil, nonce, meta[40:], header)
	if err != nil {
		return fmt.Errorf("open encrypted descriptor: %w", err)
	}
	storedHash := sha256.Sum256(payload)
	if string(inner[:8]) != "GRDNBLB1" || binary.LittleEndian.Uint64(inner[8:]) != size ||
		binary.LittleEndian.Uint64(inner[16:]) != 123456789 || binary.LittleEndian.Uint64(inner[24:]) != 987654321 ||
		!bytes.Equal(storedHash[:], inner[64:96]) {
		return errors.New("inner extent, timestamps or ciphertext binding differ")
	}

	header[88] = 2
	data := aead(sequence(32, 96), header)
	id := sha256.Sum256(inner[:64])
	raw := sha256.New()
	for pos, offset, index := 0, 0, uint64(0); pos < size; index++ {
		length := min(chunk, size-pos)
		aad := append(bytes.Clone(header), id[:]...)
		aad = binary.LittleEndian.AppendUint64(aad, uint64(pos))
		aad = binary.LittleEndian.AppendUint64(aad, size)
		aad = binary.LittleEndian.AppendUint64(aad, uint64(length))
		binary.BigEndian.PutUint64(nonce[4:], index)
		plain, err := data.Open(nil, nonce, payload[offset:offset+length+16], aad)
		if err != nil {
			return fmt.Errorf("open payload chunk %d: %w", index, err)
		}
		for i, b := range plain {
			if b != byte((7+(pos+i)*13)%251) {
				return fmt.Errorf("payload differs at byte %d", pos+i)
			}
		}
		raw.Write(plain)
		pos += length
		offset += length + 16
	}
	if !bytes.Equal(inner[32:64], raw.Sum(nil)) {
		return errors.New("plaintext digest differs from the sealed descriptor")
	}
	return nil
}

func main() {
	if len(os.Args) != 3 {
		fmt.Fprintln(os.Stderr, "usage: private descriptor-ciphertext payload-ciphertext")
		os.Exit(2)
	}
	metadata, err := os.ReadFile(os.Args[1])
	if err == nil {
		var payload []byte
		payload, err = os.ReadFile(os.Args[2])
		if err == nil {
			err = check(metadata, payload)
		}
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	fmt.Println("Go verified the encrypted descriptor, chunk positions, times and plaintext")
}
