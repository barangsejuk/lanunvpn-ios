package main

import (
	"runtime/debug"
	"sync"
	"time"
)

const (
	iosMemoryLimit = 28 * 1024 * 1024
	freeInterval   = 2 * time.Second
)

var initMemOnce sync.Once

// InitMemoryLimit configures aggressive Go GC and periodic OS page release
// so the iOS NetworkExtension stays well below Apple's 50 MiB ceiling.
func InitMemoryLimit() {
	initMemOnce.Do(func() {
		debug.SetGCPercent(10)
		debug.SetMemoryLimit(iosMemoryLimit)
		go func() {
			ticker := time.NewTicker(freeInterval)
			defer ticker.Stop()
			for range ticker.C {
				if IsXrayRunning() || IsSSHRunning() {
					debug.FreeOSMemory()
				}
			}
		}()
	})
}
