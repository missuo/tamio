//
//  NSRemoteTextDecoder.h
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Turns one stream of a channel's output into text. The network cuts output
/// wherever it likes, so a character can end in a later read than it began:
/// its first bytes are kept until the rest arrive. Use one per stream, as
/// stdout and stderr are cut independently.
@interface NSRemoteTextDecoder : NSObject

/// The text completed by these bytes, empty when they only begin a character.
- (NSString *)decode:(const void *)bytes length:(NSUInteger)length;

/// What is left once the stream has ended: U+FFFD for a character that was
/// never completed, otherwise empty.
- (NSString *)finish;

@end

NS_ASSUME_NONNULL_END
