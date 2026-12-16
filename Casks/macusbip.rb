cask "macusbip" do
  version "0.1.58"
  sha256 "8e385bbdcaac65d98fe84c6edc20785a89d20860ab6d4564cc24743db531fcc7"

  url "https://github.com/tarekwasfy01/MacUSBIP/releases/download/v#{version}/MacUSBIP-#{version}.pkg"
  name "MacUSBIP"
  desc "Open-source USB/IP client and server with HAL audio and USB storage"
  homepage "https://github.com/tarekwasfy01/MacUSBIP"

  depends_on macos: :sonoma

  pkg "MacUSBIP-#{version}.pkg"
  generated_script "uninstall-macusbip.sh", content: <<~SH
    #!/bin/sh
    set -eu

    /bin/launchctl bootout system/com.tarekwqasfy.usbip.rootserver >/dev/null 2>&1 || true
    /bin/rm -f "/Library/LaunchDaemons/com.tarekwqasfy.usbip.rootserver.plist"
    /bin/rm -rf "/Library/Application Support/USBIPMac"
    /bin/rm -rf "/Applications/USBIP Client.app"
    /bin/rm -rf "/Applications/USBIP Client Universal.app"
  SH

  uninstall quit:    "com.tarekwqasfy.usbip",
            script:  {
              executable: "uninstall-macusbip.sh",
              sudo:       true,
            },
            pkgutil: "com.tarekwqasfy.usbip"

  caveats <<~EOS
    The installer adds a privileged USB/IP sharing helper and will ask macOS for administrator approval.
    Eject remote storage volumes and stop active audio sessions before uninstalling.
    USB/IP traffic is unencrypted and unauthenticated. Use a trusted network or secure tunnel.
  EOS
end
