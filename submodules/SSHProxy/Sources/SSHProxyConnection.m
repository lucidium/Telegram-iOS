#import <SSHProxy/SSHProxy.h>
#import <MtProtoKit/MTNetworkUsageManager.h>
#import <CommonCrypto/CommonDigest.h>
#import <libssh2.h>
#import <arpa/inet.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netdb.h>
#import <netinet/tcp.h>
#import <unistd.h>

static const NSUInteger bufferLimit = 32 * 1024 * 1024;
static const NSUInteger keyLimit = 64 * 1024;

typedef NS_ENUM(NSUInteger, SSHPhase) {
    SSHIdle, SSHResolving, SSHConnecting, SSHHandshake, SSHAuthenticating, SSHOpening, SSHOpen, SSHClosed
};

static int initializeSSH(void) {
    static dispatch_once_t once;
    static int result;
    dispatch_once(&once, ^{ result = libssh2_init(0); });
    return result;
}

// libssh2 1.11.1 exposes in-memory authentication but no public offline key
// reader. Use the same backend entry point that its authentication path uses.
extern int _libssh2_pub_priv_keyfilememory(LIBSSH2_SESSION *, unsigned char **, size_t *, unsigned char **, size_t *, const char *, size_t, const char *);

NSData *SSHProxyEd25519Fingerprint(NSData *privateKey, NSString *passphrase) {
    if (!privateKey.length || privateKey.length > keyLimit || initializeSSH() != 0) return nil;
    LIBSSH2_SESSION *session = libssh2_session_init();
    if (!session) return nil;
    unsigned char *method = NULL, *blob = NULL;
    size_t methodLength = 0, length = 0;
    int result = _libssh2_pub_priv_keyfilememory(session, &method, &methodLength, &blob, &length, privateKey.bytes, privateKey.length, passphrase.UTF8String);
    NSData *fingerprint = nil;
    if (result == 0 && methodLength == 11 && !memcmp(method, "ssh-ed25519", 11) && length == 51) {
        uint8_t digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(blob, (CC_LONG)length, digest);
        fingerprint = [NSData dataWithBytes:digest length:sizeof(digest)];
    }
    libssh2_free(session, method);
    libssh2_free(session, blob);
    libssh2_session_free(session);
    return fingerprint;
}

// Dispatch may still be unregistering a source after cancel returns. Its cancel
// handler owns this descriptor until the kernel has finished with the source.
@interface SSHSocket : NSObject
@property (nonatomic, readonly) int fd;
- (instancetype)initWithDescriptor:(int)fd;
@end
@implementation SSHSocket
- (instancetype)initWithDescriptor:(int)fd {
    if ((self = [super init])) {
        _fd = fd;
    }
    return self;
}
- (void)dealloc {
    close(_fd);
}
@end

@interface SSHRead : NSObject
@property (nonatomic) NSUInteger length;
@property (nonatomic) long tag;
@property (nonatomic) NSMutableData *data;
@end
@implementation SSHRead
@end

@interface SSHProxyConnection ()
@property (atomic, weak) id<MTTcpConnectionInterfaceDelegate> delegate;
@end

@implementation SSHProxyConnection {
    MTSocksProxySettings *_settings;
    SSHProxyCredentialProvider _credentialProvider;
    dispatch_queue_t _queue;
    dispatch_queue_t _delegateQueue;
    SSHPhase _phase;
    NSString *_target;
    uint16_t _targetPort;
    NSString *_interface;
    NSArray<NSData *> *_addresses;
    NSUInteger _nextAddress;
    SSHSocket *_socket;
    dispatch_source_t _readSource;
    dispatch_source_t _writeSource;
    BOOL _reading;
    BOOL _writing;
    LIBSSH2_SESSION *_session;
    LIBSSH2_CHANNEL *_channel;
    NSData *_privateKey;
    NSString *_passphrase;
    NSMutableArray<NSData *> *_writes;
    NSUInteger _writeOffset;
    NSUInteger _queuedBytes;
    NSMutableArray<SSHRead *> *_reads;
    NSUInteger _requestedBytes;
    MTNetworkUsageManager *_usage;
    MTNetworkUsageManagerInterface _networkInterface;
}

- (instancetype)initWithSettings:(MTSocksProxySettings *)settings credentialProvider:(SSHProxyCredentialProvider)credentialProvider delegate:(id<MTTcpConnectionInterfaceDelegate>)delegate delegateQueue:(dispatch_queue_t)delegateQueue {
    if ((self = [super init])) {
        _settings = settings;
        _credentialProvider = [credentialProvider copy];
        _delegate = delegate;
        _delegateQueue = delegateQueue;
        _queue = dispatch_queue_create("org.telegram.ssh.stream", DISPATCH_QUEUE_SERIAL);
        _reads = [NSMutableArray array];
        _writes = [NSMutableArray array];
    }
    return self;
}

- (void)notify:(void (^)(id<MTTcpConnectionInterfaceDelegate>))callback {
    dispatch_async(_delegateQueue, ^{
        id<MTTcpConnectionInterfaceDelegate> delegate = self.delegate;
        if (delegate) {
            callback(delegate);
        }
    });
}

- (void)setGetLogPrefix:(NSString *(^)())getLogPrefix {
}

- (void)setUsageCalculationInfo:(MTNetworkUsageCalculationInfo *)info {
    dispatch_async(_queue, ^{
        self->_usage = info ? [[MTNetworkUsageManager alloc] initWithInfo:info] : nil;
    });
}

- (void)resetDelegate {
    self.delegate = nil;
}

- (void)disconnect {
    dispatch_async(_queue, ^{
        [self finish:0];
    });
}

- (void)setReadInterest:(BOOL)read writeInterest:(BOOL)write {
    if (_reading != read) {
        _reading = read;
        if (read) dispatch_resume(_readSource);
        else dispatch_suspend(_readSource);
    }
    if (_writing != write) {
        _writing = write;
        if (write) dispatch_resume(_writeSource);
        else dispatch_suspend(_writeSource);
    }
}

- (void)releaseSocket {
    if (_readSource) {
        [self setReadInterest:YES writeInterest:YES];
        dispatch_source_cancel(_readSource);
        dispatch_source_cancel(_writeSource);
        _readSource = nil;
        _writeSource = nil;
    }
    if (_session) {
        // Abort any outstanding write/close exchange before freeing the session.
        shutdown(_socket.fd, SHUT_RDWR);
        libssh2_session_free(_session);
        _channel = NULL;
        _session = NULL;
    }
    _socket = nil;
    _reading = NO;
    _writing = NO;
}

- (void)dealloc {
    [self releaseSocket];
}

- (void)finish:(NSInteger)error {
    if (_phase == SSHClosed) return;
    if (error && self.statusChanged) self.statusChanged(error);
    _phase = SSHClosed;
    [self releaseSocket];
    _privateKey = nil;
    _passphrase = nil;
    _credentialProvider = nil;
    [_reads removeAllObjects];
    [_writes removeAllObjects];
    [self notify:^(id<MTTcpConnectionInterfaceDelegate> delegate) {
        [delegate connectionInterfaceDidDisconnectWithError:error ? [NSError errorWithDomain:@"SSHProxy" code:error userInfo:nil] : nil];
    }];
}

static BOOL isNumericAddress(NSString *host) {
    struct in6_addr v6;
    struct in_addr v4;
    return host.length && (inet_pton(AF_INET, host.UTF8String, &v4) == 1 || inet_pton(AF_INET6, host.UTF8String, &v6) == 1);
}

- (bool)connectToHost:(NSString *)target onPort:(uint16_t)port viaInterface:(NSString *)interface withTimeout:(NSTimeInterval)timeout error:(NSError **)error {
    NSString *host = _settings.ip;
    NSString *username = _settings.username;
    if (!isNumericAddress(target) || !port || !host.length || !username.length || !_settings.port ||
        !_settings.sshCredentialReference.length || _settings.sshHostKeySHA256.length != CC_SHA256_DIGEST_LENGTH ||
        strlen(host.UTF8String) != [host lengthOfBytesUsingEncoding:NSUTF8StringEncoding] ||
        strlen(username.UTF8String) != [username lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) {
        if (self.statusChanged) self.statusChanged(SSHProxyErrorInvalidProfile);
        if (error) *error = [NSError errorWithDomain:@"SSHProxy" code:SSHProxyErrorInvalidProfile userInfo:nil];
        return false;
    }
    dispatch_async(_queue, ^{
        if (self->_phase != SSHIdle) return;
        self->_phase = SSHResolving;
        self->_target = [target copy];
        self->_targetPort = port;
        self->_interface = [interface copy];
        __weak SSHProxyConnection *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((timeout > 0 ? timeout : 12) * NSEC_PER_SEC)), self->_queue, ^{
            SSHProxyConnection *connection = weakSelf;
            if (connection && connection->_phase < SSHOpen) [connection finish:SSHProxyErrorTimeout];
        });

        NSString *service = [@(self->_settings.port) stringValue];
        dispatch_queue_t queue = self->_queue;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            struct addrinfo hints = { .ai_family = AF_UNSPEC, .ai_socktype = SOCK_STREAM, .ai_protocol = IPPROTO_TCP };
            struct addrinfo *results = NULL;
            NSMutableArray *addresses = [NSMutableArray array];
            if (getaddrinfo(host.UTF8String, service.UTF8String, &hints, &results) == 0) {
                for (struct addrinfo *item = results; item; item = item->ai_next) {
                    [addresses addObject:[NSData dataWithBytes:item->ai_addr length:item->ai_addrlen]];
                }
                freeaddrinfo(results);
            }
            dispatch_async(queue, ^{
                SSHProxyConnection *connection = weakSelf;
                if (!connection || connection->_phase != SSHResolving) return;
                connection->_addresses = addresses;
                [connection connectNextAddress];
            });
        });
    });
    return true;
}

- (void)connectNextAddress {
    [self releaseSocket];
    _phase = SSHConnecting;
    while (_nextAddress < _addresses.count) {
        NSData *data = _addresses[_nextAddress++];
        const struct sockaddr *address = data.bytes;
        int fd = socket(address->sa_family, SOCK_STREAM, IPPROTO_TCP);
        if (fd < 0) continue;
        SSHSocket *socketOwner = [[SSHSocket alloc] initWithDescriptor:fd];
        int enabled = 1;
        if (fcntl(fd, F_SETFL, O_NONBLOCK) < 0 || setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) < 0) continue;
        if (_interface.length) {
            unsigned index = if_nametoindex(_interface.UTF8String);
            BOOL ipv6 = address->sa_family == AF_INET6;
            if (!index || setsockopt(fd, ipv6 ? IPPROTO_IPV6 : IPPROTO_IP, ipv6 ? IPV6_BOUND_IF : IP_BOUND_IF, &index, sizeof(index)) < 0) continue;
        }
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &enabled, sizeof(enabled));
        if (connect(fd, address, (socklen_t)data.length) < 0 && errno != EINPROGRESS) continue;
        _socket = socketOwner;
        _readSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, _queue);
        _writeSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, fd, 0, _queue);
        __weak SSHProxyConnection *weakSelf = self;
        dispatch_block_t onReady = ^{
            SSHProxyConnection *connection = weakSelf;
            if (connection && connection->_socket == socketOwner) [connection drive];
        };
        for (dispatch_source_t source in @[_readSource, _writeSource]) {
            dispatch_source_set_event_handler(source, onReady);
            dispatch_source_set_cancel_handler(source, ^{ (void)socketOwner.fd; });
        }
        [self setReadInterest:NO writeInterest:YES];
        if (_nextAddress < _addresses.count) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 2), _queue, ^{
                SSHProxyConnection *connection = weakSelf;
                if (connection && connection->_phase == SSHConnecting && connection->_socket == socketOwner) [connection connectNextAddress];
            });
        }
        return;
    }
    [self finish:SSHProxyErrorUnreachable];
}

static MTNetworkUsageManagerInterface networkInterfaceForSocket(int fd) {
    struct sockaddr_storage local;
    socklen_t len = sizeof(local);
    struct ifaddrs *interfaces = NULL;
    MTNetworkUsageManagerInterface result = MTNetworkUsageManagerInterfaceOther;
    if (getsockname(fd, (struct sockaddr *)&local, &len) == 0 && getifaddrs(&interfaces) == 0) {
        for (struct ifaddrs *it = interfaces; it; it = it->ifa_next) {
            if (!it->ifa_addr || it->ifa_addr->sa_family != local.ss_family || strncmp(it->ifa_name, "pdp_ip", 6)) continue;
            const struct sockaddr *address = it->ifa_addr;
            BOOL matches = local.ss_family == AF_INET6
                ? !memcmp(&((struct sockaddr_in6 *)&local)->sin6_addr, &((const struct sockaddr_in6 *)address)->sin6_addr, sizeof(struct in6_addr))
                : ((struct sockaddr_in *)&local)->sin_addr.s_addr == ((const struct sockaddr_in *)address)->sin_addr.s_addr;
            if (matches) {
                result = MTNetworkUsageManagerInterfaceWWAN;
                break;
            }
        }
        freeifaddrs(interfaces);
    }
    return result;
}

static LIBSSH2_SEND_FUNC(sendBytes) {
    SSHProxyConnection *connection = (__bridge SSHProxyConnection *)*abstract;
    ssize_t count = send(socket, buffer, length, flags);
    if (count < 0) return errno == EINTR ? -EAGAIN : -errno;
    [connection->_usage addOutgoingBytes:count interface:connection->_networkInterface];
    return count;
}

static LIBSSH2_RECV_FUNC(receiveBytes) {
    SSHProxyConnection *connection = (__bridge SSHProxyConnection *)*abstract;
    ssize_t count = recv(socket, buffer, length, flags);
    if (count < 0) return errno == EINTR ? -EAGAIN : -errno;
    [connection->_usage addIncomingBytes:count interface:connection->_networkInterface];
    return count;
}

- (BOOL)beginHandshake {
    int status = 0;
    socklen_t length = sizeof(status);
    if (getsockopt(_socket.fd, SOL_SOCKET, SO_ERROR, &status, &length) < 0 || status) {
        [self connectNextAddress];
        return NO;
    }
    if (initializeSSH() != 0 || !(_session = libssh2_session_init_ex(NULL, NULL, NULL, (__bridge void *)self))) {
        [self finish:SSHProxyErrorHandshake];
        return NO;
    }
    _networkInterface = networkInterfaceForSocket(_socket.fd);
    libssh2_session_set_blocking(_session, 0);
    libssh2_session_callback_set2(_session, LIBSSH2_CALLBACK_SEND, (libssh2_cb_generic *)sendBytes);
    libssh2_session_callback_set2(_session, LIBSSH2_CALLBACK_RECV, (libssh2_cb_generic *)receiveBytes);
    if (libssh2_session_method_pref(_session, LIBSSH2_METHOD_HOSTKEY, "ssh-ed25519") != 0) {
        [self finish:SSHProxyErrorHandshake];
        return NO;
    }
    _phase = SSHHandshake;
    return YES;
}

- (BOOL)verifiedHostKey {
    size_t length = 0;
    int type = 0;
    const char *blob = libssh2_session_hostkey(_session, &length, &type);
    if (!blob || type != LIBSSH2_HOSTKEY_TYPE_ED25519 || length > UINT32_MAX) return NO;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(blob, (CC_LONG)length, digest);
    return [_settings.sshHostKeySHA256 isEqualToData:[NSData dataWithBytes:digest length:sizeof(digest)]];
}

- (void)awaitDirections:(int)directions {
    BOOL read = directions & LIBSSH2_SESSION_BLOCK_INBOUND;
    BOOL write = directions & LIBSSH2_SESSION_BLOCK_OUTBOUND;
    [self setReadInterest:read || !write writeInterest:write];
}

- (BOOL)completedOperation:(int)result error:(SSHProxyError)error {
    if (result == LIBSSH2_ERROR_EAGAIN) {
        [self awaitDirections:libssh2_session_block_directions(_session)];
    } else if (result != 0) {
        [self finish:error];
    }
    return result == 0;
}

- (void)drive {
    if (_phase == SSHConnecting && ![self beginHandshake]) return;
    if (_phase == SSHHandshake) {
        if (![self completedOperation:libssh2_session_handshake(_session, _socket.fd) error:SSHProxyErrorHandshake]) return;
        if (![self verifiedHostKey]) {
            [self finish:SSHProxyErrorHostKeyMismatch];
            return;
        }
        NSString *passphrase = nil;
        _privateKey = [_credentialProvider(_settings.sshCredentialReference, &passphrase) copy];
        _passphrase = [passphrase copy];
        _credentialProvider = nil;
        if (!_privateKey.length || _privateKey.length > keyLimit) {
            [self finish:SSHProxyErrorMissingCredential];
            return;
        }
        _phase = SSHAuthenticating;
    }
    if (_phase == SSHAuthenticating) {
        NSString *user = _settings.username;
        int result = libssh2_userauth_publickey_frommemory(_session, user.UTF8String, [user lengthOfBytesUsingEncoding:NSUTF8StringEncoding], NULL, 0, _privateKey.bytes, _privateKey.length, _passphrase.UTF8String);
        if (![self completedOperation:result error:SSHProxyErrorAuthentication]) return;
        _privateKey = nil;
        _passphrase = nil;
        _phase = SSHOpening;
    }
    if (_phase == SSHOpening) {
        _channel = libssh2_channel_direct_tcpip_ex(_session, _target.UTF8String, _targetPort, "127.0.0.1", 0);
        if (!_channel) {
            [self completedOperation:libssh2_session_last_errno(_session) error:SSHProxyErrorChannelOpen];
            return;
        }
        _phase = SSHOpen;
        if (self.statusChanged) self.statusChanged(0);
        [self notify:^(id<MTTcpConnectionInterfaceDelegate> delegate) { [delegate connectionInterfaceDidConnect]; }];
    }
    if (_phase != SSHOpen) return;

    int directions = 0;
    while (_writes.count) {
        NSData *data = _writes.firstObject;
        size_t length = MIN(32768, data.length - _writeOffset);
        ssize_t count = libssh2_channel_write(_channel, (const char *)data.bytes + _writeOffset, length);
        if (count == LIBSSH2_ERROR_EAGAIN || count == 0) {
            directions |= libssh2_session_block_directions(_session);
            if (!directions) directions = LIBSSH2_SESSION_BLOCK_INBOUND;
            break;
        }
        if (count < 0) {
            [self finish:SSHProxyErrorStream];
            return;
        }
        _writeOffset += count;
        _queuedBytes -= count;
        if (_writeOffset == data.length) {
            [_writes removeObjectAtIndex:0];
            _writeOffset = 0;
        }
    }
    while (_reads.count) {
        SSHRead *request = _reads.firstObject;
        char buffer[32768];
        ssize_t count = libssh2_channel_read(_channel, buffer, MIN(sizeof(buffer), request.length - request.data.length));
        if (count == LIBSSH2_ERROR_EAGAIN || (count == 0 && !libssh2_channel_eof(_channel))) {
            int readDirections = libssh2_session_block_directions(_session);
            directions |= readDirections ? readDirections : LIBSSH2_SESSION_BLOCK_INBOUND;
            break;
        }
        if (count <= 0) {
            [self finish:SSHProxyErrorStream];
            return;
        }
        [request.data appendBytes:buffer length:count];
        long tag = request.tag;
        if (request.data.length == request.length) {
            _requestedBytes -= request.length;
            [_reads removeObjectAtIndex:0];
            int32_t networkType = _networkInterface == MTNetworkUsageManagerInterfaceWWAN ? 1 : 0;
            [self notify:^(id<MTTcpConnectionInterfaceDelegate> delegate) {
                [delegate connectionInterfaceDidReadData:request.data withTag:tag networkType:networkType];
            }];
        } else {
            [self notify:^(id<MTTcpConnectionInterfaceDelegate> delegate) {
                [delegate connectionInterfaceDidReadPartialDataOfLength:count tag:tag];
            }];
        }
    }
    if (directions) [self awaitDirections:directions];
    else [self setReadInterest:NO writeInterest:NO];
}

- (void)writeData:(NSData *)data {
    if (!data.length) return;
    NSData *immutable = [data copy];
    dispatch_async(_queue, ^{
        if (self->_phase == SSHClosed) return;
        if (immutable.length > bufferLimit - self->_queuedBytes) {
            [self finish:SSHProxyErrorBufferLimit];
            return;
        }
        [self->_writes addObject:immutable];
        self->_queuedBytes += immutable.length;
        if (self->_phase == SSHOpen) [self drive];
    });
}

- (void)readDataToLength:(NSUInteger)length withTimeout:(NSTimeInterval)timeout tag:(long)tag {
    dispatch_async(_queue, ^{
        if (self->_phase == SSHClosed) return;
        if (!length || length > bufferLimit - self->_requestedBytes || self->_reads.count >= 1024) {
            [self finish:SSHProxyErrorBufferLimit];
            return;
        }
        SSHRead *request = [[SSHRead alloc] init];
        request.length = length;
        request.tag = tag;
        request.data = [NSMutableData data];
        [self->_reads addObject:request];
        self->_requestedBytes += length;
        if (timeout >= 0) {
            __weak SSHProxyConnection *weakSelf = self;
            __weak SSHRead *weakRequest = request;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)), self->_queue, ^{
                SSHProxyConnection *connection = weakSelf;
                SSHRead *pending = weakRequest;
                if (connection && pending && [connection->_reads containsObject:pending]) [connection finish:SSHProxyErrorTimeout];
            });
        }
        if (self->_phase == SSHOpen) [self drive];
    });
}
@end
