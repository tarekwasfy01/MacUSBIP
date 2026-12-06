# Contributing

## Before opening a pull request

- Keep the feature scope consistent with [the alpha support matrix](docs/ALPHA.md).
- Run `go test ./...` and `./scripts/build.sh` on macOS 14 or newer.
- For changes to device attach or sharing, include the device class, Mac model,
  macOS version, and whether a development HCI profile was used. Remove USB
  serial numbers and private network details from logs.
- Preserve the license headers in source files and update
  [third-party notices](THIRD-PARTY-NOTICES.md) when adding upstream code.
- Never submit signing keys, provisioning profiles, keychain exports, SSH
  credentials, or raw user debug bundles.

## Scope expectations

USB audio, isochronous transfers, and mass storage are outside the current alpha
scope. Changes that claim support for them need hardware-backed results and
updated documentation before the claim is added.
