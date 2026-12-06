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

The original HID attach test was run with a Development signature and a Development provisioning profile on two registered Macs. A separate Developer ID provisioning profile has since been generated with `ProvisionsAllDevices` and `com.apple.developer.usb.host-controller-interface`, and is embedded in the locally signed universal build. Do not check either provisioning profile into source control.

The Developer ID app and installer have trusted Apple timestamps and the app signature verifies locally. Notarization and HID attach on a clean Mac are still pending. Keep the binary release in draft until both are complete.

## Release status

The source can be published under the licenses in this repository. A public binary release must state its HCI entitlement status and must not include the Development profile. Do not describe the alpha as tested on arbitrary Macs until a clean install/attach test succeeds on a Mac not limited by the Development profile.
