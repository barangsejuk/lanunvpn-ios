package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"regexp"
	"strings"
	"time"
)

const (
	hotspotSocksPort = 10808
	hotspotHTTPPort  = 10809
	hotspotSSPort    = 10810
	hotspotPACPort   = 18080
	hotspotClientTTL = 60 * time.Second
)

var reAcceptedPeer = regexp.MustCompile(`from (?:tcp:|udp:)?([0-9.]+):[0-9]+ accepted`)

// HotspotProxyConfigJSON builds the Xray JSON configuration matching Android's Hotspot.proxy()
// (SOCKS5 on :10808, HTTP on :10809, Shadowsocks aes-128-gcm on :10810 forwarding to tunnel SOCKS5).
func HotspotProxyConfigJSON(bindIP string, tunnelSocksPort int, tunnelSocksPass, ssPassword, accessLogPath string) (string, error) {
	if net.ParseIP(bindIP) == nil {
		return "", errors.New("Invalid bind IP.")
	}
	if tunnelSocksPort <= 0 || tunnelSocksPort > 65535 {
		return "", errors.New("Invalid upstream SOCKS port.")
	}
	if ssPassword == "" {
		return "", errors.New("Empty Shadowsocks password.")
	}

	logCfg := map[string]any{
		"loglevel": "warning",
	}
	if accessLogPath != "" {
		logCfg["access"] = accessLogPath
	}

	server := map[string]any{
		"address": "127.0.0.1",
		"port":    tunnelSocksPort,
	}
	if tunnelSocksPass != "" {
		server["users"] = []map[string]any{
			{
				"user": "lanun",
				"pass": tunnelSocksPass,
			},
		}
	}

	cfg := map[string]any{
		"log": logCfg,
		"inbounds": []map[string]any{
			{
				"tag":      "hs-socks",
				"listen":   bindIP,
				"port":     hotspotSocksPort,
				"protocol": "socks",
				"settings": map[string]any{
					"auth": "noauth",
					"udp":  true,
					"ip":   bindIP,
				},
			},
			{
				"tag":      "hs-http",
				"listen":   bindIP,
				"port":     hotspotHTTPPort,
				"protocol": "http",
				"settings": map[string]any{},
			},
			{
				"tag":      "hs-ss",
				"listen":   bindIP,
				"port":     hotspotSSPort,
				"protocol": "shadowsocks",
				"settings": map[string]any{
					"method":   "aes-128-gcm",
					"password": ssPassword,
					"network":  "tcp,udp",
				},
			},
		},
		"outbounds": []map[string]any{
			{
				"tag":      "tunnel",
				"protocol": "socks",
				"settings": map[string]any{
					"servers": []map[string]any{server},
				},
			},
		},
	}

	raw, err := json.Marshal(cfg)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// BuildPACScript returns the Proxy Auto-Config body served at :18080/proxy.pac.
func BuildPACScript(bindIP string) string {
	return fmt.Sprintf(
		"function FindProxyForURL(url, host) {\n    return \"PROXY %s:%d; SOCKS5 %s:%d; SOCKS %s:%d; DIRECT\";\n}\n",
		bindIP, hotspotHTTPPort, bindIP, hotspotSocksPort, bindIP, hotspotSocksPort,
	)
}

func ParseAcceptedPeerLine(line string, nowMs int64, clients map[string]int64) {
	m := reAcceptedPeer.FindStringSubmatch(line)
	if len(m) >= 2 {
		clients[m[1]] = nowMs
	}
}

func handlePACConn(conn net.Conn, pacBody string) {
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))

	reader := bufio.NewReaderSize(conn, 2048)
	reqLine, err := reader.ReadString('\n')
	if err != nil {
		return
	}
	for {
		line, err := reader.ReadString('\n')
		if err != nil || line == "\r\n" || line == "\n" {
			break
		}
	}

	fields := strings.Fields(reqLine)
	if len(fields) >= 2 && strings.EqualFold(fields[0], "GET") && strings.HasPrefix(fields[1], "/proxy.pac") {
		resp := fmt.Sprintf(
			"HTTP/1.1 200 OK\r\nContent-Type: application/x-ns-proxy-autoconfig\r\nContent-Length: %d\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n%s",
			len(pacBody), pacBody,
		)
		_ = writeAll(conn, []byte(resp))
		return
	}
	notFound := "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
	_ = writeAll(conn, []byte(notFound))
}
