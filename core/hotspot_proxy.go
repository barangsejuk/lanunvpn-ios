package main

import (
	"bufio"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/md5"
	"crypto/rand"
	"crypto/sha1"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"runtime/debug"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	hotspotMaxConns       = 64
	hotspotMaxUDPSessions = 64
	hotspotDialTimeout    = 10 * time.Second
	hotspotHandshakeTO    = 10 * time.Second
	hotspotUDPIdleTimeout = 60 * time.Second
	ssSaltSize            = 16
	ssKeySize             = 16
	ssNonceSize           = 12
	ssTagSize             = 16
	ssMaxChunkPayload     = 0x3FFF
)

type hotspotPorts struct {
	socks int
	http  int
	ss    int
	pac   int
}

type hotspotServer struct {
	bindIP          string
	listenIP        string
	mode            string
	directErr       string
	password        string
	ssMasterKey     []byte
	tunnelSocksPort int
	tunnelSocksPass string
	ports           hotspotPorts
	ssUDPPort       int

	socksLn net.Listener
	httpLn  net.Listener
	ssLn    net.Listener
	pacLn   net.Listener
	ssUDP   *net.UDPConn

	sem chan struct{}

	mu          sync.Mutex
	closed      bool
	conns       map[net.Conn]struct{}
	udpSessions map[string]*ssUDPSession
	clients     map[string]int64
}

type hotspotState struct {
	mu     sync.Mutex
	server *hotspotServer
}

var hs = &hotspotState{}

func StartHotspotProxy(bindIP string, tunnelSocksPort int, tunnelSocksPass, logDir string) (string, error) {
	_ = logDir
	srv, err := startHotspotProxyOnPorts(bindIP, tunnelSocksPort, tunnelSocksPass, hotspotPorts{
		socks: hotspotSocksPort,
		http:  hotspotHTTPPort,
		ss:    hotspotSSPort,
		pac:   hotspotPACPort,
	})
	if err != nil {
		return "", err
	}
	return srv.password, nil
}

func startHotspotProxyOnPorts(bindIP string, tunnelSocksPort int, tunnelSocksPass string, ports hotspotPorts) (*hotspotServer, error) {
	ip := net.ParseIP(strings.TrimSpace(bindIP))
	if ip == nil || ip.To4() == nil {
		return nil, errors.New("Enter a valid IPv4 hotspot address.")
	}
	if tunnelSocksPort <= 0 || tunnelSocksPort > 65535 {
		return nil, errors.New("Invalid upstream SOCKS port.")
	}
	cleanIP := ip.To4().String()

	password, err := randomHexToken(8)
	if err != nil {
		return nil, err
	}

	// Stop any previous instance before binding the fixed hotspot ports so retries never self-collide.
	hs.mu.Lock()
	prev := hs.server
	hs.server = nil
	hs.mu.Unlock()
	if prev != nil {
		prev.close()
	}

	srv := &hotspotServer{
		bindIP:          cleanIP,
		password:        password,
		ssMasterKey:     evpBytesToKey([]byte(password), ssKeySize),
		tunnelSocksPort: tunnelSocksPort,
		tunnelSocksPass: tunnelSocksPass,
		sem:             make(chan struct{}, hotspotMaxConns),
		conns:           make(map[net.Conn]struct{}),
		udpSessions:     make(map[string]*ssUDPSession),
		clients:         make(map[string]int64),
	}

	var (
		pacLn, socksLn, httpLn, ssLn net.Listener
		ssUDP                        *net.UDPConn
		bound                        hotspotPorts
		ssUDPPort                    int
		bindErr                      error
	)

	if ip.IsLoopback() {
		srv.listenIP = cleanIP
		srv.mode = "direct"
		pacLn, socksLn, httpLn, ssLn, ssUDP, bound, ssUDPPort, bindErr = bindHotspotListeners(cleanIP, ports)
		if bindErr != nil {
			return nil, bindErr
		}
	} else {
		// 1) Try 0.0.0.0 so hotspot keeps working across bridge100 setup/flaps.
		pacLn, socksLn, httpLn, ssLn, ssUDP, bound, ssUDPPort, bindErr = bindHotspotListeners("0.0.0.0", ports)
		if bindErr == nil {
			srv.listenIP = "0.0.0.0"
			srv.mode = "direct"
		} else {
			err0 := bindErr
			// 2) Try specific hotspot gateway IP if wildcard listen is blocked.
			pacLn, socksLn, httpLn, ssLn, ssUDP, bound, ssUDPPort, bindErr = bindHotspotListeners(cleanIP, ports)
			if bindErr == nil {
				srv.listenIP = cleanIP
				srv.mode = "direct"
			} else {
				errClean := bindErr
				// 3) Fallback for iOS PacketTunnel extension sandboxes that deny non-loopback binds:
				//    listen on 127.0.0.1 ephemeral ports and let the host app relay 0.0.0.0 -> 127.0.0.1.
				pacLn, socksLn, httpLn, ssLn, ssUDP, bound, ssUDPPort, bindErr = bindHotspotListeners("127.0.0.1", hotspotPorts{})
				if bindErr != nil {
					return nil, fmt.Errorf("direct bind (%v / %v) and loopback fallback failed: %w", err0, errClean, bindErr)
				}
				srv.listenIP = "127.0.0.1"
				srv.mode = "app_relay"
				srv.directErr = fmt.Sprintf("%v | %v", err0, errClean)
			}
		}
	}

	srv.pacLn = pacLn
	srv.socksLn = socksLn
	srv.httpLn = httpLn
	srv.ssLn = ssLn
	srv.ssUDP = ssUDP
	srv.ports = bound
	srv.ssUDPPort = ssUDPPort

	hs.mu.Lock()
	hs.server = srv
	hs.mu.Unlock()

	pacBody := BuildPACScript(cleanIP)
	go srv.acceptLoop(pacLn, func(c net.Conn, _ string) { handlePACConn(c, pacBody) })
	go srv.acceptLoop(socksLn, srv.handleSocksConn)
	go srv.acceptLoop(httpLn, srv.handleHTTPConn)
	go srv.acceptLoop(ssLn, srv.handleShadowsocksTCP)
	go srv.serveShadowsocksUDP()

	return srv, nil
}

func bindHotspotListeners(listenAddr string, ports hotspotPorts) (
	pacLn net.Listener,
	socksLn net.Listener,
	httpLn net.Listener,
	ssLn net.Listener,
	ssUDP *net.UDPConn,
	bound hotspotPorts,
	ssUDPPort int,
	err error,
) {
	cleanup := func() {
		for _, ln := range []net.Listener{pacLn, socksLn, httpLn, ssLn} {
			if ln != nil {
				_ = ln.Close()
			}
		}
		if ssUDP != nil {
			_ = ssUDP.Close()
		}
	}

	lc := net.ListenConfig{Control: setReuseSocketOptions}
	ctx := context.Background()

	pacLn, err = lc.Listen(ctx, "tcp4", net.JoinHostPort(listenAddr, strconv.Itoa(ports.pac)))
	if err != nil {
		cleanup()
		return nil, nil, nil, nil, nil, hotspotPorts{}, 0, fmt.Errorf("PAC (%s:%d): %w", listenAddr, ports.pac, err)
	}
	socksLn, err = lc.Listen(ctx, "tcp4", net.JoinHostPort(listenAddr, strconv.Itoa(ports.socks)))
	if err != nil {
		cleanup()
		return nil, nil, nil, nil, nil, hotspotPorts{}, 0, fmt.Errorf("SOCKS5 (%s:%d): %w", listenAddr, ports.socks, err)
	}
	httpLn, err = lc.Listen(ctx, "tcp4", net.JoinHostPort(listenAddr, strconv.Itoa(ports.http)))
	if err != nil {
		cleanup()
		return nil, nil, nil, nil, nil, hotspotPorts{}, 0, fmt.Errorf("HTTP (%s:%d): %w", listenAddr, ports.http, err)
	}
	ssLn, err = lc.Listen(ctx, "tcp4", net.JoinHostPort(listenAddr, strconv.Itoa(ports.ss)))
	if err != nil {
		cleanup()
		return nil, nil, nil, nil, nil, hotspotPorts{}, 0, fmt.Errorf("Shadowsocks TCP (%s:%d): %w", listenAddr, ports.ss, err)
	}

	wantUDPPort := ports.ss
	if wantUDPPort == 0 {
		wantUDPPort = ssLn.Addr().(*net.TCPAddr).Port
	}
	pc, err := lc.ListenPacket(ctx, "udp4", net.JoinHostPort(listenAddr, strconv.Itoa(wantUDPPort)))
	if err != nil && ports.ss == 0 {
		pc, err = lc.ListenPacket(ctx, "udp4", net.JoinHostPort(listenAddr, "0"))
	}
	if err != nil {
		cleanup()
		return nil, nil, nil, nil, nil, hotspotPorts{}, 0, fmt.Errorf("Shadowsocks UDP (%s:%d): %w", listenAddr, wantUDPPort, err)
	}
	uc, ok := pc.(*net.UDPConn)
	if !ok {
		_ = pc.Close()
		cleanup()
		return nil, nil, nil, nil, nil, hotspotPorts{}, 0, errors.New("unexpected packet listener type")
	}
	ssUDP = uc

	bound = hotspotPorts{
		socks: socksLn.Addr().(*net.TCPAddr).Port,
		http:  httpLn.Addr().(*net.TCPAddr).Port,
		ss:    ssLn.Addr().(*net.TCPAddr).Port,
		pac:   pacLn.Addr().(*net.TCPAddr).Port,
	}
	ssUDPPort = ssUDP.LocalAddr().(*net.UDPAddr).Port
	return pacLn, socksLn, httpLn, ssLn, ssUDP, bound, ssUDPPort, nil
}

func StopHotspotProxy() {
	hs.mu.Lock()
	srv := hs.server
	hs.server = nil
	hs.mu.Unlock()
	if srv != nil {
		srv.close()
		debug.FreeOSMemory()
	}
}

func GetHotspotStatusJSON() string {
	hs.mu.Lock()
	srv := hs.server
	hs.mu.Unlock()

	if srv == nil {
		raw, _ := json.Marshal(map[string]any{
			"active":   false,
			"bindIP":   "",
			"password": "",
			"clients":  []string{},
		})
		return string(raw)
	}
	return srv.statusJSON()
}

func (s *hotspotServer) statusJSON() string {
	nowMs := time.Now().UnixMilli()
	cutoff := nowMs - hotspotClientTTL.Milliseconds()

	s.mu.Lock()
	active := !s.closed
	bindIP := s.bindIP
	mode := s.mode
	directErr := s.directErr
	password := s.password
	ports := s.ports
	ssUDPPort := s.ssUDPPort
	activeClients := make([]string, 0, len(s.clients))
	for ip, ts := range s.clients {
		if ts >= cutoff {
			activeClients = append(activeClients, ip)
		} else {
			delete(s.clients, ip)
		}
	}
	s.mu.Unlock()

	sort.Strings(activeClients)
	payload := map[string]any{
		"active":   active,
		"bindIP":   bindIP,
		"mode":     mode,
		"password": password,
		"clients":  activeClients,
	}
	if mode == "app_relay" {
		payload["loopbackPorts"] = map[string]int{
			"socks": ports.socks,
			"http":  ports.http,
			"ss":    ports.ss,
			"ssUDP": ssUDPPort,
			"pac":   ports.pac,
		}
		if directErr != "" {
			payload["directError"] = directErr
		}
	}
	raw, _ := json.Marshal(payload)
	return string(raw)
}

func (s *hotspotServer) recordClient(ip string) {
	if ip == "" {
		return
	}
	now := time.Now().UnixMilli()
	s.mu.Lock()
	if !s.closed {
		s.clients[ip] = now
	}
	s.mu.Unlock()
}

func (s *hotspotServer) trackConn(c net.Conn) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return false
	}
	s.conns[c] = struct{}{}
	return true
}

func (s *hotspotServer) untrackConn(c net.Conn) {
	s.mu.Lock()
	delete(s.conns, c)
	s.mu.Unlock()
	_ = c.Close()
}

func (s *hotspotServer) close() {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.closed = true
	conns := make([]net.Conn, 0, len(s.conns))
	for c := range s.conns {
		conns = append(conns, c)
	}
	sessions := make([]*ssUDPSession, 0, len(s.udpSessions))
	for _, sess := range s.udpSessions {
		sessions = append(sessions, sess)
	}
	s.udpSessions = make(map[string]*ssUDPSession)
	s.clients = make(map[string]int64)
	s.mu.Unlock()

	for _, ln := range []net.Listener{s.pacLn, s.socksLn, s.httpLn, s.ssLn} {
		if ln != nil {
			_ = ln.Close()
		}
	}
	if s.ssUDP != nil {
		_ = s.ssUDP.Close()
	}
	for _, c := range conns {
		_ = c.Close()
	}
	for _, sess := range sessions {
		sess.close()
	}
}

func isAllowedHotspotPeer(addr net.Addr) (string, bool) {
	if addr == nil {
		return "", false
	}
	var ip net.IP
	switch a := addr.(type) {
	case *net.TCPAddr:
		ip = a.IP
	case *net.UDPAddr:
		ip = a.IP
	default:
		host, _, err := net.SplitHostPort(addr.String())
		if err != nil {
			return "", false
		}
		ip = net.ParseIP(host)
	}
	if ip == nil {
		return "", false
	}
	if ip4 := ip.To4(); ip4 != nil {
		if ip4.IsLoopback() || ip4.IsPrivate() || ip4.IsLinkLocalUnicast() {
			return ip4.String(), true
		}
		return "", false
	}
	if ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() {
		return ip.String(), true
	}
	return "", false
}

func (s *hotspotServer) acceptLoop(ln net.Listener, handler func(net.Conn, string)) {
	for {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		peerIP, allowed := isAllowedHotspotPeer(conn.RemoteAddr())
		if !allowed {
			_ = conn.Close()
			continue
		}
		select {
		case s.sem <- struct{}{}:
			if !s.trackConn(conn) {
				<-s.sem
				_ = conn.Close()
				return
			}
			s.recordClient(peerIP)
			go func() {
				defer func() {
					s.untrackConn(conn)
					<-s.sem
				}()
				handler(conn, peerIP)
			}()
		default:
			_ = conn.Close()
		}
	}
}

// --- Upstream SOCKS5 client (connects to local Xray / SSH tunnel proxy) ---

func dialUpstreamSOCKS5TCP(socksPort int, socksPass, host string, port int) (net.Conn, error) {
	conn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(socksPort)), hotspotDialTimeout)
	if err != nil {
		return nil, err
	}
	if tc, ok := conn.(*net.TCPConn); ok {
		_ = tc.SetNoDelay(true)
	}
	if err := socks5ClientHandshake(conn, socksPass, 0x01, host, port, nil); err != nil {
		_ = conn.Close()
		return nil, err
	}
	return conn, nil
}

type upstreamUDPConn struct {
	ctrl net.Conn
	udp  *net.UDPConn
}

func openUpstreamSOCKS5UDP(socksPort int, socksPass string) (*upstreamUDPConn, error) {
	ctrl, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(socksPort)), hotspotDialTimeout)
	if err != nil {
		return nil, err
	}
	var relayIP net.IP
	var relayPort int
	if err := socks5ClientHandshake(ctrl, socksPass, 0x03, "0.0.0.0", 0, func(ip net.IP, port int) {
		relayIP = ip
		relayPort = port
	}); err != nil {
		_ = ctrl.Close()
		return nil, err
	}
	if relayPort <= 0 || relayPort > 65535 {
		_ = ctrl.Close()
		return nil, errors.New("upstream SOCKS5 returned invalid UDP relay port")
	}
	if relayIP == nil || relayIP.IsUnspecified() {
		relayIP = net.IPv4(127, 0, 0, 1)
	}
	udp, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: relayIP, Port: relayPort})
	if err != nil {
		_ = ctrl.Close()
		return nil, err
	}
	return &upstreamUDPConn{ctrl: ctrl, udp: udp}, nil
}

func (u *upstreamUDPConn) close() {
	if u.udp != nil {
		_ = u.udp.Close()
	}
	if u.ctrl != nil {
		_ = u.ctrl.Close()
	}
}

func socks5ClientHandshake(conn net.Conn, pass string, cmd byte, host string, port int, onBind func(net.IP, int)) error {
	_ = conn.SetDeadline(time.Now().Add(hotspotHandshakeTO))
	defer func() { _ = conn.SetDeadline(time.Time{}) }()

	if pass != "" {
		if _, err := conn.Write([]byte{0x05, 0x02, 0x00, 0x02}); err != nil {
			return err
		}
	} else {
		if _, err := conn.Write([]byte{0x05, 0x01, 0x00}); err != nil {
			return err
		}
	}

	var methodResp [2]byte
	if _, err := io.ReadFull(conn, methodResp[:]); err != nil {
		return err
	}
	if methodResp[0] != 0x05 || methodResp[1] == 0xFF {
		return errors.New("upstream SOCKS5 auth rejected")
	}
	if methodResp[1] == 0x02 {
		user := "lanun"
		if len(user) > 255 || len(pass) > 255 {
			return errors.New("SOCKS5 credentials too long")
		}
		authReq := make([]byte, 0, 3+len(user)+len(pass))
		authReq = append(authReq, 0x01, byte(len(user)))
		authReq = append(authReq, user...)
		authReq = append(authReq, byte(len(pass)))
		authReq = append(authReq, pass...)
		if _, err := conn.Write(authReq); err != nil {
			return err
		}
		var authResp [2]byte
		if _, err := io.ReadFull(conn, authResp[:]); err != nil {
			return err
		}
		if authResp[1] != 0x00 {
			return errors.New("upstream SOCKS5 login failed")
		}
	}

	addrWire, err := encodeSocksAddr(host, port)
	if err != nil {
		return err
	}
	req := make([]byte, 0, 3+len(addrWire))
	req = append(req, 0x05, cmd, 0x00)
	req = append(req, addrWire...)
	if _, err := conn.Write(req); err != nil {
		return err
	}

	var hdr [4]byte
	if _, err := io.ReadFull(conn, hdr[:]); err != nil {
		return err
	}
	if hdr[0] != 0x05 || hdr[1] != 0x00 {
		return fmt.Errorf("upstream SOCKS5 error %d", hdr[1])
	}
	bndHost, bndPort, err := readSocksAddrAfterATYP(conn, hdr[3])
	if err != nil {
		return err
	}
	if onBind != nil {
		onBind(net.ParseIP(bndHost), bndPort)
	}
	return nil
}

// --- Downstream SOCKS5 Server (:10808, noauth, TCP + UDP ASSOCIATE) ---

func (s *hotspotServer) handleSocksConn(clientConn net.Conn, peerIP string) {
	_ = clientConn.SetDeadline(time.Now().Add(hotspotHandshakeTO))
	br := bufio.NewReaderSize(clientConn, 4096)

	var hdr [2]byte
	if _, err := io.ReadFull(br, hdr[:]); err != nil {
		return
	}
	if hdr[0] != 0x05 || hdr[1] == 0 {
		return
	}
	methods := make([]byte, int(hdr[1]))
	if _, err := io.ReadFull(br, methods); err != nil {
		return
	}
	hasNoAuth := false
	for _, m := range methods {
		if m == 0x00 {
			hasNoAuth = true
			break
		}
	}
	if !hasNoAuth {
		_, _ = clientConn.Write([]byte{0x05, 0xFF})
		return
	}
	if _, err := clientConn.Write([]byte{0x05, 0x00}); err != nil {
		return
	}

	var reqHdr [4]byte
	if _, err := io.ReadFull(br, reqHdr[:]); err != nil {
		return
	}
	if reqHdr[0] != 0x05 {
		return
	}
	dstHost, dstPort, err := readSocksAddrAfterATYP(br, reqHdr[3])
	if err != nil {
		return
	}
	_ = clientConn.SetDeadline(time.Time{})

	switch reqHdr[1] {
	case 0x01: // CONNECT
		upConn, err := dialUpstreamSOCKS5TCP(s.tunnelSocksPort, s.tunnelSocksPass, dstHost, dstPort)
		if err != nil {
			_, _ = clientConn.Write([]byte{0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
			return
		}
		if !s.trackConn(upConn) {
			_ = upConn.Close()
			return
		}
		defer s.untrackConn(upConn)

		if _, err := clientConn.Write([]byte{0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0}); err != nil {
			return
		}
		if err := flushBuffered(br, upConn); err != nil {
			return
		}
		relayBiDir(clientConn, upConn)

	case 0x03: // UDP ASSOCIATE
		s.handleSocksUDPAssociate(clientConn, peerIP)

	default:
		_, _ = clientConn.Write([]byte{0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
	}
}

func (s *hotspotServer) handleSocksUDPAssociate(ctrlConn net.Conn, peerIP string) {
	localBind := s.listenIP
	udpLn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.ParseIP(localBind).To4(), Port: 0})
	if err != nil {
		_, _ = ctrlConn.Write([]byte{0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	defer udpLn.Close()

	upUDP, err := openUpstreamSOCKS5UDP(s.tunnelSocksPort, s.tunnelSocksPass)
	if err != nil {
		_, _ = ctrlConn.Write([]byte{0x05, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	defer upUDP.close()

	replyIP := net.ParseIP(s.bindIP).To4()
	if ta, ok := ctrlConn.LocalAddr().(*net.TCPAddr); ok {
		if ip4 := ta.IP.To4(); ip4 != nil && !ip4.IsUnspecified() {
			replyIP = ip4
		}
	}
	if replyIP == nil {
		replyIP = net.IPv4(127, 0, 0, 1)
	}
	bndPort := udpLn.LocalAddr().(*net.UDPAddr).Port
	reply := []byte{0x05, 0x00, 0x00, 0x01, replyIP[0], replyIP[1], replyIP[2], replyIP[3], byte(bndPort >> 8), byte(bndPort)}
	if _, err := ctrlConn.Write(reply); err != nil {
		return
	}

	var clientAddrMu sync.Mutex
	var lastClientAddr *net.UDPAddr

	done := make(chan struct{})
	var closeOnce sync.Once
	shutdown := func() {
		closeOnce.Do(func() {
			close(done)
			_ = udpLn.Close()
			upUDP.close()
		})
	}

	// Upstream UDP -> Client UDP
	go func() {
		defer shutdown()
		buf := make([]byte, 64*1024)
		for {
			n, err := upUDP.udp.Read(buf)
			if err != nil {
				return
			}
			if n <= 4 {
				continue
			}
			clientAddrMu.Lock()
			dst := lastClientAddr
			clientAddrMu.Unlock()
			if dst != nil {
				_, _ = udpLn.WriteToUDP(buf[:n], dst)
				s.recordClient(peerIP)
			}
		}
	}()

	// Client UDP -> Upstream SOCKS5 UDP
	go func() {
		defer shutdown()
		buf := make([]byte, 64*1024)
		for {
			n, from, err := udpLn.ReadFromUDP(buf)
			if err != nil {
				return
			}
			fromIP, ok := isAllowedHotspotPeer(from)
			if !ok || (peerIP != "" && fromIP != peerIP) {
				continue
			}
			if n <= 4 || buf[2] != 0x00 { // skip fragmented SOCKS UDP
				continue
			}
			clientAddrMu.Lock()
			lastClientAddr = from
			clientAddrMu.Unlock()
			s.recordClient(fromIP)
			_, _ = upUDP.udp.Write(buf[:n])
		}
	}()

	// RFC 1928: keep UDP association alive until TCP control connection closes.
	var sink [128]byte
	for {
		if _, err := ctrlConn.Read(sink[:]); err != nil {
			break
		}
	}
	shutdown()
	<-done
}

// --- Downstream HTTP / CONNECT Proxy (:10809) ---

func (s *hotspotServer) handleHTTPConn(clientConn net.Conn, _ string) {
	_ = clientConn.SetDeadline(time.Now().Add(hotspotHandshakeTO))
	br := bufio.NewReaderSize(clientConn, 8192)
	req, err := http.ReadRequest(br)
	if err != nil {
		return
	}
	_ = clientConn.SetDeadline(time.Time{})

	if req.Method == http.MethodConnect {
		target := req.Host
		if target == "" {
			target = req.URL.Host
		}
		host, port, err := splitHostPortDefault(target, 443)
		if err != nil {
			_, _ = clientConn.Write([]byte("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"))
			return
		}
		upConn, err := dialUpstreamSOCKS5TCP(s.tunnelSocksPort, s.tunnelSocksPass, host, port)
		if err != nil {
			_, _ = clientConn.Write([]byte("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"))
			return
		}
		if !s.trackConn(upConn) {
			_ = upConn.Close()
			return
		}
		defer s.untrackConn(upConn)

		if _, err := clientConn.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n")); err != nil {
			return
		}
		if err := flushBuffered(br, upConn); err != nil {
			return
		}
		relayBiDir(clientConn, upConn)
		return
	}

	targetHost := req.URL.Host
	if targetHost == "" {
		targetHost = req.Host
	}
	host, port, err := splitHostPortDefault(targetHost, 80)
	if err != nil {
		_, _ = clientConn.Write([]byte("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"))
		return
	}
	upConn, err := dialUpstreamSOCKS5TCP(s.tunnelSocksPort, s.tunnelSocksPass, host, port)
	if err != nil {
		_, _ = clientConn.Write([]byte("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"))
		return
	}
	if !s.trackConn(upConn) {
		_ = upConn.Close()
		return
	}
	defer s.untrackConn(upConn)

	if req.Host == "" {
		req.Host = targetHost
	}
	req.URL.Scheme = ""
	req.URL.Host = ""
	req.Header.Del("Proxy-Connection")
	req.Header.Del("Proxy-Authorization")
	if !strings.Contains(strings.ToLower(req.Header.Get("Connection")), "upgrade") {
		req.Close = true
		req.Header.Del("Connection")
	}

	if err := req.Write(upConn); err != nil {
		return
	}
	if err := flushBuffered(br, upConn); err != nil {
		return
	}
	relayBiDir(clientConn, upConn)
}

// --- Downstream Shadowsocks AEAD Server (:10810, aes-128-gcm, TCP + UDP) ---

func (s *hotspotServer) handleShadowsocksTCP(clientConn net.Conn, _ string) {
	_ = clientConn.SetReadDeadline(time.Now().Add(hotspotHandshakeTO))
	br := bufio.NewReaderSize(clientConn, 8192)
	var clientSalt [ssSaltSize]byte
	if _, err := io.ReadFull(br, clientSalt[:]); err != nil {
		return
	}
	readAEAD, err := newSSAEAD(s.ssMasterKey, clientSalt[:])
	if err != nil {
		return
	}
	ssIn := &ssStreamReader{r: br, aead: readAEAD}

	dstHost, dstPort, err := readSocksAddrStream(ssIn)
	if err != nil {
		return
	}
	_ = clientConn.SetReadDeadline(time.Time{})

	upConn, err := dialUpstreamSOCKS5TCP(s.tunnelSocksPort, s.tunnelSocksPass, dstHost, dstPort)
	if err != nil {
		return
	}
	if !s.trackConn(upConn) {
		_ = upConn.Close()
		return
	}
	defer s.untrackConn(upConn)

	ssOut := &ssStreamWriter{w: clientConn, masterKey: s.ssMasterKey}
	relayBiDirRW(ssIn, clientConn, upConn, ssOut)
}

type ssUDPSession struct {
	peerAddr *net.UDPAddr
	peerIP   string
	up       *upstreamUDPConn
	lastUsed atomic.Int64
	closed   atomic.Bool
	closeFn  func()
}

func (u *ssUDPSession) close() {
	if u.closed.Swap(true) {
		return
	}
	if u.closeFn != nil {
		u.closeFn()
	}
	if u.up != nil {
		u.up.close()
	}
}

func (s *hotspotServer) serveShadowsocksUDP() {
	buf := make([]byte, 64*1024)
	for {
		n, from, err := s.ssUDP.ReadFromUDP(buf)
		if err != nil {
			return
		}
		peerIP, allowed := isAllowedHotspotPeer(from)
		if !allowed {
			continue
		}
		if n <= ssSaltSize+ssTagSize {
			continue
		}
		salt := buf[:ssSaltSize]
		aead, err := newSSAEAD(s.ssMasterKey, salt)
		if err != nil {
			continue
		}
		var zeroNonce [ssNonceSize]byte
		plain, err := aead.Open(nil, zeroNonce[:], buf[ssSaltSize:n], nil)
		if err != nil {
			continue
		}
		dstHost, dstPort, payload, err := parseSocksAddrPacket(plain)
		if err != nil || len(payload) == 0 {
			continue
		}
		s.recordClient(peerIP)

		sess := s.getOrCreateSSUDPSession(from, peerIP)
		if sess == nil {
			continue
		}
		addrWire, err := encodeSocksAddr(dstHost, dstPort)
		if err != nil {
			continue
		}
		pkt := make([]byte, 0, 3+len(addrWire)+len(payload))
		pkt = append(pkt, 0x00, 0x00, 0x00)
		pkt = append(pkt, addrWire...)
		pkt = append(pkt, payload...)
		_, _ = sess.up.udp.Write(pkt)
	}
}

func (s *hotspotServer) getOrCreateSSUDPSession(peerAddr *net.UDPAddr, peerIP string) *ssUDPSession {
	key := peerAddr.String()
	now := time.Now().UnixMilli()

	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return nil
	}
	if sess, ok := s.udpSessions[key]; ok && !sess.closed.Load() {
		sess.lastUsed.Store(now)
		s.mu.Unlock()
		return sess
	}
	// Evict stale UDP sessions first if map is busy.
	cutoff := now - hotspotUDPIdleTimeout.Milliseconds()
	var evicted []*ssUDPSession
	for k, v := range s.udpSessions {
		if v.lastUsed.Load() < cutoff || len(s.udpSessions) >= hotspotMaxUDPSessions {
			delete(s.udpSessions, k)
			evicted = append(evicted, v)
		}
	}
	s.mu.Unlock()

	for _, e := range evicted {
		e.close()
	}

	up, err := openUpstreamSOCKS5UDP(s.tunnelSocksPort, s.tunnelSocksPass)
	if err != nil {
		return nil
	}

	sess := &ssUDPSession{
		peerAddr: peerAddr,
		peerIP:   peerIP,
		up:       up,
	}
	sess.lastUsed.Store(now)
	sess.closeFn = func() {
		s.mu.Lock()
		if cur, ok := s.udpSessions[key]; ok && cur == sess {
			delete(s.udpSessions, key)
		}
		s.mu.Unlock()
	}

	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		up.close()
		return nil
	}
	s.udpSessions[key] = sess
	s.mu.Unlock()

	go s.pumpSSUDPReply(sess)
	return sess
}

func (s *hotspotServer) pumpSSUDPReply(sess *ssUDPSession) {
	defer sess.close()
	buf := make([]byte, 64*1024)
	for {
		_ = sess.up.udp.SetReadDeadline(time.Now().Add(hotspotUDPIdleTimeout))
		n, err := sess.up.udp.Read(buf)
		if err != nil {
			return
		}
		if n <= 4 || buf[2] != 0x00 {
			continue
		}
		plain := buf[3:n]
		if len(plain) > 60000 {
			continue
		}
		out := make([]byte, ssSaltSize+len(plain)+ssTagSize)
		if _, err := io.ReadFull(rand.Reader, out[:ssSaltSize]); err != nil {
			return
		}
		aead, err := newSSAEAD(s.ssMasterKey, out[:ssSaltSize])
		if err != nil {
			return
		}
		var zeroNonce [ssNonceSize]byte
		sealed := aead.Seal(out[ssSaltSize:ssSaltSize], zeroNonce[:], plain, nil)
		sess.lastUsed.Store(time.Now().UnixMilli())
		s.recordClient(sess.peerIP)
		_, _ = s.ssUDP.WriteToUDP(out[:ssSaltSize+len(sealed)], sess.peerAddr)
	}
}

// --- Shadowsocks AEAD Crypto & Stream Helpers ---

func evpBytesToKey(password []byte, keyLen int) []byte {
	key := make([]byte, 0, keyLen)
	sum := md5.Sum(password)
	key = append(key, sum[:]...)
	for len(key) < keyLen {
		h := md5.New()
		_, _ = h.Write(sum[:])
		_, _ = h.Write(password)
		h.Sum(sum[:0])
		key = append(key, sum[:]...)
	}
	return key[:keyLen]
}

func hkdfSHA1Subkey(masterKey, salt []byte) []byte {
	prkMac := hmac.New(sha1.New, salt)
	_, _ = prkMac.Write(masterKey)
	prk := prkMac.Sum(nil)

	expMac := hmac.New(sha1.New, prk)
	_, _ = expMac.Write([]byte("ss-subkey"))
	_, _ = expMac.Write([]byte{0x01})
	okm := expMac.Sum(nil)
	return okm[:ssKeySize]
}

func newSSAEAD(masterKey, salt []byte) (cipher.AEAD, error) {
	subkey := hkdfSHA1Subkey(masterKey, salt)
	block, err := aes.NewCipher(subkey)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

func incrementNonce(nonce []byte) {
	for i := range nonce {
		nonce[i]++
		if nonce[i] != 0 {
			return
		}
	}
}

type ssStreamReader struct {
	r     io.Reader
	aead  cipher.AEAD
	nonce [ssNonceSize]byte
	buf   []byte
	off   int
}

func (sr *ssStreamReader) Read(p []byte) (int, error) {
	for sr.off >= len(sr.buf) {
		var encLen [2 + ssTagSize]byte
		if _, err := io.ReadFull(sr.r, encLen[:]); err != nil {
			return 0, err
		}
		var lenPlain [2]byte
		if _, err := sr.aead.Open(lenPlain[:0], sr.nonce[:], encLen[:], nil); err != nil {
			return 0, err
		}
		incrementNonce(sr.nonce[:])

		payloadLen := int(binary.BigEndian.Uint16(lenPlain[:]))
		if payloadLen == 0 || payloadLen > ssMaxChunkPayload {
			return 0, errors.New("invalid Shadowsocks AEAD chunk length")
		}
		needed := payloadLen + ssTagSize
		if cap(sr.buf) < needed {
			sr.buf = make([]byte, needed)
		} else {
			sr.buf = sr.buf[:needed]
		}
		if _, err := io.ReadFull(sr.r, sr.buf[:needed]); err != nil {
			return 0, err
		}
		dec, err := sr.aead.Open(sr.buf[:0], sr.nonce[:], sr.buf[:needed], nil)
		if err != nil {
			return 0, err
		}
		incrementNonce(sr.nonce[:])
		sr.buf = dec
		sr.off = 0
	}
	n := copy(p, sr.buf[sr.off:])
	sr.off += n
	return n, nil
}

type ssStreamWriter struct {
	mu        sync.Mutex
	w         io.Writer
	masterKey []byte
	aead      cipher.AEAD
	nonce     [ssNonceSize]byte
	saltSent  bool
}

func (sw *ssStreamWriter) Write(p []byte) (int, error) {
	sw.mu.Lock()
	defer sw.mu.Unlock()

	if !sw.saltSent {
		var salt [ssSaltSize]byte
		if _, err := io.ReadFull(rand.Reader, salt[:]); err != nil {
			return 0, err
		}
		aead, err := newSSAEAD(sw.masterKey, salt[:])
		if err != nil {
			return 0, err
		}
		if err := writeAll(sw.w, salt[:]); err != nil {
			return 0, err
		}
		sw.aead = aead
		sw.saltSent = true
	}

	written := 0
	for len(p) > 0 {
		chunk := len(p)
		if chunk > ssMaxChunkPayload {
			chunk = ssMaxChunkPayload
		}
		var lenPlain [2]byte
		binary.BigEndian.PutUint16(lenPlain[:], uint16(chunk))
		pkt := make([]byte, 2+ssTagSize+chunk+ssTagSize)
		sw.aead.Seal(pkt[:0], sw.nonce[:], lenPlain[:], nil)
		incrementNonce(sw.nonce[:])

		sw.aead.Seal(pkt[2+ssTagSize:2+ssTagSize], sw.nonce[:], p[:chunk], nil)
		incrementNonce(sw.nonce[:])

		if err := writeAll(sw.w, pkt); err != nil {
			return written, err
		}
		written += chunk
		p = p[chunk:]
	}
	return written, nil
}

// --- Address, Framing, and Relay Helpers ---

func encodeSocksAddr(host string, port int) ([]byte, error) {
	if port < 0 || port > 65535 {
		return nil, errors.New("invalid port")
	}
	var out []byte
	if ip := net.ParseIP(host); ip != nil {
		if ip4 := ip.To4(); ip4 != nil {
			out = make([]byte, 0, 1+4+2)
			out = append(out, 0x01)
			out = append(out, ip4...)
		} else {
			ip16 := ip.To16()
			out = make([]byte, 0, 1+16+2)
			out = append(out, 0x04)
			out = append(out, ip16...)
		}
	} else {
		if len(host) == 0 || len(host) > 255 {
			return nil, errors.New("invalid domain length")
		}
		out = make([]byte, 0, 2+len(host)+2)
		out = append(out, 0x03, byte(len(host)))
		out = append(out, host...)
	}
	out = append(out, byte(port>>8), byte(port))
	return out, nil
}

func readSocksAddrStream(r io.Reader) (string, int, error) {
	var atyp [1]byte
	if _, err := io.ReadFull(r, atyp[:]); err != nil {
		return "", 0, err
	}
	return readSocksAddrAfterATYP(r, atyp[0])
}

func readSocksAddrAfterATYP(r io.Reader, atyp byte) (string, int, error) {
	var host string
	switch atyp {
	case 0x01:
		var ip4 [4]byte
		if _, err := io.ReadFull(r, ip4[:]); err != nil {
			return "", 0, err
		}
		host = net.IP(ip4[:]).String()
	case 0x03:
		var l [1]byte
		if _, err := io.ReadFull(r, l[:]); err != nil {
			return "", 0, err
		}
		if l[0] == 0 {
			return "", 0, errors.New("empty SOCKS domain")
		}
		dom := make([]byte, int(l[0]))
		if _, err := io.ReadFull(r, dom); err != nil {
			return "", 0, err
		}
		host = string(dom)
	case 0x04:
		var ip16 [16]byte
		if _, err := io.ReadFull(r, ip16[:]); err != nil {
			return "", 0, err
		}
		host = net.IP(ip16[:]).String()
	default:
		return "", 0, errors.New("unsupported address type")
	}
	var portBuf [2]byte
	if _, err := io.ReadFull(r, portBuf[:]); err != nil {
		return "", 0, err
	}
	return host, int(binary.BigEndian.Uint16(portBuf[:])), nil
}

func parseSocksAddrPacket(pkt []byte) (string, int, []byte, error) {
	if len(pkt) < 4 {
		return "", 0, nil, errors.New("short address packet")
	}
	var host string
	off := 1
	switch pkt[0] {
	case 0x01:
		if len(pkt) < off+4+2 {
			return "", 0, nil, errors.New("short IPv4 address")
		}
		host = net.IP(pkt[off : off+4]).String()
		off += 4
	case 0x03:
		dlen := int(pkt[off])
		off++
		if dlen == 0 || len(pkt) < off+dlen+2 {
			return "", 0, nil, errors.New("short domain address")
		}
		host = string(pkt[off : off+dlen])
		off += dlen
	case 0x04:
		if len(pkt) < off+16+2 {
			return "", 0, nil, errors.New("short IPv6 address")
		}
		host = net.IP(pkt[off : off+16]).String()
		off += 16
	default:
		return "", 0, nil, errors.New("unsupported packet address type")
	}
	port := int(binary.BigEndian.Uint16(pkt[off : off+2]))
	return host, port, pkt[off+2:], nil
}

func splitHostPortDefault(target string, defaultPort int) (string, int, error) {
	target = strings.TrimSpace(target)
	if target == "" {
		return "", 0, errors.New("empty HTTP proxy target")
	}
	if strings.Contains(target, ":") {
		// Handle bare IPv6 like "[::1]" without port or "[::1]:443"
		if strings.HasPrefix(target, "[") && strings.HasSuffix(target, "]") {
			return strings.Trim(target, "[]"), defaultPort, nil
		}
		h, pStr, err := net.SplitHostPort(target)
		if err == nil {
			p, pErr := strconv.Atoi(pStr)
			if pErr != nil || p <= 0 || p > 65535 || h == "" {
				return "", 0, errors.New("invalid HTTP proxy port")
			}
			return strings.Trim(h, "[]"), p, nil
		}
		if net.ParseIP(target) != nil {
			return target, defaultPort, nil
		}
		return "", 0, errors.New("malformed HTTP proxy host:port")
	}
	return target, defaultPort, nil
}

func flushBuffered(br *bufio.Reader, dst io.Writer) error {
	n := br.Buffered()
	if n <= 0 {
		return nil
	}
	buf := make([]byte, n)
	readN, _ := br.Read(buf)
	if readN <= 0 {
		return nil
	}
	return writeAll(dst, buf[:readN])
}

func relayBiDir(a, b net.Conn) {
	relayBiDirRW(a, a, b, a)
}

func relayBiDirRW(aReader io.Reader, aCloser net.Conn, bCloser net.Conn, aWriter io.Writer) {
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		_, _ = io.Copy(bCloser, aReader)
		closeWrite(bCloser)
	}()
	go func() {
		defer wg.Done()
		_, _ = io.Copy(aWriter, bCloser)
		closeWrite(aCloser)
	}()
	wg.Wait()
}
