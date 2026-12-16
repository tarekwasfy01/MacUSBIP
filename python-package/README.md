# macusbip

Install the MacUSBIP macOS app and privileged sharing helper from Python. The package embeds the MacUSBIP 0.1.58 release PKG in a `ditto` ZIP. It verifies both the ZIP and extracted PKG against pinned SHA-256 digests, then launches Apple's Installer. The PKG bytes stay unchanged, preserving the app bundle, provisioning profile, entitlements, and signatures embedded in the release package.

The Python wrapper does not edit or re-sign the PKG. macOS Installer performs the system installation and its own security checks. The installer asks for administrator authorization when required.

## Requirements

- macOS 14 or newer
- Python 3.9 or newer
- Apple command-line tools (`pkgutil`, `xcrun`, `ditto`)
- Network access to PyPI for `pip install`

## Install MacUSBIP

```sh
python3 -m pip install macusbip
macusbip
```

`pip install` installs the Python files. Run `macusbip` afterward to start the PKG installer and approve the macOS administrator prompt. Pip does not execute privileged installers as a package installation side effect.

The installer CLI supports:

```sh
macusbip              # verify bundled bytes, then launch Apple's installer
macusbip install      # same as the default action
macusbip verify       # check pinned hashes and report Apple's signature/staple results
python3 -m macusbip   # same CLI
```

The Python wrapper never asks for or stores your Mac password. macOS presents the authorization dialog.

## MacUSBIP app CLI

After installing the PKG, the app's CLI uses the same Go USB/IP engine as the GUI. Set a shell variable for the app executable and inspect its built-in help:

```sh
USBIP="/Applications/USBIP Client.app/Contents/MacOS/USBIPMac"
"$USBIP" --usbip-cli help
```

App CLI commands use the `--usbip-cli` prefix. Add `--debug` to supported commands for detailed transfer diagnostics. Logs can contain device identifiers and network addresses; review them before sharing.

### Discover and inspect devices

| Command | Effect |
| --- | --- |
| `local [--debug]` | List locally connected USB devices, IDs, sharing state, and share eligibility. |
| `shared [--debug]` | List locally selected devices for sharing. |
| `discover [--debug]` | Scan eligible local IPv4 subnets for USB/IP servers on port 3240. |
| `list <host:port> [--debug]` | List devices exported by a remote server. |
| `inspect <host:port> <busID> [--debug]` | Temporarily import a device to inspect USB descriptors and its attach plan. |

```sh
"$USBIP" --usbip-cli local
"$USBIP" --usbip-cli discover
"$USBIP" --usbip-cli list 192.168.1.20:3240
"$USBIP" --usbip-cli inspect 192.168.1.20:3240 20-2
```

### Share devices and control the server

| Command | Effect |
| --- | --- |
| `share <local-id> [--debug]` | Select a local device for sharing, using the ID from `local`. |
| `unshare <local-id> [--debug]` | Remove a device from the share selection. |
| `admin-server start [port]` | Start the installed privileged LaunchDaemon. Port defaults to 3240. macOS requests administrator approval. |
| `admin-server stop [port]` | Stop the installed daemon with administrator approval. |
| `admin-server status [port]` | Check whether the port is listening and the helper is installed. |
| `serve [port] [--debug]` | Run a foreground USB/IP server with the current process privileges. Stop it with Ctrl+C. |
| `daemon-serve` | Internal LaunchDaemon entry point configured by the installer. |

For normal sharing, use the installed helper and `admin-server`. A foreground server may lack permission to capture a device. Do not start two servers on the same port.

```sh
"$USBIP" --usbip-cli share 20-2
"$USBIP" --usbip-cli admin-server start 3240
"$USBIP" --usbip-cli admin-server status 3240
```

### Attach USB devices and start audio

| Command | Effect |
| --- | --- |
| `attach <host:port> <busID[,busID...]> [--debug]` | Attach one or more remote devices. The process remains active until Ctrl+C, which detaches them. |
| `audio-start <host:port> <busID> [--debug]` | Install the HAL plugin, route system audio, and start USB/IP audio. Keep this process running. Ctrl+C stops it and restores audio. |
| `audio-status` | Show audio status in the current CLI process. A separate process cannot inspect the GUI's in-memory session. |
| `audio-stop` | Stop audio in the current process and remove its MacUSBIP HAL installation. Prefer Ctrl+C in the process that started audio. |

```sh
"$USBIP" --usbip-cli attach 192.168.1.20:3240 20-2 --debug
# Eject any mounted volume in Finder before pressing Ctrl+C.
```

For audio, use `audio-start` or the GUI's **System audio** action. Do not run generic USB attach for the same audio device. HAL installation and removal require administrator approval and restart Core Audio.

### Preferences and logs

| Command | Effect |
| --- | --- |
| `config show` | Show saved settings and selected shared devices. |
| `config set-address <host:port>` | Save the default remote address. |
| `config set-port <port>` | Save the server port. Restart the server to apply it. |
| `config set-debug on\|off` | Save the debug-logging preference. |
| `logs` | Print recent USB/IP system logs. |

The Activity view can export a debug log. Review device IDs and addresses before posting logs publicly.

### Optional remote control

The control listener accepts bearer-token requests. It defaults to listening on network interfaces and uses plain HTTP. Prefer `--control-loopback` with an authenticated SSH tunnel. Do not expose it to the internet or send tokens over an untrusted network. Store a private token in a file with at least 32 random bytes and owner-only permissions.

| Command | Effect |
| --- | --- |
| `control <token-file> [control-port] [usbip-port] [--debug] [--control-loopback]` | Start the control listener and a USB/IP server. Defaults are 3241 and the saved USB/IP port. Stop with Ctrl+C. |
| `remote <url> <token-file> status\|logs\|devices\|shared\|settings\|server-status` | Read the matching control endpoint. |
| `remote <url> <token-file> address <host:port>` | Update the remote-address preference. |
| `remote <url> <token-file> share\|unshare <local-id>` | Change a device's share selection. |
| `remote <url> <token-file> debug on\|off` | Change debug logging. |
| `remote <url> <token-file> port <port>` | Change the saved USB/IP port. |
| `remote <url> <token-file> server-start\|server-restart [port]` | Start or restart the control process's USB/IP server. |
| `remote <url> <token-file> server-stop` | Stop that server. |

The control listener manages its own foreground server. It is not a general shell and does not control attachments held in the GUI's memory.

### Troubleshooting

- If `list` fails, check the host's server status, port, firewall, and local-network permission.
- If attach succeeds but Finder does not show a disk, inspect Disk Utility and the debug log. USB enumeration can finish before SCSI discovery or filesystem mounting.
- For a storage timeout, stop the attachment safely and reconnect the drive before retrying. Avoid repeated writes to an unstable device.
- For audio, check the selected Core Audio output and stream status. Stop the audio session to restore the previous output.

## Compatibility and security

MacUSBIP targets macOS 14 or newer on Apple silicon and Intel Macs. Hardware compatibility depends on device descriptors and macOS support. The project has tested Mac-to-Mac USB storage mounting and file operations with Udisk 2.0, and USB audio transport with a MOTU M4 at 48 kHz using four input and four output channels. These results do not guarantee compatibility with every USB drive or audio interface.

USB/IP traffic is unauthenticated and unencrypted. Use a trusted local network or a secure tunnel. Do not mount or write the same storage device on both Macs, and eject mounted storage before detaching it.

## License and project links

The Python wrapper is distributed under the BSD 2-Clause License, included as `LICENSE` in the wheel and source archive. The embedded PKG remains the original MacUSBIP release artifact. See the [main repository](https://github.com/tarekwasfy01/MacUSBIP), [full project CLI documentation](https://github.com/tarekwasfy01/MacUSBIP/blob/main/docs/CLI.md), and [third-party notices](https://github.com/tarekwasfy01/MacUSBIP/blob/main/THIRD-PARTY-NOTICES.md).
