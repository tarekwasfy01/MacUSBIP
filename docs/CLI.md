# CLI reference

The CLI is part of the installed app and uses the same Go USB/IP engine as the GUI. Set a shell variable for the executable first.

```sh
USBIP="/Applications/USBIP Client.app/Contents/MacOS/USBIPMac"
"$USBIP" --usbip-cli help
```

Commands below take the `--usbip-cli` prefix. Add `--debug` where shown to record detailed USB/IP transfer diagnostics. Debug output can contain device identifiers and network addresses. Review logs before sharing them.

## Discover and inspect

| Command | Effect |
| --- | --- |
| `local [--debug]` | List locally connected USB devices, IDs, sharing state and whether each can be shared. |
| `shared [--debug]` | List locally selected device IDs. |
| `discover [--debug]` | Scan eligible local IPv4 subnets for USB/IP servers on port 3240. |
| `list <host:port> [--debug]` | Read the remote exported-device list. |
| `inspect <host:port> <busID> [--debug]` | Import temporarily to inspect USB descriptors and the attachment plan. |

Example

```sh
"$USBIP" --usbip-cli local
"$USBIP" --usbip-cli list 192.168.1.20:3240
"$USBIP" --usbip-cli inspect 192.168.1.20:3240 20-2
```

## Share and server control

| Command | Effect |
| --- | --- |
| `share <local-id> [--debug]` | Mark a local device as shared using the ID from `local`. |
| `unshare <local-id> [--debug]` | Remove that selection. |
| `admin-server start [port]` | Start the installed privileged LaunchDaemon. Defaults to 3240. macOS requests administrator approval. |
| `admin-server stop [port]` | Stop the installed daemon with administrator approval. |
| `admin-server status [port]` | Check whether the local port is listening and the helper is installed. |
| `serve [port] [--debug]` | Run a foreground USB/IP server with the current process privileges. Stop with Ctrl+C. |
| `daemon-serve` | Internal LaunchDaemon entry point. The installer configures it. |

For normal sharing, use the PKG-installed helper and `admin-server`. A foreground server may lack permission to capture a device. Avoid running two servers on the same port.

```sh
"$USBIP" --usbip-cli share 20-2
"$USBIP" --usbip-cli admin-server start 3240
"$USBIP" --usbip-cli admin-server status 3240
```

## Attach and audio

| Command | Effect |
| --- | --- |
| `attach <host:port> <busID[,busID...]> [--debug]` | Attach one or more remote USB devices. The process stays active until Ctrl+C, which detaches them. |
| `audio-start <host:port> <busID> [--debug]` | Install the HAL plugin, route system audio and start the USB/IP audio stream. Keep this process running. Ctrl+C stops it and restores audio. |
| `audio-status` | Read audio status in the current CLI process. A separate process does not inspect the GUI's in-memory session. |
| `audio-stop` | Stop audio in the current process and remove the MacUSBIP HAL installation. Prefer Ctrl+C in the process that started audio. |

```sh
"$USBIP" --usbip-cli attach 192.168.1.20:3240 20-2 --debug
# Press Ctrl+C after ejecting any mounted volume in Finder.
```

For audio, use `audio-start` or the GUI's **System audio** action. Do not run generic USB attach for the same audio device. HAL installation and removal require administrator approval and restart Core Audio.

## Preferences and logs

| Command | Effect |
| --- | --- |
| `config show` | Show local saved settings and selected shared devices. |
| `config set-address <host:port>` | Save the default remote address. |
| `config set-port <port>` | Save the default server port. Restart the server to apply it. |
| `config set-debug on\|off` | Save the debug-logging preference. |
| `logs` | Print recent USB/IP system logs. |

The Activity view can export a debug log. Sharing logs may disclose device IDs and addresses. Review them before posting publicly.

## Optional remote control

The control listener accepts bearer-token requests. It defaults to listening on network interfaces and uses plain HTTP. Prefer `--control-loopback` and an authenticated SSH tunnel. Do not expose it to the internet or send tokens over an untrusted network. Create a private token file containing at least 32 bytes and restrict its permissions to the owner.

| Command | Effect |
| --- | --- |
| `control <token-file> [control-port] [usbip-port] [--debug] [--control-loopback]` | Start the control listener and a USB/IP server. Defaults are 3241 and the saved USB/IP port. Stop with Ctrl+C. |
| `remote <url> <token-file> status\|logs\|devices\|shared\|settings\|server-status` | Read the corresponding control endpoint. |
| `remote <url> <token-file> address <host:port>` | Update the remote address preference. |
| `remote <url> <token-file> share\|unshare <local-id>` | Change a device's sharing selection. |
| `remote <url> <token-file> debug on\|off` | Change debug logging. |
| `remote <url> <token-file> port <port>` | Change the saved USB/IP port. |
| `remote <url> <token-file> server-start\|server-restart [port]` | Start or restart the control process's USB/IP server. |
| `remote <url> <token-file> server-stop` | Stop that server. |

The control listener manages its own foreground server. It does not provide a general shell or control the GUI's in-memory attachments. Use a trusted, authenticated transport for remote administration.

## Troubleshooting

- If `list` fails, check the host's server status, port, firewall and local-network permission.
- If attach succeeds but Finder does not show a disk, inspect Disk Utility and the debug log. USB enumeration can finish before SCSI discovery or filesystem mounting.
- For a storage timeout, stop the attachment safely, check the host's USB device state and retry after reconnecting the stick if needed. Avoid repeated writes to an unstable device.
- For audio, check the selected Core Audio output and the stream status. Stop the audio session to restore the previous output.
