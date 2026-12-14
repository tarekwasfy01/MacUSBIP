package usbipclient

import "testing"

func TestPlanAcceptsNineByteAudioEndpointDescriptor(t *testing.T) {
	report := DescriptorReport{
		Device: Device{Speed: SpeedHigh, Vendor: 0x07fd, Product: 0x0008},
		DeviceDescriptor: "1201000200000040fd070800000100000001",
		// UAC1 extends the standard endpoint descriptor with bRefresh and
		// bSynchAddress, making this valid endpoint descriptor nine bytes long.
		ConfigurationDescriptor: "09021b000101008032090400000101020000090581010001010000",
	}

	plan, err := report.Plan()
	if err != nil {
		t.Fatalf("Plan rejected a valid nine-byte audio endpoint descriptor: %v", err)
	}
	if len(plan.Endpoints) != 1 || plan.Endpoints[0].TransferType != "isochronous" {
		t.Fatalf("unexpected endpoint plan: %+v", plan.Endpoints)
	}
}
