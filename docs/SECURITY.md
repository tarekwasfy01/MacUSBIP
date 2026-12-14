# Security notes

## Network protocol

USB/IP does not provide encryption, peer authentication, or access control. A reachable server can let a remote peer control the exported USB device. Do not expose TCP port 3240 to the public internet. Use a trusted LAN or a separately secured network tunnel.

## Privileged sharing daemon

The optional sharing daemon runs as root so it can capture USB devices and listen for USB/IP clients. macOS requests administrator approval when the service is registered or started. Sharing may temporarily release the host Mac's driver and gives the remote client exclusive ownership of the device.

## Core Audio HAL plugin

System-audio mode installs the bundled MacUSBIP HAL plugin in the system audio plugin directory and restarts Core Audio. The plugin exposes audio endpoints and exchanges PCM with the app over loopback UDP. It is removed when the session stops; a previously installed MacUSBIP plugin is preserved and restored. Only install signed builds from a trusted source.

## Signing material

Never commit .p12, .key, .p8, provisioning profiles, private SSH keys, API tokens, passwords, or generated keychains. The public Developer ID app may embed its authorized distribution profile. Do not add a separate development profile or release credentials to source control.

## Reporting a vulnerability

Do not post exploit details, private logs, credentials, or device serial numbers in a public issue. Contact the repository owner privately first. If private GitHub vulnerability reporting is enabled, use that channel.
