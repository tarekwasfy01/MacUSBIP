// Copyright (c) 2026 Tarek Wasfy. All rights reserved.
package usbipclient

import (
	"encoding/binary"
	"fmt"
)

type interfaceAlternate struct {
	start, end        int
	number, alternate byte
	class, subclass   byte
	protocol          byte
}

// preferBOTAlternate removes a UAS alternate setting only when that same USB
// interface also advertises Bulk-Only Transport. The macOS virtual host
// controller cannot provide UAS bulk streams; leaving the BOT setting visible
// lets Apple's ordinary USB mass-storage driver issue SCSI commands over BOT.
// A UAS-only interface is left intact because there is no safe fallback.
func preferBOTAlternate(config []byte) ([]byte, bool, error) {
	if len(config) < 9 || config[0] < 9 || config[1] != 2 || int(binary.LittleEndian.Uint16(config[2:4])) != len(config) {
		return nil, false, fmt.Errorf("invalid configuration header")
	}

	var alternates []interfaceAlternate
	current := -1
	for offset := int(config[0]); offset < len(config); {
		if len(config)-offset < 2 {
			return nil, false, fmt.Errorf("truncated descriptor at %d", offset)
		}
		size := int(config[offset])
		if size < 2 || size > len(config)-offset {
			return nil, false, fmt.Errorf("invalid descriptor length at %d", offset)
		}
		typ := config[offset+1]
		if typ == 4 || typ == 0x0b { // interface boundary or interface association
			if current >= 0 {
				alternates[current].end = offset
				current = -1
			}
			if typ == 4 {
				if size < 9 {
					return nil, false, fmt.Errorf("short interface descriptor at %d", offset)
				}
				alternates = append(alternates, interfaceAlternate{
					start: offset, end: len(config), number: config[offset+2],
					alternate: config[offset+3], class: config[offset+5],
					subclass: config[offset+6], protocol: config[offset+7],
				})
				current = len(alternates) - 1
			}
		}
		offset += size
	}

	botInterfaces := make(map[byte]bool)
	for _, alt := range alternates {
		if alt.class == 0x08 && alt.subclass == 0x06 && alt.protocol == 0x50 {
			botInterfaces[alt.number] = true
		}
	}
	remove := make(map[int]bool)
	for index, alt := range alternates {
		if alt.class == 0x08 && alt.subclass == 0x06 && alt.protocol == 0x62 && botInterfaces[alt.number] {
			remove[index] = true
		}
	}
	if len(remove) == 0 {
		return config, false, nil
	}

	out := make([]byte, 0, len(config))
	out = append(out, config[:int(config[0])]...)
	position := int(config[0])
	for index, alt := range alternates {
		if alt.start < position || alt.end < alt.start || alt.end > len(config) {
			return nil, false, fmt.Errorf("overlapping or invalid interface descriptor range")
		}
		out = append(out, config[position:alt.start]...)
		if !remove[index] {
			out = append(out, config[alt.start:alt.end]...)
		}
		position = alt.end
	}
	out = append(out, config[position:]...)
	if len(out) > 0xffff {
		return nil, false, fmt.Errorf("filtered configuration exceeds USB descriptor limit")
	}
	binary.LittleEndian.PutUint16(out[2:4], uint16(len(out)))
	return out, true, nil
}
