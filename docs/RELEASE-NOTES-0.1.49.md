# MacUSBIP 0.1.49

Mac-to-Mac USB/IP audio transport is now included through a temporary Core Audio HAL plugin. This release's tested MOTU M4 path uses USB Audio Class 2 at 48 kHz with four input and four output channels.

## Highlights

- Full-duplex audio: macOS playback is routed to USB/IP isochronous OUT; remote USB audio input is routed to a virtual Core Audio microphone.
- The HAL plugin opens its UDP input bridge when loaded, preventing USB input from failing before a recording app opens the virtual microphone.
- Audio start/stop installs and removes the HAL plugin with administrator authorization and restores the previous audio output.
- The GUI and diagnostic CLI use the same Go USB/IP and audio paths.
- Universal arm64 and x86_64 app and installer; Developer ID signed, notarized, and stapled.

## Verification

A live MOTU M4 smoke test confirmed stable attach, ongoing transfers on isochronous endpoints 0x81 and 0x01, and zero reported transfer/IOKit errors in the observed interval. A short 440 Hz test tone reached the HAL-to-USB/IP audio relay.

## Limitations

USB mass storage remains unsupported. Audio compatibility is verified for the MOTU M4 only; other devices, endpoints, and sample formats need their own hardware tests. USB/IP is not encrypted or authenticated.
