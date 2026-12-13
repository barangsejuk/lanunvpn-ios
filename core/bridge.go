package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"encoding/json"
	"strings"
	"unsafe"
)

func goStr(p *C.char) string {
	if p == nil {
		return ""
	}
	return C.GoString(p)
}

func main() {}

//export LanunStartXray
func LanunStartXray(configJSON *C.char, assetDir *C.char) *C.char {
	cfg := C.GoString(configJSON)
	assets := ""
	if assetDir != nil {
		assets = C.GoString(assetDir)
	}
	if err := StartXray(cfg, assets); err != nil {
		return C.CString(err.Error())
	}
	return nil
}

//export LanunStopXray
func LanunStopXray() {
	StopXray()
}

//export LanunIsXrayRunning
func LanunIsXrayRunning() C.int {
	if IsXrayRunning() {
		return 1
	}
	return 0
}

//export LanunStartSSH
func LanunStartSSH(host *C.char, port C.int, user *C.char, sshPass *C.char, expectedPin *C.char, socksPass *C.char) *C.char {
	type sshResp struct {
		Port        int    `json:"port,omitempty"`
		Fingerprint string `json:"fingerprint,omitempty"`
		Error       string `json:"error,omitempty"`
	}
	h := C.GoString(host)
	u := C.GoString(user)
	sp := C.GoString(sshPass)
	ep := ""
	if expectedPin != nil {
		ep = C.GoString(expectedPin)
	}
	xp := C.GoString(socksPass)

	localPort, fp, err := StartSSH(h, int(port), u, sp, ep, xp)
	var out sshResp
	if err != nil {
		out.Error = err.Error()
	} else {
		out.Port = localPort
		out.Fingerprint = fp
	}
	b, _ := json.Marshal(out)
	return C.CString(string(b))
}

//export LanunStopSSH
func LanunStopSSH() {
	StopSSH()
}

//export LanunIsSSHRunning
func LanunIsSSHRunning() C.int {
	if IsSSHRunning() {
		return 1
	}
	return 0
}

//export LanunDetectCountry
func LanunDetectCountry(socksPort C.int, socksPass *C.char) *C.char {
	loc := DetectExitCountry(int(socksPort), goStr(socksPass))
	return C.CString(loc)
}

//export LanunProbeConnectivity
func LanunProbeConnectivity(socksPort C.int, socksPass *C.char) C.int {
	return C.int(ProbeConnectivity(int(socksPort), goStr(socksPass)))
}

//export LanunIsCustomPayload
func LanunIsCustomPayload(path *C.char) C.int {
	if IsCustomPayload(goStr(path)) {
		return 1
	}
	return 0
}

//export LanunValidateCustomPayload
func LanunValidateCustomPayload(transport, security, tlsJSON, host, path *C.char) *C.char {
	var tlsMap map[string]any
	rawTLS := strings.TrimSpace(goStr(tlsJSON))
	if rawTLS != "" && rawTLS != "null" {
		_ = json.Unmarshal([]byte(rawTLS), &tlsMap)
	}
	if err := ValidateCustomPayload(goStr(transport), goStr(security), tlsMap, goStr(host), goStr(path)); err != nil {
		return C.CString(err.Error())
	}
	return nil
}

//export LanunStartHotspot
func LanunStartHotspot(bindIP *C.char, socksPort C.int, socksPass *C.char, logDir *C.char) *C.char {
	pass, err := StartHotspotProxy(goStr(bindIP), int(socksPort), goStr(socksPass), goStr(logDir))
	res := map[string]any{}
	if err != nil {
		res["error"] = err.Error()
	} else {
		res["password"] = pass
	}
	raw, _ := json.Marshal(res)
	return C.CString(string(raw))
}

//export LanunStopHotspot
func LanunStopHotspot() {
	StopHotspotProxy()
}

//export LanunHotspotStatus
func LanunHotspotStatus() *C.char {
	return C.CString(GetHotspotStatusJSON())
}

//export LanunFreeString
func LanunFreeString(ptr *C.char) {
	if ptr != nil {
		C.free(unsafe.Pointer(ptr))
	}
}
