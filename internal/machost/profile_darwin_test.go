//go:build darwin && cgo

package machost

import "testing"

func TestValidateNativeUSBProfileAcceptsNineByteAudioEndpoint(t *testing.T) {
	device := []byte{
		18, 1, 0, 2, 0, 0, 0, 64, 0x45, 0x20, 0x08, 0, 0, 1, 1, 2, 3, 1,
	}
	configuration := []byte{
		9, 2, 27, 0, 1, 1, 0, 0x80, 50,
		9, 4, 0, 0, 1, 1, 0, 0, 0,
		9, 5, 0x81, 1, 0, 2, 1, 0, 0,
	}
	if !validateNativeUSBProfile(device, configuration, 3) {
		t.Fatal("native USB profile rejected a valid nine-byte UAC1 endpoint descriptor")
	}
}
