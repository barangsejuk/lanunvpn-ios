package main

import (
	"crypto/tls"
	"fmt"
	"io"
	"net"
	"time"
)

const (
	probeConnectTimeout = 2500 * time.Millisecond
	probeTLSTimeout     = 5000 * time.Millisecond
)

var probeTargets = []string{
	"one.one.one.one",
	"www.google.com",
}

// ProbeConnectivity verifies end-to-end TLS reachability through the local SOCKS5 proxy,
// matching Android's Probe35 check against one.one.one.one and www.google.com on port 443.
// Returns latency in milliseconds, or -1 if both targets fail.
func ProbeConnectivity(socksPort int, socksPass string) int {
	if socksPort <= 0 || socksPort > 65535 {
		return -1
	}
	for _, host := range probeTargets {
		if ms := probeHostThroughSocks5(socksPort, socksPass, host); ms > 0 {
			return ms
		}
	}
	return -1
}

func probeHostThroughSocks5(socksPort int, socksPass, host string) int {
	start := time.Now()
	proxyAddr := fmt.Sprintf("127.0.0.1:%d", socksPort)
	conn, err := net.DialTimeout("tcp", proxyAddr, probeConnectTimeout)
	if err != nil {
		return -1
	}
	defer conn.Close()

	_ = conn.SetDeadline(time.Now().Add(probeTLSTimeout))

	if socksPass != "" {
		if _, err := conn.Write([]byte{0x05, 0x01, 0x02}); err != nil {
			return -1
		}
	} else {
		if _, err := conn.Write([]byte{0x05, 0x01, 0x00}); err != nil {
			return -1
		}
	}

	methodReply := make([]byte, 2)
	if _, err := io.ReadFull(conn, methodReply); err != nil {
		return -1
	}
	if methodReply[0] != 0x05 {
		return -1
	}

	switch methodReply[1] {
	case 0x00:
	case 0x02:
		if socksPass == "" {
			return -1
		}
		user := "lanun"
		auth := make([]byte, 0, 3+len(user)+len(socksPass))
		auth = append(auth, 0x01, byte(len(user)))
		auth = append(auth, user...)
		auth = append(auth, byte(len(socksPass)))
		auth = append(auth, socksPass...)
		if _, err := conn.Write(auth); err != nil {
			return -1
		}
		authReply := make([]byte, 2)
		if _, err := io.ReadFull(conn, authReply); err != nil || authReply[1] != 0x00 {
			return -1
		}
	default:
		return -1
	}

	if len(host) == 0 || len(host) > 255 {
		return -1
	}
	req := make([]byte, 0, 7+len(host))
	req = append(req, 0x05, 0x01, 0x00, 0x03, byte(len(host)))
	req = append(req, host...)
	req = append(req, 0x01, 0xBB) // port 443
	if _, err := conn.Write(req); err != nil {
		return -1
	}

	respHead := make([]byte, 4)
	if _, err := io.ReadFull(conn, respHead); err != nil || respHead[1] != 0x00 {
		return -1
	}
	var addrLen int
	switch respHead[3] {
	case 0x01:
		addrLen = 4
	case 0x03:
		l := make([]byte, 1)
		if _, err := io.ReadFull(conn, l); err != nil {
			return -1
		}
		addrLen = int(l[0])
	case 0x04:
		addrLen = 16
	default:
		return -1
	}
	discard := make([]byte, addrLen+2)
	if _, err := io.ReadFull(conn, discard); err != nil {
		return -1
	}

	tlsConn := tls.Client(conn, &tls.Config{
		ServerName: host,
	})
	_ = tlsConn.SetDeadline(time.Now().Add(probeTLSTimeout))
	if err := tlsConn.Handshake(); err != nil {
		return -1
	}
	_ = tlsConn.Close()

	elapsed := int(time.Since(start).Milliseconds())
	if elapsed < 1 {
		elapsed = 1
	}
	return elapsed
}
