# Changelog

## 0.1.58 — 2026-12-15

- Restore whole bulk-OUT host transfers and retain bounded mass-storage reads.
- Forward no-data SCSI commands to the device and preserve real command status. Clear cached BOT state after reset or configuration changes.
- Add BOT regression tests and an isolated USB/IP RAM-disk wire round trip.
- Improve server setup recovery and distinguish active USB bridges from confirmed filesystem mounts in the GUI.
- Document the cross-Mac Udisk 2.0 GUI smoke test and the complete CLI.
- Retain the HAL-based Mac-to-Mac audio path tested with MOTU M4 at 48 kHz.

## 0.1.57 — 2026-12-15 (test candidate)

- Keep packet-sized host-pipe splitting limited to mass-storage bulk-IN reads. Bulk-OUT writes remain a single host-pipe request, restoring the behavior from the known-good 0.1.56 path after packet-split writes were followed by intermittent BOT CSW timeouts in cross-Mac testing.
- The updated host helper and client still need a fresh laptop test; this candidate is not a release build.

## 0.1.56 — 2026-12-15

- Limit packet-sized host-pipe splitting to USB mass-storage bulk-IN data. Keep bulk-OUT BOT payloads, including SCSI writes, in one host-pipe transfer; the 0.1.55 new-host test showed a write payload succeeded but its following CSW stalled when writes were packet-split.
- Verified the signed 0.1.56 client and installed 0.1.56 host helper locally with Udisk 2.0: Finder mount remained stable for over 8 minutes, two 1 MiB write/copy/hash/delete cycles passed, and 263 BOT CSWs completed without transfer errors. Cross-Mac storage testing remains outstanding.
- Validate the fix with the physical Udisk and the production client/server path before cross-Mac testing.

## 0.1.55 — 2026-12-14

- Cache the USB mass-storage `GET_MAX_LUN` result per attached bridge. The physical Udisk answered the initial query with LUN 0, but a later repeat timed out and tore down an otherwise working session; repeated queries now reuse the real initial result.
- Add regression coverage proving a repeated `GET_MAX_LUN` does not send another control transfer to a peer that may hang.
- Notarized universal client passed same-Mac HCI testing: Udisk 2.0 mounted in Finder, and temporary 128 KiB and 1 MiB write/read/copy/hash/delete tests passed. The locally installed 0.1.55 root server also passed a 1 MiB file test. Long-duration stability of the new helper and cross-Mac behavior remain under test.

## 0.1.54 — 2026-12-14

- Split USB mass-storage `READ(10)` and `READ(16)` commands larger than 2 KiB into sequential SCSI commands of at most 2 KiB, then return one combined data phase and matching CSW to the virtual device. This also splits 4 KiB reads, which the physical Udisk test showed can stall at specific LBAs.
- Preserve real media data; each subcommand, data phase, and CSW is verified before completing the original read.
- Verified the 12-sector Udisk READ at LBA 2048 through the production Go USB/IP bridge: physical 8-sector and 4-sector reads completed and the combined 6144-byte response had a successful CSW.
- After a native 4 KiB read timed out at LBA 3400, repeated the same physical read 100 times through the production Go USB/IP bridge with 2 KiB chunks; all chunks and matching CSWs completed. The next signed-HCI attach still needs hardware verification.
- Confirmed native HCI enumeration, exFAT Finder mount, and a read-only directory listing on the physical Udisk 2.0 using the 0.1.54 working-tree app's CLI attach path. A later 4 KiB read at LBA 3400 timed out and caused macOS to unmount the device; this is the reason for reducing the split size to 2 KiB. Cross-Mac and sustained-transfer behavior remain unverified.

## 0.1.53 — 2026-12-14

- Split host-side USB mass-storage bulk data into endpoint-packet-sized I/O requests while preserving one USB/IP transfer and BOT data phase. Testing showed this improves reads up to 4 KiB, but larger data phases can still stall.
- Keep `INQUIRY`, capacity discovery, and media reads/writes on the real device path; no SCSI payload data is fabricated.
- Include host-side packet size, chunk count, actual length, and IOKit result in storage diagnostics.

## 0.1.52 — 2026-12-14

- Clarify in the Connect view that a running USB/IP bridge does not prove macOS registered a disk or mounted a Finder volume.
- Change the connection count to report active USB bridges, avoiding a false implication that storage is mounted.
- Confirm the client BOT/SCSI-to-Finder path with the volatile loopback RAM disk: macOS registered and mounted it, and a 1 KiB write/read check passed.
- Physical Udisk transfer still requires the sharing Mac to return the SCSI `INQUIRY` data phase; the old host's current response is incomplete.

## 0.1.51 — 2026-12-14

- Extend the narrow BOT CSW fallback to `TEST_UNIT_READY` as well as `PREVENT ALLOW MEDIUM REMOVAL`, because the old laptop server accepted the first TUR CBW but did not complete its CSW.
- Keep `INQUIRY`, capacity discovery, and all media reads and writes on the real USB/IP path.
- GUI attach status continues to distinguish USB enumeration from a Finder mount.

## 0.1.50 — 2026-12-14

- Add a narrowly scoped Bulk-Only Transport fallback for `PREVENT ALLOW MEDIUM REMOVAL`, which was hanging during Mac-to-Mac storage discovery. The command carries no media data; MacUSBIP returns a matching successful CSW locally so later capacity and block commands can continue over USB/IP.
- Keep storage transport shared by GUI and CLI, and make the GUI distinguish USB enumeration from Finder volume mounting.
- Add regression coverage for the synthetic BOT CSW path.

## 0.1.49 — 2026-12-14

### Added
- Mac-to-Mac USB Audio Class transport through a virtual Core Audio HAL plugin.
- Four-channel input and output mapping for MOTU M4 at 48 kHz.
- Automatic installation, Core Audio registration, default-output routing, and removal of the temporary HAL plugin.
- Full-duplex audio bridge: HAL output to USB/IP isochronous OUT, and USB/IP isochronous IN to the virtual microphone.
- Universal, Developer ID signed and Apple-notarized app and installer.

### Fixed
- Bind the HAL input relay socket when the plugin loads, before USB/IP input streaming begins. This prevents an early connection-refused error from terminating attach.
- Resolve the previous audio output by its device UID after the HAL plugin is removed and Core Audio restarts.
- Keep package installation successful when launchd bootstrap is unavailable during the installer postinstall phase.

### Verified
- MOTU M4 enumeration and 4-in/4-out 48 kHz audio profile.
- Sustained live attach and isochronous USB transfers with zero reported transfer or IOKit errors during the observed smoke-test interval.
- A short low-level test tone reached the HAL-to-USB/IP relay while the attach remained active.

### Limitations
- USB mass storage is not supported.
- Audio compatibility is hardware- and descriptor-dependent; the tested audio interface is the MOTU M4.
- USB/IP traffic is not encrypted or authenticated.
