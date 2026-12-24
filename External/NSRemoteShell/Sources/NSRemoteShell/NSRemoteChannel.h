//
//  NSRemoteChannel.h
//  
//
//  Created by Lakr Aream on 2022/2/6.
//

#import <Foundation/Foundation.h>

#import "GenericHeaders.h"
#import "NSRemoteShell.h"

NS_ASSUME_NONNULL_BEGIN

@interface NSRemoteChannel : NSObject <NSRemoteOperableObject>

typedef NSString* _Nonnull (^NSRemoteChannelRequestDataBlock)(void);
typedef void (^NSRemoteChannelReceiveDataBlock)(NSString *);
typedef BOOL (^NSRemoteChannelContinuationBlock)(void);
typedef CGSize (^NSRemoteChannelTerminalSizeBlock)(void);

@property (nonatomic, nullable, readonly, assign) LIBSSH2_SESSION *representedSession;
@property (nonatomic, nullable, readonly, assign) LIBSSH2_CHANNEL *representedChannel;

@property (nonatomic, readonly) BOOL channelCompleted;

@property (nonatomic, readonly, assign) int exitStatus;

/// The encoding received bytes are decoded with before they reach the
/// receive block: an NSStringEncoding, 0 for UTF-8 (the default). The shell
/// that owns the channel sets it, so a server whose commands print in, say,
/// GBK is decoded as GBK instead of arriving as mojibake.
@property (nonatomic, assign) NSUInteger outputEncoding;

- (instancetype)initWithRepresentedSession:(LIBSSH2_SESSION*)representedSession
                     withRepresentedChanel:(LIBSSH2_CHANNEL*)representedChannel;

- (void)onTermination:(dispatch_block_t)terminationHandler;

- (void)setRequestDataChain:(NSRemoteChannelRequestDataBlock _Nonnull)requestData;
- (void)setReceivedDataChain:(NSRemoteChannelReceiveDataBlock _Nonnull)receiveData;
- (void)setContinuationChain:(NSRemoteChannelContinuationBlock _Nonnull)continuation;
- (void)setTerminalSizeChain:(NSRemoteChannelTerminalSizeBlock _Nonnull)terminalSize;

- (void)setChannelTimeoutWith:(double)timeoutValueFromNowInSecond;
- (void)setChannelTimeoutWithScheduled:(NSDate*)timeoutDate;

- (void)unsafeChannelTerminalSizeUpdate;

- (void)unsafeCallNonblockingOperations;
- (BOOL)unsafeInsanityCheckAndReturnDidSuccess;
- (void)unsafeDisconnectAndPrepareForRelease;

@end

NS_ASSUME_NONNULL_END
