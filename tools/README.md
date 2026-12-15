# USB/IP storage diagnostics

`usbip-scsi-ramdisk.py` runs a loopback-only USB/IP mass-storage target. Its
16 MiB backing image is volatile RAM. It starts with an MBR partition and a
FAT16 volume named `MACUSBIP`, so macOS should mount it in Finder automatically
when the client attaches `sim-1`.

Start the target:

```sh
python3 tools/usbip-scsi-ramdisk.py --port 34240
```

In a second terminal, attach it using the MacUSBIP CLI:

```sh
"/Applications/USBIP Client.app/Contents/MacOS/USBIPMac" \
  --usbip-cli attach 127.0.0.1:34240 sim-1 --debug
```

The volume should appear at `/Volumes/MACUSBIP`. Writes only affect the
simulator process and disappear when it exits. Run its image/BOT checks with:

```sh
python3 tools/test_usbip_scsi_ramdisk.py
```

This verifies the guest-side USB/IP, enumeration, filesystem mount, and file
I/O path. It does not substitute for testing the physical device's USB host
pipe, which must be checked separately.

To exercise the Go USB/IP bridge against a separate loopback simulator process,
including a RAM-only write and a multi-block readback, run from the project root:

```sh
MACUSBIP_SIMULATOR_TEST=1 go test ./internal/usbipclient -run TestRAMDiskWireRoundTrip -count=1
```

This test does not create a native macOS device or verify a Finder mount.
