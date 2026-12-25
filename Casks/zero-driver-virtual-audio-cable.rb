cask "zero-driver-virtual-audio-cable" do
  version "0.1.0"
  sha256 "dad252507e66af04198c5df64181b6529b7d1ae2d9005e5bc51559acb00db228"

  url "https://github.com/tarekwasfy01/Zero-Driver-Virtual-Audio-Cable-for-Mac/releases/download/v#{version}/Zero-Driver.Virtual.Audio.Cable.for.Mac-#{version}.pkg"
  name "Zero-Driver Virtual Audio Cable for Mac"
  desc "Local Core Audio loopback cable with virtual playback and recording endpoints"
  homepage "https://github.com/tarekwasfy01/Zero-Driver-Virtual-Audio-Cable-for-Mac"

  depends_on macos: ">= :sonoma"

  pkg "Zero-Driver.Virtual.Audio.Cable.for.Mac-#{version}.pkg"

  uninstall pkgutil: "com.tarekwasfy.zerodrivervirtualaudiocable.pkg",
            delete:  "/Applications/Zero-Driver Virtual Audio Cable for Mac.app"

  caveats <<~EOS
    On first launch, enable Zero-Driver Virtual Audio Cable for Mac under
    System Settings → Privacy & Security → Screen & System Audio Recording
    → Only System Audio Recording, then quit and reopen the app.
  EOS
end
