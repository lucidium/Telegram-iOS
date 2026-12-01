#import <MtProtoKit/MTApiEnvironment.h>
#import <MtProtoKit/MTContext.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SSHProxyError) {
    SSHProxyErrorInvalidProfile = 1,
    SSHProxyErrorUnreachable,
    SSHProxyErrorHandshake,
    SSHProxyErrorHostKeyMismatch,
    SSHProxyErrorMissingCredential,
    SSHProxyErrorAuthentication,
    SSHProxyErrorChannelOpen,
    SSHProxyErrorStream,
    SSHProxyErrorTimeout,
    SSHProxyErrorBufferLimit,
};

/// Invoked on the connection's serial queue after verifying the server host key.
/// A locked or missing credential must return nil without prompting.
typedef NSData * _Nullable (^SSHProxyCredentialProvider)(NSString *reference, NSString * _Nullable * _Nonnull passphrase);

/// Fingerprint of the signing key after libssh2 unlocks the imported OpenSSH file.
FOUNDATION_EXPORT NSData * _Nullable SSHProxyEd25519Fingerprint(NSData *privateKey, NSString *passphrase);

@interface SSHProxyConnection : NSObject <MTTcpConnectionInterface>
@property (nonatomic, copy, nullable) void (^statusChanged)(NSInteger error);
- (instancetype)initWithSettings:(MTSocksProxySettings *)settings
              credentialProvider:(SSHProxyCredentialProvider)credentialProvider
                        delegate:(id<MTTcpConnectionInterfaceDelegate>)delegate
                   delegateQueue:(dispatch_queue_t)delegateQueue;
@end

NS_ASSUME_NONNULL_END
