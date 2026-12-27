//go:build windows && amd64

// A foreground helper for one explicitly requested assistance session.
// Only the local UI reads the invitation. EOF on its pipe revokes the session.
package main

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/netip"
	"os"
	"time"

	"github.com/endless-net/client-apps/native/vnc/rfb"
)

var errRefused = errors.New("invitation refused")

func invitation(ip netip.Addr, control bool) (*tls.Config, []byte, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, nil, err
	}
	now := time.Now()
	cert := &x509.Certificate{SerialNumber: big.NewInt(1), NotBefore: now.Add(-time.Minute), NotAfter: now.Add(65 * time.Minute),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}, IPAddresses: []net.IP{ip.AsSlice()}}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, &key.PublicKey, key)
	if err != nil {
		return nil, nil, err
	}
	fingerprint := sha256.Sum256(der)
	code := make([]byte, 65)
	copy(code, fingerprint[:])
	if control {
		code[32] = 1
	}
	if _, err = rand.Read(code[33:]); err != nil {
		return nil, nil, err
	}
	return &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}}, code, nil
}

func authorize(reader io.Reader, expected []byte) bool {
	var got [33]byte
	defer clear(got[:])
	_, err := io.ReadFull(reader, got[:])
	return err == nil && len(expected) == len(got) && subtle.ConstantTimeCompare(got[:], expected) == 1
}

func serve(endpoint netip.AddrPort, control bool) error {
	ip := endpoint.Addr()
	if endpoint.Port() == 0 || !ip.IsGlobalUnicast() || ip.Is4In6() || ip.Zone() != "" {
		return errRefused
	}
	cfg, code, err := invitation(ip, control)
	if err != nil {
		return err
	}
	defer clear(code)
	listener, err := net.ListenTCP("tcp", net.TCPAddrFromAddrPort(endpoint))
	if err != nil {
		return err
	}
	defer func() { _ = listener.Close() }()
	expiry := time.Now().Add(3 * time.Minute)
	if err = listener.SetDeadline(expiry); err != nil {
		return err
	}
	if _, err = fmt.Println("invite", base64.RawURLEncoding.EncodeToString(code)); err != nil {
		return err
	}
	decisions := make(chan string, 1)
	ctx, cancel := context.WithTimeout(context.Background(), time.Hour)
	defer cancel()
	go func() {
		scanner := bufio.NewScanner(os.Stdin)
		if scanner.Scan() && scanner.Text() == "accept" {
			decisions <- "accept"
			scanner.Scan()
		}
		cancel()
		_ = listener.Close()
	}()
	raw, err := listener.AcceptTCP()
	if err != nil {
		return err
	}
	_ = listener.Close()
	defer func() { _ = raw.Close() }()
	conn := tls.Server(raw, cfg)
	if err = conn.SetDeadline(minTime(expiry, time.Now().Add(12*time.Second))); err != nil {
		return err
	}
	if !authorize(conn, code[32:]) {
		return errRefused
	}
	clear(code)
	if _, err = fmt.Println("request", raw.RemoteAddr()); err != nil {
		return err
	}
	select {
	case <-ctx.Done():
		return errRefused
	case <-time.After(time.Until(expiry)):
		return errRefused
	case <-decisions:
	}
	if err = conn.SetDeadline(time.Time{}); err != nil {
		return err
	}
	return rfb.RunConsole(ctx, conn, control, func() { fmt.Println("active") })
}

func minTime(a, b time.Time) time.Time {
	if a.Before(b) {
		return a
	}
	return b
}

func main() {
	if len(os.Args) != 3 || (os.Args[2] != "view" && os.Args[2] != "control") {
		os.Exit(2)
	}
	endpoint, err := netip.ParseAddrPort(os.Args[1])
	if err != nil || serve(endpoint, os.Args[2] == "control") != nil {
		os.Exit(1)
	}
}
