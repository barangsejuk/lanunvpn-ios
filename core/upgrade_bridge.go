package main

import (
	"bufio"
	"crypto/rand"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/textproto"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	maxPayloadLen          = 32768
	maxPayloadRequests     = 8
	maxUpgradeHeaderBytes  = 64 * 1024
	maxUpgradeBodyDrain    = 1024 * 1024
	maxUpgradeResponses    = 16
	bridgeConcurrencyLimit = 128
	bridgeDialTimeout      = 10 * time.Second
	bridgeHandshakeTimeout = 10 * time.Second
)

var (
	reCustomToken = regexp.MustCompile(`(?i)\[(crlf|split|host)\]|[\r\n]`)
	reRequestLine = regexp.MustCompile("^[A-Za-z0-9!#$%&'*+.^_`|~-]+ [^\\s]+ HTTP/1\\.[01]$")
	reHeaderLine  = regexp.MustCompile("^[A-Za-z0-9!#$%&'*+.^_`|~-]+:.*$")
	reHostInvalid = regexp.MustCompile(`[\s\[\]]`)
	reCRLFToken   = regexp.MustCompile(`(?i)\[crlf\]`)
	reHostToken   = regexp.MustCompile(`(?i)\[host\]`)
	reSplitToken  = regexp.MustCompile(`(?i)\[split\]`)
	reWSKeyHeader = regexp.MustCompile("(?im)^sec-websocket-key:[^\\r\\n\\x00]*")
)

var allowedCustomTLSKeys = map[string]struct{}{
	"serverName":    {},
	"alpn":          {},
	"fingerprint":   {},
	"allowInsecure": {},
}

func IsCustomPayload(path string) bool {
	if path == "" {
		return false
	}
	if reCustomToken.MatchString(path) {
		return true
	}
	return reRequestLine.MatchString(strings.TrimSpace(path))
}

func ValidateCustomPayload(transport, security string, tlsSettings map[string]any, host, path string) error {
	if !IsCustomPayload(path) {
		return nil
	}
	netType := strings.ToLower(strings.TrimSpace(transport))
	if netType != "ws" && netType != "httpupgrade" {
		return errors.New("Custom payloads require WebSocket or HTTPUpgrade transport.")
	}
	sec := strings.ToLower(strings.TrimSpace(security))
	if sec != "" && sec != "none" && sec != "tls" {
		return errors.New("Custom payloads require standard TLS or no TLS.")
	}
	for k := range tlsSettings {
		if _, ok := allowedCustomTLSKeys[k]; !ok {
			return errors.New("Additional TLS settings are unsupported for custom payloads.")
		}
	}
	testHost := strings.TrimSpace(host)
	if testHost == "" {
		testHost = "example.test"
	}
	_, err := BuildCustomPayload(path, testHost, "dGhlIHNhbXBsZSBub25jZQ==", netType == "ws")
	return err
}

func BuildCustomPayload(template, host, wsKey string, isWS bool) ([]string, error) {
	if len(template) == 0 {
		return nil, errors.New("Check the payload.")
	}
	if len(template) > maxPayloadLen || strings.ContainsRune(template, 0) || reHostInvalid.MatchString(host) {
		return nil, errors.New("Check the host and payload length.")
	}

	normalized := strings.ReplaceAll(template, "\r\n", "\n")
	normalized = strings.ReplaceAll(normalized, "\r", "\n")
	normalized = strings.ReplaceAll(normalized, "\n", "\r\n")
	normalized = reCRLFToken.ReplaceAllString(normalized, "\r\n")
	normalized = reHostToken.ReplaceAllLiteralString(normalized, host)
	normalized = reSplitToken.ReplaceAllString(normalized, "\x00")

	plain := strings.ReplaceAll(normalized, "\x00", "")
	rawSections := strings.Split(plain, "\r\n\r\n")
	if len(rawSections) > 1 && rawSections[len(rawSections)-1] == "" {
		rawSections = rawSections[:len(rawSections)-1]
	}
	if len(rawSections) == 0 {
		return nil, errors.New("Check the payload.")
	}
	if len(rawSections) > maxPayloadRequests {
		return nil, errors.New("Too many requests in the payload.")
	}

	var lastHeaders map[string]bool
	for _, sec := range rawSections {
		if sec == "" {
			return nil, errors.New("Check the HTTP header format.")
		}
		lines := strings.Split(sec, "\r\n")
		if !reRequestLine.MatchString(lines[0]) {
			return nil, errors.New("Check the HTTP method and path in the payload.")
		}
		hdrs := make(map[string]bool, len(lines))
		for _, line := range lines[1:] {
			if !reHeaderLine.MatchString(line) {
				return nil, errors.New("Check the HTTP header format.")
			}
			name, _, _ := strings.Cut(line, ":")
			hdrs[strings.ToLower(strings.TrimSpace(name))] = true
		}
		lastHeaders = hdrs
	}

	built := normalized
	if isWS && wsKey != "" && lastHeaders["sec-websocket-key"] {
		built = reWSKeyHeader.ReplaceAllLiteralString(built, "Sec-WebSocket-Key: "+wsKey)
	}

	var extra []string
	if !lastHeaders["host"] && host != "" {
		extra = append(extra, "Host: "+host)
	}
	if !lastHeaders["upgrade"] {
		extra = append(extra, "Upgrade: websocket")
	}
	if !lastHeaders["connection"] {
		extra = append(extra, "Connection: Upgrade")
	}
	if isWS {
		if wsKey != "" && !lastHeaders["sec-websocket-key"] {
			extra = append(extra, "Sec-WebSocket-Key: "+wsKey)
		}
		if !lastHeaders["sec-websocket-version"] {
			extra = append(extra, "Sec-WebSocket-Version: 13")
		}
	}

	extraBlock := strings.Join(extra, "\r\n")
	if extraBlock != "" {
		if strings.HasSuffix(built, "\r\n\r\n") {
			built = built[:len(built)-4] + "\r\n" + extraBlock + "\r\n\r\n"
		} else if strings.HasSuffix(built, "\r\n") {
			built += extraBlock + "\r\n\r\n"
		} else {
			built += "\r\n" + extraBlock + "\r\n\r\n"
		}
	} else if !strings.HasSuffix(built, "\r\n\r\n") {
		if strings.HasSuffix(built, "\r\n") {
			built += "\r\n"
		} else {
			built += "\r\n\r\n"
		}
	}

	if len(strings.ReplaceAll(built, "\x00", "")) > maxPayloadLen {
		return nil, errors.New("Check the host and payload length.")
	}

	rawChunks := strings.Split(built, "\x00")
	chunks := make([]string, 0, len(rawChunks))
	for _, c := range rawChunks {
		if c != "" {
			chunks = append(chunks, c)
		}
	}
	if len(chunks) == 0 {
		return nil, errors.New("Check the payload.")
	}
	return chunks, nil
}

type upgradeRoute struct {
	uuidPath      string
	template      string
	host          string
	transport     string
	targetAddr    string
	targetPort    int
	useTLS        bool
	sni           string
	allowInsecure bool
}

type upgradeBridge struct {
	mu       sync.Mutex
	listener net.Listener
	routes   map[string]upgradeRoute
	sem      chan struct{}
	closed   bool
	conns    map[net.Conn]struct{}
}

func PrepareUpgradeBridge(configJSON string) (string, *upgradeBridge, error) {
	var root map[string]any
	if err := json.Unmarshal([]byte(configJSON), &root); err != nil {
		return configJSON, nil, nil
	}
	outbounds, _ := root["outbounds"].([]any)
	if len(outbounds) == 0 {
		return configJSON, nil, nil
	}

	var bridge *upgradeBridge
	var routes map[string]upgradeRoute

	for _, item := range outbounds {
		outbound, ok := item.(map[string]any)
		if !ok {
			continue
		}
		if !strings.EqualFold(asString(outbound["protocol"]), "vless") {
			continue
		}
		stream, ok := outbound["streamSettings"].(map[string]any)
		if !ok {
			continue
		}
		network := strings.ToLower(strings.TrimSpace(asString(stream["network"])))
		if network != "ws" && network != "httpupgrade" {
			continue
		}

		var rawPath, host string
		if network == "ws" {
			ws, _ := stream["wsSettings"].(map[string]any)
			rawPath = asString(ws["path"])
			host = headerHost(asMap(ws["headers"]))
			if host == "" {
				host = asString(ws["host"])
			}
		} else {
			hu, _ := stream["httpupgradeSettings"].(map[string]any)
			rawPath = asString(hu["path"])
			host = asString(hu["host"])
			if host == "" {
				host = headerHost(asMap(hu["headers"]))
			}
		}

		if !IsCustomPayload(rawPath) {
			continue
		}

		security := strings.ToLower(strings.TrimSpace(asString(stream["security"])))
		tlsSettings := asMap(stream["tlsSettings"])

		settings := asMap(outbound["settings"])
		vnext, _ := settings["vnext"].([]any)
		if len(vnext) == 0 {
			return "", nil, errors.New("Invalid VLESS outbound server configuration.")
		}
		server, _ := vnext[0].(map[string]any)
		targetAddr := strings.TrimSpace(asString(server["address"]))
		targetPort := asInt(server["port"])
		if targetAddr == "" || targetPort <= 0 || targetPort > 65535 {
			return "", nil, errors.New("Invalid VLESS outbound server address or port.")
		}

		sni := strings.TrimSpace(asString(tlsSettings["serverName"]))
		if host == "" {
			if sni != "" {
				host = sni
			} else {
				host = targetAddr
			}
		}
		if sni == "" {
			sni = host
		}
		allowInsecure, _ := tlsSettings["allowInsecure"].(bool)

		if err := ValidateCustomPayload(network, security, tlsSettings, host, rawPath); err != nil {
			return "", nil, err
		}

		if bridge == nil {
			ln, err := net.Listen("tcp", "127.0.0.1:0")
			if err != nil {
				return "", nil, fmt.Errorf("custom payload bridge listen failed: %w", err)
			}
			routes = make(map[string]upgradeRoute)
			bridge = &upgradeBridge{
				listener: ln,
				routes:   routes,
				sem:      make(chan struct{}, bridgeConcurrencyLimit),
				conns:    make(map[net.Conn]struct{}),
			}
		}

		token, err := randomHexToken(16)
		if err != nil {
			bridge.Close()
			return "", nil, err
		}
		uuidPath := "/" + token
		routes[uuidPath] = upgradeRoute{
			uuidPath:      uuidPath,
			template:      rawPath,
			host:          host,
			transport:     network,
			targetAddr:    targetAddr,
			targetPort:    targetPort,
			useTLS:        security == "tls",
			sni:           sni,
			allowInsecure: allowInsecure,
		}

		localPort := bridge.listener.Addr().(*net.TCPAddr).Port
		server["address"] = "127.0.0.1"
		server["port"] = localPort
		stream["security"] = "none"
		delete(stream, "tlsSettings")
		delete(stream, "realitySettings")

		if network == "ws" {
			ws, _ := stream["wsSettings"].(map[string]any)
			if ws == nil {
				ws = make(map[string]any)
				stream["wsSettings"] = ws
			}
			ws["path"] = uuidPath
			ws["headers"] = map[string]any{"Host": "localhost"}
		} else {
			hu, _ := stream["httpupgradeSettings"].(map[string]any)
			if hu == nil {
				hu = make(map[string]any)
				stream["httpupgradeSettings"] = hu
			}
			hu["path"] = uuidPath
			hu["host"] = "localhost"
			delete(hu, "headers")
		}
	}

	if bridge == nil {
		return configJSON, nil, nil
	}

	outBytes, err := json.Marshal(root)
	if err != nil {
		bridge.Close()
		return "", nil, err
	}
	go bridge.acceptLoop()
	return string(outBytes), bridge, nil
}

func (b *upgradeBridge) Close() {
	b.mu.Lock()
	if b.closed {
		b.mu.Unlock()
		return
	}
	b.closed = true
	ln := b.listener
	conns := make([]net.Conn, 0, len(b.conns))
	for c := range b.conns {
		conns = append(conns, c)
	}
	b.mu.Unlock()

	if ln != nil {
		_ = ln.Close()
	}
	for _, c := range conns {
		_ = c.Close()
	}
}

func (b *upgradeBridge) trackConn(c net.Conn) {
	b.mu.Lock()
	if b.closed {
		b.mu.Unlock()
		_ = c.Close()
		return
	}
	b.conns[c] = struct{}{}
	b.mu.Unlock()
}

func (b *upgradeBridge) untrackConn(c net.Conn) {
	b.mu.Lock()
	delete(b.conns, c)
	b.mu.Unlock()
	_ = c.Close()
}

func (b *upgradeBridge) acceptLoop() {
	for {
		conn, err := b.listener.Accept()
		if err != nil {
			return
		}
		select {
		case b.sem <- struct{}{}:
			b.trackConn(conn)
			go func() {
				defer func() {
					<-b.sem
					b.untrackConn(conn)
				}()
				b.relay(conn)
			}()
		default:
			_ = conn.Close()
		}
	}
}

func (b *upgradeBridge) relay(xrayConn net.Conn) {
	_ = xrayConn.SetReadDeadline(time.Now().Add(bridgeHandshakeTimeout))
	xr := bufio.NewReaderSize(xrayConn, 8192)
	reqHead, err := readHTTPHead(xr, maxUpgradeHeaderBytes)
	if err != nil {
		return
	}
	_ = xrayConn.SetReadDeadline(time.Time{})

	reqPath, wsKey := parseLocalUpgradeRequest(reqHead)
	route, ok := b.routes[reqPath]
	if !ok {
		return
	}

	chunks, err := BuildCustomPayload(route.template, route.host, wsKey, route.transport == "ws")
	if err != nil {
		return
	}

	target := net.JoinHostPort(route.targetAddr, strconv.Itoa(route.targetPort))
	upRaw, err := net.DialTimeout("tcp", target, bridgeDialTimeout)
	if err != nil {
		return
	}
	b.trackConn(upRaw)
	defer b.untrackConn(upRaw)

	if tcpConn, ok := upRaw.(*net.TCPConn); ok {
		_ = tcpConn.SetNoDelay(true)
	}

	var upConn net.Conn = upRaw
	if route.useTLS {
		tlsConn := tls.Client(upRaw, &tls.Config{
			ServerName:         route.sni,
			InsecureSkipVerify: route.allowInsecure,
			NextProtos:         []string{"http/1.1"},
		})
		_ = tlsConn.SetDeadline(time.Now().Add(bridgeHandshakeTimeout))
		if err := tlsConn.Handshake(); err != nil {
			return
		}
		_ = tlsConn.SetDeadline(time.Time{})
		upConn = tlsConn
	}

	for i, chunk := range chunks {
		if err := writeAll(upConn, []byte(chunk)); err != nil {
			return
		}
		// Give the OS TCP stack a chance to emit distinct segments when [split] is used.
		if i+1 < len(chunks) {
			runtime.Gosched()
			time.Sleep(1500 * time.Microsecond)
		}
	}

	_ = upConn.SetReadDeadline(time.Now().Add(bridgeHandshakeTimeout))
	ur := bufio.NewReaderSize(upConn, 8192)
	for i := 0; i < maxUpgradeResponses; i++ {
		respHead, err := readHTTPHead(ur, maxUpgradeHeaderBytes)
		if err != nil {
			return
		}
		statusCode, chunked, contentLength := parseResponseMeta(respHead)
		if statusCode == 101 {
			_ = upConn.SetReadDeadline(time.Time{})
			normalized101 := normalize101ResponseHead(respHead)
			if err := writeAll(xrayConn, normalized101); err != nil {
				return
			}
			if buffered := ur.Buffered(); buffered > 0 {
				extra := make([]byte, buffered)
				n, _ := ur.Read(extra)
				if n > 0 {
					if err := writeAll(xrayConn, extra[:n]); err != nil {
						return
					}
				}
			}
			break
		}
		if (statusCode >= 100 && statusCode <= 199) || statusCode == 204 || statusCode == 304 {
			continue
		}
		if chunked {
			if err := drainChunkedBody(ur, maxUpgradeBodyDrain); err != nil {
				return
			}
			continue
		}
		if contentLength >= 0 {
			if contentLength > maxUpgradeBodyDrain {
				return
			}
			if contentLength > 0 {
				if _, err := io.CopyN(io.Discard, ur, contentLength); err != nil {
					return
				}
			}
			continue
		}
		return
	}

	// Drain any pipelined client bytes buffered alongside Xray's Upgrade request.
	if buffered := xr.Buffered(); buffered > 0 {
		extra := make([]byte, buffered)
		n, _ := xr.Read(extra)
		if n > 0 {
			if err := writeAll(upConn, extra[:n]); err != nil {
				return
			}
		}
	}

	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		_, _ = io.Copy(upConn, xrayConn)
		closeWrite(upConn)
	}()
	go func() {
		defer wg.Done()
		_, _ = io.Copy(xrayConn, upConn)
		closeWrite(xrayConn)
	}()
	wg.Wait()
}

func readHTTPHead(r *bufio.Reader, limit int) ([]byte, error) {
	var buf []byte
	for len(buf) < limit {
		b, err := r.ReadByte()
		if err != nil {
			return nil, err
		}
		buf = append(buf, b)
		if len(buf) >= 4 &&
			buf[len(buf)-4] == '\r' &&
			buf[len(buf)-3] == '\n' &&
			buf[len(buf)-2] == '\r' &&
			buf[len(buf)-1] == '\n' {
			return buf, nil
		}
	}
	return nil, errors.New("HTTP header exceeds limit")
}

func parseLocalUpgradeRequest(head []byte) (path string, wsKey string) {
	text := string(head)
	lines := strings.Split(text, "\r\n")
	if len(lines) == 0 {
		return "", ""
	}
	parts := strings.Split(lines[0], " ")
	if len(parts) == 3 && parts[0] == "GET" && strings.HasPrefix(parts[2], "HTTP/1.") {
		path = parts[1]
	}
	for _, line := range lines[1:] {
		if line == "" {
			break
		}
		k, v, ok := strings.Cut(line, ":")
		if ok && strings.EqualFold(strings.TrimSpace(k), "sec-websocket-key") {
			wsKey = strings.TrimSpace(v)
		}
	}
	return path, wsKey
}

// normalize101ResponseHead ensures downstream Xray httpupgrade/ws readers receive
// canonical 101 headers ("101 Switching Protocols", Upgrade: websocket, Connection: Upgrade).
func normalize101ResponseHead(head []byte) []byte {
	trimmed := strings.TrimSuffix(string(head), "\r\n\r\n")
	lines := strings.Split(trimmed, "\r\n")
	if len(lines) == 0 {
		return head
	}
	out := make([]string, 0, len(lines)+2)
	out = append(out, "HTTP/1.1 101 Switching Protocols")
	sawUpgrade := false
	sawConnection := false
	for _, line := range lines[1:] {
		if line == "" {
			continue
		}
		k, _, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		key := strings.ToLower(strings.TrimSpace(k))
		switch key {
		case "upgrade":
			out = append(out, "Upgrade: websocket")
			sawUpgrade = true
		case "connection":
			out = append(out, "Connection: Upgrade")
			sawConnection = true
		default:
			out = append(out, line)
		}
	}
	if !sawUpgrade {
		out = append(out, "Upgrade: websocket")
	}
	if !sawConnection {
		out = append(out, "Connection: Upgrade")
	}
	return []byte(strings.Join(out, "\r\n") + "\r\n\r\n")
}

func parseResponseMeta(head []byte) (status int, chunked bool, contentLength int64) {
	lines := strings.Split(string(head), "\r\n")
	if len(lines) == 0 {
		return 0, false, -1
	}
	fields := strings.Fields(lines[0])
	if len(fields) >= 2 && strings.HasPrefix(strings.ToUpper(fields[0]), "HTTP/1.") {
		status, _ = strconv.Atoi(fields[1])
	}
	contentLength = -1
	for _, line := range lines[1:] {
		if line == "" {
			break
		}
		k, v, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		key := strings.ToLower(strings.TrimSpace(k))
		val := strings.TrimSpace(v)
		switch key {
		case "transfer-encoding":
			if strings.Contains(strings.ToLower(val), "chunked") {
				chunked = true
			}
		case "content-length":
			if n, err := strconv.ParseInt(val, 10, 64); err == nil && n >= 0 {
				contentLength = n
			}
		}
	}
	return status, chunked, contentLength
}

func drainChunkedBody(r *bufio.Reader, limit int64) error {
	var total int64
	tp := textproto.NewReader(r)
	for {
		sizeLine, err := tp.ReadLine()
		if err != nil {
			return err
		}
		hexPart, _, _ := strings.Cut(sizeLine, ";")
		sz, err := strconv.ParseInt(strings.TrimSpace(hexPart), 16, 64)
		if err != nil || sz < 0 {
			return errors.New("invalid chunk size")
		}
		if sz == 0 {
			for {
				trailer, err := tp.ReadLine()
				if err != nil {
					return err
				}
				if trailer == "" {
					return nil
				}
			}
		}
		total += sz
		if total > limit {
			return errors.New("response body exceeds limit")
		}
		if _, err := io.CopyN(io.Discard, r, sz); err != nil {
			return err
		}
		b1, err := r.ReadByte()
		if err != nil {
			return err
		}
		if b1 == '\r' {
			b2, err := r.ReadByte()
			if err != nil {
				return err
			}
			if b2 != '\n' {
				_ = r.UnreadByte()
			}
		} else if b1 != '\n' {
			return errors.New("malformed chunk terminator")
		}
	}
}

func writeAll(w io.Writer, data []byte) error {
	for len(data) > 0 {
		n, err := w.Write(data)
		if n > 0 {
			data = data[n:]
		}
		if err != nil {
			return err
		}
	}
	return nil
}

func closeWrite(c net.Conn) {
	if cw, ok := c.(interface{ CloseWrite() error }); ok {
		_ = cw.CloseWrite()
		return
	}
	_ = c.Close()
}

func randomHexToken(numBytes int) (string, error) {
	b := make([]byte, numBytes)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

func asString(v any) string {
	s, _ := v.(string)
	return s
}

func asMap(v any) map[string]any {
	m, _ := v.(map[string]any)
	return m
}

func asInt(v any) int {
	switch n := v.(type) {
	case float64:
		return int(n)
	case int:
		return n
	case int64:
		return int(n)
	default:
		return 0
	}
}

func headerHost(headers map[string]any) string {
	for k, v := range headers {
		if strings.EqualFold(k, "host") {
			return strings.TrimSpace(asString(v))
		}
	}
	return ""
}
