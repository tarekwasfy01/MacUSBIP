# Security notes

## Network protocol

USB/IP does not provide encryption, peer authentication, or access control. A reachable server may let a remote peer control the USB device being shared. Do not expose TCP port 3240 to the public internet. Use only a trusted LAN or a separately secured network tunnel.

## Privileged sharing daemon

The optional sharing daemon runs as root so it can capture USB devices and listen for USB/IP clients. macOS requests administrator approval when the service is first registered. Share only devices you intend to hand to another machine; the local Mac's driver can be detached during the lease.

## Signing material

Never commit `.p12`, `.key`, `.p8`, provisioning profiles, private SSH keys, API tokens, or generated keychain files. Release signing credentials should be accessed from a local protected keychain and notarization credentials from a local notarytool keychain profile. Public release artifacts must not embed the restricted Development profile.

## Reporting a vulnerability

Do not post exploit details, private logs, credentials, or device serial numbers in a public issue. Contact the repository owner privately first. If private GitHub vulnerability reporting is enabled, use that channel.
