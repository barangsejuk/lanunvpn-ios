package main

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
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

func TestUpgradeBridgeContentLengthZeroAnd101Normalization(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer ln.Close()

	upPort := ln.Addr().(*net.TCPAddr).Port
	errCh := make(chan error, 1)

	go func() {
		conn, err := ln.Accept()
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
		if !strings.HasPrefix(string(h1), "POST /cdn-cgi/trace HTTP/1.1\r\n") || !strings.Contains(string(h1), "Host: mcmc-my.metricelltestcloud.com") {
			errCh <- io.ErrUnexpectedEOF
			return
		}
		// Intermediate empty-body response (Content-Length: 0) must still advance to the 2nd response.
		_, _ = conn.Write([]byte("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"))

		h2, err := readHTTPHead(r, maxUpgradeHeaderBytes)
		if err != nil {
			errCh <- err
			return
		}
		s2 := string(h2)
		if !strings.HasPrefix(s2, "CF-RAY /xvless-hup HTTP/1.1\r\n") || !strings.Contains(s2, "Host: media.lanun.online") {
			errCh <- io.ErrShortBuffer
			return
		}
		// Non-canonical 101 status & multi-value Connection header must be normalized for Xray httpupgrade.
		_, _ = conn.Write([]byte("HTTP/1.1 101 \r\nConnection: keep-alive, Upgrade\r\nUpgrade: WebSocket\r\n\r\n"))
		_, _ = io.Copy(conn, r)
	}()

	payloadTemplate := "POST /cdn-cgi/trace HTTP/1.1[crlf]Host: mcmc-my.metricelltestcloud.com[crlf][crlf][split]CF-RAY /xvless-hup HTTP/1.1[crlf]Host: [host][crlf]Upgrade: websocket[crlf][crlf]"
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
					"network":  "httpupgrade",
					"security": "none",
					"httpupgradeSettings": map[string]any{
						"path": payloadTemplate,
						"host": "media.lanun.online",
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
	defer bridge.Close()

	var parsed map[string]any
	_ = json.Unmarshal([]byte(rewrittenJSON), &parsed)
	ob := parsed["outbounds"].([]any)[0].(map[string]any)
	hu := ob["streamSettings"].(map[string]any)["httpupgradeSettings"].(map[string]any)
	uuidPath := hu["path"].(string)
	vnext := ob["settings"].(map[string]any)["vnext"].([]any)[0].(map[string]any)
	localPort := int(vnext["port"].(float64))

	client, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(localPort)), 3*time.Second)
	if err != nil {
		t.Fatalf("dial local bridge: %v", err)
	}
	defer client.Close()

	_, _ = client.Write([]byte("GET " + uuidPath + " HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"))

	cr := bufio.NewReader(client)
	resp, err := readHTTPHead(cr, maxUpgradeHeaderBytes)
	if err != nil {
		t.Fatalf("read normalized 101 from bridge: %v", err)
	}
	respStr := string(resp)
	if !strings.HasPrefix(respStr, "HTTP/1.1 101 Switching Protocols\r\n") ||
		!strings.Contains(respStr, "Upgrade: websocket\r\n") ||
		!strings.Contains(respStr, "Connection: Upgrade\r\n") {
		t.Fatalf("101 response was not canonicalized: %q", respStr)
	}

	_, _ = client.Write([]byte("eastel-ok"))
	echo := make([]byte, 9)
	if _, err := io.ReadFull(cr, echo); err != nil {
		t.Fatalf("echo read failed: %v", err)
	}
	if string(echo) != "eastel-ok" {
		t.Fatalf("unexpected echo payload: %q", string(echo))
	}

	select {
	case srvErr := <-errCh:
		t.Fatalf("upstream server error: %v", srvErr)
	default:
	}
}

func TestHotspotPeerAllowlistAndMultiProtocolProxy(t *testing.T) {
	if _, ok := isAllowedHotspotPeer(&net.TCPAddr{IP: net.ParseIP("8.8.8.8"), Port: 1234}); ok {
		t.Fatal("public IP must be rejected by hotspot peer filter")
	}
	for _, allowed := range []string{"172.20.10.2", "192.168.1.50", "10.0.0.9", "169.254.1.2", "127.0.0.1"} {
		if _, ok := isAllowedHotspotPeer(&net.TCPAddr{IP: net.ParseIP(allowed), Port: 1234}); !ok {
			t.Fatalf("expected %s to be allowed", allowed)
		}
	}

	// Mock origin TCP + UDP echo + HTTP server
	echoTCPLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("echo tcp listen: %v", err)
	}
	defer echoTCPLn.Close()
	go func() {
		for {
			c, err := echoTCPLn.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				buf := make([]byte, 4096)
				for {
					n, err := conn.Read(buf)
					if n > 0 {
						if err := writeAll(conn, buf[:n]); err != nil {
							return
						}
					}
					if err != nil {
						return
					}
				}
			}(c)
		}
	}()
	echoTCPPort := echoTCPLn.Addr().(*net.TCPAddr).Port

	httpSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "lanun-http-ok:"+r.URL.Path)
	}))
	defer httpSrv.Close()
	httpOriginAddr := strings.TrimPrefix(httpSrv.URL, "http://")

	echoUDPLn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("echo udp listen: %v", err)
	}
	defer echoUDPLn.Close()
	go func() {
		buf := make([]byte, 4096)
		for {
			n, from, err := echoUDPLn.ReadFromUDP(buf)
			if err != nil {
				return
			}
			_, _ = echoUDPLn.WriteToUDP(buf[:n], from)
		}
	}()
	echoUDPPort := echoUDPLn.LocalAddr().(*net.UDPAddr).Port

	// Mock authenticated upstream SOCKS5 proxy ("lanun" / "upsecret")
	upSocksLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("upstream socks listen: %v", err)
	}
	defer upSocksLn.Close()
	go serveMockAuthSocks5(t, upSocksLn, "lanun", "upsecret")
	upSocksPort := upSocksLn.Addr().(*net.TCPAddr).Port

	srv, err := startHotspotProxyOnPorts("127.0.0.1", upSocksPort, "upsecret", hotspotPorts{})
	if err != nil {
		t.Fatalf("startHotspotProxyOnPorts failed: %v", err)
	}
	defer StopHotspotProxy()

	// 1) SOCKS5 TCP CONNECT through hotspot -> upstream -> TCP echo
	sConn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(srv.ports.socks)), 2*time.Second)
	if err != nil {
		t.Fatalf("dial hs socks: %v", err)
	}
	if err := socks5ClientHandshake(sConn, "", 0x01, "127.0.0.1", echoTCPPort, nil); err != nil {
		sConn.Close()
		t.Fatalf("hs socks CONNECT failed: %v", err)
	}
	_, _ = sConn.Write([]byte("socks-tcp-ok"))
	sBuf := make([]byte, 12)
	if _, err := io.ReadFull(sConn, sBuf); err != nil || string(sBuf) != "socks-tcp-ok" {
		sConn.Close()
		t.Fatalf("hs socks echo failed: %q %v", string(sBuf), err)
	}
	sConn.Close()

	// 2) SOCKS5 UDP ASSOCIATE through hotspot -> upstream -> UDP echo
	uCtrl, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(srv.ports.socks)), 2*time.Second)
	if err != nil {
		t.Fatalf("dial hs socks udp ctrl: %v", err)
	}
	var udpRelayPort int
	if err := socks5ClientHandshake(uCtrl, "", 0x03, "0.0.0.0", 0, func(_ net.IP, port int) { udpRelayPort = port }); err != nil {
		uCtrl.Close()
		t.Fatalf("hs socks UDP ASSOCIATE failed: %v", err)
	}
	uSock, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: udpRelayPort})
	if err != nil {
		uCtrl.Close()
		t.Fatalf("dial hs udp relay: %v", err)
	}
	aw, _ := encodeSocksAddr("127.0.0.1", echoUDPPort)
	uReq := append(append([]byte{0, 0, 0}, aw...), []byte("socks-udp-ok")...)
	_, _ = uSock.Write(uReq)
	_ = uSock.SetReadDeadline(time.Now().Add(2 * time.Second))
	uResp := make([]byte, 2048)
	n, err := uSock.Read(uResp)
	uSock.Close()
	uCtrl.Close()
	if err != nil || !bytes.Contains(uResp[:n], []byte("socks-udp-ok")) {
		t.Fatalf("hs socks udp echo failed: n=%d err=%v", n, err)
	}

	// 3) HTTP CONNECT tunnel through hotspot -> upstream -> TCP echo
	hConn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(srv.ports.http)), 2*time.Second)
	if err != nil {
		t.Fatalf("dial hs http: %v", err)
	}
	target := net.JoinHostPort("127.0.0.1", strconv.Itoa(echoTCPPort))
	_, _ = hConn.Write([]byte("CONNECT " + target + " HTTP/1.1\r\nHost: " + target + "\r\n\r\n"))
	hBr := bufio.NewReader(hConn)
	hRespHead, err := readHTTPHead(hBr, 4096)
	if err != nil || !strings.Contains(string(hRespHead), "200 Connection Established") {
		hConn.Close()
		t.Fatalf("hs http CONNECT failed: %q %v", string(hRespHead), err)
	}
	_, _ = hConn.Write([]byte("http-connect-ok"))
	hcBuf := make([]byte, 15)
	if _, err := io.ReadFull(hBr, hcBuf); err != nil || string(hcBuf) != "http-connect-ok" {
		hConn.Close()
		t.Fatalf("hs http CONNECT echo failed: %q %v", string(hcBuf), err)
	}
	hConn.Close()

	// 4) Plain HTTP proxy request through hotspot -> upstream -> httptest
	pConn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(srv.ports.http)), 2*time.Second)
	if err != nil {
		t.Fatalf("dial hs plain http: %v", err)
	}
	_, _ = pConn.Write([]byte("GET http://" + httpOriginAddr + "/check HTTP/1.1\r\nHost: " + httpOriginAddr + "\r\nProxy-Connection: keep-alive\r\n\r\n"))
	pBody, err := io.ReadAll(pConn)
	pConn.Close()
	if err != nil || !strings.Contains(string(pBody), "lanun-http-ok:/check") {
		t.Fatalf("hs plain HTTP proxy failed: %q %v", string(pBody), err)
	}

	// 5) Shadowsocks AEAD aes-128-gcm TCP through hotspot -> upstream -> TCP echo
	ssConn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(srv.ports.ss)), 2*time.Second)
	if err != nil {
		t.Fatalf("dial hs ss tcp: %v", err)
	}
	masterKey := evpBytesToKey([]byte(srv.password), ssKeySize)
	ssW := &ssStreamWriter{w: ssConn, masterKey: masterKey}
	dstWire, _ := encodeSocksAddr("127.0.0.1", echoTCPPort)
	if _, err := ssW.Write(append(dstWire, []byte("ss-tcp-ok")...)); err != nil {
		ssConn.Close()
		t.Fatalf("ss tcp write failed: %v", err)
	}
	var srvSalt [ssSaltSize]byte
	if _, err := io.ReadFull(ssConn, srvSalt[:]); err != nil {
		ssConn.Close()
		t.Fatalf("ss tcp salt read failed: %v", err)
	}
	ssAEAD, _ := newSSAEAD(masterKey, srvSalt[:])
	ssR := &ssStreamReader{r: ssConn, aead: ssAEAD}
	ssEcho := make([]byte, 9)
	if _, err := io.ReadFull(ssR, ssEcho); err != nil || string(ssEcho) != "ss-tcp-ok" {
		ssConn.Close()
		t.Fatalf("ss tcp echo failed: %q %v", string(ssEcho), err)
	}
	ssConn.Close()

	// 6) Shadowsocks AEAD aes-128-gcm UDP through hotspot -> upstream -> UDP echo
	ssUDPClient, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: srv.ssUDPPort})
	if err != nil {
		t.Fatalf("dial hs ss udp: %v", err)
	}
	udpDstWire, _ := encodeSocksAddr("127.0.0.1", echoUDPPort)
	plainUDP := append(udpDstWire, []byte("ss-udp-ok")...)
	pktOut := make([]byte, ssSaltSize+len(plainUDP)+ssTagSize)
	_, _ = io.ReadFull(rand.Reader, pktOut[:ssSaltSize])
	uAEAD, _ := newSSAEAD(masterKey, pktOut[:ssSaltSize])
	var zeroNonce [ssNonceSize]byte
	uAEAD.Seal(pktOut[ssSaltSize:ssSaltSize], zeroNonce[:], plainUDP, nil)
	_, _ = ssUDPClient.Write(pktOut)
	_ = ssUDPClient.SetReadDeadline(time.Now().Add(2 * time.Second))
	pktIn := make([]byte, 2048)
	rn, err := ssUDPClient.Read(pktIn)
	ssUDPClient.Close()
	if err != nil || rn <= ssSaltSize+ssTagSize {
		t.Fatalf("ss udp read failed: rn=%d err=%v", rn, err)
	}
	decAEAD, _ := newSSAEAD(masterKey, pktIn[:ssSaltSize])
	decPlain, err := decAEAD.Open(nil, zeroNonce[:], pktIn[ssSaltSize:rn], nil)
	if err != nil {
		t.Fatalf("ss udp decrypt failed: %v", err)
	}
	_, _, gotUDPPayload, err := parseSocksAddrPacket(decPlain)
	if err != nil || string(gotUDPPayload) != "ss-udp-ok" {
		t.Fatalf("ss udp payload mismatch: %q %v", string(gotUDPPayload), err)
	}

	// 7) Status JSON reports active + clients + stops cleanly
	status := GetHotspotStatusJSON()
	if !strings.Contains(status, `"active":true`) || !strings.Contains(status, `"127.0.0.1"`) {
		t.Fatalf("unexpected hotspot status JSON: %s", status)
	}
	StopHotspotProxy()
	stopped := GetHotspotStatusJSON()
	if !strings.Contains(stopped, `"active":false`) {
		t.Fatalf("expected inactive hotspot after stop, got: %s", stopped)
	}
}

func TestHotspotAppRelayStatusJSON(t *testing.T) {
	srv := &hotspotServer{
		bindIP:    "172.20.10.1",
		listenIP:  "127.0.0.1",
		mode:      "app_relay",
		directErr: "permission denied",
		password:  "abcd1234abcd1234",
		ports: hotspotPorts{
			socks: 51001,
			http:  51002,
			ss:    51003,
			pac:   51004,
		},
		ssUDPPort: 51005,
		clients:   map[string]int64{"172.20.10.2": time.Now().UnixMilli()},
	}
	raw := srv.statusJSON()
	var parsed map[string]any
	if err := json.Unmarshal([]byte(raw), &parsed); err != nil {
		t.Fatalf("statusJSON unmarshal: %v", err)
	}
	if parsed["mode"] != "app_relay" || parsed["bindIP"] != "172.20.10.1" {
		t.Fatalf("unexpected relay metadata: %#v", parsed)
	}
	lp, ok := parsed["loopbackPorts"].(map[string]any)
	if !ok || int(lp["socks"].(float64)) != 51001 || int(lp["ssUDP"].(float64)) != 51005 {
		t.Fatalf("missing loopbackPorts in relay JSON: %#v", parsed)
	}
}

func serveMockAuthSocks5(t *testing.T, ln net.Listener, expectedUser, expectedPass string) {
	t.Helper()
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		go func(conn net.Conn) {
			defer conn.Close()
			br := bufio.NewReader(conn)
			var g [2]byte
			if _, err := io.ReadFull(br, g[:]); err != nil {
				return
			}
			m := make([]byte, int(g[1]))
			if _, err := io.ReadFull(br, m); err != nil {
				return
			}
			_, _ = conn.Write([]byte{0x05, 0x02})
			var ah [2]byte
			if _, err := io.ReadFull(br, ah[:]); err != nil {
				return
			}
			ub := make([]byte, int(ah[1]))
			if _, err := io.ReadFull(br, ub); err != nil {
				return
			}
			var pl [1]byte
			if _, err := io.ReadFull(br, pl[:]); err != nil {
				return
			}
			pb := make([]byte, int(pl[0]))
			if _, err := io.ReadFull(br, pb); err != nil {
				return
			}
			if string(ub) != expectedUser || string(pb) != expectedPass {
				_, _ = conn.Write([]byte{0x01, 0x01})
				return
			}
			_, _ = conn.Write([]byte{0x01, 0x00})

			var req [4]byte
			if _, err := io.ReadFull(br, req[:]); err != nil {
				return
			}
			dstHost, dstPort, err := readSocksAddrAfterATYP(br, req[3])
			if err != nil {
				return
			}
			switch req[1] {
			case 0x01:
				up, err := net.DialTimeout("tcp", net.JoinHostPort(dstHost, strconv.Itoa(dstPort)), 2*time.Second)
				if err != nil {
					_, _ = conn.Write([]byte{0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
					return
				}
				defer up.Close()
				_, _ = conn.Write([]byte{0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
				_ = flushBuffered(br, up)
				relayBiDir(conn, up)
			case 0x03:
				udpLn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
				if err != nil {
					return
				}
				defer udpLn.Close()
				p := udpLn.LocalAddr().(*net.UDPAddr).Port
				_, _ = conn.Write([]byte{0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, byte(p >> 8), byte(p)})
				go func() {
					buf := make([]byte, 64*1024)
					for {
						n, from, err := udpLn.ReadFromUDP(buf)
						if err != nil {
							return
						}
						if n <= 4 {
							continue
						}
						h, pt, pay, err := parseSocksAddrPacket(buf[3:n])
						if err != nil {
							continue
						}
						dst, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.ParseIP(h), Port: pt})
						if err != nil {
							continue
						}
						_, _ = dst.Write(pay)
						_ = dst.SetReadDeadline(time.Now().Add(2 * time.Second))
						rb := make([]byte, 4096)
						rn, err := dst.Read(rb)
						dst.Close()
						if err != nil {
							continue
						}
						aw, _ := encodeSocksAddr(h, pt)
						out := append(append([]byte{0, 0, 0}, aw...), rb[:rn]...)
						_, _ = udpLn.WriteToUDP(out, from)
					}
				}()
				var tmp [64]byte
				for {
					if _, err := conn.Read(tmp[:]); err != nil {
						return
					}
				}
			}
		}(c)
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

func TestCustomHTTPUpgradePostSplit(t *testing.T) {
	rawPath := "POST /cdn-cgi/trace HTTP/1.1[crlf]Host: mcmc-my.metricelltestcloud.com[crlf][crlf][split]CF-RAY /xvless-hup HTTP/1.1[crlf]Host: [host][crlf]Upgrade: websocket[crlf][crlf]"
	if err := ValidateCustomPayload("httpupgrade", "none", nil, "media.lanun.online", rawPath); err != nil {
		t.Fatalf("ValidateCustomPayload failed: %v", err)
	}
	chunks, err := BuildCustomPayload(rawPath, "media.lanun.online", "", false)
	if err != nil {
		t.Fatalf("BuildCustomPayload failed: %v", err)
	}
	if len(chunks) != 2 {
		t.Fatalf("expected 2 split chunks, got %d: %#v", len(chunks), chunks)
	}
	if !strings.HasPrefix(chunks[0], "POST /cdn-cgi/trace HTTP/1.1\r\nHost: mcmc-my.metricelltestcloud.com\r\n\r\n") {
		t.Fatalf("unexpected chunk 0: %q", chunks[0])
	}
	if !strings.Contains(chunks[1], "CF-RAY /xvless-hup HTTP/1.1\r\n") ||
		!strings.Contains(chunks[1], "Host: media.lanun.online\r\n") ||
		!strings.Contains(chunks[1], "Upgrade: websocket\r\n") ||
		!strings.Contains(chunks[1], "Connection: Upgrade\r\n") {
		t.Fatalf("unexpected chunk 1: %q", chunks[1])
	}

	upstreamLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen upstream: %v", err)
	}
	defer upstreamLn.Close()

	upPort := upstreamLn.Addr().(*net.TCPAddr).Port
	errCh := make(chan error, 1)
	go func() {
		conn, err := upstreamLn.Accept()
		if err != nil {
			errCh <- err
			return
		}
		defer conn.Close()
		br := bufio.NewReader(conn)
		req1, err := readHTTPHead(br, maxUpgradeHeaderBytes)
		if err != nil {
			errCh <- err
			return
		}
		if !strings.Contains(string(req1), "POST /cdn-cgi/trace HTTP/1.1") {
			errCh <- io.ErrUnexpectedEOF
			return
		}
		req2, err := readHTTPHead(br, maxUpgradeHeaderBytes)
		if err != nil {
			errCh <- err
			return
		}
		if !strings.Contains(string(req2), "CF-RAY /xvless-hup HTTP/1.1") {
			errCh <- io.ErrUnexpectedEOF
			return
		}
		body := "fl=1\n"
		resp1 := "HTTP/1.1 200 OK\r\nContent-Length: " + strconv.Itoa(len(body)) + "\r\n\r\n" + body
		resp2 := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"
		if err := writeAll(conn, []byte(resp1+resp2)); err != nil {
			errCh <- err
			return
		}
		var echo [4]byte
		if _, err := io.ReadFull(br, echo[:]); err != nil {
			errCh <- err
			return
		}
		_, err = conn.Write(echo[:])
		errCh <- err
	}()

	cfgObj := map[string]any{
		"inbounds": []any{map[string]any{
			"tag":      "lanun-in",
			"listen":   "127.0.0.1",
			"port":     10808,
			"protocol": "socks",
		}},
		"outbounds": []any{map[string]any{
			"tag":      "proxy",
			"protocol": "vless",
			"settings": map[string]any{
				"vnext": []any{map[string]any{
					"address": "127.0.0.1",
					"port":    upPort,
					"users":   []any{map[string]any{"id": "f6609fa7-b080-4a51-a931-aeef64c38e5b", "encryption": "none"}},
				}},
			},
			"streamSettings": map[string]any{
				"network":  "httpupgrade",
				"security": "none",
				"httpupgradeSettings": map[string]any{
					"path": rawPath,
					"host": "media.lanun.online",
				},
			},
		}},
	}
	rawCfg, _ := json.Marshal(cfgObj)
	effectiveCfg, bridge, err := PrepareUpgradeBridge(string(rawCfg))
	if err != nil || bridge == nil {
		t.Fatalf("PrepareUpgradeBridge failed: err=%v bridge=%v", err, bridge)
	}
	defer bridge.Close()

	var parsed map[string]any
	if err := json.Unmarshal([]byte(effectiveCfg), &parsed); err != nil {
		t.Fatalf("unmarshal effectiveCfg: %v", err)
	}
	ob := parsed["outbounds"].([]any)[0].(map[string]any)
	hu := ob["streamSettings"].(map[string]any)["httpupgradeSettings"].(map[string]any)
	uuidPath := hu["path"].(string)

	c, err := net.DialTimeout("tcp", bridge.listener.Addr().String(), 2*time.Second)
	if err != nil {
		t.Fatalf("dial bridge: %v", err)
	}
	defer c.Close()
	_, _ = c.Write([]byte("GET " + uuidPath + " HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"))
	cr := bufio.NewReader(c)
	head101, err := readHTTPHead(cr, maxUpgradeHeaderBytes)
	if err != nil {
		t.Fatalf("read normalized 101: %v", err)
	}
	if !strings.HasPrefix(string(head101), "HTTP/1.1 101 Switching Protocols") {
		t.Fatalf("unexpected 101 head: %q", string(head101))
	}
	_, _ = c.Write([]byte("PING"))
	var pong [4]byte
	if _, err := io.ReadFull(cr, pong[:]); err != nil || string(pong[:]) != "PING" {
		t.Fatalf("relay echo failed: %q err=%v", string(pong[:]), err)
	}
	if err := <-errCh; err != nil {
		t.Fatalf("upstream failed: %v", err)
	}
}

