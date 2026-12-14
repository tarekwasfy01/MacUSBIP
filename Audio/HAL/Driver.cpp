// MacUSBIP virtual full-duplex Core Audio endpoint.
// Original MacUSBIP code: BSD-2-Clause. HAL boilerplate uses libASPL (MIT).
#include <aspl/Driver.hpp>
#include <CoreAudio/AudioServerPlugIn.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#include <algorithm>
#include <array>
#include <cstring>
#include <memory>

namespace {
constexpr UInt32 kSampleRate = 48000;
// Match the MOTU M4's four-channel input and output topology. Keeping the HAL
// endpoint stereo silently dropped inputs 3/4 and duplicated outputs 1/2.
constexpr UInt32 kChannels = 4;
constexpr UInt16 kAppInputPort = 38760;  // relay -> virtual microphone
constexpr UInt16 kAppOutputPort = 38761; // virtual speakers -> relay

class AudioHandler final : public aspl::ControlRequestHandler, public aspl::IORequestHandler {
public:
    AudioHandler() {
        // Keep the HAL microphone bridge available as soon as Core Audio loads
        // the driver. USB/IP input starts before a recording client necessarily
        // opens the virtual input stream; binding only in OnStartIO made the
        // first UDP write fail with ECONNREFUSED and tore down the whole attach.
        socket_ = ::socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (socket_ < 0) return;
        int flags = fcntl(socket_, F_GETFL, 0);
        if (flags < 0 || fcntl(socket_, F_SETFL, flags | O_NONBLOCK) < 0) {
            ::close(socket_); socket_ = -1; return;
        }
        sockaddr_in local{};
        local.sin_family = AF_INET;
        local.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        local.sin_port = htons(kAppInputPort);
        if (::bind(socket_, reinterpret_cast<sockaddr*>(&local), sizeof(local)) < 0) {
            ::close(socket_); socket_ = -1; return;
        }
        destination_.sin_family = AF_INET;
        destination_.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        destination_.sin_port = htons(kAppOutputPort);
    }

    ~AudioHandler() override { if (socket_ >= 0) ::close(socket_); }

    OSStatus OnStartIO() override {
        return socket_ >= 0 ? kAudioHardwareNoError : kAudioHardwareUnspecifiedError;
    }

    void OnStopIO() override {}

    void OnReadClientInput(const std::shared_ptr<aspl::Client>&,
        const std::shared_ptr<aspl::Stream>&, Float64, Float64,
        void* bytes, UInt32 bytesCount) override {
        std::memset(bytes, 0, bytesCount);
        if (socket_ < 0) return;
        // Keep packet remainders between callbacks; one non-blocking socket
        // read per callback bounds work on Core Audio's realtime thread.
        auto* out = static_cast<UInt8*>(bytes);
        UInt32 copied = 0;
        if (pendingOffset_ < pendingSize_) {
            copied = std::min(bytesCount, pendingSize_ - pendingOffset_);
            std::memcpy(out, pending_.data() + pendingOffset_, copied);
            pendingOffset_ += copied;
            if (pendingOffset_ == pendingSize_) pendingOffset_ = pendingSize_ = 0;
        }
        if (copied < bytesCount && pendingSize_ == 0) {
            const auto n = ::recv(socket_, pending_.data(), pending_.size(), MSG_DONTWAIT);
            if (n > 0) {
                pendingSize_ = static_cast<UInt32>(n);
                const UInt32 amount = std::min(bytesCount - copied, pendingSize_);
                std::memcpy(out + copied, pending_.data(), amount);
                copied += amount;
                pendingOffset_ = amount;
                if (pendingOffset_ == pendingSize_) pendingOffset_ = pendingSize_ = 0;
            }
        }
    }

    void OnWriteMixedOutput(const std::shared_ptr<aspl::Stream>&,
        Float64, Float64, const void* bytes, UInt32 bytesCount) override {
        if (socket_ >= 0 && bytesCount <= 60000) {
            (void)::sendto(socket_, bytes, bytesCount, MSG_DONTWAIT,
                reinterpret_cast<sockaddr*>(&destination_), sizeof(destination_));
        }
    }
private:
    int socket_ = -1;
    std::array<UInt8, 65536> pending_{};
    UInt32 pendingOffset_ = 0;
    UInt32 pendingSize_ = 0;
    sockaddr_in destination_{};
};

std::shared_ptr<aspl::Driver> CreateDriver() {
    auto context = std::make_shared<aspl::Context>();
    aspl::DeviceParameters params;
    params.Name = "MacUSBIP Audio";
    params.Manufacturer = "MacUSBIP";
    params.SampleRate = kSampleRate;
    params.ChannelCount = kChannels;
    params.DeviceUID = "com.tarekwasfy.usbip.audio.device";
    params.ModelUID = "com.tarekwasfy.usbip.audio";
    params.EnableMixing = true;
    auto device = std::make_shared<aspl::Device>(context, params);
    aspl::StreamParameters format;
    format.Direction = aspl::Direction::Input;
	format.Format.mFormatID = kAudioFormatLinearPCM;
	format.Format.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    format.Format.mSampleRate = kSampleRate;
    format.Format.mChannelsPerFrame = kChannels;
	format.Format.mBitsPerChannel = 16;
	format.Format.mBytesPerFrame = kChannels * sizeof(SInt16);
	format.Format.mBytesPerPacket = kChannels * sizeof(SInt16);
	format.Format.mFramesPerPacket = 1;
    auto input = device->AddStreamWithControlsAsync(format);
    format.Direction = aspl::Direction::Output;
    auto output = device->AddStreamWithControlsAsync(format);

    auto handler = std::make_shared<AudioHandler>();
    device->SetControlHandler(handler);
    device->SetIOHandler(handler);
    auto plugin = std::make_shared<aspl::Plugin>(context);
    plugin->AddDevice(device);
    return std::make_shared<aspl::Driver>(context, plugin);
}
}

extern "C" __attribute__((visibility("default"))) void* MacUSBIPAudioEntryPoint(CFAllocatorRef, CFUUIDRef typeUUID) {
    if (!CFEqual(typeUUID, kAudioServerPlugInTypeUUID)) return nullptr;
    static std::shared_ptr<aspl::Driver> driver = CreateDriver();
    return driver->GetReference();
}
