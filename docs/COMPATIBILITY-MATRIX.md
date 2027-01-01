# Compatibility matrix

| Connection | HID | Audio | Mass Storage |
|---|:---:|:---:|:---:|
| Mac → Mac | 🟢 | 🟢 | 🟢 |
| Mac → Linux | 🟢 | 🟢 | 🟢 |
| Linux → Mac | 🟢 | 🟢 | 🟢 |
| Mac → Windows | 🟢 | 🟢 | 🟢 |
| Windows → Mac | 🟢 | 🟢 | 🟢 |

🟢 means at least one successful test for the listed device class. Results are device-specific.

- Linux covers Ubuntu and WSL2. Linux → Mac used emulated USB devices with the Linux USB/IP server.
- Mac → Linux HID passed with Logitech. HyperX registered as an ALSA device for playback and capture. The storage pass was reported for Udisk.
- Mac → Windows HID passed with Logitech using [usbip-win](https://github.com/cezanne/usbip-win) or [usbip-win2](https://github.com/vadimgrn/usbip-win2) with a packet-normalizing relay. HyperX USB output passed with a direct Windows USB/IP probe after a server restart. Udisk passed USB enumeration; a disk read did not complete.
- Windows → Mac used [usbipd-win](https://github.com/dorssel/usbipd-win). Logitech USB transfers and Udisk file write/read passed. HyperX completed short USB audio transfers. Physical playback and capture were not verified.
- Mac → Mac included a successful Udisk read and a local HyperX output test. Repeated storage reads were intermittent.

See [cross-platform test notes](COMPATIBILITY-TESTS.md) and the [hardware test record](TESTED-HARDWARE.md) for the individual runs and limitations.
