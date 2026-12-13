//go:build !darwin

package main

import "syscall"

func setReuseSocketOptions(network, address string, c syscall.RawConn) error {
	return nil
}
