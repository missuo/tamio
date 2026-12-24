//
//  NSRemoteShell.h
//
//
//  Created by Lakr Aream on 2022/2/4.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

#import "NSRemoteFile.h"

NS_ASSUME_NONNULL_BEGIN

/// Decides whether the key a server presented is the one to trust for it.
/// `keyType` is the name SSH gives the algorithm ("ssh-ed25519", "ssh-rsa", ...),
/// `key` the public key as the server sent it. Called on the connecting thread.
typedef BOOL (^NSRemoteShellHostKeyVerifier)(NSString *host, NSNumber *port, NSString *keyType, NSData *key);

/// Names the host key algorithms to ask the address for first, as SSH names
/// them ("ssh-ed25519", "ecdsa-sha2-nistp256", "rsa-sha2-512", ...). A server
/// with several host keys presents the first kind the client lists, so the
/// verifier sees the key it saved whatever order the library would try them
/// in. The library's own order follows; nil or empty keeps it as it is.
/// Called on the connecting thread.
typedef NSArray<NSString *> * _Nullable (^NSRemoteShellHostKeyPreference)(NSString *host, NSNumber *port);

@interface NSRemoteShell : NSObject

/// Asked on every connection, after the handshake and before anything is sent
/// to the server. When it answers NO the connection is closed. With none set,
/// every host key is accepted.
@property (class, nonatomic, nullable, copy) NSRemoteShellHostKeyVerifier hostKeyVerifier;

/// Asked on every connection, before the handshake, for the host key
/// algorithms to put first. See NSRemoteShellHostKeyPreference.
@property (class, nonatomic, nullable, copy) NSRemoteShellHostKeyPreference hostKeyPreference;

@property (nonatomic, readonly, getter=isConnected) BOOL connected;
@property (nonatomic, readonly, getter=isConnectedFileTransfer) BOOL connectedFileTransfer;
@property (nonatomic, readonly, getter=isAuthenticated) BOOL authenticated;

@property (nonatomic, readonly, strong) NSString *remoteHost;
@property (nonatomic, readonly, strong) NSNumber *remotePort;
@property (nonatomic, readonly, strong) NSNumber *operationTimeout;

/// The encoding exec output is decoded with before it reaches the app: an
/// NSStringEncoding, 0 for UTF-8 (the default). A server whose commands print
/// in, say, GBK sets it so the output is not mojibake. Only the exec path
/// honours it; the terminal decodes as it always has.
@property (nonatomic, assign) NSUInteger outputEncoding;

@property (nonatomic, readonly, nullable, strong) NSString *resolvedRemoteIpAddress;
@property (nonatomic, readonly, nullable, strong) NSString *remoteBanner;
@property (nonatomic, readonly, nullable, strong) NSString *remoteFingerPrint;

#pragma mark initializer

- (instancetype)init;
- (instancetype)setupConnectionHost:(NSString *)targetHost;
- (instancetype)setupConnectionPort:(NSNumber *)targetPort;
- (instancetype)setupConnectionTimeout:(NSNumber *)timeout;

/// Connects through a command instead of a TCP socket: the command is run with
/// the host and port, and its stdin and stdout carry the SSH stream. An empty
/// command connects directly, as before. %h and %p in the command are the host
/// and the port.
- (instancetype)setupProxyCommand:(nullable NSString *)command;

#pragma mark event loop

- (void)handleRequestsIfNeeded;
- (void)explicitRequestStatusPickup;

#pragma mark connection

- (void)requestConnectAndWait;
- (void)requestDisconnectAndWait;

#pragma mark authenticate

- (void)authenticateWith:(NSString *)username
             andPassword:(NSString *)password;
- (void)authenticateWith:(NSString *)username
            andPublicKey:(nullable NSString *)publicKey
           andPrivateKey:(NSString *)privateKey
             andPassword:(nullable NSString *)password;
/// The protocol's "none" method: a sign-in with no credential, which a server
/// that trusts the connection itself (Tailscale SSH) accepts. One that wants
/// credentials refuses, and getLastError says which it takes.
- (void)authenticateWithoutCredentials:(NSString *)username;
/// Signs in with a key an SSH agent holds (ssh-agent, 1Password, Secretive):
/// the agent signs, the private key never comes here. `socketPath` is the
/// agent's socket, nil for SSH_AUTH_SOCK. With `publicKey` ("ssh-ed25519
/// AAAA…") only that key is offered, else each key the agent lists in turn.
/// An agent may ask the user to approve each signature, so a key is given
/// up to 25 seconds.
- (void)authenticateWith:(NSString *)username
         withAgentSocket:(nullable NSString *)socketPath
               publicKey:(nullable NSString *)publicKey;

#pragma mark helper

- (nullable NSString *)getLastError;
/// The last error without taking it, so getLastError still reports it.
- (nullable NSString *)peekLastError;
- (nullable NSString*)getLastFileTransferError;

#pragma mark execution

- (int)beginExecuteWithCommand:(NSString*)withCommand
                   withTimeout:(NSNumber*)withTimeoutSecond
                  withOnCreate:(dispatch_block_t)withOnCreate
                    withOutput:(nullable void (^)(NSString*))withOutput
       withContinuationHandler:(nullable BOOL (^)(void))withContinuationBlock;

- (void)beginShellWithTerminalType:(nullable NSString*)withTerminalType
                      withOnCreate:(dispatch_block_t)withOnCreate
                  withTerminalSize:(nullable CGSize (^)(void))withRequestTerminalSize
               withWriteDataBuffer:(nullable NSString* (^)(void))withWriteDataBuffer
              withOutputDataBuffer:(void (^)(NSString * _Nonnull))withOutputDataBuffer
           withContinuationHandler:(BOOL (^)(void))withContinuationBlock;

#pragma mark port map

- (void)createPortForwardWithLocalPort:(NSNumber*)localPort
                 withForwardTargetHost:(NSString*)targetHost
                 withForwardTargetPort:(NSNumber*)targetPort
                          withOnCreate:(dispatch_block_t)withOnCreate
               withContinuationHandler:(BOOL (^)(void))continuationBlock;

- (void)createPortForwardWithRemotePort:(NSNumber*)remotePort
                  withForwardTargetHost:(NSString*)targetHost
                  withForwardTargetPort:(NSNumber*)targetPort
                           withOnCreate:(dispatch_block_t)withOnCreate
                withContinuationHandler:(BOOL (^)(void))continuationBlock;

#pragma mark sftp

typedef void (^NSRemoteFileTransferProgressBlock)(NSString *filename, NSProgress *uploadProgress, long bytesPerSecond);
typedef void (^NSRemoteFileDeleteProgressBlock)(NSString *currentFile);

- (void)requestConnectFileTransferAndWait;
- (void)requestDisconnectFileTransferAndWait;
- (nullable NSArray<NSRemoteFile*>*)requestFileListAt:(NSString*)atDirPath;
- (nullable NSRemoteFile*)requestFileInfoAt:(NSString*)atPath;
- (BOOL)requestRenameFileAndWait:(NSString*)atPath
                     withNewPath:(NSString*)newPath;
- (BOOL)requestUploadForFileAndWait:(NSString*)atPath
                        toDirectory:(NSString*)toDirectory
                         onProgress:(NSRemoteFileTransferProgressBlock _Nonnull)onProgress
            withContinuationHandler:(BOOL (^)(void))continuationBlock;
/// As above, with the file or folder taking `name` in `toDirectory` instead
/// of its own (nil keeps its own), so a copy can sit beside one already there.
- (BOOL)requestUploadForFileAndWait:(NSString*)atPath
                        toDirectory:(NSString*)toDirectory
                              named:(nullable NSString*)name
                         onProgress:(NSRemoteFileTransferProgressBlock _Nonnull)onProgress
            withContinuationHandler:(BOOL (^)(void))continuationBlock;
- (BOOL)requestDeleteForFileAndWait:(NSString*)atPath
                  withProgressBlock:(NSRemoteFileDeleteProgressBlock _Nonnull)onProgress
            withContinuationHandler:(BOOL (^)(void))continuationBlock;
//- (void)requestDeleteUsingRMCommandForFileAndWait:(NSString*)atPath; // how to escape parameters safely?
- (BOOL)requestCreateDirAndWait:(NSString*)atPath;
- (BOOL)requestDownloadFromFileAndWait:(NSString*)atPath
                           toLocalPath:(NSString*)toPath
                            onProgress:(NSRemoteFileTransferProgressBlock _Nonnull)onProgress               withContinuationHandler:(BOOL (^)(void))continuationBlock;

#pragma mark destory

/// This function is used to force shutdown everything, including the run loop and it's associated thread
/// when ARC is not working, call this function
- (void)destroyPermanently;

@end

NS_ASSUME_NONNULL_END
