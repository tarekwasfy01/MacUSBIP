// Copyright (c) 2026 Tarek Wasfy. All rights reserved.
// Capability probe plus experimental persistent virtual-host runtime.
#import <Foundation/Foundation.h>
#import <IOUSBHost/IOUSBHost.h>
#include "host.h"
#import "commands_darwin.h"
#include <string.h>
#include <pthread.h>
#include <stdlib.h>
#include <stdint.h>

static void vcom_host_interest_handler(void *refcon, io_service_t service,
        uint32_t messageType, void *messageArgument) {
    (void)refcon;
    if (messageType == kUSBHostMessageControllerException) {
        // IOKit passes small message arguments inline in the pointer value.
        uintptr_t exception = (uintptr_t)messageArgument;
        NSLog(@"VCOM USB host controller exception type=%lu service=%u",
            (unsigned long)exception, service);
    } else if (getenv("VCOM_USBIP_TRACE_CI")) {
        NSLog(@"VCOM USB host interest message=%08x service=%u",
            messageType, service);
    }
}

int vcom_host_probe(char **output) {
    if (!output) return -1;
    *output = NULL;
    @autoreleasepool {
        IOUSBHostCIMessage messages[2] = {0};
        messages[0].control = IOUSBHostCIMessageControlValid |
            IOUSBHostCIMessageControlNoResponse |
            (IOUSBHostCIMessageTypeControllerCapabilities << IOUSBHostCIMessageControlTypePhase) |
            (1 << IOUSBHostCICapabilitiesMessageControlPortCountPhase);
        messages[0].data0 = (3 << IOUSBHostCICapabilitiesMessageData0CommandTimeoutThresholdPhase) |
            (2 << IOUSBHostCICapabilitiesMessageData0ConnectionLatencyPhase);
        messages[1].control = IOUSBHostCIMessageControlValid |
            IOUSBHostCIMessageControlNoResponse |
            (IOUSBHostCIMessageTypePortCapabilities << IOUSBHostCIMessageControlTypePhase) |
            (1 << IOUSBHostCIPortCapabilitiesMessageControlPortNumberPhase);
        messages[1].data0 = (500/8) << IOUSBHostCIPortCapabilitiesMessageData0MaxPowerPhase;
        NSData *capabilities = [NSData dataWithBytes:messages length:sizeof(messages)];
        NSError *error = nil;
        mach_timebase_info_data_t timebase;
        mach_timebase_info(&timebase);
        uint64_t epoch = mach_absolute_time();
        IOUSBHostControllerInterface *controller = [[IOUSBHostControllerInterface alloc]
            // Match Apple's IOUSBHostControllerInterface.h instantiation
            // example. A zero interrupt rate is not a valid probe config.
            initWithCapabilities:capabilities queue:nil interruptRateHz:1000 error:&error
            commandHandler:^(IOUSBHostControllerInterface *host, IOUSBHostCIMessage command) {
                NSError *responseError = nil;
                if (!vcom_host_command(host, &command, epoch, mach_absolute_time(), timebase, &responseError)) {
                    NSLog(@"VCOM disconnected controller command failed: %@", responseError);
                }
            }
            doorbellHandler:^(IOUSBHostControllerInterface *host,
                IOUSBHostCIDoorbell *doorbells, uint32_t count) {}
            interestHandler:vcom_host_interest_handler];
        BOOL available = controller != nil;
        NSMutableDictionary *result = [@{@"controllerCreated": @(available),
            @"probeOnly": @YES,
            @"serialPortsCreated": @NO,
            @"requiredEntitlement": @"com.apple.developer.usb.host-controller-interface"} mutableCopy];
        if (error) {
            result[@"errorDomain"] = error.domain;
            result[@"errorCode"] = @(error.code);
            result[@"error"] = error.localizedDescription;
            id failureReason = error.userInfo[NSLocalizedFailureReasonErrorKey];
            id debugDescription = error.userInfo[NSDebugDescriptionErrorKey];
            if ([failureReason isKindOfClass:[NSString class]])
                result[@"failureReason"] = failureReason;
            if ([debugDescription isKindOfClass:[NSString class]])
                result[@"debugDescription"] = debugDescription;
            NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
            if ([underlying isKindOfClass:[NSError class]]) {
                result[@"underlyingErrorDomain"] = underlying.domain;
                result[@"underlyingErrorCode"] = @(underlying.code);
                result[@"underlyingError"] = underlying.localizedDescription;
            }
            if ([error.domain isEqualToString:IOUSBHostErrorDomain]) {
                switch ((IOReturn)error.code) {
                    case kIOReturnNotOpen: result[@"errorCodeName"] = @"kIOReturnNotOpen"; break;
                    case kIOReturnNotPermitted: result[@"errorCodeName"] = @"kIOReturnNotPermitted"; break;
                    case kIOReturnNotPrivileged: result[@"errorCodeName"] = @"kIOReturnNotPrivileged"; break;
                    default: break;
                }
            }
        }
        if (controller) [controller destroy];
#if !__has_feature(objc_arc)
        [controller release];
#endif
        NSData *json = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil];
        #if !__has_feature(objc_arc)
        [result release];
#endif
        if (!json) return -1;
        NSString *jsonString = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
        *output = strdup(jsonString.UTF8String);
#if !__has_feature(objc_arc)
        [jsonString release];
#endif
        if (!*output) return -1;
        return available ? 0 : 2;
    }
}

#import "devices_darwin.h"
#import "profile_darwin.h"

typedef struct {
    IOUSBHostControllerInterface *controller;
    VCOMUSBDeviceProfile *profile;
    VCOMHostDeviceRegistry *devices;
    NSMutableDictionary<NSNumber *, VCOMHostDeviceRegistry *> *registriesByPort;
    NSMutableDictionary<NSNumber *, VCOMHostDeviceRegistry *> *registriesByAddress;
    dispatch_queue_t queue;
    uintptr_t goHandle;
    pthread_mutex_t initializationLock;
    pthread_cond_t initializationCondition;
    BOOL initialized;
    BOOL closing;
    NSUInteger portCount;
    NSMutableSet<NSNumber *> *enabledPorts;
    mach_timebase_info_data_t timebase;
    uint64_t epoch;
} VCOMHostRuntime;

static void awaitRuntimeInitialization(VCOMHostRuntime *runtime) {
    pthread_mutex_lock(&runtime->initializationLock);
    while (!runtime->initialized)
        pthread_cond_wait(&runtime->initializationCondition,&runtime->initializationLock);
    pthread_mutex_unlock(&runtime->initializationLock);
}
static void publishRuntimeInitialization(VCOMHostRuntime *runtime) {
    pthread_mutex_lock(&runtime->initializationLock);
    runtime->initialized=YES;
    pthread_cond_broadcast(&runtime->initializationCondition);
    pthread_mutex_unlock(&runtime->initializationLock);
}

static BOOL installRegistryHandlers(VCOMHostRuntime *runtime,
                                   VCOMHostDeviceRegistry *devices,
                                   uintptr_t goHandle) {
#if defined(VCOM_NATIVE_STANDALONE)
    (void)runtime; (void)devices; (void)goHandle;
    return YES;
#else
    BOOL installed=[devices setEndpointReadyHandler:^(NSUInteger endpoint,uint64_t generation){
        goVCOMEndpointReady(goHandle,(uint8_t)endpoint,generation);
    }];
    installed=installed && [devices setEndpointCommandHandler:^BOOL(IOUSBHostCIMessage command,NSUInteger endpoint,uint64_t generation){
        return goVCOMEndpointCommand(goHandle,(uint8_t)endpoint,generation,
                                     command.control,command.data0,command.data1)!=0;
    }];
    installed=installed && [devices setDeviceCommandHandler:^BOOL(IOUSBHostCIMessage command){
        return goVCOMDeviceCommand(goHandle,command.control,command.data0,command.data1)!=0;
    }];
    installed=installed && [devices setNativeEventHandler:^(NSUInteger event,NSUInteger endpoint){
        goVCOMNativeEvent(goHandle,(uint32_t)event,(uint32_t)endpoint);
    }];
    return installed;
#endif
}

static char *jsonError(NSError *error) {
    NSMutableDictionary *body=[@{@"error":error.localizedDescription ?: @"host runtime failed",
                                 @"domain":error.domain ?: @"VCOMHostRuntime",
                                 @"code":@(error.code)} mutableCopy];
    id failureReason=error.userInfo[NSLocalizedFailureReasonErrorKey];
    id debugDescription=error.userInfo[NSDebugDescriptionErrorKey];
    if([failureReason isKindOfClass:[NSString class]])body[@"failureReason"]=failureReason;
    if([debugDescription isKindOfClass:[NSString class]])body[@"debugDescription"]=debugDescription;
    NSError *underlying=error.userInfo[NSUnderlyingErrorKey];
    if([underlying isKindOfClass:[NSError class]]){
        body[@"underlyingErrorDomain"]=underlying.domain;
        body[@"underlyingErrorCode"]=@(underlying.code);
        body[@"underlyingError"]=underlying.localizedDescription;
    }
    NSData *json=[NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if(!json){
#if !__has_feature(objc_arc)
        [body release];
#endif
        return NULL;
    }
    NSString *string=[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    char *result=string ? strdup(string.UTF8String) : NULL;
#if !__has_feature(objc_arc)
    [string release];
    [body release];
#endif
    return result;
}

int vcom_host_runtime_start(const uint8_t *deviceBytes, size_t deviceLength,
                            const uint8_t *configurationBytes, size_t configurationLength,
                            uint32_t usbipSpeed, uint32_t portCount, uintptr_t goHandle,
                            void **output, char **errorJSON) {
    if(output)*output=NULL;if(errorJSON)*errorJSON=NULL;
    if(!output||!deviceBytes||!configurationBytes||deviceLength>4096||configurationLength>65535||
       portCount==0||portCount>15)return -1;
    @autoreleasepool {
        NSError *error=nil;
        NSData *deviceData=[NSData dataWithBytes:deviceBytes length:deviceLength];
        NSData *configurationData=[NSData dataWithBytes:configurationBytes length:configurationLength];
        VCOMUSBDeviceProfile *profile=[[VCOMUSBDeviceProfile alloc] initWithDeviceDescriptor:deviceData configurationDescriptor:configurationData speed:usbipSpeed error:&error];
        if(!profile){if(errorJSON)*errorJSON=jsonError(error);return 1;}
        NSMutableData *capabilityData=[NSMutableData dataWithLength:(portCount+1)*sizeof(IOUSBHostCIMessage)];
        IOUSBHostCIMessage *capabilities=capabilityData.mutableBytes;
        capabilities[0].control=IOUSBHostCIMessageControlValid|IOUSBHostCIMessageControlNoResponse|
            (IOUSBHostCIMessageTypeControllerCapabilities<<IOUSBHostCIMessageControlTypePhase)|
            (portCount<<IOUSBHostCICapabilitiesMessageControlPortCountPhase);
        // Endpoint pause/destroy commands may wait for an outstanding USB/IP
        // interrupt poll to be cancelled and drained. The minimum (2 s)
        // threshold caused AppleUSBUserHCI to raise a fatal CommandTimeout
        // while that cancellation was still in flight, tearing down HID.
        // Use the documented maximum 2^3 = 8 s window for these async commands.
        capabilities[0].data0=(3<<IOUSBHostCICapabilitiesMessageData0CommandTimeoutThresholdPhase)|
            (2<<IOUSBHostCICapabilitiesMessageData0ConnectionLatencyPhase);
        for(uint32_t port=1;port<=portCount;port++){
            capabilities[port].control=IOUSBHostCIMessageControlValid|IOUSBHostCIMessageControlNoResponse|
                (IOUSBHostCIMessageTypePortCapabilities<<IOUSBHostCIMessageControlTypePhase)|
                (port<<IOUSBHostCIPortCapabilitiesMessageControlPortNumberPhase);
            capabilities[port].data0=(500/8)<<IOUSBHostCIPortCapabilitiesMessageData0MaxPowerPhase;
        }
        VCOMHostRuntime *runtime=calloc(1,sizeof(*runtime));if(!runtime)return -1;
        pthread_mutex_init(&runtime->initializationLock,NULL);
        pthread_cond_init(&runtime->initializationCondition,NULL);
        runtime->profile=profile;
        runtime->portCount=portCount;
        runtime->goHandle=goHandle;
        runtime->queue=dispatch_queue_create("com.tarek.VirtualSerialPortCables.host", DISPATCH_QUEUE_SERIAL);
        if(!runtime->queue){
#if !__has_feature(objc_arc)
            [profile release];
#endif
            pthread_cond_destroy(&runtime->initializationCondition);pthread_mutex_destroy(&runtime->initializationLock);
            free(runtime);return -1;
        }
        runtime->timebase=(mach_timebase_info_data_t){0};mach_timebase_info(&runtime->timebase);runtime->epoch=mach_absolute_time();
        runtime->controller=[[IOUSBHostControllerInterface alloc] initWithCapabilities:capabilityData queue:runtime->queue interruptRateHz:1000 error:&error
            commandHandler:^(IOUSBHostControllerInterface *host,IOUSBHostCIMessage command){
                awaitRuntimeInitialization(runtime);
                if(runtime->closing)return;
                BOOL trace = getenv("VCOM_USBIP_TRACE_CI") != NULL;
                if(trace) NSLog(@"VCOM CI[%p] command type=%u control=%08x data0=%08x data1=%016llx",
                    host,(unsigned)IOUSBHostCIMessageTypeFromMessage(&command),command.control,command.data0,(unsigned long long)command.data1);
                NSError *commandError=nil;
                NSMutableDictionary *ports=[NSMutableDictionary dictionary];
                NSMutableDictionary *addresses=[NSMutableDictionary dictionary];
                for(NSNumber *number in runtime->enabledPorts){
                    VCOMHostDeviceRegistry *registered=runtime->registriesByPort[number];
                    if(registered){
                        ports[number]=registered;
                        addresses[@(registered.deviceAddress)]=registered;
                    }
                }
                BOOL handled=vcom_host_command_with_registries(host,&command,runtime->epoch,mach_absolute_time(),runtime->timebase,
                    runtime->portCount,ports,addresses,&commandError);
                if(trace) NSLog(@"VCOM CI[%p] command handled=%d error=%@",host,handled,commandError);
                if(!handled)
                    NSLog(@"VCOM host command failed: %@",commandError);
            }
            doorbellHandler:^(IOUSBHostControllerInterface *host,IOUSBHostCIDoorbell *bells,uint32_t count){
                awaitRuntimeInitialization(runtime);
                if(runtime->closing)return;
                for(uint32_t i=0;i<count;i++){
                    NSError *doorbellError=nil;
                    NSUInteger address=(bells[i]&IOUSBHostCIDoorbellDeviceAddress)>>IOUSBHostCIDoorbellDeviceAddressPhase;
                    VCOMHostDeviceRegistry *devices=runtime->registriesByAddress[@(address)];
                    BOOL enabled=devices && [runtime->enabledPorts containsObject:@(devices.rootPort)];
                    BOOL handled=enabled && [devices handleDoorbell:bells[i] error:&doorbellError];
                    if(!handled&&doorbellError)NSLog(@"VCOM doorbell failed: %@",doorbellError);
                }
            }
            interestHandler:vcom_host_interest_handler];
        if(!runtime->controller){publishRuntimeInitialization(runtime);dispatch_sync(runtime->queue, ^{});if(errorJSON)*errorJSON=jsonError(error);
#if !__has_feature(objc_arc)
            [profile release];[runtime->queue release];
#endif
            pthread_cond_destroy(&runtime->initializationCondition);pthread_mutex_destroy(&runtime->initializationLock);
            free(runtime);return 2;}
        runtime->registriesByPort=[[NSMutableDictionary alloc] init];
        runtime->registriesByAddress=[[NSMutableDictionary alloc] init];
        runtime->enabledPorts=[[NSMutableSet alloc] init];
        runtime->devices=[[VCOMHostDeviceRegistry alloc] initWithHost:runtime->controller profile:profile rootPort:1 deviceAddress:1];
        if(!runtime->devices){publishRuntimeInitialization(runtime);[runtime->controller destroy];dispatch_sync(runtime->queue, ^{});
#if !__has_feature(objc_arc)
            [runtime->controller release];[profile release];[runtime->queue release];[runtime->registriesByPort release];[runtime->registriesByAddress release];[runtime->enabledPorts release];
#endif
            pthread_cond_destroy(&runtime->initializationCondition);pthread_mutex_destroy(&runtime->initializationLock);
            free(runtime);if(errorJSON)*errorJSON=jsonError([NSError errorWithDomain:@"VCOMHostRuntime" code:2 userInfo:@{NSLocalizedDescriptionKey:@"Device registry rejected profile"}]);return 1;}
        runtime->registriesByPort[@1]=runtime->devices;
        runtime->registriesByAddress[@1]=runtime->devices;
        if(!installRegistryHandlers(runtime,runtime->devices,goHandle)){
            publishRuntimeInitialization(runtime);[runtime->controller destroy];dispatch_sync(runtime->queue, ^{});
#if !__has_feature(objc_arc)
            [runtime->devices release];[runtime->registriesByPort release];[runtime->registriesByAddress release];[runtime->enabledPorts release];[runtime->controller release];[profile release];[runtime->queue release];
#endif
            pthread_cond_destroy(&runtime->initializationCondition);pthread_mutex_destroy(&runtime->initializationLock);free(runtime);
            if(errorJSON)*errorJSON=jsonError([NSError errorWithDomain:@"VCOMHostRuntime" code:3 userInfo:@{NSLocalizedDescriptionKey:@"Could not install endpoint-ready callback"}]);return 1;
        }
        publishRuntimeInitialization(runtime);
        *output=runtime;return 0;
    }
}

int vcom_host_runtime_dispatch(void *opaque, uintptr_t goHandle) {
    VCOMHostRuntime *runtime=opaque;if(!runtime||!runtime->queue||!goHandle)return -1;
#if defined(VCOM_NATIVE_STANDALONE)
    return -1;
#else
    dispatch_async(runtime->queue, ^{ goVCOMRunDispatch(goHandle); });
    return 0;
#endif
}

int vcom_host_runtime_add_device(void *opaque,const uint8_t *deviceBytes,size_t deviceLength,
                                 const uint8_t *configurationBytes,size_t configurationLength,
                                 uint32_t usbipSpeed,uint8_t rootPort,uint8_t deviceAddress,
                                 uintptr_t goHandle,char **errorJSON) {
    if(errorJSON)*errorJSON=NULL;
    VCOMHostRuntime *runtime=opaque;
    if(!runtime||!runtime->controller||!runtime->registriesByPort||!runtime->registriesByAddress||
       !deviceBytes||!configurationBytes||!goHandle||!rootPort||rootPort>runtime->portCount||
       !deviceAddress||deviceAddress>127||deviceLength>4096||configurationLength>65535)return -1;
    @autoreleasepool {
        NSData *deviceData=[NSData dataWithBytes:deviceBytes length:deviceLength];
        NSData *configurationData=[NSData dataWithBytes:configurationBytes length:configurationLength];
        NSError *profileError=nil;
        VCOMUSBDeviceProfile *profile=[[VCOMUSBDeviceProfile alloc] initWithDeviceDescriptor:deviceData
            configurationDescriptor:configurationData speed:usbipSpeed error:&profileError];
        if(!profile){if(errorJSON)*errorJSON=jsonError(profileError);return 1;}
        __block int result=0;
        __block NSError *failure=nil;
        dispatch_sync(runtime->queue, ^{
            if(runtime->closing){result=2;failure=[NSError errorWithDomain:@"VCOMHostRuntime" code:4
                userInfo:@{NSLocalizedDescriptionKey:@"Controller is closing"}];return;}
            if(runtime->registriesByPort[@(rootPort)]||runtime->registriesByAddress[@(deviceAddress)]){
                result=2;failure=[NSError errorWithDomain:@"VCOMHostRuntime" code:5
                    userInfo:@{NSLocalizedDescriptionKey:@"Root port or local USB address is already assigned"}];return;
            }
            VCOMHostDeviceRegistry *devices=[[VCOMHostDeviceRegistry alloc] initWithHost:runtime->controller
                profile:profile rootPort:rootPort deviceAddress:deviceAddress];
            if(!devices){result=2;failure=[NSError errorWithDomain:@"VCOMHostRuntime" code:6
                userInfo:@{NSLocalizedDescriptionKey:@"Device registry rejected profile"}];return;}
            if(!installRegistryHandlers(runtime,devices,goHandle)){
                result=2;failure=[NSError errorWithDomain:@"VCOMHostRuntime" code:7
                    userInfo:@{NSLocalizedDescriptionKey:@"Could not install device callbacks"}];
#if !__has_feature(objc_arc)
                [devices release];
#endif
                return;
            }
            runtime->registriesByPort[@(rootPort)]=devices;
            runtime->registriesByAddress[@(deviceAddress)]=devices;
#if !__has_feature(objc_arc)
            [devices release];
#endif
        });
#if !__has_feature(objc_arc)
        [profile release];
#endif
        if(result!=0&&errorJSON)*errorJSON=jsonError(failure);
        return result;
    }
}

int vcom_host_runtime_connect_port(void *opaque,uint8_t rootPort) {
    VCOMHostRuntime *runtime=opaque;
    if(!runtime||!rootPort||rootPort>runtime->portCount)return -1;
    __block BOOL connected=NO;
    dispatch_sync(runtime->queue, ^{
        VCOMHostDeviceRegistry *devices=runtime->registriesByPort[@(rootPort)];
        NSError *error=nil;
        if(devices){
            [runtime->enabledPorts addObject:@(rootPort)];
            IOUSBHostCIPortStateMachine *port=[runtime->controller getPortStateMachineForPort:rootPort error:&error];
            connected=port && (!port.powered || [devices setPortConnected:YES error:&error]);
        }
        if(!connected&&error)NSLog(@"VCOM attach port %u failed: %@",rootPort,error);
    });
    return connected?0:1;
}

int vcom_host_runtime_connect_ports(void *opaque,const uint8_t *rootPorts,size_t count) {
    VCOMHostRuntime *runtime=opaque;
    if(!runtime||!rootPorts||!count||count>runtime->portCount)return -1;
    for(size_t index=0;index<count;index++){
        if(!rootPorts[index]||rootPorts[index]>runtime->portCount)return -1;
    }
    __block BOOL connected=YES;
    dispatch_sync(runtime->queue, ^{
        NSError *error=nil;
        for(size_t index=0;index<count;index++){
            NSUInteger number=rootPorts[index];
            if(!runtime->registriesByPort[@(number)]){connected=NO;break;}
            [runtime->enabledPorts addObject:@(number)];
        }
        if(!connected)return;
        for(size_t index=0;index<count;index++){
            NSUInteger number=rootPorts[index];
            VCOMHostDeviceRegistry *devices=runtime->registriesByPort[@(number)];
            IOUSBHostCIPortStateMachine *port=[runtime->controller getPortStateMachineForPort:number error:&error];
            if(!port|| (port.powered && ![devices setPortConnected:YES error:&error])){
                connected=NO;
                break;
            }
        }
        if(!connected&&error)NSLog(@"VCOM batch root-port attach failed: %@",error);
    });
    return connected?0:1;
}

void *vcom_host_runtime_registry(void *opaque) {
    VCOMHostRuntime *runtime=opaque;
    return runtime && runtime->devices ? (__bridge void *)runtime->devices : NULL;
}

void *vcom_host_runtime_registry_for_port(void *opaque,uint8_t rootPort) {
    VCOMHostRuntime *runtime=opaque;
    if(!runtime)return NULL;
    VCOMHostDeviceRegistry *devices=runtime->registriesByPort[@(rootPort)];
    return devices ? (__bridge void *)devices : NULL;
}

int vcom_host_runtime_respond_endpoint_command(void *opaque,uint8_t rootPort,uint8_t endpoint,uint64_t generation,
                                                uint32_t control,uint32_t data0,uint64_t data1) {
    VCOMHostRuntime *runtime=opaque;
    if(!runtime)return -1;
    VCOMHostDeviceRegistry *devices=runtime->registriesByPort[@(rootPort)];
    if(!devices)return -1;
    IOUSBHostCIMessage command={.control=control,.data0=data0,.data1=data1};
    NSError *error=nil;
    return [devices respondToEndpointCommand:command endpoint:endpoint generation:generation
                                      status:IOUSBHostCIMessageStatusSuccess error:&error] ? 0 : 1;
}

int vcom_host_runtime_respond_device_command(void *opaque,uint32_t control,uint32_t data0,uint64_t data1) {
    VCOMHostRuntime *runtime=opaque;
    if(!runtime)return -1;
    NSUInteger address=(data0&IOUSBHostCICommandMessageData0DeviceAddress)>>IOUSBHostCICommandMessageData0DeviceAddressPhase;
    VCOMHostDeviceRegistry *devices=runtime->registriesByAddress[@(address)];
    if(!devices)return -1;
    IOUSBHostCIMessage command={.control=control,.data0=data0,.data1=data1};
    NSError *error=nil;
    return [devices respondToDeviceCommand:command status:IOUSBHostCIMessageStatusSuccess error:&error] ? 0 : 1;
}

int vcom_host_runtime_disconnect(void *opaque) {
    return vcom_host_runtime_disconnect_port(opaque,1);
}

int vcom_host_runtime_disconnect_port(void *opaque,uint8_t rootPort) {
    VCOMHostRuntime *runtime=opaque;
    if(!runtime||!runtime->controller||!rootPort||rootPort>runtime->portCount)return -1;
    __block BOOL disconnected=NO;
    dispatch_sync(runtime->queue, ^{
        NSError *error=nil;
        IOUSBHostCIPortStateMachine *port=[runtime->controller getPortStateMachineForPort:rootPort error:&error];
        if(port){port.connected=NO;disconnected=YES;}
        else if(error) NSLog(@"VCOM detach port lookup failed: %@",error);
    });
    return disconnected ? 0 : 1;
}

int vcom_host_runtime_stop(void *opaque) {
    VCOMHostRuntime *runtime=opaque;if(!runtime)return 0;
    @autoreleasepool {
        // Quiesce callbacks and release the active CI state machines before
        // closing the controller's user-client session.
        dispatch_sync(runtime->queue, ^{
            runtime->closing=YES;
            NSError *error=nil;
            for(NSUInteger number=1;number<=runtime->portCount;number++){
                IOUSBHostCIPortStateMachine *port=[runtime->controller getPortStateMachineForPort:number error:&error];
                if(port)port.connected=NO;
            }
        });
        dispatch_sync(runtime->queue, ^{});
#if !__has_feature(objc_arc)
        [runtime->registriesByPort release];runtime->registriesByPort=nil;
        [runtime->registriesByAddress release];runtime->registriesByAddress=nil;
        [runtime->enabledPorts release];runtime->enabledPorts=nil;
        [runtime->devices release];runtime->devices=nil;
        [runtime->profile release];runtime->profile=nil;
#endif
        [runtime->controller destroy];
#if !__has_feature(objc_arc)
        [runtime->controller release];
        [runtime->queue release];
#endif
        pthread_cond_destroy(&runtime->initializationCondition);pthread_mutex_destroy(&runtime->initializationLock);
        free(runtime);return 0;
    }
}
