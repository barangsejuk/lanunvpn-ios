package main

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/xtls/xray-core/core"
	_ "github.com/xtls/xray-core/main/distro/all"
)

func TestXrayDNSAndRoutingConfigLoads(t *testing.T) {
	cfg := map[string]any{
		"log": map[string]any{"loglevel": "error"},
		"dns": map[string]any{
			"servers":       []string{"tcp://1.1.1.1", "tcp://8.8.8.8"},
			"queryStrategy": "UseIP",
		},
		"routing": map[string]any{
			"domainStrategy": "AsIs",
			"rules": []any{
				map[string]any{
					"type":        "field",
					"inboundTag":  []string{"lanun-in"},
					"network":     "udp",
					"port":        "53",
					"outboundTag": "dns-out",
				},
			},
		},
		"inbounds": []any{
			map[string]any{
				"tag":      "lanun-in",
				"listen":   "127.0.0.1",
				"port":     10809,
				"protocol": "socks",
				"settings": map[string]any{
					"auth":     "password",
					"accounts": []any{map[string]any{"user": "lanun", "pass": "testpass"}},
					"udp":      true,
					"ip":       "127.0.0.1",
				},
				"sniffing": map[string]any{
					"enabled":      true,
					"routeOnly":    true,
					"destOverride": []string{"http", "tls", "quic"},
				},
			},
		},
		"outbounds": []any{
			map[string]any{
				"tag":      "proxy",
				"protocol": "vless",
				"settings": map[string]any{
					"vnext": []any{
						map[string]any{
							"address": "104.18.20.212",
							"port":    80,
							"users": []any{
								map[string]any{
									"id":         "f6609fa7-b080-4a51-a931-aeef64c38e5b",
									"encryption": "none",
								},
							},
						},
					},
				},
				"streamSettings": map[string]any{
					"network":  "httpupgrade",
					"security": "none",
					"httpupgradeSettings": map[string]any{
						"path": "POST /cdn-cgi/trace HTTP/1.1[crlf]Host: mcmc-my.metricelltestcloud.com[crlf][crlf][split]CF-RAY /xvless-hup HTTP/1.1[crlf]Host: [host][crlf]Upgrade: websocket[crlf][crlf]",
						"host": "media.lanun.online",
					},
				},
			},
			map[string]any{
				"tag":      "dns-out",
				"protocol": "dns",
			},
		},
	}

	raw, err := json.Marshal(cfg)
	if err != nil {
		t.Fatalf("json.Marshal: %v", err)
	}

	effective, bridge, err := PrepareUpgradeBridge(string(raw))
	if err != nil || bridge == nil {
		t.Fatalf("PrepareUpgradeBridge failed: err=%v bridge=%v", err, bridge)
	}
	defer bridge.Close()

	xrayCfg, err := core.LoadConfig("json", strings.NewReader(effective))
	if err != nil {
		t.Fatalf("core.LoadConfig failed: %v", err)
	}

	inst, err := core.New(xrayCfg)
	if err != nil {
		t.Fatalf("core.New failed: %v", err)
	}
	_ = inst.Close()
}
