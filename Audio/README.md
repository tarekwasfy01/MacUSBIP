# MacUSBIP Audio

MacUSBIP routes system output through a virtual Core Audio device to USB audio OUT and routes USB audio IN back to the virtual microphone over USB/IP isochronous transfers. macOS routes system sound into the MacUSBIP virtual output, which the app selects when audio streaming starts.

## Current state

`HAL/Driver.cpp` defines a full-duplex four-channel virtual HAL device using the vendored `libASPL` framework. Its realtime callback sends interleaved 48 kHz signed 16-bit PCM over nonblocking loopback UDP port 38761. USB/IP isochronous OUT carries that output to the device; USB/IP isochronous IN is converted and sent to the virtual microphone over port 38760. Four-channel devices such as MOTU M4 preserve channels 1–4 independently.

The Connect page's **System audio** action installs the bundled HAL driver under `/Library/Audio/Plug-Ins/HAL` using a macOS administrator prompt, restarts Core Audio, waits for the virtual device, selects it as the system output, and starts both USB audio directions. If an older MacUSBIP bundle exists, setup moves it to a named backup and restores it when the session stops; unrelated HAL bundles are never overwritten. Stopping or losing the remote USB audio device restores the output device that was active before, removes the temporary HAL driver, and restarts Core Audio; macOS asks for administrator authorization for those system changes. The relay supports UAC1/UAC2 PCM at 48 kHz, mono through four channels, and 16/24/32-bit sample formats when the device descriptors expose usable isochronous endpoints. The MOTU M4's 24-bit input/output samples use four-byte USB subslots and map all four channels independently. The USB audio device remains an exclusive USB/IP import while streaming.

The callback uses fixed 48 kHz, four-channel, signed 16-bit interleaved PCM. USB/IP remains the transport to the remote USB audio device; only the local Core Audio boundary uses loopback UDP. Do not add USB/IP framing, locks, logging, allocation-heavy work, or network connections to realtime HAL callbacks.

Build the local HAL driver with `./Audio/build-hal.sh`. The app build scripts include and sign the driver in the app bundle. The application installs it only when the user starts system audio and macOS authorizes the administrator prompt. If automatic removal cannot run, uninstall manually:

```sh
osascript -e 'do shell script "rm -rf /Library/Audio/Plug-Ins/HAL/MacUSBIPAudio.driver && launchctl kickstart -k system/com.apple.audio.coreaudiod" with administrator privileges'
```

Automated tests verify UAC1/UAC2 descriptor selection, packet sizing, configuration requests, local UDP PCM ingestion, four-channel sample conversion, and exact PCM bytes in a fake USB/IP isochronous OUT endpoint. They do not prove physical USB headset compatibility, USB isochronous IN behavior on every host, or uninterrupted realtime playback. Test on a development Mac before distribution.

## Upstream attribution

HAL object model and framework source are from `gavv/libASPL`, vendored at commit `633e0f70203edd87d320fc5a3cae901e1363aac5`. The MIT license and Apple sample-code notices are retained in `ThirdParty/libASPL/` and `licenses/`.
