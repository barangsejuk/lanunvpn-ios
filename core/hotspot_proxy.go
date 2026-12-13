package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/xtls/xray-core/core"
)

type hotspotState struct {
	mu           sync.Mutex
	active       bool
	bindIP       string
	password     string
	xrayInstance *core.Instance
	pacListener  net.Listener
	accessLog    string
	accessOffset int64
	clients      map[string]int64
}

var hs = &hotspotState{
	clients: make(map[string]int64),
}

func StartHotspotProxy(bindIP string, tunnelSocksPort int, tunnelSocksPass, logDir string) (string, error) {
	hs.mu.Lock()
	defer hs.mu.Unlock()

	stopHotspotLocked()

	ip := net.ParseIP(strings.TrimSpace(bindIP))
	if ip == nil || ip.To4() == nil {
		return "", errors.New("Enter a valid IPv4 hotspot address.")
	}
	cleanIP := ip.To4().String()

	password, err := randomHexToken(8)
	if err != nil {
		return "", err
	}

	pacLn, err := net.Listen("tcp", net.JoinHostPort(cleanIP, strconv.Itoa(hotspotPACPort)))
	if err != nil {
		return "", fmt.Errorf("Could not bind PAC server on %s:%d: %w", cleanIP, hotspotPACPort, err)
	}

	accessLog := ""
	if logDir != "" {
		accessLog = filepath.Join(logDir, "hotspot-access.log")
		_ = os.Remove(accessLog)
	}

	cfgJSON, err := HotspotProxyConfigJSON(cleanIP, tunnelSocksPort, tunnelSocksPass, password, accessLog)
	if err != nil {
		_ = pacLn.Close()
		return "", err
	}

	cfg, err := core.LoadConfig("json", strings.NewReader(cfgJSON))
	if err != nil {
		_ = pacLn.Close()
		return "", fmt.Errorf("Hotspot config load failed: %w", err)
	}
	instance, err := core.New(cfg)
	if err != nil {
		_ = pacLn.Close()
		return "", fmt.Errorf("Hotspot engine init failed: %w", err)
	}
	if err := instance.Start(); err != nil {
		_ = instance.Close()
		_ = pacLn.Close()
		return "", fmt.Errorf("Hotspot proxy start failed: %w", err)
	}

	hs.active = true
	hs.bindIP = cleanIP
	hs.password = password
	hs.xrayInstance = instance
	hs.pacListener = pacLn
	hs.accessLog = accessLog
	hs.accessOffset = 0
	hs.clients = make(map[string]int64)

	go servePACLoop(pacLn, cleanIP)
	return password, nil
}

func StopHotspotProxy() {
	hs.mu.Lock()
	defer hs.mu.Unlock()
	stopHotspotLocked()
}

func stopHotspotLocked() {
	hs.active = false
	if hs.pacListener != nil {
		_ = hs.pacListener.Close()
		hs.pacListener = nil
	}
	if hs.xrayInstance != nil {
		_ = hs.xrayInstance.Close()
		hs.xrayInstance = nil
	}
	if hs.accessLog != "" {
		_ = os.Remove(hs.accessLog)
		hs.accessLog = ""
	}
	hs.accessOffset = 0
	hs.bindIP = ""
	hs.password = ""
	hs.clients = make(map[string]int64)
}

func GetHotspotStatusJSON() string {
	hs.mu.Lock()
	defer hs.mu.Unlock()

	if hs.active && hs.accessLog != "" {
		pollHotspotAccessLogLocked()
	}

	nowMs := time.Now().UnixMilli()
	cutoff := nowMs - hotspotClientTTL.Milliseconds()
	activeClients := make([]string, 0, len(hs.clients))
	for ip, ts := range hs.clients {
		if ts >= cutoff {
			activeClients = append(activeClients, ip)
		} else {
			delete(hs.clients, ip)
		}
	}
	sort.Strings(activeClients)

	payload := map[string]any{
		"active":   hs.active,
		"bindIP":   hs.bindIP,
		"password": hs.password,
		"clients":  activeClients,
	}
	raw, _ := json.Marshal(payload)
	return string(raw)
}

func pollHotspotAccessLogLocked() {
	f, err := os.Open(hs.accessLog)
	if err != nil {
		return
	}
	defer f.Close()

	info, err := f.Stat()
	if err != nil {
		return
	}
	if info.Size() < hs.accessOffset {
		hs.accessOffset = 0
	}
	if hs.accessOffset > 0 {
		if _, err := f.Seek(hs.accessOffset, io.SeekStart); err != nil {
			return
		}
	}

	nowMs := time.Now().UnixMilli()
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		ParseAcceptedPeerLine(scanner.Text(), nowMs, hs.clients)
	}
	if off, err := f.Seek(0, io.SeekCurrent); err == nil {
		hs.accessOffset = off
	}
}

func servePACLoop(ln net.Listener, bindIP string) {
	body := BuildPACScript(bindIP)
	for {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		go handlePACConn(conn, body)
	}
}
