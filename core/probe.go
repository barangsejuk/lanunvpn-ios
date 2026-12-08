package main

import (
	"crypto/tls"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"regexp"
	"time"
)

var cfLocRe = regexp.MustCompile(`(?m)^loc=([A-Z]{2})\r?$`)

// DetectExitCountry queries Cloudflare trace through the local SOCKS5 proxy
// and returns the 2-letter ISO exit country code, or "" if unavailable.
func DetectExitCountry(socksPort int, socksPass string) string {
	conn, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", socksPort), 3*time.Second)
	if err != nil {
		return ""
	}
	defer func() { _ = conn.Close() }()
	_ = conn.SetDeadline(time.Now().Add(6 * time.Second))

	// 1. Greeting (username/password auth 0x02)
	if _, err := conn.Write([]byte{0x05, 0x01, 0x02}); err != nil {
		return ""
	}
	var methodResp [2]byte
	if _, err := io.ReadFull(conn, methodResp[:]); err != nil || methodResp[0] != 0x05 || methodResp[1] != 0x02 {
		return ""
	}

	// 2. Auth packet: 0x01 | ulen | "lanun" | plen | socksPass
	user := []byte("lanun")
	pass := []byte(socksPass)
	if len(pass) > 255 {
		return ""
	}
	authPkt := make([]byte, 3+len(user)+len(pass))
	authPkt[0] = 0x01
	authPkt[1] = byte(len(user))
	copy(authPkt[2:], user)
	authPkt[2+len(user)] = byte(len(pass))
	copy(authPkt[3+len(user):], pass)
	if _, err := conn.Write(authPkt); err != nil {
		return ""
	}
	var authResp [2]byte
	if _, err := io.ReadFull(conn, authResp[:]); err != nil || authResp[0] != 0x01 || authResp[1] != 0x00 {
		return ""
	}

	// 3. CONNECT www.cloudflare.com:443
	host := []byte("www.cloudflare.com")
	req := make([]byte, 4+1+len(host)+2)
	req[0] = 0x05
	req[1] = 0x01
	req[2] = 0x00
	req[3] = 0x03
	req[4] = byte(len(host))
	copy(req[5:], host)
	binary.BigEndian.PutUint16(req[5+len(host):], 443)
	if _, err := conn.Write(req); err != nil {
		return ""
	}

	var repHead [4]byte
	if _, err := io.ReadFull(conn, repHead[:]); err != nil || repHead[0] != 0x05 || repHead[1] != 0x00 {
		return ""
	}
	var discardLen int
	switch repHead[3] {
	case 0x01:
		discardLen = 4 + 2
	case 0x04:
		discardLen = 16 + 2
	case 0x03:
		var dl [1]byte
		if _, err := io.ReadFull(conn, dl[:]); err != nil {
			return ""
		}
		discardLen = int(dl[0]) + 2
	default:
		return ""
	}
	discard := make([]byte, discardLen)
	if _, err := io.ReadFull(conn, discard); err != nil {
		return ""
	}

	// 4. TLS + HTTP trace request
	tlsConn := tls.Client(conn, &tls.Config{ServerName: "www.cloudflare.com"})
	_ = tlsConn.SetDeadline(time.Now().Add(6 * time.Second))
	if _, err := tlsConn.Write([]byte("GET /cdn-cgi/trace HTTP/1.1\r\nHost: www.cloudflare.com\r\nConnection: close\r\n\r\n")); err != nil {
		return ""
	}

	body, err := io.ReadAll(io.LimitReader(tlsConn, 16*1024))
	if err != nil && len(body) == 0 {
		return ""
	}
	m := cfLocRe.FindSubmatch(body)
	if len(m) == 2 {
		return string(m[1])
	}
	return ""
}
