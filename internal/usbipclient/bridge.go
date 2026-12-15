// Copyright (c) 2026 Tarek Wasfy. All rights reserved.
package usbipclient

import (
	"context"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"sync"
)

// DeviceBridge routes endpoint addresses to an imported USB/IP session. It does
// not publish a native device. Control configuration changes serialize against
// active transfers; ordinary endpoint requests can complete concurrently.
type DeviceBridge struct {
	session                 *Session
	plan                    AttachmentPlan
	configurationDescriptor []byte
	mu                      sync.RWMutex
	mscMu                   sync.Mutex
	mscPrefetchedRead       *massStorageRead
	mscMaxLUNKnown          bool
	mscMaxLUN               byte
	configured              bool
	configErr               error
	address                 uint8
	alternates              map[uint8]uint8
}

type massStorageRead struct {
	tag    uint32
	data   []byte
	offset uint32
}

const maxMassStorageReadChunk = 2048

func NewDeviceBridge(session *Session, report DescriptorReport) (*DeviceBridge, error) {
	if session == nil {
		return nil, fmt.Errorf("nil USB/IP session")
	}
	if session.Device.BusID != report.Device.BusID || session.Device.Bus != report.Device.Bus || session.Device.Number != report.Device.Number || session.Device.Speed != report.Device.Speed || session.Device.Vendor != report.Device.Vendor || session.Device.Product != report.Device.Product {
		return nil, fmt.Errorf("plan does not belong to imported device")
	}
	configuration, err := hex.DecodeString(report.ConfigurationDescriptor)
	if err != nil {
		return nil, fmt.Errorf("decode configuration descriptor: %w", err)
	}
	configuration, fallback, err := preferBOTAlternate(configuration)
	if err != nil {
		return nil, fmt.Errorf("prepare mass-storage configuration: %w", err)
	}
	if fallback {
		report.ConfigurationDescriptor = hex.EncodeToString(configuration)
		report.MassStorageFallback = "UAS alternate setting hidden; using device BOT alternate setting"
	}
	plan, err := report.Plan()
	if err != nil {
		return nil, err
	}
	bridge := &DeviceBridge{session: session, plan: plan, configurationDescriptor: configuration, alternates: make(map[uint8]uint8)}
	for _, intf := range plan.Interfaces {
		bridge.alternates[intf.Number] = 0
	}
	return bridge, nil
}

// Configured reports whether macOS has successfully selected the imported
// device's nonzero USB configuration. It is safe to poll while control requests
// run on endpoint workers.
func (b *DeviceBridge) Configured() bool {
	b.mu.RLock()
	defer b.mu.RUnlock()
	return b.configured
}

// ConfigurationError reports the most recent failed SET_CONFIGURATION, which
// is the point at which Attach otherwise waits until its broad enumeration timeout.
func (b *DeviceBridge) ConfigurationError() error {
	b.mu.RLock()
	defer b.mu.RUnlock()
	return b.configErr
}

// Control forwards endpoint-zero setup packets. SET_ADDRESS belongs to the
// local virtual bus and must never readdress the already imported remote USB
// device. Configuration is enabled only after successful remote completion.
func (b *DeviceBridge) Control(ctx context.Context, setup [8]byte, data []byte) ([]byte, error) {
	completion, err := b.ControlDetailed(ctx, setup, data)
	if err == nil && setup[0]&0x80 == 0 && completion.ActualLength != uint32(binary.LittleEndian.Uint16(setup[6:8])) {
		err = io.ErrShortWrite
	}
	return completion.Data, err
}

func (b *DeviceBridge) ControlDetailed(ctx context.Context, setup [8]byte, data []byte) (TransferCompletion, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return TransferCompletion{}, err
	}
	length := binary.LittleEndian.Uint16(setup[6:8])
	value := binary.LittleEndian.Uint16(setup[2:4])
	index := binary.LittleEndian.Uint16(setup[4:6])
	in := setup[0]&0x80 != 0
	if (in && len(data) != 0) || (!in && len(data) != int(length)) {
		return TransferCompletion{}, fmt.Errorf("control payload does not match setup")
	}
	standard := setup[0]&0x60 == 0
	// Keep the virtual HCI's filtered descriptor and the bytes macOS reads from
	// EP0 identical. This also fixes wTotalLength for devices that expose both
	// UAS and BOT alternate settings; forwarding the original descriptor would
	// make macOS select an endpoint layout the virtual controller cannot serve.
	if setup[0] == 0x80 && setup[1] == 6 && value&0xff00 == 0x0200 && value&0xff == 0 && index == 0 {
		if len(b.configurationDescriptor) == 0 {
			return TransferCompletion{}, fmt.Errorf("configuration descriptor unavailable")
		}
		actual := min(int(length), len(b.configurationDescriptor))
		data := append([]byte(nil), b.configurationDescriptor[:actual]...)
		return TransferCompletion{Data: data, ActualLength: uint32(actual)}, nil
	}
	if standard && setup[1] == 5 {
		if setup[0] != 0 || value > 127 || index != 0 || length != 0 || b.configured {
			return TransferCompletion{}, fmt.Errorf("invalid SET_ADDRESS")
		}
		b.address = uint8(value)
		return TransferCompletion{}, nil
	}
	setConfig := standard && setup[1] == 9
	if setConfig && (setup[0] != 0 || index != 0 || length != 0 || (value != 0 && value != uint16(b.plan.Configuration))) {
		return TransferCompletion{}, fmt.Errorf("unsupported SET_CONFIGURATION")
	}
	setInterface := standard && setup[1] == 11
	if setInterface {
		if setup[0] != 0x01 || length != 0 || index > 255 || !b.configured {
			return TransferCompletion{}, fmt.Errorf("unsupported SET_INTERFACE")
		}
		knownAlternate := false
		for _, intf := range b.plan.Interfaces {
			if uint16(intf.Number) == index && uint16(intf.AlternateSetting) == value {
				knownAlternate = true
				break
			}
		}
		if !knownAlternate {
			return TransferCompletion{}, fmt.Errorf("SET_INTERFACE targets an unknown alternate setting")
		}
	}
	getMaxLUN := isMassStorageGetMaxLUN(setup) && b.hasMassStorageInterface(index)
	if getMaxLUN && b.mscMaxLUNKnown {
		if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
			fmt.Fprintf(os.Stderr, "USBIP_MSC_GET_MAX_LUN result=cached maxLUN=%d\n", b.mscMaxLUN)
		}
		return TransferCompletion{Data: []byte{b.mscMaxLUN}, ActualLength: 1}, nil
	}
	result, err := b.session.TransferDetailed(ctx, 0, in, setup, data, uint32(length))
	if getMaxLUN {
		if err == nil && result.ActualLength == 1 && len(result.Data) == 1 {
			b.mscMaxLUNKnown = true
			b.mscMaxLUN = result.Data[0]
		} else if isExpectedGetMaxLUNStall(setup, err) {
			// A BOT device may STALL this optional query to signal one LUN.
			// Cache the spec-defined LUN 0 fallback so a later repeat cannot hang
			// on a server that stopped completing the query after the first reply.
			b.mscMaxLUNKnown = true
			b.mscMaxLUN = 0
		}
	}
	if os.Getenv("VCOM_USBIP_TRACE_CI") != "" && getMaxLUN {
		switch {
		case isExpectedGetMaxLUNStall(setup, err):
			// BOT permits a single-LUN device to STALL GET_MAX_LUN; the host then
			// continues with LUN 0. Keep the USB STALL intact for Apple's driver.
			fmt.Fprintln(os.Stderr, "USBIP_MSC_GET_MAX_LUN result=STALL expected=true lunFallback=0")
		case err != nil:
			fmt.Fprintf(os.Stderr, "USBIP_MSC_GET_MAX_LUN result=error err=%v\n", err)
		case len(result.Data) == 1:
			fmt.Fprintf(os.Stderr, "USBIP_MSC_GET_MAX_LUN result=success maxLUN=%d\n", result.Data[0])
		default:
			fmt.Fprintf(os.Stderr, "USBIP_MSC_GET_MAX_LUN result=invalid actual=%d dataBytes=%d\n", result.ActualLength, len(result.Data))
		}
	}
	if err != nil && !b.configured && !errors.Is(err, context.Canceled) {
		// Any endpoint-zero failure during enumeration can strand the native
		// controller before SET_CONFIGURATION. Preserve real USB/protocol failures
		// for Attach readiness, but do not latch context cancellation: macOS can
		// pause EP0 during enumeration, cancel the in-flight SET_CONFIGURATION,
		// and retry the still-current HCI stage after the pause is acknowledged.
		b.configErr = err
	}
	if err == nil {
		// BOT reset and configuration changes invalidate any translated READ
		// phase and cached LUN information from the previous device state.
		if setConfig || (setup[0] == 0x21 && setup[1] == 0xff && value == 0 && length == 0 && b.hasMassStorageInterface(index)) {
			b.mscMu.Lock()
			b.mscPrefetchedRead = nil
			b.mscMu.Unlock()
			b.mscMaxLUNKnown = false
		}
		if setConfig {
			b.configured = value != 0
			for interfaceNumber := range b.alternates {
				b.alternates[interfaceNumber] = 0
			}
		}
		if !b.configured {
			b.configErr = nil
		}
		if setInterface {
			b.alternates[uint8(index)] = uint8(value)
		}
	}
	if setConfig && os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
		fmt.Fprintf(os.Stderr, "VCOM USB/IP SET_CONFIGURATION value=%d err=%v configured=%t\n", value, err, b.configured)
	}
	return result, err
}

func isMassStorageGetMaxLUN(setup [8]byte) bool {
	return setup[0] == 0xa1 && setup[1] == 0xfe &&
		binary.LittleEndian.Uint16(setup[2:4]) == 0 &&
		binary.LittleEndian.Uint16(setup[6:8]) == 1
}

func (b *DeviceBridge) hasMassStorageInterface(number uint16) bool {
	if number > 255 {
		return false
	}
	for _, intf := range b.plan.Interfaces {
		if intf.Number == uint8(number) && intf.Class == 0x08 && intf.Subclass == 0x06 && intf.Protocol == 0x50 {
			return true
		}
	}
	return false
}

func isExpectedGetMaxLUNStall(setup [8]byte, err error) bool {
	if !isMassStorageGetMaxLUN(setup) {
		return false
	}
	var transferErr *USBTransferError
	return errors.As(err, &transferErr) && transferErr.Status == -32
}

// Transfer uses the USB endpoint address (including bit 7 for IN), while the
// USB/IP wire carries the endpoint number and direction in separate fields.
func (b *DeviceBridge) Transfer(ctx context.Context, address uint8, data []byte, length uint32) ([]byte, error) {
	completion, err := b.TransferDetailed(ctx, address, data, length)
	if err == nil && address&0x80 == 0 && completion.ActualLength != length {
		err = io.ErrShortWrite
	}
	return completion.Data, err
}

func (b *DeviceBridge) TransferDetailed(ctx context.Context, address uint8, data []byte, length uint32) (TransferCompletion, error) {
	b.mu.RLock()
	if !b.configured {
		b.mu.RUnlock()
		if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
			fmt.Fprintf(os.Stderr, "VCOM USB/IP transfer rejected: not configured endpoint=0x%02x\n", address)
		}
		return TransferCompletion{}, fmt.Errorf("device is not configured")
	}
	var selected *EndpointPlan
	isMassStorage := false
	for _, ep := range b.plan.Endpoints {
		if ep.Address != address || b.alternates[ep.Interface] != ep.AlternateSetting {
			continue
		}
		in := address&0x80 != 0
		if in && len(data) != 0 || !in && uint32(len(data)) != length {
			b.mu.RUnlock()
			return TransferCompletion{}, fmt.Errorf("endpoint payload does not match direction/length")
		}
		selected = &ep
		for _, intf := range b.plan.Interfaces {
			if intf.Number == ep.Interface && intf.Class == 0x08 && intf.Subclass == 0x06 && intf.Protocol == 0x50 {
				isMassStorage = true
				break
			}
		}
		break
	}
	b.mu.RUnlock()
	if selected == nil {
		return TransferCompletion{}, fmt.Errorf("endpoint 0x%02x is not in the active configuration", address)
	}
	// Do not hold the bridge state lock while waiting for USB/IP. Interrupt-IN
	// requests can remain pending indefinitely while a HID device is idle; an
	// EP0 control request must still be able to acquire the write lock.
	in := address&0x80 != 0
	if selected.TransferType == "isochronous" {
		return b.transferIsochronous(ctx, *selected, address, data, length, 0)
	}
	if selected.TransferType == "interrupt" {
		return b.session.TransferDetailedWithInterval(ctx, uint32(address&0xf), in, [8]byte{}, data, length, selected.USBIPInterval)
	}
	if isMassStorage && selected.TransferType == "bulk" {
		if !in {
			b.mscMu.Lock()
			pending := b.mscPrefetchedRead != nil
			b.mscMu.Unlock()
			if pending {
				return TransferCompletion{}, fmt.Errorf("unexpected OUT transfer while a split BOT READ is pending")
			}
			if read, ok := splitMassStorageReadCBW(data); ok {
				completion, handled, splitErr := b.prefetchSplitMassStorageRead(ctx, address, read)
				if handled || splitErr != nil {
					return completion, splitErr
				}
			}
		} else {
			if completion, handled, fallbackErr := b.takePrefetchedMSRead(address, length); handled || fallbackErr != nil {
				return completion, fallbackErr
			}
		}
	}
	completion, err := b.session.TransferDetailed(ctx, uint32(address&0xf), in, [8]byte{}, data, length)
	if isMassStorage && selected.TransferType == "bulk" && os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
		traceMassStorageBOT(address, data, length, completion, err)
	}
	return completion, err
}

type massStorageReadCBW struct {
	cbw        []byte
	tag        uint32
	transfer   uint32
	lba        uint64
	blocks     uint32
	blockBytes uint32
	opcode     byte
}

func splitMassStorageReadCBW(data []byte) (massStorageReadCBW, bool) {
	if len(data) != 31 || binary.LittleEndian.Uint32(data[0:4]) != 0x43425355 ||
		data[12] != 0x80 || data[13] != 0 || data[14] == 0 || data[14] > 16 {
		return massStorageReadCBW{}, false
	}
	opcode := data[15]
	cdb := data[15 : 15+int(data[14])]
	if opcode != 0x28 && opcode != 0x88 {
		return massStorageReadCBW{}, false
	}
	lba, blocks, ok := scsiBlockRange(opcode, cdb)
	transfer := binary.LittleEndian.Uint32(data[8:12])
	if !ok || blocks < 2 || transfer <= maxMassStorageReadChunk || transfer%blocks != 0 {
		return massStorageReadCBW{}, false
	}
	blockBytes := transfer / blocks
	if blockBytes == 0 || blockBytes > maxMassStorageReadChunk || transfer > 16<<20 {
		return massStorageReadCBW{}, false
	}
	if blockBytes != 512 && blockBytes != 1024 && blockBytes != 2048 && blockBytes != 4096 {
		return massStorageReadCBW{}, false
	}
	if opcode == 0x28 && lba+uint64(blocks) > uint64(^uint32(0))+1 {
		return massStorageReadCBW{}, false
	}
	return massStorageReadCBW{cbw: append([]byte(nil), data...), tag: binary.LittleEndian.Uint32(data[4:8]),
		transfer: transfer, lba: lba, blocks: blocks, blockBytes: blockBytes, opcode: opcode}, true
}

// For devices that time out on one large BOT data phase, translate a READ(10/16)
// into consecutive smaller SCSI reads. Each physical command gets its own CBW,
// data phase, and CSW; the virtual device still sees one original command/data/CSW.
func (b *DeviceBridge) prefetchSplitMassStorageRead(ctx context.Context, endpointOut uint8, read massStorageReadCBW) (TransferCompletion, bool, error) {
	blocksPerChunk := uint32(maxMassStorageReadChunk) / read.blockBytes
	if blocksPerChunk == 0 || blocksPerChunk >= read.blocks {
		return TransferCompletion{}, false, nil
	}
	endpointIn := endpointOut | 0x80
	data := make([]byte, 0, read.transfer)
	remaining := read.blocks
	lba := read.lba
	chunkIndex := uint32(0)

	b.mscMu.Lock()
	defer b.mscMu.Unlock()
	if b.mscPrefetchedRead != nil {
		return TransferCompletion{}, true, fmt.Errorf("BOT READ data/status from prior command is still pending")
	}
	for remaining > 0 {
		count := min(blocksPerChunk, remaining)
		chunkBytes := count * read.blockBytes
		cbw := append([]byte(nil), read.cbw...)
		tag := read.tag + chunkIndex + 1
		binary.LittleEndian.PutUint32(cbw[4:8], tag)
		binary.LittleEndian.PutUint32(cbw[8:12], chunkBytes)
		cdb := cbw[15 : 15+int(cbw[14])]
		if read.opcode == 0x28 {
			binary.BigEndian.PutUint32(cdb[2:6], uint32(lba))
			binary.BigEndian.PutUint16(cdb[7:9], uint16(count))
		} else {
			binary.BigEndian.PutUint64(cdb[2:10], lba)
			binary.BigEndian.PutUint32(cdb[10:14], count)
		}
		sent, err := b.session.TransferDetailed(ctx, uint32(endpointOut&0x0f), false, [8]byte{}, cbw, uint32(len(cbw)))
		if err != nil {
			return TransferCompletion{}, true, fmt.Errorf("split READ_10/16 chunk CBW at LBA %d: %w", lba, err)
		}
		if sent.ActualLength != uint32(len(cbw)) {
			return TransferCompletion{}, true, fmt.Errorf("short split READ_10/16 CBW at LBA %d: %d bytes: %w", lba, sent.ActualLength, io.ErrShortWrite)
		}
		part, err := b.session.TransferDetailed(ctx, uint32(endpointIn&0x0f), true, [8]byte{}, nil, chunkBytes)
		if err != nil {
			return TransferCompletion{}, true, fmt.Errorf("split READ_10/16 data at LBA %d: %w", lba, err)
		}
		if part.ActualLength != chunkBytes || uint32(len(part.Data)) != chunkBytes {
			return TransferCompletion{}, true, fmt.Errorf("short split READ_10/16 at LBA %d: got %d of %d bytes", lba, part.ActualLength, chunkBytes)
		}
		data = append(data, part.Data...)
		csw, err := b.session.TransferDetailed(ctx, uint32(endpointIn&0x0f), true, [8]byte{}, nil, 13)
		if err != nil {
			return TransferCompletion{}, true, fmt.Errorf("split READ_10/16 CSW at LBA %d: %w", lba, err)
		}
		if len(csw.Data) < 13 || binary.LittleEndian.Uint32(csw.Data[:4]) != 0x53425355 ||
			binary.LittleEndian.Uint32(csw.Data[4:8]) != tag || binary.LittleEndian.Uint32(csw.Data[8:12]) != 0 || csw.Data[12] != 0 {
			return TransferCompletion{}, true, fmt.Errorf("invalid split READ_10/16 CSW at LBA %d: %x", lba, csw.Data)
		}
		lba += uint64(count)
		remaining -= count
		chunkIndex++
	}
	b.mscPrefetchedRead = &massStorageRead{tag: read.tag, data: data}
	if os.Getenv("VCOM_USBIP_TRACE_CI") != "" {
		fmt.Fprintf(os.Stderr, "USBIP_MSC_READ_SPLIT lba=%d blocks=%d bytes=%d chunks=%d chunkBytesMax=%d result=success\n",
			read.lba, read.blocks, read.transfer, chunkIndex, maxMassStorageReadChunk)
	}
	return TransferCompletion{ActualLength: 31}, true, nil
}

func (b *DeviceBridge) takePrefetchedMSRead(address uint8, length uint32) (TransferCompletion, bool, error) {
	b.mscMu.Lock()
	defer b.mscMu.Unlock()
	if b.mscPrefetchedRead == nil {
		return TransferCompletion{}, false, nil
	}
	read := b.mscPrefetchedRead
	if address&0x80 == 0 {
		return TransferCompletion{}, true, fmt.Errorf("unexpected OUT transfer while a split BOT READ is pending")
	}
	if read.offset == uint32(len(read.data)) {
		if length < 13 {
			return TransferCompletion{}, true, fmt.Errorf("BOT CSW request is too short: %d bytes", length)
		}
		csw := make([]byte, 13)
		binary.LittleEndian.PutUint32(csw[:4], 0x53425355)
		binary.LittleEndian.PutUint32(csw[4:8], read.tag)
		b.mscPrefetchedRead = nil
		return TransferCompletion{Data: csw, ActualLength: 13}, true, nil
	}
	if read.offset >= uint32(len(read.data)) {
		return TransferCompletion{}, false, nil
	}
	count := min(length, uint32(len(read.data))-read.offset)
	start := read.offset
	read.offset += count
	return TransferCompletion{Data: append([]byte(nil), read.data[start:read.offset]...), ActualLength: count}, true, nil
}

// traceMassStorageBOT records BOT command/status progress without logging any
// block data. It is enabled by the app's existing USB/IP debug switch.
func traceMassStorageBOT(address uint8, outbound []byte, requested uint32, completion TransferCompletion, err error) {
	in := address&0x80 != 0
	if !in && len(outbound) >= 31 && binary.LittleEndian.Uint32(outbound[:4]) == 0x43425355 {
		cdb := byte(0)
		var lba uint64
		var blocks uint32
		rangeKnown := false
		if outbound[14] > 0 && outbound[14] <= 16 && 15+int(outbound[14]) <= len(outbound) {
			cdb = outbound[15]
			cdbBytes := outbound[15 : 15+int(outbound[14])]
			lba, blocks, rangeKnown = scsiBlockRange(cdb, cdbBytes)
		}
		rangeText := "lba=na blocks=na"
		if rangeKnown {
			rangeText = fmt.Sprintf("lba=%d blocks=%d", lba, blocks)
		}
		fmt.Fprintf(os.Stderr, "USBIP_MSC_BOT stage=CBW endpoint=0x%02x tag=%d cdb=0x%02x command=%s lun=%d expected=%d directionIn=%t %s outBytes=%d err=%v\n",
			address, binary.LittleEndian.Uint32(outbound[4:8]), cdb, scsiCommandName(cdb), outbound[13],
			binary.LittleEndian.Uint32(outbound[8:12]), outbound[12]&0x80 != 0, rangeText, len(outbound), err)
		return
	}
	if in && len(completion.Data) >= 13 && binary.LittleEndian.Uint32(completion.Data[:4]) == 0x53425355 {
		fmt.Fprintf(os.Stderr, "USBIP_MSC_BOT stage=CSW endpoint=0x%02x tag=%d status=%d residue=%d actual=%d requested=%d err=%v\n",
			address, binary.LittleEndian.Uint32(completion.Data[4:8]), completion.Data[12],
			binary.LittleEndian.Uint32(completion.Data[8:12]), completion.ActualLength, requested, err)
		return
	}
	stage := "DATA_OUT"
	if in {
		stage = "DATA_IN_OR_CSW_WAIT"
	}
	fmt.Fprintf(os.Stderr, "USBIP_MSC_BOT stage=%s endpoint=0x%02x requested=%d actual=%d err=%v\n",
		stage, address, requested, completion.ActualLength, err)
}

func scsiBlockRange(opcode byte, cdb []byte) (uint64, uint32, bool) {
	switch opcode {
	case 0x28, 0x2a: // READ(10), WRITE(10)
		if len(cdb) < 10 {
			return 0, 0, false
		}
		return uint64(binary.BigEndian.Uint32(cdb[2:6])), uint32(binary.BigEndian.Uint16(cdb[7:9])), true
	case 0x88, 0x8a: // READ(16), WRITE(16)
		if len(cdb) < 16 {
			return 0, 0, false
		}
		return binary.BigEndian.Uint64(cdb[2:10]), binary.BigEndian.Uint32(cdb[10:14]), true
	default:
		return 0, 0, false
	}
}

func scsiCommandName(opcode byte) string {
	switch opcode {
	case 0x00:
		return "TEST_UNIT_READY"
	case 0x03:
		return "REQUEST_SENSE"
	case 0x12:
		return "INQUIRY"
	case 0x1a:
		return "MODE_SENSE_6"
	case 0x1e:
		return "PREVENT_ALLOW_MEDIUM_REMOVAL"
	case 0x25:
		return "READ_CAPACITY_10"
	case 0x28:
		return "READ_10"
	case 0x2a:
		return "WRITE_10"
	case 0x35:
		return "SYNCHRONIZE_CACHE_10"
	case 0x5a:
		return "MODE_SENSE_10"
	case 0x88:
		return "READ_16"
	case 0x8a:
		return "WRITE_16"
	default:
		return "UNKNOWN"
	}
}

// IsPersistentInterruptInput reports whether an endpoint is an interrupt-IN
// endpoint whose host-controller read is expected to remain pending until the
// device produces data. HID devices commonly have no report to send while idle.
func (b *DeviceBridge) IsPersistentInterruptInput(address uint8) bool {
	b.mu.RLock()
	defer b.mu.RUnlock()
	for _, ep := range b.plan.Endpoints {
		if ep.Address == address && ep.TransferType == "interrupt" && address&0x80 != 0 &&
			b.alternates[ep.Interface] == ep.AlternateSetting {
			return true
		}
	}
	return false
}

// TransferIsochronousDetailed forwards one native isochronous service
// opportunity, preserving the frame number supplied by the host controller.
func (b *DeviceBridge) TransferIsochronousDetailed(ctx context.Context, address uint8, data []byte, length, startFrame uint32) (TransferCompletion, error) {
	b.mu.RLock()
	if !b.configured {
		b.mu.RUnlock()
		return TransferCompletion{}, fmt.Errorf("device is not configured")
	}
	for _, ep := range b.plan.Endpoints {
		if ep.Address == address && b.alternates[ep.Interface] == ep.AlternateSetting {
			if ep.TransferType != "isochronous" {
				b.mu.RUnlock()
				return TransferCompletion{}, fmt.Errorf("endpoint is not isochronous")
			}
			if (address&0x80 != 0 && len(data) != 0) || (address&0x80 == 0 && uint32(len(data)) != length) {
				b.mu.RUnlock()
				return TransferCompletion{}, fmt.Errorf("endpoint payload does not match direction/length")
			}
			b.mu.RUnlock()
			return b.transferIsochronous(ctx, ep, address, data, length, startFrame)
		}
	}
	b.mu.RUnlock()
	return TransferCompletion{}, fmt.Errorf("endpoint 0x%02x is not in the active configuration", address)
}

func (b *DeviceBridge) transferIsochronous(ctx context.Context, ep EndpointPlan, address uint8, data []byte, length, startFrame uint32) (TransferCompletion, error) {
	if length == 0 {
		return TransferCompletion{}, fmt.Errorf("zero-length isochronous transfer")
	}
	packet := IsoPacket{Offset: 0, Length: length}
	return b.session.IsochronousTransferDetailed(ctx, uint32(address&0xf), address&0x80 != 0,
		data, length, startFrame, ep.USBIPInterval, []IsoPacket{packet})
}
