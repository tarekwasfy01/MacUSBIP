#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOUSBHost/IOUSBHost.h>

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
    BOOL ok = [device sendDeviceRequest:setup
                                   data:data
                       bytesTransferred:&actual
                      completionTimeout:(NSTimeInterval)timeoutMilliseconds / 1000.0
                                  error:&error];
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

void usbip_host_object_destroy(void *object) {
    if (object) CFBridgingRelease(object);
}
