//
//  NSRemoteTextDecoder.m
//

#import "NSRemoteTextDecoder.h"
#import "UTF8Stream.h"

@implementation NSRemoteTextDecoder {
    UTF8Stream _stream;
}

- (NSString *)decode:(const void *)bytes length:(NSUInteger)length {
    if (length < 1) { return @""; }
    NSMutableData *text = [[NSMutableData alloc] initWithLength:UTF8StreamCapacity(length)];
    if (!text) { return @""; }
    size_t written = UTF8StreamRead(&_stream, bytes, length, [text mutableBytes]);
    return [self stringWithBytes:[text bytes] length:written];
}

- (NSString *)finish {
    uint8_t text[3];
    size_t written = UTF8StreamFinish(&_stream, text);
    return [self stringWithBytes:text length:written];
}

- (NSString *)stringWithBytes:(const void *)bytes length:(size_t)length {
    // never nil, the stream only writes valid UTF-8
    return [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding] ?: @"";
}

@end
