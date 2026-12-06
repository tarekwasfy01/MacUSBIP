//go:build darwin && cgo

package main

import (
	"os"
	"testing"
)

func TestSetUSBIPTracing(t *testing.T) {
	const key = "VCOM_USBIP_TRACE_CI"
	old, hadOld := os.LookupEnv(key)
	t.Cleanup(func() {
		if hadOld {
			_ = os.Setenv(key, old)
		} else {
			_ = os.Unsetenv(key)
		}
	})

	setUSBIPTracing(true)
	if got := os.Getenv(key); got != "1" {
		t.Fatalf("trace env after enabling = %q, want 1", got)
	}
	setUSBIPTracing(false)
	if _, ok := os.LookupEnv(key); ok {
		t.Fatal("trace env remained set after disabling")
	}
}
