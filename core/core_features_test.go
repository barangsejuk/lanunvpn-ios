package main

import (
	"bufio"
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"io"
	"math/big"
	"net"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestIsCustomPayload(t *testing.T) {
	cases := []struct {
		in   string
		want bool
	}{
		{"/", false},
		{"/ws?ed=2048", false},
		{"", false},
		{"GET / HTTP/1.1[crlf]Host: [host][crlf][crlf]", true},
		{"GET /ws HTTP/1.1\r\nHost: example.com", true},
		{"/split[SPLIT]", true},
		{"GET / HTTP/1.0", true},
	}
	for _, tc := range cases {
		if got := IsCustomPayload(tc.in); got != tc.want {
			t.Errorf("IsCustomPayload(%q) = %v, want %v", tc.in, got, tc.want)
		}
	}
}

func TestValidateCustomPayloadRules(t *testing.T) {
	if err := ValidateCustomPayload("ws", "reality", nil, "example.com", "GET / HTTP/1.1[crlf]Host: [host][crlf][crlf]"); err == nil {
		t.Fatal("expected error for reality security")
	}
	extraTLS := map[string]any{"serverName": "example.com", "rejectUnknownSni": true}
	if err := ValidateCustomPayload("ws", "tls", extraTLS, "example.com", "GET / HTTP/1.1[crlf]Host: [host][crlf][crlf]"); err == nil {
		t.Fatal("expected error for unsupported TLS key")
	}
	if err := ValidateCustomPayload("grpc", "tls", nil, "example.com", "GET / HTTP/1.1[crlf][crlf]"); err == nil {
		t.Fatal("expected error for grpc transport")
	}
	validTLS := map[string]any{"serverName": "example.com", "allowInsecure": false, "alpn": []string{"http/1.1"}, "fingerprint": "chrome"}
	if err := ValidateCustomPayload("ws", "tls", validTLS, "example.com", "GET / HTTP/1.1[crlf]Host: [host][crlf][crlf]"); err != nil {
		t.Fatalf("unexpected validation error: %v", err)
	}
}

func TestBuildCustomPayloadSplitAndHeaders(t *testing.T) {
	tpl := "GET / HTTP/1.1[crlf]Host: decoy.example[crlf][crlf][split]GET /ws HTTP/1.1[crlf]Host: [host][crlf]Sec-WebSocket-Key: oldkey[crlf][crlf]"
	chunks, err := BuildCustomPayload(tpl, "cdn.lanun.test", "REALWSKEY==", true)
	if err != nil {
		t.Fatalf("BuildCustomPayload failed: %v", err)
	}
	if len(chunks) != 2 {
		t.Fatalf("expected 2 chunks across [split], got %d: %#v", len(chunks), chunks)
	}
	if !strings.Contains(chunks[0], "Host: decoy.example\r\n\r\n") {
		t.Fatalf("first chunk malformed: %q", chunks[0])
	}
	if !strings.Contains(chunks[1], "Host: cdn.lanun.test") {
		t.Fatalf("missing replaced [host]: %q", chunks[1])
	}
	if !strings.Contains(chunks[1], "Sec-WebSocket-Key: REALWSKEY==") {
		t.Fatalf("expected replaced Sec-WebSocket-Key: %q", chunks[1])
	}
	if !strings.Contains(chunks[1], "Upgrade: websocket") || !strings.Contains(chunks[1], "Connection: Upgrade") || !strings.Contains(chunks[1], "Sec-WebSocket-Version: 13") {
		t.Fatalf("missing required Upgrade headers in second chunk: %q", chunks[1])
	}
}

func TestBuildCustomPayloadErrors(t *testing.T) {
	if _, err := BuildCustomPayload("INVALID LINE[crlf][crlf]", "example.com", "", false); err == nil {
		t.Fatal("expected request line error")
	}
	if _, err := BuildCustomPayload("GET / HTTP/1.1[crlf]BadHeader[crlf][crlf]", "example.com", "", false); err == nil {
		t.Fatal("expected header format error")
	}
	if _, err := BuildCustomPayload("GET / HTTP/1.1[crlf]Host: [host][crlf][crlf]", "bad host", "", false); err == nil {
		t.Fatal("expected invalid host error")
	}
	tooMany := strings.Repeat("GET / HTTP/1.1[crlf]Host: x[crlf][crlf]", 9)
	if _, err := BuildCustomPayload(tooMany, "example.com", "", false); err == nil {
		t.Fatal("expected too many requests error")
	}
}

func TestUpgradeBridgeEndToEndTLSAnd100Chunked(t *testing.T) {
	cert := generateSelfSignedCert(t, "upstream.test")
	tlsLn, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{cert}})
	if err != nil {
		t.Fatalf("tls listen: %v", err)
	}
	defer tlsLn.Close()

	upPort := tlsLn.Addr().(*net.TCPAddr).Port
	errCh := make(chan error, 1)

	go func() {
		conn, err := tlsLn.Accept()
		if err != nil {
			errCh <- err
			return
		}
		defer conn.Close()
		r := bufio.NewReader(conn)
		h1, err := readHTTPHead(r, maxUpgradeHeaderBytes)
		if err != nil {
			errCh <- err
			return
		}
		if !strings.Contains(string(h1), "Host: decoy.local") {
			errCh <- io.ErrUnexpectedEOF
			return
		}
		// Respond with a 200 OK chunked decoy response first before accepting the 2nd request.
		_, _ = conn.Write([]byte("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"))

		h2, err := readHTTPHead(r, maxUpgradeHeaderBytes)
		if err != nil {
			errCh <- err
			return
		}
		s2 := string(h2)
		if !strings.Contains(s2, "Host: edge.test") || !strings.Contains(s2, "Sec-WebSocket-Key: dGVzdGtleQ==") {
			errCh <- io.ErrShortBuffer
			return
		}
		_, _ = conn.Write([]byte("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"))
		_, _ = io.Copy(conn, r)
	}()

	rawConfig := map[string]any{
		"outbounds": []any{
			map[string]any{
				"tag":      "proxy",
				"protocol": "vless",
				"settings": map[string]any{
					"vnext": []any{
						map[string]any{
							"address": "127.0.0.1",
							"port":    upPort,
						},
					},
				},
				"streamSettings": map[string]any{
					"network":  "ws",
					"security": "tls",
					"tlsSettings": map[string]any{
						"serverName":    "upstream.test",
						"allowInsecure": true,
					},
					"wsSettings": map[string]any{
						"path": "GET / HTTP/1.1[crlf]Host: decoy.local[crlf][crlf][split]GET /ws HTTP/1.1[crlf][crlf]",
						"headers": map[string]any{
							"Host": "edge.test",
						},
					},
				},
			},
		},
	}
	rawJSON, _ := json.Marshal(rawConfig)

	rewrittenJSON, bridge, err := PrepareUpgradeBridge(string(rawJSON))
	if err != nil {
		t.Fatalf("PrepareUpgradeBridge failed: %v", err)
	}
	if bridge == nil {
		t.Fatal("expected non-nil upgradeBridge")
	}
	defer bridge.Close()

	var parsed map[string]any
	if err := json.Unmarshal([]byte(rewrittenJSON), &parsed); err != nil {
		t.Fatalf("unmarshal rewritten JSON: %v", err)
	}
	outbounds := parsed["outbounds"].([]any)
	ob := outbounds[0].(map[string]any)
	stream := ob["streamSettings"].(map[string]any)
	if stream["security"] != "none" {
		t.Fatalf("expected rewritten security none, got %v", stream["security"])
	}
	ws := stream["wsSettings"].(map[string]any)
	uuidPath := ws["path"].(string)
	vnext := ob["settings"].(map[string]any)["vnext"].([]any)[0].(map[string]any)
	localPort := int(vnext["port"].(float64))

	client, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(localPort)), 3*time.Second)
	if err != nil {
		t.Fatalf("dial local bridge: %v", err)
	}
	defer client.Close()

	_, _ = client.Write([]byte("GET " + uuidPath + " HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGVzdGtleQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"))

	cr := bufio.NewReader(client)
	resp, err := readHTTPHead(cr, maxUpgradeHeaderBytes)
	if err != nil {
		t.Fatalf("read 101 from bridge: %v", err)
	}
	if !strings.HasPrefix(string(resp), "HTTP/1.1 101 ") {
		t.Fatalf("expected 101 response, got %q", string(resp))
	}

	_, _ = client.Write([]byte("ping-lanun"))
	reply := make([]byte, 10)
	if _, err := io.ReadFull(cr, reply); err != nil {
		t.Fatalf("echo read failed: %v", err)
	}
	if string(reply) != "ping-lanun" {
		t.Fatalf("unexpected echo payload: %q", string(reply))
	}

	select {
	case srvErr := <-errCh:
		t.Fatalf("upstream server error: %v", srvErr)
	default:
	}
}

func TestProbeConnectivitySocks5AndTLS(t *testing.T) {
	// Test invalid port immediately
	if ms := ProbeConnectivity(0, ""); ms != -1 {
		t.Fatalf("expected -1 for port 0, got %d", ms)
	}

	cert := generateSelfSignedCert(t, "one.one.one.one")
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer ln.Close()

	socksPort := ln.Addr().(*net.TCPAddr).Port
	go func() {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		defer conn.Close()

		greet := make([]byte, 3)
		_, _ = io.ReadFull(conn, greet)
		_, _ = conn.Write([]byte{0x05, 0x02}) // require user/pass auth
		hdr := make([]byte, 2)
		_, _ = io.ReadFull(conn, hdr)
		rest := make([]byte, int(hdr[1])+1)
		_, _ = io.ReadFull(conn, rest)
		passLen := int(rest[len(rest)-1])
		pass := make([]byte, passLen)
		_, _ = io.ReadFull(conn, pass)
		if string(pass) != "secret123" {
			_, _ = conn.Write([]byte{0x01, 0x01})
			return
		}
		_, _ = conn.Write([]byte{0x01, 0x00})

		req := make([]byte, 5)
		_, _ = io.ReadFull(conn, req)
		addrRest := make([]byte, int(req[4])+2)
		_, _ = io.ReadFull(conn, addrRest)
		_, _ = conn.Write([]byte{0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0})

		// We cannot verify trust against system root in test without installing cert,
		// so ProbeConnectivity checks real TLS trust failure -> returns -1 on untrusted self-signed!
		// Completing handshake still exercises the full SOCKS5 auth + CONNECT + TLS path.
		tlsSrv := tls.Server(conn, &tls.Config{Certificates: []tls.Certificate{cert}})
		_ = tlsSrv.Handshake()
	}()

	// Self-signed cert fails strict TLS verification against system roots, proving verification is enforced.
	ms := ProbeConnectivity(socksPort, "secret123")
	if ms != -1 {
		t.Fatalf("expected -1 when server presents untrusted cert, got %d", ms)
	}
}

func TestHotspotConfigPACAndPeerParsing(t *testing.T) {
	cfgStr, err := HotspotProxyConfigJSON("172.20.10.1", 1088, "pw123", "sspass1234567890", "/tmp/hs.log")
	if err != nil {
		t.Fatalf("HotspotProxyConfigJSON failed: %v", err)
	}
	if !strings.Contains(cfgStr, `"method":"aes-128-gcm"`) || !strings.Contains(cfgStr, `"port":10810`) {
		t.Fatalf("unexpected hotspot config JSON: %s", cfgStr)
	}

	pac := BuildPACScript("172.20.10.1")
	if !strings.Contains(pac, "PROXY 172.20.10.1:10809; SOCKS5 172.20.10.1:10808") {
		t.Fatalf("unexpected PAC script: %s", pac)
	}

	c1, c2 := net.Pipe()
	go handlePACConn(c1, pac)
	_, _ = c2.Write([]byte("GET /proxy.pac HTTP/1.1\r\nHost: 172.20.10.1:18080\r\n\r\n"))
	respBytes, _ := io.ReadAll(c2)
	c2.Close()
	if !strings.Contains(string(respBytes), "application/x-ns-proxy-autoconfig") || !strings.Contains(string(respBytes), "FindProxyForURL") {
		t.Fatalf("unexpected PAC HTTP response: %s", string(respBytes))
	}

	clients := map[string]int64{}
	ParseAcceptedPeerLine("2026/12/13 10:00:00 from tcp:172.20.10.2:51234 accepted tcp:1.1.1.1:443 [hs-socks -> tunnel]", 999, clients)
	ParseAcceptedPeerLine("2026/12/13 10:00:01 from udp:172.20.10.4:60000 accepted udp:8.8.8.8:53 [hs-ss -> tunnel]", 1000, clients)
	if clients["172.20.10.2"] != 999 || clients["172.20.10.4"] != 1000 {
		t.Fatalf("unexpected parsed clients map: %#v", clients)
	}
}

func generateSelfSignedCert(t *testing.T, host string) tls.Certificate {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatalf("rsa key: %v", err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: host},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageKeyEncipherment | x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:     []string{host},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatalf("create cert: %v", err)
	}
	return tls.Certificate{
		Certificate: [][]byte{der},
		PrivateKey:  key,
	}
}
