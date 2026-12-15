package usbipclient

import "testing"

func TestSCSIBlockRange(t *testing.T) {
	read10 := []byte{0x28, 0, 0x12, 0x34, 0x56, 0x78, 0, 0x00, 0x08, 0}
	lba, blocks, ok := scsiBlockRange(0x28, read10)
	if !ok || lba != 0x12345678 || blocks != 8 {
		t.Fatalf("READ(10) range = lba=%x blocks=%d ok=%t", lba, blocks, ok)
	}

	write16 := []byte{0x8a, 0, 0, 0, 0, 0, 0, 0, 1, 2, 0, 0, 0, 3, 0, 0}
	lba, blocks, ok = scsiBlockRange(0x8a, write16)
	if !ok || lba != 0x0000000000000102 || blocks != 3 {
		t.Fatalf("WRITE(16) range = lba=%x blocks=%d ok=%t", lba, blocks, ok)
	}

	for _, test := range []struct {
		opcode byte
		cdb    []byte
	}{{0x28, read10[:9]}, {0x8a, write16[:15]}, {0x12, []byte{0x12}}} {
		if _, _, ok := scsiBlockRange(test.opcode, test.cdb); ok {
			t.Fatalf("opcode 0x%02x unexpectedly produced a block range for %x", test.opcode, test.cdb)
		}
	}
}
