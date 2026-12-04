# USB/IP Client for macOS

A native SwiftUI client for importing devices exported by a USB/IP server. Enter a server address, refresh its exported devices, select devices, and attach or detach them through macOS `IOUSBHostControllerInterface`.

## Requirements

- macOS 14 or newer
- Xcode command line tools and Go
- Apple provisioning profile and signing identity with `com.apple.developer.usb.host-controller-interface` for device attachment

The USB host-controller entitlement is managed by Apple. The source can be built without signing for development, but macOS device attachment requires an authorized profile and signature. Local entitlement access does not imply App Store approval.

## Build

```sh
./scripts/build.sh
```

To sign with an authorized development identity:

```sh
SIGN_IDENTITY="SHA-1 identity" ./scripts/build.sh
```

The app is emitted at `build/USBIP Client.app`. Run it, enter `host:3240` (or the server's configured port), select **Refresh**, then select devices and choose **Attach selected**. USB/IP does not encrypt or authenticate this connection. Use a trusted network.

## Scope

This first app provides USB/IP device listing, attach, and detach. macOS enumerates imported devices and binds available system class drivers. Device-class compatibility depends on descriptors, endpoints, and the macOS driver stack. CDC serial devices may appear as `/dev/cu.*`. Audio, printers, storage, and other classes need separate interoperability validation.

The initial UI attaches devices from one server at a time because they share one native macOS host-controller session. Detach all devices before changing servers.

## Licensing

Original app and engine code are BSD-2-Clause. Adapted USB/IP protocol code retains its MIT notice. The USB/IP status conversion retains its upstream BSD-2-Clause notice. Go runtime notices are supplied under `licenses/`. See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
