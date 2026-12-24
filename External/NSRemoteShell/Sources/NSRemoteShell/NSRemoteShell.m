//
//  NSRemoteShell.m
//
//
//  Created by Lakr Aream on 2022/2/4.
//

#import "NSRemoteShell.h"

#import "TSEventLoop.h"

#import "NSRemoteChannel.h"
#import "NSLocalForward.h"
#import "NSRemoteForward.h"

#import "GenericHeaders.h"
#import "GenericNetworking.h"

#import "Constructor.h"

@interface NSRemoteShell ()

@property (nonatomic, readwrite, assign) BOOL destroyed;

@property (nonatomic, readonly, nonnull, strong) TSEventLoop *associatedLoop;

@property (nonatomic, readwrite, nonnull, strong) NSString *remoteHost;
@property (nonatomic, readwrite, nonnull, strong) NSNumber *remotePort;
@property (nonatomic, readwrite, nonnull, strong) NSNumber *operationTimeout;
@property (nonatomic, readwrite, nullable, copy) NSString *proxyCommand;

@property (nonatomic, readwrite, nullable, strong) NSString *resolvedRemoteIpAddress;
@property (nonatomic, readwrite, nullable, strong) NSString *remoteBanner;
@property (nonatomic, readwrite, nullable, strong) NSString *remoteFingerPrint;
@property (nonatomic, readwrite, nullable, strong) NSString *lastError;
@property (nonatomic, readwrite, nullable, strong) NSString *lastFileTransferError;

@property (nonatomic, readwrite, getter=isConnected) BOOL connected;
@property (nonatomic, readwrite, getter=isConnectedFileTransfer) BOOL connectedFileTransfer;
@property (nonatomic, readwrite, getter=isAuthenticated) BOOL authenticated;

@property (nonatomic, readwrite, assign) int associatedSocket;
@property (nonatomic, readwrite, nullable, assign) LIBSSH2_SESSION *associatedSession;
@property (nonatomic, readwrite, nullable, assign) LIBSSH2_SFTP *associatedFileTransfer;
@property (nonatomic, readwrite, nullable, strong) dispatch_source_t associatedSocketSource;

@property (nonatomic, readwrite, nonnull, strong) NSMutableArray<id<NSRemoteOperableObject>> *operableObjects;
@property (nonatomic, readwrite, nonnull, strong) NSMutableArray *requestInvokations;
@property (nonatomic, readwrite, nonnull, strong) NSLock *requestLoopLock;

@property (nonatomic, readwrite, assign) unsigned keepAliveAttampt;
@property (nonatomic, readwrite, nullable, strong) NSDate *keepAliveLastAttampt;
@property (nonatomic, readwrite, nullable, strong) NSDate *keepAliveLastSuccessAttampt;

@end

@implementation NSRemoteShell

static NSRemoteShellHostKeyVerifier sharedHostKeyVerifier;

+ (NSRemoteShellHostKeyVerifier)hostKeyVerifier {
    @synchronized ([NSRemoteShell class]) {
        return sharedHostKeyVerifier;
    }
}

+ (void)setHostKeyVerifier:(NSRemoteShellHostKeyVerifier)hostKeyVerifier {
    @synchronized ([NSRemoteShell class]) {
        sharedHostKeyVerifier = [hostKeyVerifier copy];
    }
}

static NSRemoteShellHostKeyPreference sharedHostKeyPreference;

+ (NSRemoteShellHostKeyPreference)hostKeyPreference {
    @synchronized ([NSRemoteShell class]) {
        return sharedHostKeyPreference;
    }
}

+ (void)setHostKeyPreference:(NSRemoteShellHostKeyPreference)hostKeyPreference {
    @synchronized ([NSRemoteShell class]) {
        sharedHostKeyPreference = [hostKeyPreference copy];
    }
}

static NSString *NSRemoteShellHostKeyTypeName(int type) {
    switch (type) {
        case LIBSSH2_HOSTKEY_TYPE_RSA: return @"ssh-rsa";
        case LIBSSH2_HOSTKEY_TYPE_DSS: return @"ssh-dss";
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_256: return @"ecdsa-sha2-nistp256";
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_384: return @"ecdsa-sha2-nistp384";
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_521: return @"ecdsa-sha2-nistp521";
        case LIBSSH2_HOSTKEY_TYPE_ED25519: return @"ssh-ed25519";
        default: return @"unknown";
    }
}

#pragma mark init

- (instancetype)init {
    self = [super init];
    
    if (self) {
        _destroyed = NO;
        _associatedLoop = [[TSEventLoop alloc] initWithParent:self];
        _remoteHost = @"";
        _remotePort = @(22);
        _operationTimeout = @(8);
        _proxyCommand = NULL;
        _connected = NO;
        _authenticated = NO;
        _resolvedRemoteIpAddress = NULL;
        _lastError = NULL;
        _associatedSocket = 0;
        _associatedSession = NULL;
        _associatedFileTransfer = NULL;
        _operableObjects = [[NSMutableArray alloc] init];
        _requestInvokations = [[NSMutableArray alloc] init];
        _requestLoopLock = [[NSLock alloc] init];
    }
    
    return self;
}

- (void)dealloc {
    self.destroyed = YES;
    NSRLog(@"shell object at %p deallocating", self);
    [self.requestLoopLock lock];
    [self unsafeDisconnect];
    [self.associatedLoop destroyLoop];
    [self.requestLoopLock unlock];
}

- (void)destroyPermanently {
    @synchronized (self) {
        if (self.destroyed) { return; }
        self.destroyed = YES;
    }
    NSRLog(@"shell object at %p destroy permanently", self);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        [self.requestLoopLock lock];
        [self.associatedLoop destroyLoop];
        [self unsafeDisconnect];
        // so there won't be any connect request semaphore f***ing us
        @synchronized (self.requestInvokations) {
            for (dispatch_block_t invocation in self.requestInvokations) {
                if (invocation) { invocation(); }
            }
            // call again to make sure no connect invocation
            [self unsafeDisconnect];
            [self.requestInvokations removeAllObjects];
        }
        // and no more semaphore sitting there in sub channels
        for (id<NSRemoteOperableObject> object in [self.operableObjects copy]) {
            [object unsafeDisconnectAndPrepareForRelease];
        }
        [self.operableObjects removeAllObjects];
        // should cancel any source
        [self unsafeDispatchSourceMakeDecision];
        [self.requestLoopLock unlock];
    });
}

- (instancetype)setupConnectionHost:(NSString*)targetHost {
    @synchronized(self) {
        [self setRemoteHost:targetHost];
    }
    return self;
}

- (instancetype)setupConnectionPort:(NSNumber*)targetPort {
    @synchronized(self) {
        [self setRemotePort:targetPort];
    }
    return self;
}

- (instancetype)setupProxyCommand:(NSString*)command {
    NSString *trimmed = [command stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    @synchronized(self) {
        self.proxyCommand = trimmed.length > 0 ? trimmed : NULL;
    }
    return self;
}

- (instancetype)setupConnectionTimeout:(NSNumber*)timeout {
    if (timeout.doubleValue < 1) {
        NSRLog(@"setting timeout value %@ below 1 is not supported", [timeout stringValue]);
#if DEBUG
        NSRLog(@"for debug purpose, call ivar setter on operationTimeout with a NSNumber");
#endif
        return self;
    }
    @synchronized(self) {
        [self setOperationTimeout:timeout];
    }
    return self;
}

// MARK: - EVENT LOOP

- (void)handleRequestsIfNeeded {
    if (![self.requestLoopLock tryLock]) {
        return;
    }
    @synchronized (self.requestInvokations) {
        for (dispatch_block_t invocation in self.requestInvokations) {
            if (invocation) { invocation(); }
        }
        [self.requestInvokations removeAllObjects];
        [self unsafeKeepAliveCheck];
        [self unsafeDispatchSourceMakeDecision];
        NSMutableArray *newArray = [[NSMutableArray alloc] init];
        // Written out rather than as a do { } while (0) macro: a `continue`
        // inside one only leaves the do, so every finished channel was kept,
        // with everything it had printed, until the connection closed.
        for (id<NSRemoteOperableObject> object in [self.operableObjects copy]) {
            if (!object) { continue; }
            if (![object unsafeInsanityCheckAndReturnDidSuccess]) {
                [object unsafeDisconnectAndPrepareForRelease];
                continue;
            }
            [object unsafeCallNonblockingOperations];
            if (![object unsafeInsanityCheckAndReturnDidSuccess]) {
                [object unsafeDisconnectAndPrepareForRelease];
                continue;
            }
            [newArray addObject:object];
        }
        self.operableObjects = newArray;
        [self unsafeDispatchSourceMakeDecision];
    }
    [self unsafeReadLastError];
    [self.requestLoopLock unlock];
}

- (void)explicitRequestStatusPickup {
    @synchronized (self.associatedLoop) {
        [self.associatedLoop explicitRequestHandle];
    }
}

// MARK: - API

#pragma control

- (void)requestConnectAndWait {
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeConnect];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self explicitRequestStatusPickup];
    MakeDispatchSemaphoreWaitWithTimeout(sem)
}

- (void)requestDisconnectAndWait {
    if (self.destroyed) return;
    
    /*
     kill these values so we will clean the things up if in fly
     especially for file transfer
     the loop for read and loop for write will check the connectedFileTransfer
     each time before execution io rw
     so we won't wait too much time before f**k up
     */
    self.connected = NO;
    self.connectedFileTransfer = NO;
    self.authenticated = NO;
    
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeDisconnect];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
}

- (void)authenticateWith:(NSString*)username andPassword:(NSString*)password {
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeAuthenticateWith:username
                              andPassword:password];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem)
}

- (void)authenticateWith:(NSString*)username andPublicKey:(NSString*)publicKey andPrivateKey:(NSString*)privateKey andPassword:(NSString*)password {
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeAuthenticateWith:username
                             andPublicKey:publicKey
                            andPrivateKey:privateKey
                              andPassword:password];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem)
}

- (void)authenticateWith:(NSString*)username withAgentSocket:(NSString*)socketPath publicKey:(NSString*)publicKey {
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeAuthenticateWith:username withAgentSocket:socketPath publicKey:publicKey];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem)
}

- (void)authenticateWithoutCredentials:(NSString*)username {
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeAuthenticateWithoutCredentials:username];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem)
}

#pragma exec

- (int)beginExecuteWithCommand:(NSString*)withCommand
                   withTimeout:(NSNumber*)withTimeoutSecond
                  withOnCreate:(dispatch_block_t)withOnCreate
                    withOutput:(nullable void (^)(NSString*))withOutput
       withContinuationHandler:(nullable BOOL (^)(void))withContinuationBlock {
    if (self.destroyed) return 0;
    __block int exitCode = 0;
    NSRLog(@"requesting execute: %@", withCommand);
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeExecuteRemote:withCommand
                       withExecTimeout:withTimeoutSecond
                          withOnCreate:withOnCreate
                            withOutput:withOutput
               withContinuationHandler:withContinuationBlock
                       withSetExitCode:&exitCode
               withCompletionSemaphore:sem];
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    return exitCode;
}

- (void)beginShellWithTerminalType:(nullable NSString*)withTerminalType
                      withOnCreate:(dispatch_block_t)withOnCreate
                  withTerminalSize:(nullable CGSize (^)(void))withRequestTerminalSize
               withWriteDataBuffer:(nullable NSString* (^)(void))withWriteDataBuffer
              withOutputDataBuffer:(void (^)(NSString * _Nonnull))withOutputDataBuffer
           withContinuationHandler:(BOOL (^)(void))withContinuationBlock;
{
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeOpenShellWithTerminal:withTerminalType
                              withTerminalSize:withRequestTerminalSize
                                 withWriteData:withWriteDataBuffer
                                    withOutput:withOutputDataBuffer
                                  withOnCreate:withOnCreate
                       withContinuationHandler:withContinuationBlock
                       withCompletionSemaphore:sem];
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
}

#pragma port

- (void)createPortForwardWithLocalPort:(NSNumber*)localPort
                 withForwardTargetHost:(NSString*)targetHost
                 withForwardTargetPort:(NSNumber*)targetPort
                          withOnCreate:(dispatch_block_t)withOnCreate
               withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeCreatePortForwardWithLocalPort:localPort
                                  withForwardTargetHost:targetHost
                                  withForwardTargetPort:targetPort
                                           withOnCreate:withOnCreate
                                withContinuationHandler:continuationBlock
                                withCompletionSemaphore:sem];
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
}

- (void)createPortForwardWithRemotePort:(NSNumber*)remotePort
                  withForwardTargetHost:(NSString*)targetHost
                  withForwardTargetPort:(NSNumber*)targetPort
                           withOnCreate:(dispatch_block_t)withOnCreate
                withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeCreatePortForwardWithRemotePort:remotePort
                                   withForwardTargetHost:targetHost
                                   withForwardTargetPort:targetPort
                                            withOnCreate:withOnCreate
                                 withContinuationHandler:continuationBlock
                                 withCompletionSemaphore:sem];
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
}

#pragma sftp

- (void)requestConnectFileTransferAndWait {
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeConnectFileTransferWithCompleteBlock:^{
                DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
            }];
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem);
}
- (void)requestDisconnectFileTransferAndWait {
    if (self.destroyed) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    @synchronized (self.requestInvokations) {
        id block = [^{
            [self unsafeFileTransferCloseFor:self.associatedFileTransfer];
            self.associatedFileTransfer = NULL;
            self.connectedFileTransfer = NO;
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem);
}

- (nullable NSArray<NSRemoteFile *>*)requestFileListAt:(NSString*)atDirPath {
    if (self.destroyed) return NULL;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSArray<NSRemoteFile*>* result = NULL;
    @synchronized (self.requestInvokations) {
        id block = [^{
            result = [self unsafeGetDirFileListAt:atDirPath];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem);
    return result;
}
- (nullable NSRemoteFile*)requestFileInfoAt:(NSString*)atPath {
    if (self.destroyed) return NULL;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSRemoteFile *result = NULL;
    @synchronized (self.requestInvokations) {
        id block = [^{
            result = [self unsafeGetFileInfo:atPath];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem);
    return result;
}

- (BOOL) requestRenameFileAndWait:(NSString *)atPath
                      withNewPath:(NSString *)newPath
{
    if (self.destroyed) return NO;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL success = NO;
    @synchronized (self.requestInvokations) {
        id block = [^{
            success = [self unsafeRenameFileAndWait:atPath
                                         withNewPath:newPath];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem);
    return success;
}

- (BOOL)requestUploadForFileAndWait:(NSString*)atPath
                        toDirectory:(NSString*)toDirectory
                         onProgress:(NSRemoteFileTransferProgressBlock _Nonnull)onProgress
            withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    return [self requestUploadForFileAndWait:atPath
                                 toDirectory:toDirectory
                                       named:nil
                                  onProgress:onProgress
                     withContinuationHandler:continuationBlock];
}

- (BOOL)requestUploadForFileAndWait:(NSString*)atPath
                        toDirectory:(NSString*)toDirectory
                              named:(nullable NSString*)name
                         onProgress:(NSRemoteFileTransferProgressBlock _Nonnull)onProgress
            withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    if (self.destroyed) return NO;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL success = NO;
    @synchronized (self.requestInvokations) {
        id block = [^{
            success = [self unsafeUploadRecursiveForFile:atPath
                                              toDirectory:toDirectory
                                                    named:name
                                               onProgress:onProgress
                                  withContinuationHandler:continuationBlock
                                                    depth:0];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    return success;
}

- (BOOL)requestDeleteForFileAndWait:(NSString*)atPath
                  withProgressBlock:(NSRemoteFileDeleteProgressBlock _Nonnull)onProgress
            withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    if (self.destroyed) return NO;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL success = NO;
    @synchronized (self.requestInvokations) {
        id block = [^{
            success = [self unsafeDeleteForFile:atPath
                               withProgressBlock:onProgress
                         withContinuationHandler:continuationBlock];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    return success;
}

- (BOOL)requestCreateDirAndWait:(NSString*)atPath
{
    if (self.destroyed) return NO;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL success = NO;
    @synchronized (self.requestInvokations) {
        id block = [^{
            success = [self unsafeCreateDirAndWait:atPath];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    MakeDispatchSemaphoreWaitWithTimeout(sem);
    return success;
}

- (BOOL)requestDownloadFromFileAndWait:(NSString*)atPath
                           toLocalPath:(NSString*)toPath
                            onProgress:(NSRemoteFileTransferProgressBlock)onProgress
               withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    if (self.destroyed) return NO;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL success = NO;
    @synchronized (self.requestInvokations) {
        id block = [^{
            success = [self unsafeDownloadRecursiveAtPath:atPath
                                               toLocalPath:toPath
                                                onProgress:onProgress
                                   withContinuationHandler:continuationBlock
                                                     depth:0];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(sem);
        } copy];
        [self.requestInvokations addObject:block];
    }
    [self.associatedLoop explicitRequestHandle];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    return success;
}

// MARK: - HELPER

- (nullable NSString*)peekLastError {
    NSString *result;
    @synchronized (self) {
        result = self.lastError;
    }
    return [result isEqualToString:@""] ? NULL : result;
}

- (nullable NSString*)getLastError {
    NSString *result;
    @synchronized (self) {
        result = self.lastError;
        self.lastError = NULL;
    }
    if ([result isEqualToString:@""]) {
        return NULL;
    }
    return result;
}

- (nullable NSString*)getLastFileTransferError {
    NSString *result;
    @synchronized (self) {
        result = self.lastFileTransferError;
        self.lastFileTransferError = NULL;
    }
    if ([result isEqualToString:@""]) {
        return NULL;
    }
    return result;
}

// MARK: - UNCHECKED CONCURRENCY

#pragma control

/// Puts the host key algorithms the preference names ahead of libssh2's own
/// order. A server with several host keys presents the first kind the client
/// asks for, and libssh2's order has changed between versions: a key saved
/// under one order would otherwise look like a changed key under the next.
- (void)unsafePreferHostKeyAlgorithmsForSession:(LIBSSH2_SESSION *)session {
    NSRemoteShellHostKeyPreference preference = [NSRemoteShell hostKeyPreference];
    if (!preference) { return; }
    NSArray<NSString *> *preferred = preference(self.remoteHost, self.remotePort);
    if (preferred.count == 0) { return; }

    const char **supported = NULL;
    int count = libssh2_session_supported_algs(session, LIBSSH2_METHOD_HOSTKEY, &supported);
    if (count <= 0 || !supported) { return; }
    NSMutableArray<NSString *> *order = [[NSMutableArray alloc] initWithCapacity:count + preferred.count];
    NSMutableSet<NSString *> *listed = [[NSMutableSet alloc] init];
    for (NSString *name in preferred) {
        if (name.length == 0 || [listed containsObject:name]) { continue; }
        [listed addObject:name];
        [order addObject:name];
    }
    for (int index = 0; index < count; index++) {
        NSString *name = supported[index] ? [NSString stringWithUTF8String:supported[index]] : nil;
        if (name.length == 0 || [listed containsObject:name]) { continue; }
        [listed addObject:name];
        [order addObject:name];
    }
    libssh2_free(session, supported);

    // A name libssh2 does not know is dropped from the list by libssh2 itself.
    NSString *prefs = [order componentsJoinedByString:@","];
    int rc = libssh2_session_method_pref(session, LIBSSH2_METHOD_HOSTKEY, prefs.UTF8String);
    if (rc != 0) {
        NSRLog(@"host key preference %@ for %@ was not taken: %d", prefs, self.remoteHost, rc);
    }
}

- (void)unsafeConnect {
    [self unsafeDisconnect];
    @synchronized (self) {
        self.lastError = NULL;
    }

    int sock = 0;
    if (self.proxyCommand.length > 0) {
        NSString *failure = nil;
        sock = [GenericNetworking createSocketWithProxyCommand:self.proxyCommand
                                                     targetHost:self.remoteHost
                                                     targetPort:self.remotePort
                                                        failure:&failure];
        if (!sock) {
            NSRLog(@"proxy command failed for %@: %@", self.remoteHost, failure);
            @synchronized (self) {
                self.lastError = failure ?: @"The proxy command did not start.";
            }
            return;
        }
    } else {
        sock = [GenericNetworking createSocketWithTargetHost:self.remoteHost
                                               withTargetPort:self.remotePort
                                         requireNonblockingIO:NO
                                           withConnectTimeout:self.operationTimeout];
        if (!sock) {
            NSRLog(@"failed to create socket to host");
            return;
        }
    }
    self.associatedSocket = sock;

    self.resolvedRemoteIpAddress = [GenericNetworking getResolvedIpAddressWith:sock];

    LIBSSH2_SESSION *constructorSession = libssh2_session_init_ex(0, 0, 0, (__bridge void*)(self));
    if (!constructorSession) {
        [self unsafeDisconnect];
        return;
    }
    self.associatedSession = constructorSession;

    libssh2_session_set_timeout(constructorSession, [self.operationTimeout doubleValue] * 1000);

    libssh2_session_set_blocking(constructorSession, 0);
    [self unsafePreferHostKeyAlgorithmsForSession:constructorSession];
    BOOL sessionHandshakeComplete = NO;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(self.associatedSession, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        long rc = libssh2_session_handshake(constructorSession, sock);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        sessionHandshakeComplete = (rc == 0);
        break;
    }
    if (!sessionHandshakeComplete) {
        NSString *proxyFailure = self.proxyCommand.length > 0
            ? [GenericNetworking proxyFailureForSocket:sock]
            : nil;
        [self unsafeDisconnect];
        if (proxyFailure.length > 0) {
            @synchronized (self) {
                self.lastError = proxyFailure;
            }
        }
        return;
    }
    
    do {
        const char *banner = libssh2_session_banner_get(constructorSession);
        if (banner) {
            NSString *generateBanner = [[NSString alloc] initWithUTF8String:banner];
            self.remoteBanner = generateBanner;
        }
    } while (0);
    
    do {
        const char *hash = libssh2_hostkey_hash(constructorSession, LIBSSH2_HOSTKEY_HASH_SHA1);
        if (hash) {
            NSMutableString *fingerprint = [[NSMutableString alloc]
                                            initWithFormat:@"%02X", (unsigned char)hash[0]];
            for (int i = 1; i < 20; i++) {
                [fingerprint appendFormat:@":%02X", (unsigned char)hash[i]];
            }
            self.remoteFingerPrint = [fingerprint copy];
        }
    } while (0);
    
    // The handshake proved the server holds this key; whether it is the key
    // of the host we meant to reach is for the verifier to say.
    NSRemoteShellHostKeyVerifier verifier = [NSRemoteShell hostKeyVerifier];
    if (verifier) {
        size_t keyLength = 0;
        int keyType = LIBSSH2_HOSTKEY_TYPE_UNKNOWN;
        const char *key = libssh2_session_hostkey(constructorSession, &keyLength, &keyType);
        BOOL trusted = NO;
        if (key && keyLength > 0) {
            trusted = verifier(self.remoteHost,
                               self.remotePort,
                               NSRemoteShellHostKeyTypeName(keyType),
                               [NSData dataWithBytes:key length:keyLength]);
        }
        if (!trusted) {
            NSRLog(@"host key of %@ was not accepted, closing", self.remoteHost);
            [self unsafeDisconnect];
            @synchronized (self) {
                self.lastError = @"The server's host key was not accepted.";
            }
            return;
        }
    }
    
    // because we are running non-blocking-mode
    // we are responsible for sending the keep alive packet
    // we set the interval value as smallest
    // so wont case other problem (not 1 but 2)
    libssh2_keepalive_config(constructorSession, 0, 2);
    
    self.connected = YES;
    NSRLog(@"constructed libssh2 session to %@ with %@", self.remoteHost, self.resolvedRemoteIpAddress);
}

- (void)unsafeDisconnect {
    for (id<NSRemoteOperableObject> object in [self.operableObjects copy]) {
        if (object) { [object unsafeDisconnectAndPrepareForRelease]; }
    }
    self.operableObjects = [[NSMutableArray alloc] init];
    
    [self unsafeFileTransferCloseFor:self.associatedFileTransfer];
    self.associatedFileTransfer = NULL;
    self.connectedFileTransfer = NO;
    
    [self unsafeSessionCloseFor:self.associatedSession];
    self.associatedSession = NULL;
    self.connected = NO;
    self.authenticated = NO;
    
    if (self.associatedSocket) {
        [GenericNetworking destroyNativeSocket:self.associatedSocket];
    }
    self.associatedSocket = 0;
    
    self.resolvedRemoteIpAddress = NULL;
    self.remoteBanner = NULL;
    self.remoteFingerPrint = NULL;
    
    self.keepAliveAttampt = 0;
    self.keepAliveLastAttampt = NULL;
    self.keepAliveLastSuccessAttampt = NULL;
    
    // any error occurred during connect will result disconnect
    [self unsafeReadLastError];
}

- (void)unsafeDispatchSourceMakeDecision {
    if ([self.operableObjects count] > 0) {
        if (!self.associatedSocketSource) {
            dispatch_source_t socketDataSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,
                                                                        self.associatedSocket,
                                                                        0,
                                                                        dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0));
            if (!socketDataSource) {
                NSRLog(@"failed to create dispatch source for socket");
                [self unsafeDisconnect];
                return;
            }
            dispatch_source_set_event_handler(socketDataSource, ^{
                [self.associatedLoop explicitRequestHandle];
            });
            dispatch_resume(socketDataSource);
            self.associatedSocketSource = socketDataSource;
        }
    } else {
        if (self.associatedSocketSource) {
            dispatch_source_cancel(self.associatedSocketSource);
            self.associatedSocketSource = NULL;
        }
    }
}

- (void)unsafeKeepAliveCheck {
    // some ssh impl wont accept keep alive if not and may break connection
    if (!(self.isConnected && self.isAuthenticated)) {
        return;
    }
    
    // the session is valid, at most one attempt per interval
    // failed attempts used to retry on every event loop tick so a brief
    // congestion burst racked up max retries in well under a second
    if (self.keepAliveLastAttampt) {
        NSDate *nextRun = [self.keepAliveLastAttampt dateByAddingTimeInterval:KEEPALIVE_INTERVAL];
        if ([nextRun timeIntervalSinceNow] >= 0) {
            return;
        }
    }
    
    // now sending the keep alive packet
    self.keepAliveAttampt += 1;
    self.keepAliveLastAttampt = [[NSDate alloc] init];
    int nextInterval = 0;
    int retVal = libssh2_keepalive_send(self.associatedSession, &nextInterval);
    
    //Returns 0 on success, or LIBSSH2_ERROR_SOCKET_SEND on I/O errors.
    if (retVal == 0) {
        self.keepAliveLastSuccessAttampt = [[NSDate alloc] init];
        self.keepAliveAttampt = 0;
    } else {
        // treat anything else as error and close if retry too much times
        if (self.keepAliveAttampt > KEEPALIVE_ERROR_TOLERANCE_MAX_RETRY) {
            NSRLog(@"shell object at %p closing session due to broken pipe", self);
            [self unsafeDisconnect];
            return;
        }
        return;
    }
}

- (void)unsafeReadLastError {
    if (!self.associatedSession) { return; }
    long long rv = libssh2_session_last_errno(self.associatedSession);
    if (rv == 0 || rv == LIBSSH2_ERROR_EAGAIN) {
        return; // reset when get
    }
    char *msg;
    int len;
    libssh2_session_last_error(self.associatedSession, &msg, &len, 0);
    // clear error since we have it
    libssh2_session_set_last_error(self.associatedSession, 0, NULL);
    NSString *message = [[NSString alloc] initWithUTF8String:msg];
    NSRLog(@"shell object at %p setting last error %@", self, message);
    @synchronized (self) {
        self.lastError = message;
    }
}

/// Records libssh2's error when it gave one, `fallback` otherwise: a request
/// that timed out leaves an error with no message, which would tell the user
/// nothing.
- (void)unsafeSetLastErrorWithDefault:(NSString*)fallback {
    @synchronized (self) {
        self.lastError = NULL;
    }
    [self unsafeReadLastError];
    @synchronized (self) {
        if (self.lastError.length == 0) { self.lastError = fallback; }
    }
}

- (void)unsafeFileTransferCloseFor:(LIBSSH2_SFTP*)sftp {
    if (!sftp) return;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (libssh2_sftp_shutdown(sftp) == LIBSSH2_ERROR_EAGAIN) {
        if ([date timeIntervalSinceNow] < 0) { break; }
        usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
    }
}

- (void)unsafeSessionCloseFor:(LIBSSH2_SESSION*)session {
    if (!session) return;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (libssh2_session_disconnect(session, "closed by client") == LIBSSH2_ERROR_EAGAIN) {
        if ([date timeIntervalSinceNow] < 0) { break; }
        usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
    }
    // Nothing more is wanted from the server. Freeing closes each channel
    // still open, and closing waits for the server's reply; on a link that
    // went quiet (the Mac slept, the network changed) that reply never comes,
    // the loop below gives up, and the whole session, about 96 KB, leaks on
    // every reconnect. With the socket shut, libssh2 sees the link closed and
    // frees everything at once. The disconnect message, if it went out, is
    // still delivered before the FIN.
    if (self.associatedSocket > 0) {
        shutdown(self.associatedSocket, SHUT_RDWR);
    }
    while (libssh2_session_free(session) == LIBSSH2_ERROR_EAGAIN) {
        if ([date timeIntervalSinceNow] < 0) { break; }
        usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
    }
}

- (BOOL)unsafeValidateSession {
    do {
        if (!self.associatedSocket) { break; }
        if (!self.associatedSession) { break; }
        if (!self.connected) { break; }
        return YES;
    } while (0);
    [self unsafeDisconnect];
    return NO;
}

- (BOOL)unsafeValidateSessionSFTP {
    do {
        if (!self.associatedSocket) { break; }
        if (!self.associatedSession) { break; }
        if (!self.connected) { break; }
        if (!self.isAuthenticated) { break; }
        if (!self.associatedFileTransfer) { break; }
        return YES;
    } while (0);
    [self unsafeDisconnect];
    return NO;
}

#pragma auth

- (void)unsafeAuthenticateWith:(NSString*)username
                   andPassword:(NSString*)password {
    if (![self unsafeValidateSession]) {
        [self unsafeDisconnect];
        return;
    }
    if (self.authenticated) {
        return;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    BOOL authenticated = NO;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        long long rc = libssh2_userauth_password(session, [username UTF8String], [password UTF8String]);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        authenticated = (rc == 0);
        break;
    }
    [self unsafeReadLastError];
    if (authenticated) {
        self.authenticated = YES;
        NSRLog(@"authenticate success");
    }
}

- (void)unsafeAuthenticateWith:(NSString*)username
                  andPublicKey:(NSString*)publicKey
                 andPrivateKey:(NSString*)privateKey
                   andPassword:(NSString*)password {
    if (![self unsafeValidateSession]) {
        [self unsafeDisconnect];
        return;
    }
    if (self.authenticated) {
        return;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    BOOL authenticated = NO;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        const char *name = username ? [username UTF8String] : NULL;
        unsigned int nl = username ? (unsigned int)strlen(name) : 0;
        const char *pub = publicKey ? [publicKey UTF8String] : NULL;
        unsigned int pul = publicKey ? (unsigned int)strlen(pub): 0;
        const char *pri = privateKey ? [privateKey UTF8String] : NULL;
        unsigned int prl = privateKey ? (unsigned int)strlen(pri) : 0;
        const char *pwd = password ? [password UTF8String] : NULL;
        long long rc = libssh2_userauth_publickey_frommemory(session,
                                                             name, (unsigned int)nl,
                                                             pub, (unsigned int)pul,
                                                             pri, (unsigned int)prl,
                                                             pwd);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        authenticated = (rc == 0);
        break;
    }
    [self unsafeReadLastError];
    if (authenticated) {
        self.authenticated = YES;
        NSRLog(@"authenticate success");
    }
}

/// The key blob in an OpenSSH public key line ("ssh-ed25519 AAAA… comment").
static NSData *NSRAgentKeyBlob(NSString *publicKey) {
    NSArray<NSString *> *parts = [[publicKey stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                  componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (parts.count < 2) { return nil; }
    return [[NSData alloc] initWithBase64EncodedString:parts[1] options:0];
}

- (void)unsafeAuthenticateWith:(NSString*)username withAgentSocket:(NSString*)socketPath publicKey:(NSString*)publicKey {
    if (![self unsafeValidateSession]) {
        [self unsafeDisconnect];
        return;
    }
    if (self.authenticated) {
        return;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    // What went wrong is shown to the user as is. This package has no strings
    // of its own: NSLocalizedString reads the app's catalog in the main bundle.
    NSString *failure = nil;
    BOOL authenticated = NO;
    NSData *wanted = publicKey.length > 0 ? NSRAgentKeyBlob(publicKey) : nil;
    if (publicKey.length > 0 && !wanted) {
        @synchronized (self) { self.lastError = NSLocalizedString(@"The public key this identity names cannot be read.", nil); }
        return;
    }
    LIBSSH2_AGENT *agent = libssh2_agent_init(session);
    if (!agent) {
        @synchronized (self) { self.lastError = NSLocalizedString(@"Could not start talking to the SSH agent.", nil); }
        return;
    }
    if (socketPath.length > 0) {
        libssh2_agent_set_identity_path(agent, [socketPath fileSystemRepresentation]);
    }
    do {
        if (libssh2_agent_connect(agent) != 0) {
            failure = socketPath.length > 0
                ? [NSString stringWithFormat:NSLocalizedString(@"No SSH agent answers at %@. Is it running?", nil), socketPath]
                : NSLocalizedString(@"No SSH agent answers at SSH_AUTH_SOCK. Is one running?", nil);
            break;
        }
        if (libssh2_agent_list_identities(agent) != 0) {
            failure = NSLocalizedString(@"The SSH agent did not list its keys.", nil);
            break;
        }
        struct libssh2_agent_publickey *identity = NULL;
        struct libssh2_agent_publickey *previous = NULL;
        int listed = 0;
        int offered = 0;
        while (!authenticated) {
            int rc = libssh2_agent_get_identity(agent, &identity, previous);
            if (rc != 0) { break; } // 1: no more keys, below 0: an error
            previous = identity;
            listed += 1;
            if (wanted && (identity->blob_len != wanted.length
                           || memcmp(identity->blob, wanted.bytes, wanted.length) != 0)) {
                continue;
            }
            offered += 1;
            // The agent may wait for the user to approve the signature
            // (Touch ID in 1Password), and libssh2 asks again until it has it.
            NSDate *deadline = [[NSDate alloc] initWithTimeIntervalSinceNow:25];
            while (true) {
                if ([deadline timeIntervalSinceNow] < 0) {
                    failure = NSLocalizedString(@"The SSH agent did not sign in time. Was the request approved?", nil);
                    break;
                }
                long rc = libssh2_agent_userauth(agent, [username UTF8String], identity);
                if (rc == LIBSSH2_ERROR_EAGAIN) {
                    usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
                    continue;
                }
                authenticated = (rc == 0);
                break;
            }
            if (failure) { break; }
        }
        if (authenticated || failure) { break; }
        if (listed == 0) {
            failure = NSLocalizedString(@"The SSH agent holds no keys.", nil);
        } else if (wanted && offered == 0) {
            failure = NSLocalizedString(@"The SSH agent does not hold the key this identity names.", nil);
        } else {
            failure = [NSString stringWithFormat:wanted
                       ? NSLocalizedString(@"The server did not accept the key from the SSH agent as %@.", nil)
                       : NSLocalizedString(@"The server did not accept any key from the SSH agent as %@.", nil),
                       username];
        }
    } while (0);
    libssh2_agent_disconnect(agent);
    libssh2_agent_free(agent);
    // libssh2's own error for a refused key says less than the one above.
    libssh2_session_set_last_error(session, 0, NULL);
    if (authenticated) {
        self.authenticated = YES;
        NSRLog(@"authenticate success");
    } else if (failure) {
        @synchronized (self) { self.lastError = failure; }
    }
}

// libssh2 sends the "none" request to ask which methods the server takes; a
// server that takes "none" itself answers with success instead of a list.
- (void)unsafeAuthenticateWithoutCredentials:(NSString*)username {
    if (![self unsafeValidateSession]) {
        [self unsafeDisconnect];
        return;
    }
    if (self.authenticated) {
        return;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    BOOL authenticated = NO;
    NSString *methods = nil;
    const char *name = username ? [username UTF8String] : "";
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        char *list = libssh2_userauth_list(session, name, (unsigned int)strlen(name));
        if (list == NULL && libssh2_session_last_errno(session) == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        authenticated = libssh2_userauth_authenticated(session) != 0;
        if (list != NULL) {
            methods = [[NSString alloc] initWithUTF8String:list];
        }
        break;
    }
    [self unsafeReadLastError];
    if (authenticated) {
        self.authenticated = YES;
        NSRLog(@"authenticate success");
    } else if (methods.length > 0) {
        // The list is the refusal: the server wants one of these instead.
        @synchronized (self) {
            self.lastError = [NSString stringWithFormat:@"The server wants credentials for %@: %@.",
                              username ?: @"", [methods stringByReplacingOccurrencesOfString:@"," withString:@", "]];
        }
    }
}

#pragma exec

- (void)unsafeExecuteRemote:(NSString*)command
            withExecTimeout:(NSNumber*)timeoutSecond
               withOnCreate:(dispatch_block_t)withOnCreate
                 withOutput:(void (^)(NSString * _Nonnull))responseDataBlock
    withContinuationHandler:(BOOL (^)(void))continuationBlock
            withSetExitCode:(int*)exitCode
    withCompletionSemaphore:(dispatch_semaphore_t)completionSemaphore
{
    if (exitCode) { *exitCode = 0; }
    
    if (![self unsafeValidateSession]) {
        [self unsafeDisconnect];
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    if (!self.authenticated) {
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_CHANNEL *channel = NULL;
    
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(self.associatedSession, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        LIBSSH2_CHANNEL *channelBuilder = libssh2_channel_open_session(session);
        if (channelBuilder) {
            libssh2_session_set_last_error(session, 0, NULL);
            channel = channelBuilder;
            break;
        }
        long rc = libssh2_session_last_errno(session);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (!channel) {
        NSRLog(@"failed to allocate channel");
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    NSRemoteChannel *channelObject = [[NSRemoteChannel alloc] initWithRepresentedSession:session
                                                                   withRepresentedChanel:channel];
    channelObject.outputEncoding = self.outputEncoding;
    
    BOOL channelStartupCompleted = NO;
    date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        long rc = libssh2_channel_exec(channel, [command UTF8String]);
        if (rc == LIBSSH2_ERROR_EAGAIN) { usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT); continue; }
        channelStartupCompleted = (rc == 0);
        break;
    }
    if (!channelStartupCompleted) {
        [channelObject unsafeDisconnectAndPrepareForRelease];
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    
    if ([timeoutSecond doubleValue] > 0) {
        [channelObject setChannelTimeoutWith:[timeoutSecond doubleValue]];
    }
    
    if (responseDataBlock) { [channelObject setReceivedDataChain:responseDataBlock]; }
    if (continuationBlock) { [channelObject setContinuationChain:continuationBlock]; }
    
    if (completionSemaphore) {
        [channelObject onTermination:^{
            *exitCode = channelObject.exitStatus;
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        }];
    }
    
    [self.operableObjects addObject:channelObject];
    if (withOnCreate) { withOnCreate(); }
}

- (void)unsafeOpenShellWithTerminal:(nullable NSString*)terminalType
                   withTerminalSize:(nullable CGSize (^)(void))requestTerminalSize
                      withWriteData:(nullable NSString* (^)(void))requestWriteData
                         withOutput:(void (^)(NSString * _Nonnull))responseDataBlock
                       withOnCreate:(dispatch_block_t)withOnCreate
            withContinuationHandler:(BOOL (^)(void))continuationBlock
            withCompletionSemaphore:(dispatch_semaphore_t)completionSemaphore {
    if (![self unsafeValidateSession]) {
        [self unsafeDisconnect];
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    if (!self.authenticated) {
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_CHANNEL *channel = NULL;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(self.associatedSession, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        LIBSSH2_CHANNEL *channelBuilder = libssh2_channel_open_session(session);
        if (channelBuilder) {
            libssh2_session_set_last_error(session, 0, NULL);
            channel = channelBuilder;
            break;
        }
        long rc = libssh2_session_last_errno(session);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (!channel) {
        NSRLog(@"failed to allocate channel");
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    NSRemoteChannel *channelObject = [[NSRemoteChannel alloc] initWithRepresentedSession:session
                                                                   withRepresentedChanel:channel];
    if (requestTerminalSize) { [channelObject setTerminalSizeChain:requestTerminalSize]; }
    if (requestWriteData) { [channelObject setRequestDataChain:requestWriteData]; }
    if (responseDataBlock) { [channelObject setReceivedDataChain:responseDataBlock]; }
    if (continuationBlock) { [channelObject setContinuationChain:continuationBlock]; }
    
    do {
        NSString *requestPseudoTermial = @"xterm";
        if (terminalType) { requestPseudoTermial = terminalType; }
        BOOL requestedPty = NO;
        date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
        while (true) {
            if ([date timeIntervalSinceNow] < 0) {
                libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
                break;
            }
            long rc = libssh2_channel_request_pty(channel, [requestPseudoTermial UTF8String]);
            if (rc == LIBSSH2_ERROR_EAGAIN) {
                usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
                continue;
            }
            requestedPty = (rc == 0);
            break;
        }
        if (!requestedPty) {
            NSRLog(@"failed to request pty");
            [self unsafeSetLastErrorWithDefault:@"The server did not grant a terminal (pty) for this session."];
            [channelObject unsafeDisconnectAndPrepareForRelease];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
            return;
        }
    } while (0);
    
    do {
        BOOL channelStartupCompleted = NO;
        date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
        while (true) {
            if ([date timeIntervalSinceNow] < 0) {
                libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
                break;
            }
            long rc = libssh2_channel_shell(channel);
            if (rc == LIBSSH2_ERROR_EAGAIN) { usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT); continue; }
            channelStartupCompleted = (rc == 0);
            break;
        }
        if (!channelStartupCompleted) {
            NSRLog(@"failed to start shell");
            [self unsafeSetLastErrorWithDefault:@"The server did not start a shell for this session."];
            [channelObject unsafeDisconnectAndPrepareForRelease];
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
            return;
        }
    } while (0);
    
    // The real size goes out only once the shell is up: some servers, such as
    // JumpServer's Koko bastion, never answer a shell request that follows a
    // window-change, so the session would time out before it starts.
    [channelObject unsafeChannelTerminalSizeUpdate];
    
    if (completionSemaphore) {
        [channelObject onTermination:^{
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        }];
    }
    
    [self.operableObjects addObject:channelObject];
    if (withOnCreate) { withOnCreate(); }
}

#pragma forward

- (void)unsafeCreatePortForwardWithLocalPort:(NSNumber*)localPort
                       withForwardTargetHost:(NSString*)targetHost
                       withForwardTargetPort:(NSNumber*)targetPort
                                withOnCreate:(dispatch_block_t)withOnCreate
                     withContinuationHandler:(BOOL (^)(void))continuationBlock
                     withCompletionSemaphore:(dispatch_semaphore_t)completionSemaphore
{
    NSRLog(@"requested port forward from localhost:%@ --tunnel--> %@:%@", [localPort stringValue], targetHost, [targetPort stringValue]);
    BOOL invalid = NO ||
    ![GenericNetworking isValidateWithPort:localPort] ||
    ![GenericNetworking isValidateWithPort:targetPort] ||
    [targetHost isEqualToString:@""];
    if (invalid) {
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        NSRLog(@"invalid parameter was found");
        return;
    }
    
    if (![self unsafeValidateSession]) {
        [self unsafeDisconnect];
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    if (!self.authenticated) {
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    
    int sock4 = [GenericNetworking createSocketNonblockingListenerWithLocalPort:localPort];
    if (sock4 <= 0) {
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    
    NSRLog(@"processing channel startup for direct tcpip");
    
    LIBSSH2_SESSION *session = self.associatedSession;
    NSLocalForward *operator = [[NSLocalForward alloc] initWithRepresentedSession:session
                                                            withRepresentedSocket:sock4
                                                                   withTargetHost:targetHost
                                                                   withTargetPort:targetPort
                                                                    withLocalPort:localPort
                                                                      withTimeout:self.operationTimeout
    ];
    
    [operator setContinuationChain:continuationBlock];
    
    if (completionSemaphore) {
        [operator onTermination:^{
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        }];
    }
    
    [self.operableObjects addObject:operator];
    if (withOnCreate) { withOnCreate(); }
}

- (void)unsafeCreatePortForwardWithRemotePort:(NSNumber*)remotePort
                        withForwardTargetHost:(NSString*)targetHost
                        withForwardTargetPort:(NSNumber*)targetPort
                                 withOnCreate:(dispatch_block_t)withOnCreate
                      withContinuationHandler:(BOOL (^)(void))continuationBlock
                      withCompletionSemaphore:(dispatch_semaphore_t)completionSemaphore
{
    NSRLog(@"requested port forward from remote:%@ --tunnel--> %@:%@", [remotePort stringValue], targetHost, [targetPort stringValue]);
    BOOL invalid = NO ||
    ![GenericNetworking isValidateWithPort:remotePort] ||
    ![GenericNetworking isValidateWithPort:targetPort] ||
    [targetHost isEqualToString:@""];
    if (invalid) {
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        NSRLog(@"invalid parameter was found");
        return;
    }
    
    if (![self unsafeValidateSession]) {
        [self unsafeDisconnect];
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    if (!self.authenticated) {
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        return;
    }
    
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_LISTENER *listener = NULL;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(self.associatedSession, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        LIBSSH2_LISTENER *builder = libssh2_channel_forward_listen_ex(session,
                                                                      "127.0.0.1", // for security reason
                                                                      [remotePort intValue],
                                                                      NULL,
                                                                      SOCKET_QUEUE_MAXSIZE);
        if (builder) {
            listener = builder;
            break;
        }
        long rc = libssh2_session_last_errno(session);
        // it's a bug
        // looks like libssh2 reading with dirty memory data
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (!listener) {
        DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        NSRLog(@"libssh2_channel_forward_listen_ex was not able to receive listener");
        return;
    }
    
    NSRemoteForward *operator = [[NSRemoteForward alloc] initWithRepresentedSession:session
                                                            withRepresentedListener:listener
                                                                     withTargetHost:targetHost
                                                                     withTargetPort:targetPort
                                                                        withTimeout:self.operationTimeout];
    [operator setContinuationChain:continuationBlock];
    
    if (completionSemaphore) {
        [operator onTermination:^{
            DISPATCH_SEMAPHORE_CHECK_SIGNLE(completionSemaphore);
        }];
    }
    
    [self.operableObjects addObject:operator];
    if (withOnCreate) { withOnCreate(); }
}

#pragma sftp

- (void)unsafeConnectFileTransferWithCompleteBlock:(dispatch_block_t)withComplete {
    if (![self unsafeValidateSession]) {
        [self unsafeDisconnect];
        if (withComplete) withComplete();
        return;
    }
    if (!self.authenticated) {
        if (withComplete) withComplete();
        return;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_SFTP *sftp = NULL;
    
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(self.associatedSession, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        LIBSSH2_SFTP *sftpBuilder = libssh2_sftp_init(session);
        if (sftpBuilder) {
            libssh2_session_set_last_error(session, 0, NULL);
            sftp = sftpBuilder;
            break;
        }
        long rc = libssh2_session_last_errno(session);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (!sftp) {
        if (withComplete) withComplete();
        [self unsafeFileTransferSetErrorForFile:@"null" pathIsRemote:YES failureReason:@"libssh2_sftp_init was not able to receive session"];
        return;
    }
    
    self.associatedFileTransfer = sftp;
    self.connectedFileTransfer = YES;
    NSRLog(@"libssh2_sftp_init success");
    if (withComplete) withComplete();
}

- (nullable LIBSSH2_SFTP_HANDLE*)unsafeFileTransferOpenDirHandlerWithSession:(LIBSSH2_SESSION*)session
                                                                    withSFTP:(LIBSSH2_SFTP*)sftp
                                                                    withPath:(NSString*)path
{
    LIBSSH2_SFTP_HANDLE *handler = NULL;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        const char *cpath = [path UTF8String];
        LIBSSH2_SFTP_HANDLE *handlerBuilder = libssh2_sftp_open_ex(sftp,
                                                                   cpath,
                                                                   (unsigned int)strlen(cpath),
                                                                   0,
                                                                   0,
                                                                   LIBSSH2_SFTP_OPENDIR);
        if (handlerBuilder) {
            libssh2_session_set_last_error(session, 0, NULL);
            handler = handlerBuilder;
            break;
        }
        long rc = libssh2_session_last_errno(session);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (!handler) {
        [self unsafeFileTransferSetErrorForFile:path pathIsRemote:YES failureReason:@"remote permission denied"];
    }
    return handler;
}

- (nullable LIBSSH2_SFTP_HANDLE*)unsafeFileTransferOpenFileHandlerWithSession:(LIBSSH2_SESSION*)session
                                                                     withSFTP:(LIBSSH2_SFTP*)sftp
                                                                     withPath:(NSString*)path
                                                                     withFlag:(unsigned long)flags
                                                                     withMode:(long)mode
{
    LIBSSH2_SFTP_HANDLE *handler = NULL;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        const char *cpath = [path UTF8String];
        /*
         by using c path and strlen, utf8 char set with multi length will have the right space
         
         (lldb) po [path length];
         25

         (lldb) po strlen(cpath)
         29
         */
        LIBSSH2_SFTP_HANDLE *handlerBuilder = libssh2_sftp_open_ex(sftp,
                                                                   cpath,
                                                                   (unsigned int)strlen(cpath),
                                                                   flags,
                                                                   mode,
                                                                   LIBSSH2_SFTP_OPENFILE);
        if (handlerBuilder) {
            libssh2_session_set_last_error(session, 0, NULL);
            handler = handlerBuilder;
            break;
        }
        long rc = libssh2_session_last_errno(session);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (!handler) {
        [self unsafeFileTransferSetErrorForFile:path pathIsRemote:YES failureReason:@"remote permission denied"];
    }
    return handler;
}

- (nullable NSArray<NSRemoteFile*>*)unsafeGetDirFileListAt:(NSString*)withDirPath {
    if (![self unsafeValidateSessionSFTP]) {
        [self unsafeFileTransferSetErrorForFile:withDirPath pathIsRemote:YES failureReason:@"connection broken"];
        return NULL;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_SFTP *sftp = self.associatedFileTransfer;
    LIBSSH2_SFTP_HANDLE *handle = [self unsafeFileTransferOpenDirHandlerWithSession:session
                                                                           withSFTP:sftp
                                                                           withPath:withDirPath];
    if (!handle) {
        [self unsafeFileTransferSetErrorForFile:withDirPath pathIsRemote:YES failureReason:@"remote permission denied"];
        return NULL;
    }
    
    NSArray *ignoredFiles = @[@".", @".."];
    NSMutableArray *contents = [NSMutableArray array];
    
    long long rc = 0;
    do {
        char buffer[512];
        memset(buffer, 0, sizeof(buffer));
        LIBSSH2_SFTP_ATTRIBUTES fileAttributes = { 0 };
        NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
        while (true) {
            if ([date timeIntervalSinceNow] < 0) {
                libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
                break;
            }
            rc = libssh2_sftp_readdir(handle, buffer, sizeof(buffer), &fileAttributes);
            if (rc >= 0) { break; } // read success
            if (rc == LIBSSH2_ERROR_EAGAIN) { usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT); continue; } // go around
            break;
        }
        if (rc > 0) {
            NSString *fileName = [[NSString alloc] initWithBytes:buffer length:rc encoding:NSUTF8StringEncoding];
            if (![ignoredFiles containsObject:fileName]) {
                // Append a "/" at the end of all directories
                NSRemoteFile *file = [[NSRemoteFile alloc] initWithFilename:fileName];
                [file populateAttributes:fileAttributes];
                [contents addObject:file];
            }
        }
    } while (rc > 0);

    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (libssh2_sftp_closedir(handle) == LIBSSH2_ERROR_EAGAIN) {
        if ([date timeIntervalSinceNow] < 0) { break; }
        usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
    }
    if (rc < 0) {
        NSString *reason;
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            // only reachable when the deadline above expired mid retry
            reason = @"operation timed out";
        } else {
            reason = [[NSString alloc] initWithFormat:@"unable to read directory, libssh2 returns error %lld", rc];
        }
        [self unsafeFileTransferSetErrorForFile:withDirPath pathIsRemote:YES failureReason:reason];
        return NULL;
    }
    [contents sortUsingDescriptors: @[
        [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]
    ]];
    return contents;
}

- (nullable NSRemoteFile*)unsafeGetFileInfo:(NSString*)atPath
{
    if (![self unsafeValidateSessionSFTP]) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"connection broken"];
        return NULL;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_SFTP *sftp = self.associatedFileTransfer;
    LIBSSH2_SFTP_HANDLE *handle = [self unsafeFileTransferOpenFileHandlerWithSession:session
                                                                            withSFTP:sftp
                                                                            withPath:atPath
                                                                            withFlag:LIBSSH2_FXF_READ
                                                                            withMode:0];
    if (!handle) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"remote permission denied"];
        return NULL;
    }
    
    LIBSSH2_SFTP_ATTRIBUTES fileAttributes = { 0 };
    BOOL statSuccess = NO;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        ssize_t rc = libssh2_sftp_fstat(handle, &fileAttributes);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        if (rc == 0) {
            statSuccess = YES;
            break;
        }
        break;
    }

    date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (libssh2_sftp_closedir(handle) == LIBSSH2_ERROR_EAGAIN) {
        if ([date timeIntervalSinceNow] < 0) { break; }
        usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
    }

    if (!statSuccess) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"remote permission denied"];
        return NULL;
    }
    NSRemoteFile *file = [[NSRemoteFile alloc] initWithFilename:atPath.lastPathComponent];
    [file populateAttributes:fileAttributes];
    
    return file;
}

- (BOOL)unsafeUploadForFile:(NSString*)atPath
                toDirectory:(NSString*)toDirectory
                      named:(nullable NSString*)name
                 onProgress:(NSRemoteFileTransferProgressBlock _Nonnull)onProgress
    withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    NSString *localPath = [atPath stringByExpandingTildeInPath];
    NSURL *localFile = [[NSURL alloc] initFileURLWithPath:localPath];
    NSURL *remoteFile = [[NSURL alloc] initFileURLWithPath:toDirectory];
    remoteFile = [remoteFile URLByAppendingPathComponent:name ?: localFile.lastPathComponent];
    
//    NSRLog(@"uploading %@ to %@", localFile.path, remoteFile.path);
    
    BOOL isDir = NO;
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:localFile.path isDirectory:&isDir];
    if (!exists) {
        [self unsafeFileTransferSetErrorForFile:localFile.path pathIsRemote:NO failureReason:@"file not found"];
        return NO;
    }
    
    if (![self unsafeValidateSession]) { return NO; }
    LIBSSH2_SESSION *session = self.associatedSession;
    
    if (isDir) {
        [self unsafeFileTransferSetErrorForFile:localFile.path
                                   pathIsRemote:NO
                                  failureReason:@"this function does not support upload directory"];
        return NO;
    }
//    NSRLog(@"requesting upload file at %@ to %@", localFile.path, remoteFile.path);
    FILE *f = fopen([localFile.path UTF8String], "rb");
    if (!f) {
        [self unsafeFileTransferSetErrorForFile:localFile.path pathIsRemote:NO failureReason:@"failed to read"];
        return NO;
    }
    struct stat fi;
    memset(&fi, 0, sizeof(fi));
    if (stat([localFile.path UTF8String], &fi) != 0) {
        fclose(f);
        [self unsafeFileTransferSetErrorForFile:localFile.path pathIsRemote:NO failureReason:@"failed to read"];
        return NO;
    }
    LIBSSH2_CHANNEL *channel = NULL;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        LIBSSH2_CHANNEL *channelBuilder = libssh2_scp_send64(session,
                                                             [remoteFile.path UTF8String],
                                                             fi.st_mode & 0777,
                                                             (unsigned long)fi.st_size,
                                                             0,
                                                             0);
        if (channelBuilder) {
            libssh2_session_set_last_error(session, 0, NULL);
            channel = channelBuilder;
            break;
        }
        long rc = libssh2_session_last_errno(session);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (!channel) {
        [self unsafeFileTransferSetErrorForFile:localFile.path pathIsRemote:NO failureReason:@"remote permission denied"];
        return NO;
    }
    
    NSDate *begin = [[NSDate alloc] init];
    NSDate *previousProgressSent = [[NSDate alloc] initWithTimeIntervalSince1970:0];
    
    // 128k per transfer does not belong on the event loop thread stack
    char *buff = (char*)malloc(SFTP_BUFFER_SIZE);
    if (!buff) {
        fclose(f);
        LIBSSH2_CHANNEL_SHUTDOWN(channel);
        [self unsafeFileTransferSetErrorForFile:localFile.path pathIsRemote:NO failureReason:@"failed to allocate transfer buffer"];
        return NO;
    }
    size_t read_size;
    char *ptr;
    NSUInteger sent_size = 0;
    NSUInteger total_size = fi.st_size;
    while (sent_size < total_size) {
        if (continuationBlock && !continuationBlock()) { break; }
        if (!self.isConnectedFileTransfer) { break; }
        memset(buff, 0, SFTP_BUFFER_SIZE);
        read_size = fread(buff, 1, SFTP_BUFFER_SIZE, f);
        if (read_size <= 0) {
            break; // done or error
        }
        ptr = buff;
        long long rc = LIBSSH2_ERROR_EAGAIN;
        date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
        while (rc == LIBSSH2_ERROR_EAGAIN || read_size) {
            if ([date timeIntervalSinceNow] < 0) {
                libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
                rc = LIBSSH2_ERROR_TIMEOUT;
                break;
            }
            rc = libssh2_channel_write(channel, ptr, read_size);
            if (rc == LIBSSH2_ERROR_EAGAIN) {
                usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
                continue;
            } else if (rc > 0) {
                // rc indicates how many bytes were written this time
                sent_size += rc;
                ptr += rc;
                read_size -= rc;
            } else {
                // has error
                break;
            }
        };
        if (rc < 0 && rc != LIBSSH2_ERROR_EAGAIN) {
            break;
        }
        if (onProgress && [previousProgressSent timeIntervalSinceNow] < -0.2) {
            previousProgressSent = [[NSDate alloc] init];
            NSTimeInterval interval = [[[NSDate alloc] init] timeIntervalSinceDate:begin];
            double speed = 0;
            if (interval != 0) {
                speed = sent_size / interval;
            }
            NSProgress *progress = [[NSProgress alloc] init];
            [progress setTotalUnitCount:total_size];
            [progress setCompletedUnitCount:sent_size];
            dispatch_async(dispatch_get_main_queue(), ^{
                onProgress(atPath, progress, speed);
            });
        }
    };
    free(buff);
    [self unsafeReadLastError];
    
    if (sent_size < total_size) {
        [self unsafeFileTransferSetErrorForFile:localFile.path
                                   pathIsRemote:NO
                                  failureReason:@"transport sent did not write enough data"];
    }
    
    fclose(f);
    LIBSSH2_CHANNEL_SHUTDOWN(channel);
//    NSRLog(@"upload %@ to %@ done", localFile.path, remoteFile.path);
    if (onProgress) {
        NSProgress *progress = [[NSProgress alloc] init];
        [progress setTotalUnitCount:total_size];
        [progress setCompletedUnitCount:total_size];
        NSTimeInterval interval = [[[NSDate alloc] init] timeIntervalSinceDate:begin];
        double speed = 0;
        if (interval != 0) {
            speed = sent_size / interval;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            onProgress(atPath, progress, speed);
        });
    }
    return sent_size == total_size;
}

- (BOOL)unsafeUploadRecursiveForFile:(NSString*)atPath
                         toDirectory:(NSString*)toDirectory
                               named:(nullable NSString*)name
                          onProgress:(NSRemoteFileTransferProgressBlock _Nonnull)onProgress
             withContinuationHandler:(BOOL (^)(void))continuationBlock
                               depth:(int)depth
{
    @autoreleasepool {
        if (depth > SFTP_RECURSIVE_DEPTH) {
            [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:NO failureReason:@"too many items inside dir"];
            return NO;
        }
        if (continuationBlock && !continuationBlock()) {
            [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:NO failureReason:@"user cancel"];
            return NO;
        }
        BOOL isDir = NO;
        BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:atPath isDirectory:&isDir];
        if (!exists) {
            [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:NO failureReason:@"file not found"];
            return NO;
        }
        
        if (isDir) {
            NSError *error = NULL;
            NSArray *content = [NSFileManager.defaultManager contentsOfDirectoryAtPath:atPath
                                                                                 error:&error];
            if (error) {
                [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:NO failureReason:@"permission denied"];
                return NO;
            }
            NSURL *localBase = [[NSURL alloc] initFileURLWithPath:atPath];
            NSURL *remoteBase = [[[NSURL alloc] initFileURLWithPath:toDirectory]
                                 URLByAppendingPathComponent:name ?: localBase.lastPathComponent];
            // now create dir on remote
            if (![self unsafeCreateDirAndWait:remoteBase.path]) {
                [self unsafeFileTransferSetErrorForFile:remoteBase.path pathIsRemote:YES failureReason:@"remote permission denied"];
                return NO;
            }
            for (NSString *file in content) {
                NSURL *atPath = [localBase URLByAppendingPathComponent:file];
                NSURL *toDir = remoteBase;
                BOOL ret = [self unsafeUploadRecursiveForFile:atPath.path
                                                  toDirectory:toDir.path
                                                        named:nil
                                                   onProgress:onProgress
                                      withContinuationHandler:continuationBlock
                                                        depth:depth + 1];
                if (!ret) { return NO; }
            }
            return YES;
        } else {
            return [self unsafeUploadForFile:atPath
                                 toDirectory:toDirectory
                                       named:name
                                  onProgress:onProgress
                     withContinuationHandler:continuationBlock];
        }
    }
}

- (BOOL)unsafeDeleteForFile:(NSString*)atPath
          withProgressBlock:(NSRemoteFileDeleteProgressBlock _Nonnull)onProgress
    withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    if (![atPath hasPrefix:@"/"] || atPath.length < 1) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"invalid parameters"];
        return NO;
    }
    
#if DEBUG
    assert(atPath.length > 1);
#endif
    
    if (![self unsafeValidateSessionSFTP]) { return NO; }
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_SFTP *sftp = self.associatedFileTransfer;
//    NSRLog(@"removing file %@", atPath);
    
    return [self unsafeDeleteRecursivelyForPathAndReturnContinue:atPath
                                                     withSession:session
                                         withFileTransferHandler:sftp
                                                           depth:0
                                               withProgressBlock:onProgress
                                         withContinuationHandler:continuationBlock];
}

- (BOOL)unsafeCreateDirAndWait:(NSString*)atPath
{
    if (![atPath hasPrefix:@"/"] || atPath.length < 1) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"invalid parameter"];
        return NO;
    }
    
#if DEBUG
    assert(atPath.length > 1);
#endif
    
    if (![self unsafeValidateSessionSFTP]) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"connection broken"];
        return NO;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_SFTP *sftp = self.associatedFileTransfer;
//    NSRLog(@"creating dir %@", atPath);
    
    // before we create, ask to check if already exists
    NSRemoteFile *file = [self unsafeGetFileInfo:atPath];
    if (file) {
        if (file.isDirectory) { return YES; } // already exists
        // otherwise error later on
    }
    
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    long long rc = 0;
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        int mode = 0
        | LIBSSH2_SFTP_S_IRWXU
        | LIBSSH2_SFTP_S_IRGRP
        | LIBSSH2_SFTP_S_IXGRP
        | LIBSSH2_SFTP_S_IROTH
        | LIBSSH2_SFTP_S_IXOTH;
        const char *cpath = [atPath UTF8String];
        rc = libssh2_sftp_mkdir_ex(sftp, cpath, (unsigned int)strlen(cpath), mode);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (rc != 0) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"remote permission denied"];
        return NO;
    }
    return YES;
}

- (BOOL)unsafeDeleteRecursivelyForPathAndReturnContinue:(NSString*)atPath
                                            withSession:(LIBSSH2_SESSION*)session
                                withFileTransferHandler:(LIBSSH2_SFTP*)sftp
                                                  depth:(int)depth
                                      withProgressBlock:(NSRemoteFileDeleteProgressBlock _Nonnull)onProgress
                                withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    if (depth > SFTP_RECURSIVE_DEPTH) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"too many items inside dir"];
        return NO;
    }
    if (continuationBlock && !continuationBlock()) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"user cancel"];
        return NO;
    }
    
    // get file info at path
    NSRemoteFile *file = [self unsafeGetFileInfo:atPath];
    // note that we are unable to get handler for fstat with a dead link
    // call unlink is still possible, but we are unable to check for isDir
    if (file && file.isDirectory) {
        NSURL *curr = [[NSURL alloc] initFileURLWithPath:atPath];
        NSArray<NSRemoteFile*> *array = [self unsafeGetDirFileListAt:curr.path];
        for (NSRemoteFile *file in array) {
            NSURL *res = [curr URLByAppendingPathComponent:file.name];
            BOOL ret = [self unsafeDeleteRecursivelyForPathAndReturnContinue:res.path
                                                                 withSession:session
                                                     withFileTransferHandler:sftp
                                                                       depth:depth + 1
                                                           withProgressBlock:onProgress
                                                     withContinuationHandler:continuationBlock];
            if (!ret) { return NO; }
        }
//        NSRLog(@"calling rmdir at %@", atPath);
        if (onProgress) {
            dispatch_async(dispatch_get_main_queue(), ^{
                onProgress(atPath);
            });
        }
        NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
        long long rc = 0;
        while (true) {
            if ([date timeIntervalSinceNow] < 0) {
                libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
                break;
            }
            const char *cpath = [atPath UTF8String];
            rc = libssh2_sftp_rmdir_ex(sftp, cpath, (unsigned int)strlen(cpath));
            if (rc == LIBSSH2_ERROR_EAGAIN) {
                usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
                continue;
            }
            break;
        }
        [self unsafeReadLastError];
        if (rc != 0) {
            [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"remote permission denied"];
            return NO;
        }
        return YES;
    } else {
//        NSRLog(@"calling unlink at %@", atPath);
        if (onProgress) {
            dispatch_async(dispatch_get_main_queue(), ^{
                onProgress(atPath);
            });
        }
        NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
        long long rc = 0;
        while (true) {
            if ([date timeIntervalSinceNow] < 0) {
                libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
                break;
            }
            const char *cpath = [atPath UTF8String];
            rc = libssh2_sftp_unlink_ex(sftp, cpath, (unsigned int)strlen(cpath));
            if (rc == LIBSSH2_ERROR_EAGAIN) {
                usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
                continue;
            }
            break;
        }
        [self unsafeReadLastError];
        if (rc != 0) {
            [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"remote permission denied"];
            return NO;
        }
        return YES;
    }
}

- (BOOL)unsafeDownloadFromFileAndWait:(NSString*)atFullPath // full path
                          toLocalPath:(NSString*)toFullPath // full path
                           onProgress:(NSRemoteFileTransferProgressBlock)onProgress
              withContinuationHandler:(BOOL (^)(void))continuationBlock
{
    // we are not in charge to fix any stuff related to path
    // we are called from ourselves
    NSString *atPath = atFullPath;
    NSURL *localFile = [[NSURL alloc] initFileURLWithPath:toFullPath];
//    NSString *toPath = toFullPath;
    NSURL *remoteFile = [[NSURL alloc] initFileURLWithPath:atFullPath];
    
    //    NSRLog(@"%@ to %@", remoteFile.path, localFile.path);
    
    if (![self unsafeValidateSessionSFTP]) {
        [self unsafeFileTransferSetErrorForFile:atFullPath pathIsRemote:YES failureReason:@"broken connection"];
        return NO;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_SFTP *sftp = self.associatedFileTransfer;
    LIBSSH2_SFTP_HANDLE *handle = [self unsafeFileTransferOpenFileHandlerWithSession:session
                                                                            withSFTP:sftp
                                                                            withPath:atPath
                                                                            withFlag:LIBSSH2_FXF_READ
                                                                            withMode:0];
    if (!handle) {
        [self unsafeFileTransferSetErrorForFile:atFullPath pathIsRemote:YES failureReason:@"broken connection"];
        return NO;
    }
//    NSRLog(@"downloading file %@ to %@", atPath, toPath);
    
    struct stat fi;
    memset(&fi, 0, sizeof(fi));
    LIBSSH2_CHANNEL *channel = NULL;
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        LIBSSH2_CHANNEL *channelBuilder = libssh2_scp_recv(session, [atPath UTF8String], &fi);
        if (channelBuilder) {
            libssh2_session_set_last_error(session, 0, NULL);
            channel = channelBuilder;
            break;
        }
        long long rc = libssh2_session_last_errno(session);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (!channel) {
        libssh2_sftp_close_handle(handle);
        [self unsafeFileTransferSetErrorForFile:atFullPath pathIsRemote:YES failureReason:@"broken connection"];
        return NO;
    }
    
    int f = open([localFile.path UTF8String], O_WRONLY | O_CREAT, 0644);
    if (f < 0) {
        LIBSSH2_CHANNEL_SHUTDOWN(channel);
        libssh2_sftp_close_handle(handle);
        [self unsafeFileTransferSetErrorForFile:atFullPath pathIsRemote:YES failureReason:@"broken connection"];
        return NO;
    }
    
    NSDate *begin = [[NSDate alloc] init];
    NSDate *lastProgress = [[NSDate alloc] initWithTimeIntervalSince1970:0];
    
    // do note that the file could be empty
    // fi.st_size may be zero, the entire loop is going to be skipped
    long long recv_size = 0;
    // 128k per transfer does not belong on the event loop thread stack
    char *buff = (char*)malloc(SFTP_BUFFER_SIZE);
    if (!buff) {
        close(f);
        LIBSSH2_CHANNEL_SHUTDOWN(channel);
        libssh2_sftp_close_handle(handle);
        [self unsafeFileTransferSetErrorForFile:atFullPath pathIsRemote:YES failureReason:@"failed to allocate transfer buffer"];
        return NO;
    }
    // a read that stalls on eagain gives up after operationTimeout while
    // any progress re-arms the deadline, so long transfers are unaffected
    date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    while (recv_size < fi.st_size) {
        if (continuationBlock && !continuationBlock()) { break; }
        if (!self.isConnectedFileTransfer) { break; }
        long long recv_decision = SFTP_BUFFER_SIZE;
        memset(buff, 0, SFTP_BUFFER_SIZE);
        if ((fi.st_size - recv_size) < recv_decision) {
            // do not write over!
            // libssh2_channel_read may have dirty data
            recv_decision = (size_t)(fi.st_size - recv_size);
        }
        long long recv_write_size = libssh2_channel_read(channel, buff, recv_decision);
        if (recv_write_size < 0) {
            if (recv_write_size == LIBSSH2_ERROR_EAGAIN) {
                // do not change anything
                if ([date timeIntervalSinceNow] < 0) {
                    libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
                    break;
                }
                usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
                continue;
            }
            // error occurred
            break;
        }
        if (recv_write_size == 0) {
            // remote sent eof, no more data will arrive
            break;
        }
        if (recv_write_size > 0) {
            long long f_write_size = write(f, buff, recv_write_size);
            if (f_write_size < 0) {
                NSRLog(@"failed to write returns %lld", f_write_size);
                break;
            }
            if (f_write_size < recv_write_size) {
                NSRLog(@"write call failed to write all buffer, required %lld returns %lld",
                      f_write_size,
                      recv_write_size);
                break;
            }
            recv_size += f_write_size;
            date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
        }
        if (onProgress) {
            NSDate *now = [[NSDate alloc] init];
            if ([now timeIntervalSinceDate:lastProgress] > 0.1) {
                lastProgress = now;
                NSTimeInterval interval = [now timeIntervalSinceDate:begin];
                long long speed = 0;
                if (interval) {
                    speed = recv_size / interval;
                }
                NSProgress *progress = [[NSProgress alloc] init];
                [progress setTotalUnitCount:fi.st_size];
                [progress setCompletedUnitCount:recv_size];
                dispatch_async(dispatch_get_main_queue(), ^{
                    onProgress(remoteFile.path, progress, speed);
                });
            }
        }
    }
    free(buff);
    [self unsafeReadLastError];
    if (onProgress) {
        NSProgress *progress = [[NSProgress alloc] init];
        [progress setTotalUnitCount:fi.st_size];
        [progress setCompletedUnitCount:recv_size];
        NSTimeInterval interval = [[[NSDate alloc] init] timeIntervalSinceDate:begin];
        long long speed = 0;
        if (interval) {
            speed = recv_size / interval;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            onProgress(remoteFile.path, progress, speed);
        });
    }
    if (recv_size != fi.st_size) {
        [self unsafeFileTransferSetErrorForFile:atFullPath
                                   pathIsRemote:YES
                                  failureReason:@"transport receive did not write full data"];
    }
    [self unsafeReadLastError];
    
    close(f);
    LIBSSH2_CHANNEL_SHUTDOWN(channel);
    libssh2_sftp_close_handle(handle);
    return recv_size == fi.st_size;
}

- (BOOL)unsafeDownloadRecursiveAtPath:(NSString*)atPath
                          toLocalPath:(NSString*)toPath // target path, full path or inherit name from target
                           onProgress:(NSRemoteFileTransferProgressBlock)onProgress
              withContinuationHandler:(BOOL (^)(void))continuationBlock
                                depth:(int)depth
{
    @autoreleasepool {
        if (depth > SFTP_RECURSIVE_DEPTH) {
            [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"too many items inside dir"];
            return NO;
        }
        if (continuationBlock && !continuationBlock()) {
            [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"user canceled"];
            return NO;
        }
        
        atPath = [atPath stringByExpandingTildeInPath];
        
        NSURL *remoteFile = [[NSURL alloc] initFileURLWithPath:atPath];
        NSURL *localFile = [[NSURL alloc] initFileURLWithPath:toPath];
        
        // inherit filename from remote file path
        if ([toPath hasSuffix:@"/"]) {
            localFile = [localFile URLByAppendingPathComponent:atPath.lastPathComponent];
        }
        
        // now make sure the dir exists
        do {
            NSURL *dir = [localFile URLByDeletingLastPathComponent];
            [NSFileManager.defaultManager createDirectoryAtURL:dir
                                   withIntermediateDirectories:YES
                                                    attributes:NULL
                                                         error:NULL];
            BOOL isDir;
            BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:dir.path
                                                             isDirectory:&isDir];
            if (!exists || !isDir) {
                [self unsafeFileTransferSetErrorForFile:dir.path pathIsRemote:NO failureReason:@"permission denied"];
                return NO;
            }
        } while (false);
        
        // get list from remote
        NSRemoteFile *file = [self unsafeGetFileInfo:atPath];
        if (file && file.isDirectory) {
            NSArray<NSRemoteFile*> *array = [self unsafeGetDirFileListAt:atPath];
            if (!array) {
                [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"failed to retrieve information"];
                return NO;
            }
            // now because it is a directory, we create one on our local path
            NSURL *localBase = localFile; // don't remove this, it will make code cleaner
            // TODO: Copy All File Attribute
//            NSRLog(@"creating dir %@ to %@", remoteFile.path, localBase.path);
            [NSFileManager.defaultManager createDirectoryAtURL:localBase
                                   withIntermediateDirectories:YES
                                                    attributes:NULL
                                                         error:NULL];
            BOOL isDir = NO;
            BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:localBase.path isDirectory:&isDir];
            if (!exists || !isDir) {
                [self unsafeFileTransferSetErrorForFile:localBase.path pathIsRemote:NO failureReason:@"permission denied"];
                return NO;
            }
            NSURL *base = [[NSURL alloc] initFileURLWithPath:atPath];
            for (NSRemoteFile *file in array) {
                NSURL *targetPath = [base URLByAppendingPathComponent:file.name];
                NSURL *localTargetPath = [localBase URLByAppendingPathComponent:file.name];
                int ret = [self unsafeDownloadRecursiveAtPath:targetPath.path
                                                  toLocalPath:localTargetPath.path
                                                   onProgress:onProgress
                                      withContinuationHandler:continuationBlock
                                                        depth:depth + 1];
                if (!ret) { return NO; }
            }
            return YES;
        } else {
            // treat anything else as regular file or we will handle error later on
            // now because it is a "regular" file, overwrite requires to remove it
            BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:localFile.path];
            if (exists) {
                NSError *error = NULL;
                [NSFileManager.defaultManager removeItemAtURL:localFile error:&error];
                if (error) {
                    [self unsafeFileTransferSetErrorForFile:localFile.path pathIsRemote:NO failureReason:@"permission denied"];
                    return NO;
                }
            }
            return [self unsafeDownloadFromFileAndWait:remoteFile.path
                                           toLocalPath:localFile.path
                                            onProgress:onProgress
                               withContinuationHandler:continuationBlock];
        }
    }
}

- (BOOL)unsafeRenameFileAndWait:(NSString *)atPath
                    withNewPath:(NSString *)newPath
{
    if (![atPath hasPrefix:@"/"] || atPath.length < 1 || ![newPath hasPrefix:@"/"] || newPath.length < 1) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"invalid parameter"];
        return NO;
    }
    
#if DEBUG
    assert(atPath.length > 1);
    assert(newPath.length > 1);
#endif
    
    if (![self unsafeValidateSessionSFTP]) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"connection broken"];
        return NO;
    }
    LIBSSH2_SESSION *session = self.associatedSession;
    LIBSSH2_SFTP *sftp = self.associatedFileTransfer;
//    NSRLog(@"rename %@ to %@", atPath, newPath);
    
    NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.operationTimeout intValue]];
    long long rc = 0;
    while (true) {
        if ([date timeIntervalSinceNow] < 0) {
            libssh2_session_set_last_error(session, LIBSSH2_ERROR_TIMEOUT, NULL);
            break;
        }
        int mode = 0
        | LIBSSH2_SFTP_RENAME_OVERWRITE
        | LIBSSH2_SFTP_RENAME_ATOMIC
        | LIBSSH2_SFTP_RENAME_NATIVE;
        const char *acp = [atPath UTF8String];
        const char *ncp = [newPath UTF8String];
        rc = libssh2_sftp_rename_ex(sftp,
                                    acp,
                                    (unsigned int)strlen(acp),
                                    newPath.UTF8String,
                                    (unsigned int)strlen(ncp),
                                    mode);
        if (rc == LIBSSH2_ERROR_EAGAIN) {
            usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
            continue;
        }
        break;
    }
    [self unsafeReadLastError];
    if (rc != 0) {
        [self unsafeFileTransferSetErrorForFile:atPath pathIsRemote:YES failureReason:@"remote permission denied"];
        return NO;
    }
    return YES;
}

- (void)unsafeFileTransferSetErrorForFile:(NSString*)filePath
                             pathIsRemote:(BOOL)pathIsRemote
                            failureReason:(NSString*)failureReason
{
    NSString *description = [[NSString alloc] initWithFormat:@"%@ raising error %@ with file at path %@",
                             pathIsRemote ? @"remote" : @"local",
                             failureReason,
                             filePath];
    NSRLog(@"%@", description);
    @synchronized (self) {
        self.lastFileTransferError = description;
    }
}

@end
