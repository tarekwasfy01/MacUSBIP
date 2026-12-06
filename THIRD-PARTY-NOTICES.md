# Third-party notices

- `Server/usbipd-peer/` is distributed under the MIT License reproduced in `Server/usbipd-peer/LICENSE` (copyright Jonathan Beri, 2026).
- `internal/usbipclient/wire.go`, `speed.go`, their associated upstream vector tests, and adapted test vectors derive from `jiegec/usbip`, MIT. The copyright and license are retained in the source files and `licenses/jiegec-usbip-MIT.txt`.
- `internal/usbipclient/status.go` adapts status conversion from `vadimgrn/usbip-win2`, BSD-2-Clause. Its copyright and license are retained in the source and `licenses/usbip-win2-BSD-2-Clause.txt`.
- Go runtime license and patent notices are in `licenses/Go-LICENSE.txt` and `licenses/Go-PATENTS.txt`. No third-party Go modules are required by the current `go.mod`.
- The app uses Apple system frameworks including SwiftUI, Foundation, IOKit, and IOUSBHost. They are provided by macOS and are not redistributed here.

The `LICENSE` at the repository root applies to original MacUSBIP source outside the separately licensed subtree/files listed above. Linux USB/IP and other upstream repositories consulted during research are not included in this repository or linked into the app.
