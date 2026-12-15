package usbipclient

import (
	"context"
	"encoding/binary"
	"encoding/hex"
	"net"
	"testing"
)

func mscInterface(number, alternate, endpoints, protocol byte) []byte {
	return []byte{9, 4, number, alternate, endpoints, 8, 6, protocol, 0}
}

func bulkEndpoint(address byte) []byte {
	return []byte{7, 5, address, 2, 0, 2, 0}
}

func configurationWithAlternates(alternates ...[]byte) []byte {
	var body []byte
	for _, alternate := range alternates {
		body = append(body, alternate...)
	}
	total := 9 + len(body)
	header := []byte{9, 2, byte(total), byte(total >> 8), 1, 1, 0, 0x80, 50}
	return append(header, body...)
}

func TestPreferBOTAlternateRemovesUASAndRepairsTotalLength(t *testing.T) {
	bot := append(mscInterface(0, 0, 2, 0x50), bulkEndpoint(0x81)...)
	bot = append(bot, bulkEndpoint(0x02)...)
	uas := append(mscInterface(0, 1, 4, 0x62), bulkEndpoint(0x83)...)
	uas = append(uas, bulkEndpoint(0x04)...)
	uas = append(uas, bulkEndpoint(0x85)...)
	uas = append(uas, bulkEndpoint(0x06)...)
	original := configurationWithAlternates(bot, uas)
	got, changed, err := preferBOTAlternate(original)
	if err != nil {
		t.Fatal(err)
	}
	want := configurationWithAlternates(bot)
	if !changed || hex.EncodeToString(got) != hex.EncodeToString(want) {
		t.Fatalf("fallback result changed=%t\n got: %x\nwant: %x", changed, got, want)
	}
	if total := int(binary.LittleEndian.Uint16(got[2:4])); total != len(got) {
		t.Fatalf("wTotalLength=%d, descriptor length=%d", total, len(got))
	}
}

func TestPreferBOTAlternateLeavesUASOnlyAndOtherConfigurationsUntouched(t *testing.T) {
	for _, body := range [][]byte{
		mscInterface(0, 0, 4, 0x62),
		append(mscInterface(0, 0, 2, 0x50), bulkEndpoint(0x81)...),
	} {
		config := configurationWithAlternates(body)
		got, changed, err := preferBOTAlternate(config)
		if err != nil || changed || hex.EncodeToString(got) != hex.EncodeToString(config) {
			t.Fatalf("unexpected change to non-fallback configuration: changed=%t err=%v", changed, err)
		}
	}
}

func TestDeviceBridgeServesSameFilteredConfigurationItAdvertises(t *testing.T) {
	bot := append(mscInterface(0, 0, 2, 0x50), bulkEndpoint(0x81)...)
	bot = append(bot, bulkEndpoint(0x02)...)
	uas := append(mscInterface(0, 1, 4, 0x62), bulkEndpoint(0x83)...)
	uas = append(uas, bulkEndpoint(0x04)...)
	uas = append(uas, bulkEndpoint(0x85)...)
	uas = append(uas, bulkEndpoint(0x06)...)
	original := configurationWithAlternates(bot, uas)
	client, peer := net.Pipe()
	defer peer.Close()
	session := newSession(client, Device{Bus: 20, Number: 2, Speed: SpeedHigh, Vendor: 0x1221, Product: 0x3234, BusID: "20-2"})
	defer session.Close()
	report := DescriptorReport{
		Device:                  Device{Bus: 20, Number: 2, Speed: SpeedHigh, Vendor: 0x1221, Product: 0x3234, BusID: "20-2"},
		DeviceDescriptor:        "120100020000004021123432000001020301",
		ConfigurationDescriptor: hex.EncodeToString(original),
	}
	bridge, err := NewDeviceBridge(session, report)
	if err != nil {
		t.Fatal(err)
	}
	completion, err := bridge.ControlDetailed(context.Background(), [8]byte{0x80, 6, 0, 2, 0, 0, 9, 0}, nil)
	if err != nil {
		t.Fatal(err)
	}
	want := configurationWithAlternates(bot)
	if completion.ActualLength != 9 || len(completion.Data) != 9 || binary.LittleEndian.Uint16(completion.Data[2:4]) != uint16(len(want)) {
		t.Fatalf("short configuration response is inconsistent: %+v", completion)
	}
	completion, err = bridge.ControlDetailed(context.Background(), [8]byte{0x80, 6, 0, 2, 0, 0, byte(len(original)), byte(len(original) >> 8)}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if hex.EncodeToString(completion.Data) != hex.EncodeToString(want) || completion.ActualLength != uint32(len(want)) {
		t.Fatalf("descriptor response does not match advertised BOT topology: %+v", completion)
	}
}
