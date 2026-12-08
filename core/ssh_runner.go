package main

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
)

type sshSession struct {
	client   *ssh.Client
	listener net.Listener
	pass     string
	sem      chan struct{}
	stopOnce sync.Once
	stopCh   chan struct{}
}

var (
	sshMu     sync.Mutex
	activeSSH *sshSession
)

func normalizePin(pin string) string {
	return strings.TrimRight(strings.TrimSpace(pin), "=")
}

func formatFingerprint(key ssh.PublicKey) string {
	h := sha256.Sum256(key.Marshal())
	b64 := strings.TrimRight(base64.StdEncoding.EncodeToString(h[:]), "=")
	return "SHA256:" + b64
}

// StartSSH opens an SSH connection and local authenticated SOCKS5 proxy.
func StartSSH(host string, port int, username, sshPass, expectedPin, socksPass string) (int, string, error) {
	StopSSH()
	InitMemoryLimit()

	expected := normalizePin(expectedPin)
	var observedPin string
	var mismatch bool

	cfg := &ssh.ClientConfig{
		User: username,
		Auth: []ssh.AuthMethod{
			ssh.Password(sshPass),
			ssh.KeyboardInteractive(func(user, instruction string, questions []string, echos []bool) ([]string, error) {
				ans := make([]string, len(questions))
				for i := range ans {
					ans[i] = sshPass
				}
				return ans, nil
			}),
		},
		Timeout: 12 * time.Second,
		HostKeyCallback: func(hostname string, remote net.Addr, key ssh.PublicKey) error {
			fp := formatFingerprint(key)
			if expected != "" && fp != expected {
				mismatch = true
				return errors.New("SSH host key does not match the saved fingerprint.")
			}
			observedPin = fp
			return nil
		},
	}

	addr := net.JoinHostPort(host, strconv.Itoa(port))
	client, err := ssh.Dial("tcp", addr, cfg)
	if err != nil {
		if mismatch {
			return 0, "", errors.New("SSH host key does not match the saved fingerprint.")
		}
		return 0, "", fmt.Errorf("SSH connection failed. Check the server, port and password. (%w)", err)
	}

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		_ = client.Close()
		return 0, "", err
	}

	sess := &sshSession{
		client:   client,
		listener: ln,
		pass:     socksPass,
		sem:      make(chan struct{}, 96),
		stopCh:   make(chan struct{}),
	}

	sshMu.Lock()
	activeSSH = sess
	sshMu.Unlock()

	go sess.keepaliveLoop()
	go sess.acceptLoop()

	tcpAddr, ok := ln.Addr().(*net.TCPAddr)
	if !ok {
		sess.close()
		return 0, "", errors.New("failed to determine local SSH proxy port")
	}

	return tcpAddr.Port, observedPin, nil
}

// StopSSH stops any active SSH proxy session.
func StopSSH() {
	sshMu.Lock()
	sess := activeSSH
	activeSSH = nil
	sshMu.Unlock()

	if sess != nil {
		sess.close()
	}
}

// IsSSHRunning reports whether the SSH proxy listener is active.
func IsSSHRunning() bool {
	sshMu.Lock()
	sess := activeSSH
	sshMu.Unlock()
	if sess == nil {
		return false
	}
	select {
	case <-sess.stopCh:
		return false
	default:
		return true
	}
}

func (s *sshSession) close() {
	s.stopOnce.Do(func() {
		close(s.stopCh)
		_ = s.listener.Close()
		_ = s.client.Close()
	})
}

func (s *sshSession) keepaliveLoop() {
	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()

	failures := 0
	for {
		select {
		case <-s.stopCh:
			return
		case <-ticker.C:
			_, _, err := s.client.SendRequest("keepalive@openssh.com", true, nil)
			if err != nil {
				failures++
				if failures >= 3 {
					s.close()
					return
				}
			} else {
				failures = 0
			}
		}
	}
}

func (s *sshSession) acceptLoop() {
	for {
		conn, err := s.listener.Accept()
		if err != nil {
			return
		}
		select {
		case s.sem <- struct{}{}:
			go func(c net.Conn) {
				defer func() { <-s.sem }()
				s.handleClient(c)
			}(conn)
		default:
			_ = conn.Close()
		}
	}
}

func readSocksText(r io.Reader) (string, error) {
	var lenBuf [1]byte
	if _, err := io.ReadFull(r, lenBuf[:]); err != nil {
		return "", err
	}
	n := int(lenBuf[0])
	if n == 0 {
		return "", nil
	}
	buf := make([]byte, n)
	if _, err := io.ReadFull(r, buf); err != nil {
		return "", err
	}
	return string(buf), nil
}

func sendSocksReply(w io.Writer, code byte) {
	reply := [10]byte{0x05, code, 0x00, 0x01, 0, 0, 0, 0, 0, 0}
	_, _ = w.Write(reply[:])
}

func (s *sshSession) handleClient(conn net.Conn) {
	defer func() { _ = conn.Close() }()
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))

	var head [2]byte
	if _, err := io.ReadFull(conn, head[:]); err != nil || head[0] != 0x05 {
		return
	}
	nMethods := int(head[1])
	methods := make([]byte, nMethods)
	if _, err := io.ReadFull(conn, methods); err != nil {
		return
	}

	supportsUserPass := false
	for _, m := range methods {
		if m == 0x02 {
			supportsUserPass = true
			break
		}
	}
	if !supportsUserPass {
		_, _ = conn.Write([]byte{0x05, 0xFF})
		return
	}
	if _, err := conn.Write([]byte{0x05, 0x02}); err != nil {
		return
	}

	var authVer [1]byte
	if _, err := io.ReadFull(conn, authVer[:]); err != nil || authVer[0] != 0x01 {
		return
	}
	user, err := readSocksText(conn)
	if err != nil {
		return
	}
	pass, err := readSocksText(conn)
	if err != nil {
		return
	}

	authOK := user == "lanun" && subtle.ConstantTimeCompare([]byte(pass), []byte(s.pass)) == 1
	if !authOK {
		_, _ = conn.Write([]byte{0x01, 0x01})
		return
	}
	if _, err := conn.Write([]byte{0x01, 0x00}); err != nil {
		return
	}

	var req [4]byte
	if _, err := io.ReadFull(conn, req[:]); err != nil || req[0] != 0x05 {
		return
	}
	if req[1] != 0x01 {
		sendSocksReply(conn, 0x07)
		return
	}

	var targetHost string
	switch req[3] {
	case 0x01: // IPv4
		var ip [4]byte
		if _, err := io.ReadFull(conn, ip[:]); err != nil {
			return
		}
		targetHost = net.IP(ip[:]).String()
	case 0x03: // Domain
		d, err := readSocksText(conn)
		if err != nil {
			return
		}
		targetHost = d
	case 0x04: // IPv6
		var ip [16]byte
		if _, err := io.ReadFull(conn, ip[:]); err != nil {
			return
		}
		targetHost = net.IP(ip[:]).String()
	default:
		sendSocksReply(conn, 0x08)
		return
	}

	var portBuf [2]byte
	if _, err := io.ReadFull(conn, portBuf[:]); err != nil {
		return
	}
	targetPort := int(binary.BigEndian.Uint16(portBuf[:]))

	remote, err := s.client.Dial("tcp", net.JoinHostPort(targetHost, strconv.Itoa(targetPort)))
	if err != nil {
		sendSocksReply(conn, 0x05)
		return
	}
	defer func() { _ = remote.Close() }()

	sendSocksReply(conn, 0x00)
	_ = conn.SetDeadline(time.Time{})

	done := make(chan struct{}, 2)
	go func() {
		buf := make([]byte, 16*1024)
		_, _ = io.CopyBuffer(remote, conn, buf)
		_ = remote.Close()
		done <- struct{}{}
	}()
	go func() {
		buf := make([]byte, 16*1024)
		_, _ = io.CopyBuffer(conn, remote, buf)
		_ = conn.Close()
		done <- struct{}{}
	}()
	<-done
}
