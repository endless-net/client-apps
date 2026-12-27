//go:build windows && amd64

package main

import (
	"bytes"
	"crypto/sha256"
	"crypto/tls"
	"net/netip"
	"testing"
)

func TestInvite(t *testing.T) {
	for _, control := range []bool{false, true} {
		cfg, code, err := invitation(netip.MustParseAddr("100.64.1.2"), control)
		if err != nil {
			t.Fatal(err)
		}
		pin := sha256.Sum256(cfg.Certificates[0].Certificate[0])
		if cfg.MinVersion != tls.VersionTLS13 || !bytes.Equal(code[:32], pin[:]) || (code[32] == 1) != control {
			t.Fatal("invitation binding")
		}
		if !authorize(bytes.NewReader(code[32:]), code[32:]) {
			t.Fatal("valid token")
		}
		for _, i := range []int{32, 33, 64} {
			altered := bytes.Clone(code)
			altered[i] ^= 1
			if authorize(bytes.NewReader(altered[32:]), code[32:]) {
				t.Fatal("accepted altered mode or secret")
			}
		}
		if authorize(bytes.NewReader(code[32:64]), code[32:]) {
			t.Fatal("truncated challenge")
		}
	}
}
