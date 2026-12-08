package main

import (
	"os"
	"runtime/debug"
	"strings"
	"sync"

	"github.com/xtls/xray-core/core"
	_ "github.com/xtls/xray-core/main/distro/all"
)

var (
	xrayMu     sync.Mutex
	activeXray *core.Instance
)

// StartXray starts a single in-process Xray-core instance from JSON.
func StartXray(configJSON, assetDir string) error {
	xrayMu.Lock()
	defer xrayMu.Unlock()

	if activeXray != nil {
		_ = activeXray.Close()
		activeXray = nil
	}

	if assetDir != "" {
		_ = os.Setenv("XRAY_LOCATION_ASSET", assetDir)
	}

	InitMemoryLimit()

	cfg, err := core.LoadConfig("json", strings.NewReader(configJSON))
	if err != nil {
		return err
	}

	inst, err := core.New(cfg)
	if err != nil {
		return err
	}

	if err := inst.Start(); err != nil {
		_ = inst.Close()
		return err
	}

	activeXray = inst
	debug.FreeOSMemory()
	return nil
}

// StopXray stops the active Xray-core instance if running.
func StopXray() {
	xrayMu.Lock()
	inst := activeXray
	activeXray = nil
	xrayMu.Unlock()

	if inst != nil {
		_ = inst.Close()
		debug.FreeOSMemory()
	}
}

// IsXrayRunning reports whether an active Xray-core instance is running.
func IsXrayRunning() bool {
	xrayMu.Lock()
	inst := activeXray
	xrayMu.Unlock()
	return inst != nil && inst.IsRunning()
}
