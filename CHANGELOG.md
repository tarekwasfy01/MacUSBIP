# Changelog

## 0.1.49 — 2026-12-14

### Added
- Mac-to-Mac USB Audio Class transport through a virtual Core Audio HAL plugin.
- Four-channel input and output mapping for MOTU M4 at 48 kHz.
- Automatic installation, Core Audio registration, default-output routing, and removal of the temporary HAL plugin.
- Full-duplex audio bridge: HAL output to USB/IP isochronous OUT, and USB/IP isochronous IN to the virtual microphone.
- Universal, Developer ID signed and Apple-notarized app and installer.

### Fixed
- Bind the HAL input relay socket when the plugin loads, before USB/IP input streaming begins. This prevents an early connection-refused error from terminating attach.
- Resolve the previous audio output by its device UID after the HAL plugin is removed and Core Audio restarts.
- Keep package installation successful when launchd bootstrap is unavailable during the installer postinstall phase.

### Verified
- MOTU M4 enumeration and 4-in/4-out 48 kHz audio profile.
- Sustained live attach and isochronous USB transfers with zero reported transfer or IOKit errors during the observed smoke-test interval.
- A short low-level test tone reached the HAL-to-USB/IP relay while the attach remained active.

### Limitations
- USB mass storage is not supported.
- Audio compatibility is hardware- and descriptor-dependent; the tested audio interface is the MOTU M4.
- USB/IP traffic is not encrypted or authenticated.
