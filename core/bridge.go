package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"encoding/json"
	"unsafe"
)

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
	loc := DetectExitCountry(int(socksPort), C.GoString(socksPass))
	return C.CString(loc)
}

//export LanunFreeString
func LanunFreeString(ptr *C.char) {
	if ptr != nil {
		C.free(unsafe.Pointer(ptr))
	}
}
