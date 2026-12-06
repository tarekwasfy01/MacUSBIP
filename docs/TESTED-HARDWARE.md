# Hardware test record

## HID mouse — pass on registered development Macs

- Host: laptop USB/IP server, device `20-1`.
- Device: Logitech USB Optical Mouse, VID `046d`, PID `c077`.
- Client: local universal app signed with Apple Development identity and the authorized HCI Development profile.
- Result: USB device/configuration/HID report descriptors completed; CLI printed `ATTACH_READY`; local I/O Registry showed `USB Optical Mouse` as an active `IOUSBHostDevice` and the matching `IOHIDDevice`.
- Cleanup: the client was stopped with Ctrl+C and detached cleanly.
- Scope: this proves enumeration for this mouse and this profile-covered client Mac. It does not prove all HID reports/devices or public Developer ID distribution.

## USB mass storage — fail; excluded

- Host: laptop USB/IP server, Udisk 2.0, device `20-2`.
- Result: device/configuration descriptors transferred, but the client did not enumerate a storage device/volume. The host log showed `GET_MAX_LUN` returning `kIOReturnNotResponding`; the client reported `-71` and timed out.
- Status: excluded from alpha. Do not attach storage devices with this release.

## Audio and isochronous transfers

Not tested and out of scope for alpha.
