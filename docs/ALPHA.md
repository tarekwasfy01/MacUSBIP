# MacUSBIP alpha scope

## Included

- USB/IP discovery, device listing, attach, and detach.
- Native attachment through macOS `IOUSBHostControllerInterface` where Apple authorizes the required HCI entitlement.
- A basic HID validation path. The current hardware record is one Logitech USB Optical Mouse attached from a second Mac and enumerated on the receiving Mac.
- Optional local USB/IP sharing through the app-managed root daemon.

## Not included

- USB audio and other isochronous transfers.
- USB mass storage. The flash drive did not complete enumeration in the latest hardware test; do not use this alpha with disks or flash drives.
- A claim that every HID device or report protocol is compatible.
- End-to-end encryption or peer authentication for USB/IP network traffic.

## Apple entitlement and public binaries

The tested HID attach was run with a Development signature and a Development provisioning profile that includes `com.apple.developer.usb.host-controller-interface` for two registered Macs. The profile is not a public release credential and must not be checked in or attached to a public release.

Developer ID signing and notarization do not themselves grant the HCI entitlement. A public attach-capable binary requires an Apple-authorized Developer ID provisioning profile for this entitlement. Until that is available, a Developer ID build may install and open but cannot be represented as generally able to attach devices.

## Release status

The source can be published under the licenses in this repository. A public binary release must state its HCI entitlement status and must not include the restricted development profile. Do not describe the alpha as generally HID-capable until the distributed signature is verified to carry an Apple-authorized HCI entitlement and a clean install/attach test succeeds on a Mac not limited by the Development profile.
