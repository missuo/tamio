//
//  UTF8Stream.h
//
//  Repairs UTF-8 that arrives in pieces. Plain C, so that it has no opinion
//  about where the bytes come from.
//

#ifndef UTF8Stream_h
#define UTF8Stream_h

#include <stddef.h>
#include <stdint.h>

/// The start of a character whose remaining bytes have not arrived yet.
/// Zero it before the first use.
typedef struct {
    uint8_t held[4];
    uint8_t heldCount;
    uint8_t needed;
    uint8_t lower;
    uint8_t upper;
} UTF8Stream;

/// The most bytes UTF8StreamRead can write for `length` bytes of input: each
/// one may become a three byte U+FFFD, and so may the character held before it.
#define UTF8StreamCapacity(length) ((length) * 3 + 3)

/// Writes the complete characters of `input` to `output` and returns how many
/// bytes that took. A character cut off by the end of `input` is held for the
/// next call; bytes that can not be UTF-8 become U+FFFD.
size_t UTF8StreamRead(UTF8Stream *stream, const uint8_t *input, size_t length, uint8_t *output);

/// Ends the stream. A character still held will never be completed, so it
/// becomes one U+FFFD. `output` needs room for three bytes.
size_t UTF8StreamFinish(UTF8Stream *stream, uint8_t *output);

#endif /* UTF8Stream_h */
