// Run on a Mac with Bazel --macos_minimum_os=13.0. Arguments are listed below.
// Only the key's path is supplied on the command line. The key stays in memory.
#import <SSHProxy/SSHProxy.h>
#import <OpenSSLEncryptionProvider/OpenSSLEncryptionProvider.h>
#import <MtProtoKit/MTDatacenterAddress.h>
#import <MtProtoKit/MTDatacenterAddressSet.h>
#import <MtProtoKit/MTKeychain.h>
#import <MtProtoKit/MTProto.h>
#import <MtProtoKit/MTProxyConnectivity.h>
#import <MtProtoKit/MTQueue.h>
#import <MtProtoKit/MTRequest.h>
#import <MtProtoKit/MTRequestMessageService.h>
#import <MtProtoKit/MTSerialization.h>
#import <MtProtoKit/MTSignal.h>

// This probe requests one TL method and keeps the new MTProto auth key in RAM.
@interface ProbeState : NSObject <MTKeychain, MTSerialization>
@end
@implementation ProbeState {
    NSMutableDictionary *_values;
}
- (instancetype)init {
    if ((self = [super init])) _values = [NSMutableDictionary dictionary];
    return self;
}
- (void)setObject:(id)object forKey:(NSString *)key group:(NSString *)group {
    @synchronized (self) { _values[@[group, key]] = object; }
}
- (NSDictionary *)dictionaryForKey:(NSString *)key group:(NSString *)group {
    @synchronized (self) { return _values[@[group, key]]; }
}
- (NSNumber *)numberForKey:(NSString *)key group:(NSString *)group {
    @synchronized (self) { return _values[@[group, key]]; }
}
- (void)removeObjectForKey:(NSString *)key group:(NSString *)group {
    @synchronized (self) { [_values removeObjectForKey:@[group, key]]; }
}
- (NSUInteger)currentLayer { return 233; }
- (id)parseMessage:(NSData *)data { return nil; }
- (MTExportAuthorizationResponseParser)exportAuthorization:(int32_t)dc data:(NSData **)data { return nil; }
- (NSData *)importAuthorization:(int64_t)authId bytes:(NSData *)bytes { return nil; }
- (MTRequestDatacenterAddressListParser)requestDatacenterAddressWithData:(NSData **)data { return nil; }
- (MTRequestNoopParser)requestNoop:(NSData **)data { return nil; }
@end

static double elapsed(double start) {
    return NSProcessInfo.processInfo.systemUptime - start;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 9) {
            fprintf(stderr, "usage: LiveProbe HOST PORT USER SHA256:PIN PRIVATE_KEY_FILE DC_ID DC_IP API_ID\n");
            return 2;
        }
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        NSInteger port = args[2].integerValue;
        NSString *fingerprint = args[4];
        if (port < 1 || port > UINT16_MAX || ![fingerprint hasPrefix:@"SHA256:"] || fingerprint.length != 50) return 2;
        NSData *pin = [[NSData alloc] initWithBase64EncodedString:[[fingerprint substringFromIndex:7] stringByAppendingString:@"="] options:0];
        if (pin.length != 32 || args[6].integerValue <= 0 || args[8].intValue <= 0) return 2;
        NSString *keyPath = args[5];
        MTSocksProxySettings *profile = [[MTSocksProxySettings alloc] initWithIp:args[1] port:(uint16_t)port sshUsername:args[3] credentialReference:@"probe" hostKeySHA256:pin];
        ProbeState *state = [[ProbeState alloc] init];
        MTApiEnvironment *environment = [[MTApiEnvironment alloc] initWithDeviceModelName:@"SSH transport probe"];
        environment.apiId = args[8].intValue;
        environment.layer = @(state.currentLayer);
        environment.appVersion = @"1.0";
        environment = [environment withUpdatedLangPackCode:@"en"];
        environment = [environment withUpdatedSocksProxySettings:profile];
        MTContext *context = [[MTContext alloc] initWithSerialization:state encryptionProvider:[[OpenSSLEncryptionProvider alloc] init] apiEnvironment:environment isTestingEnvironment:false useTempAuthKeys:false];
        double start = NSProcessInfo.processInfo.systemUptime;
        context.makeSshTcpConnectionInterface = ^id<MTTcpConnectionInterface>(MTSocksProxySettings *settings, id<MTTcpConnectionInterfaceDelegate> delegate, dispatch_queue_t queue) {
            SSHProxyConnection *connection = [[SSHProxyConnection alloc] initWithSettings:settings credentialProvider:^NSData *(NSString *reference, NSString **passphrase) {
                fprintf(stderr, "%.3fs SSH host key verified\n", elapsed(start));
                NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:keyPath];
                NSData *key = [handle readDataUpToLength:65537 error:NULL];
                [handle closeFile];
                return key.length <= 65536 && SSHProxyEd25519Fingerprint(key, @"") ? key : nil;
            } delegate:delegate delegateQueue:queue];
            connection.statusChanged = ^(NSInteger error) {
                if (error == 0) fprintf(stderr, "%.3fs SSH forwarding channel opened\n", elapsed(start));
                else fprintf(stderr, "%.3fs SSH error %ld\n", elapsed(start), (long)error);
            };
            return connection;
        };
        NSInteger dc = args[6].integerValue;
        MTDatacenterAddress *address = [[MTDatacenterAddress alloc] initWithIp:args[7] port:443 preferForMedia:false restrictToTcp:false cdn:false preferForProxy:false secret:nil];
        [context setSeedAddressSetForDatacenterWithId:dc seedAddressSet:[[MTDatacenterAddressSet alloc] initWithAddressList:@[address]]];
        context.keychain = state;
        [[MTContext contextQueue] dispatchOnQueue:^{} synchronous:true];

        fprintf(stderr, "DC %ld %s:443\n", (long)dc, args[7].UTF8String);
        dispatch_semaphore_t received = dispatch_semaphore_create(0);
        __block BOOL matched = NO;
        MTSignal *ping = [MTProxyConnectivity pingProxyWithContext:context datacenterId:dc settings:profile];
        id<MTDisposable> attempt = [ping startWithNext:^(MTProxyConnectivityStatus *status) {
            matched = status.reachable;
            dispatch_semaphore_signal(received);
        }];
        long timedOut = dispatch_semaphore_wait(received, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
        [attempt dispose];
        if (timedOut || !matched) {
            fprintf(stderr, "%.3fs req_pq failed\n", elapsed(start));
            return 1;
        }
        fprintf(stderr, "%.3fs nonce-matched resPQ\n", elapsed(start));

        MTProto *proto = [[MTProto alloc] initWithContext:context datacenterId:dc usageCalculationInfo:nil requiredAuthToken:nil authTokenMasterDatacenterId:0];
        MTRequestMessageService *service = [[MTRequestMessageService alloc] initWithContext:context];
        [proto addMessageService:service];
        uint32_t method = 0xc4f9186b; // help.getConfig, swift_scheme.tl
        MTRequest *request = [[MTRequest alloc] init];
        [request setPayload:[NSData dataWithBytes:&method length:sizeof(method)] metadata:@"help.getConfig" shortMetadata:@"help.getConfig" responseParser:^id(NSData *data) {
            uint32_t constructor = 0;
            if (data.length < sizeof(constructor)) return nil;
            [data getBytes:&constructor length:sizeof(constructor)];
            return constructor == 0xcc1a241e ? @YES : nil; // config
        }];
        __block BOOL configured = NO;
        request.completed = ^(NSNumber *result, MTRequestResponseInfo *info, MTRpcError *error) {
            configured = error == nil && result.boolValue;
            dispatch_semaphore_signal(received);
        };
        [service addRequest:request];
        [proto resume];
        timedOut = dispatch_semaphore_wait(received, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
        [proto stop];
        fprintf(stderr, "%.3fs help.getConfig %s\n", elapsed(start), !timedOut && configured ? "returned Config" : "failed");
        return !timedOut && configured ? 0 : 1;
    }
}
