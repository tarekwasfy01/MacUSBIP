#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOUSBHost/IOUSBHost.h>
#import <IOUSBHost/AppleUSBDescriptorParsing.h>

static IOReturn USBIPErrorCode(NSError *error) {
    return error ? (IOReturn)error.code : kIOReturnError;
}

void *usbip_host_interface_create(io_service_t service, int32_t *status) {
    NSError *error = nil;
    IOUSBHostInterface *interface = [[IOUSBHostInterface alloc]
        initWithIOService:service
        options:IOUSBHostObjectInitOptionsNone
        queue:nil
        error:&error
        interestHandler:nil];
    if (!interface) {
        if (status) *status = USBIPErrorCode(error);
        return NULL;
    }
    if (status) *status = kIOReturnSuccess;
    return (__bridge_retained void *)interface;
}

void *usbip_host_pipe_create(void *interfaceObject, uint8_t address, int32_t *status) {
    IOUSBHostInterface *interface = (__bridge IOUSBHostInterface *)interfaceObject;
    NSError *error = nil;
    IOUSBHostPipe *pipe = [interface copyPipeWithAddress:address error:&error];
    if (!pipe) {
        if (status) *status = USBIPErrorCode(error);
        return NULL;
    }
    if (status) *status = kIOReturnSuccess;
    return (__bridge_retained void *)pipe;
}

int32_t usbip_host_device_configure(void *deviceObject, uint16_t configurationValue) {
    IOUSBHostDevice *device = (__bridge IOUSBHostDevice *)deviceObject;
    NSError *error = nil;
    // Keep the captured device's class drivers from matching while it is leased
    // to the USB/IP client. In particular, matching Mass Storage here can let
    // IOUSBMassStorageDriver reclaim and mount the device on the exporting Mac.
    BOOL ok = [device configureWithValue:configurationValue matchInterfaces:NO error:&error];
    return ok ? kIOReturnSuccess : USBIPErrorCode(error);
}

int32_t usbip_host_interface_set_alternate(void *interfaceObject, uint16_t alternateSetting) {
    IOUSBHostInterface *interface = (__bridge IOUSBHostInterface *)interfaceObject;
    NSError *error = nil;
    BOOL ok = [interface selectAlternateSetting:alternateSetting error:&error];
    return ok ? kIOReturnSuccess : USBIPErrorCode(error);
}

int32_t usbip_host_pipe_transfer_type(void *pipeObject) {
    IOUSBHostPipe *pipe = (__bridge IOUSBHostPipe *)pipeObject;
    const IOUSBHostIOSourceDescriptors *descriptors = pipe.descriptors;
    return descriptors ? (int32_t)(descriptors->descriptor.bmAttributes & 0x03) : -1;
}

int32_t usbip_host_pipe_max_packet_size(void *pipeObject) {
    IOUSBHostPipe *pipe = (__bridge IOUSBHostPipe *)pipeObject;
    const IOUSBHostIOSourceDescriptors *descriptors = pipe.descriptors;
    if (!descriptors) return -1;
    return (int32_t)(descriptors->descriptor.wMaxPacketSize & 0x07ff);
}

int32_t usbip_host_interface_endpoint_type(void *interfaceObject, uint8_t address) {
    IOUSBHostInterface *interface = (__bridge IOUSBHostInterface *)interfaceObject;
    const IOUSBConfigurationDescriptor *configuration = interface.configurationDescriptor;
    const IOUSBInterfaceDescriptor *current = interface.interfaceDescriptor;
    if (!configuration || !current) return -1;
    const IOUSBEndpointDescriptor *endpoint = NULL;
    while ((endpoint = IOUSBGetNextEndpointDescriptor(configuration, current,
                (const IOUSBDescriptorHeader *)endpoint))) {
        if (endpoint->bEndpointAddress == address)
            return endpoint->bmAttributes & 0x03;
    }
    return -1;
}

int32_t usbip_host_pipe_abort(void *pipeObject) {
    IOUSBHostPipe *pipe = (__bridge IOUSBHostPipe *)pipeObject;
    NSError *error = nil;
    BOOL ok = [pipe abortWithOption:IOUSBHostAbortOptionSynchronous error:&error];
    return ok ? kIOReturnSuccess : USBIPErrorCode(error);
}

int32_t usbip_host_device_control(void *deviceObject,
                                  uint8_t requestType,
                                  uint8_t request,
                                  uint16_t value,
                                  uint16_t index,
                                  uint16_t length,
                                  void *buffer,
                                  uint32_t timeoutMilliseconds,
                                  uint32_t *transferred) {
    IOUSBHostDevice *device = (__bridge IOUSBHostDevice *)deviceObject;
    NSMutableData *data = length ? [NSMutableData dataWithLength:length] : nil;
    if (length && buffer && !(requestType & 0x80)) {
        memcpy(data.mutableBytes, buffer, length);
    }

    IOUSBDeviceRequest setup = {0};
    setup.bmRequestType = requestType;
    setup.bRequest = request;
    setup.wValue = value;
    setup.wIndex = index;
    setup.wLength = length;
    NSUInteger actual = 0;
    NSError *error = nil;
    BOOL languageIDListRequest = requestType == 0x80 && request == 6 &&
                                 (value >> 8) == 3 && (value & 0xff) == 0 &&
                                 index == 0 && length >= 2 && data != nil;
    BOOL ok = [device sendDeviceRequest:setup
                                   data:data
                       bytesTransferred:&actual
                      completionTimeout:(NSTimeInterval)timeoutMilliseconds / 1000.0
                                  error:&error];

    // Some devices return a malformed STRING descriptor zero (language IDs).
    // macOS then repeats string requests using the first two string characters
    // as a LANGID and never issues SET_CONFIGURATION. If the reply is not a
    // structurally valid language-ID list, provide the USB-standard English
    // (US) LANGID so enumeration can proceed. String descriptors themselves
    // continue to be fetched from the device using that LANGID.
    // GET_DESCRIPTOR(String 0) only discovers the language IDs used by the
    // optional string descriptors. This flash device does not reliably answer
    // it; IOKit can surface that as different transport errors depending on the
    // host-controller path. Fall back for this exact request on any failure,
    // while leaving every other control request's status untouched.
    BOOL languageIDFallback = languageIDListRequest && (!ok || actual < 2);
    if (ok && languageIDListRequest && actual >= 2) {
        const uint8_t *bytes = data.bytes;
        BOOL valid = bytes[0] >= 4 && bytes[0] <= actual &&
                     (bytes[0] & 1) == 0 && bytes[1] == 3;
        BOOL hasPlausibleLanguageID = NO;
        if (valid) {
            for (NSUInteger offset = 2; offset + 1 < bytes[0]; offset += 2) {
                uint16_t languageID = (uint16_t)bytes[offset] |
                                      ((uint16_t)bytes[offset + 1] << 8);
                if (languageID >= 0x0400 && languageID <= 0x0c00) {
                    hasPlausibleLanguageID = YES;
                    break;
                }
            }
        }
        if (!valid || !hasPlausibleLanguageID) {
            languageIDFallback = YES;
        }
    }
    if (languageIDFallback) {
        // This device returns its strings for LANGID 0x0409 but does not answer
        // GET_DESCRIPTOR(String 0). Supply the standard four-byte English
        // language list so the importing host does not loop on a failed lookup.
        uint8_t fallback[] = {0x04, 0x03, 0x09, 0x04};
        [data replaceBytesInRange:NSMakeRange(0, data.length)
                         withBytes:fallback length:sizeof(fallback)];
        actual = sizeof(fallback);
        ok = YES;
        error = nil;
        NSLog(@"USBIP_HOST_STRING_ZERO_FALLBACK result=success langID=0x0409");
    }
    if (transferred) *transferred = (uint32_t)actual;
    if (ok && length && buffer && (requestType & 0x80) && actual) {
        memcpy(buffer, data.bytes, MIN(actual, length));
    }
    return ok ? kIOReturnSuccess : USBIPErrorCode(error);
}

int32_t usbip_host_pipe_transfer(void *pipeObject,
                                 void *buffer,
                                 uint32_t length,
                                 uint32_t timeoutMilliseconds,
                                 uint8_t isInterrupt,
                                 uint8_t isIn,
                                 uint32_t *transferred) {
    IOUSBHostPipe *pipe = (__bridge IOUSBHostPipe *)pipeObject;
    NSMutableData *data = length ? [NSMutableData dataWithLength:length] : nil;
    if (length && buffer && !isIn) memcpy(data.mutableBytes, buffer, length);
    NSUInteger actual = 0;
    NSError *error = nil;
    NSTimeInterval timeout = isInterrupt ? 0 : (NSTimeInterval)timeoutMilliseconds / 1000.0;
    BOOL ok = [pipe sendIORequestWithData:data
                         bytesTransferred:&actual
                        completionTimeout:timeout
                                    error:&error];
    if (transferred) *transferred = (uint32_t)actual;
    if (ok && length && buffer && isIn && actual) memcpy(buffer, data.bytes, MIN(actual, length));
    return ok ? kIOReturnSuccess : USBIPErrorCode(error);
}

// Submit a complete isochronous packet batch and return only after IOUSBHostPipe
// has completed it. IOUSBHostPipe's synchronous isochronous API owns the frame
// list and data until completion; the generic sendIORequestWithData overload is
// for bulk/interrupt and must not be used for isochronous endpoints.
int32_t usbip_host_pipe_iso_transfer(void *pipeObject,
                                     void *buffer,
                                     const uint32_t *packetLengths,
                                     uint32_t packetCount,
                                     uint32_t bufferLength,
                                     uint64_t firstFrameNumber,
                                     uint32_t *actualLengths,
                                     int32_t *packetStatuses) {
    if (!pipeObject || !buffer || !packetLengths || !actualLengths || !packetStatuses ||
        packetCount == 0 || packetCount > 1024) return kIOReturnBadArgument;

    IOUSBHostPipe *pipe = (__bridge IOUSBHostPipe *)pipeObject;
    NSUInteger totalLength = 0;
    for (uint32_t i = 0; i < packetCount; i++) {
        if (packetLengths[i] == 0 || totalLength > bufferLength || packetLengths[i] > bufferLength - totalLength) return kIOReturnBadArgument;
        totalLength += packetLengths[i];
    }
    if (totalLength != bufferLength) return kIOReturnBadArgument;

    NSMutableData *data = [NSMutableData dataWithBytes:buffer length:totalLength];
    IOUSBHostIsochronousFrame *frames = calloc(packetCount, sizeof(*frames));
    if (!frames) return kIOReturnNoMemory;
    NSUInteger offset = 0;
    for (uint32_t i = 0; i < packetCount; i++) {
        frames[i].status = kIOReturnInvalid;
        frames[i].requestCount = packetLengths[i];
        frames[i].completeCount = 0;
        offset += packetLengths[i];
    }

    NSError *error = nil;
    BOOL ok = [pipe sendIORequestWithData:data
                                frameList:frames
                           frameListCount:packetCount
                         firstFrameNumber:firstFrameNumber
                                    error:&error];
    NSUInteger packetOffset = 0;
    IOReturn aggregate = ok ? kIOReturnSuccess : USBIPErrorCode(error);
    for (uint32_t i = 0; i < packetCount; i++) {
        actualLengths[i] = frames[i].completeCount;
        packetStatuses[i] = frames[i].status;
        packetOffset += packetLengths[i];
        if (frames[i].status != kIOReturnSuccess && aggregate == kIOReturnSuccess) {
            aggregate = frames[i].status;
        }
    }
    if (ok && packetOffset == totalLength) memcpy(buffer, data.bytes, totalLength);
    free(frames);
    return aggregate;
}

void usbip_host_object_destroy(void *object) {
    if (object) CFBridgingRelease(object);
}
