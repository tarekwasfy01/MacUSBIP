# USB audio transport

MacUSBIP supports a tested Mac-to-Mac USB Audio Class path using USB/IP and a temporary Core Audio HAL plugin. The virtual device is created on the receiving Mac; the original USB audio interface remains attached to the host Mac and is claimed exclusively while exported.

## Signal path

- Playback: macOS Core Audio → MacUSBIP virtual speakers → loopback PCM bridge → USB/IP isochronous OUT → remote USB audio device.
- Capture: remote USB audio device → USB/IP isochronous IN → loopback PCM bridge → MacUSBIP virtual microphone → macOS Core Audio applications.

The local bridge between the HAL callbacks and the Go transport uses loopback UDP ports 38760 and 38761. USB/IP remains the transport between the two Macs. The HAL callbacks use nonblocking socket operations and fixed-size PCM buffers.

## Tested configuration

The tested device is a MOTU M4 using USB Audio Class 2 at 48 kHz with four input and four output channels. The negotiated USB endpoints in the hardware test were input endpoint 0x81 and output endpoint 0x01. The test confirmed a stable attach, ongoing transfers on both isochronous endpoints, zero reported IOKit transfer errors, and a short playback tone arriving at the HAL-to-USB/IP relay.

This is a hardware-specific compatibility result, not a guarantee for every interface, sample format, endpoint layout, USB hub, or network. USB mass storage uses a separate BOT/SCSI path; see the hardware test record.

## HAL lifecycle

When the user starts System audio, MacUSBIP:

1. Copies its signed HAL plugin to the system HAL plugin directory after macOS administrator authorization.
2. Restarts Core Audio and waits for the virtual four-channel device.
3. Saves and selects the MacUSBIP virtual output.
4. Starts the USB/IP import and both audio directions.
5. On stop or stream loss, detaches USB/IP, removes the temporary plugin, restarts Core Audio, and restores the previous output device.

The plugin binds its input relay socket when Core Audio loads it. This avoids starting USB/IP input transfers before the virtual microphone has opened its audio stream.

A prior MacUSBIP HAL bundle is preserved and restored during replacement/removal. Unrelated HAL plugins are not modified. If macOS prevents automatic cleanup, use the app's System audio stop action again after restarting the app; do not remove another vendor's HAL plugin.

## Development tests

The Go tests cover USB Audio Class 1/2 descriptor selection, endpoint and packet sizing, configuration requests, PCM conversion, and the USB/IP isochronous OUT write path with a fake endpoint. These tests complement real-device testing; they do not simulate Core Audio's realtime scheduling, physical analog input/output, or every device firmware.
