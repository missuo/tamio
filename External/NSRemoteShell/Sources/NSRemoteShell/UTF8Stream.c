//
//  UTF8Stream.c
//

#include "UTF8Stream.h"

#include <string.h>

static size_t writeReplacement(uint8_t *output) {
    output[0] = 0xEF;
    output[1] = 0xBF;
    output[2] = 0xBD;
    return 3;
}

/// Starts a character of more than one byte, or returns 0 if `byte` can not.
/// The second byte's range is narrower after some leads: it rules out overlong
/// forms, surrogates and anything past U+10FFFF.
static int beginCharacter(UTF8Stream *stream, uint8_t byte) {
    stream->lower = 0x80;
    stream->upper = 0xBF;
    if (byte >= 0xC2 && byte <= 0xDF) {
        stream->needed = 1;
    } else if (byte >= 0xE0 && byte <= 0xEF) {
        stream->needed = 2;
        if (byte == 0xE0) { stream->lower = 0xA0; }
        if (byte == 0xED) { stream->upper = 0x9F; }
    } else if (byte >= 0xF0 && byte <= 0xF4) {
        stream->needed = 3;
        if (byte == 0xF0) { stream->lower = 0x90; }
        if (byte == 0xF4) { stream->upper = 0x8F; }
    } else {
        return 0;
    }
    stream->held[0] = byte;
    stream->heldCount = 1;
    return 1;
}

size_t UTF8StreamRead(UTF8Stream *stream, const uint8_t *input, size_t length, uint8_t *output) {
    size_t written = 0;
    for (size_t index = 0; index < length; index++) {
        uint8_t byte = input[index];
        if (stream->needed > 0) {
            if (byte >= stream->lower && byte <= stream->upper) {
                stream->held[stream->heldCount++] = byte;
                stream->lower = 0x80;
                stream->upper = 0xBF;
                if (--stream->needed == 0) {
                    memcpy(output + written, stream->held, stream->heldCount);
                    written += stream->heldCount;
                    stream->heldCount = 0;
                }
                continue;
            }
            // the held character ends here unfinished, and this byte starts anew
            written += UTF8StreamFinish(stream, output + written);
        }
        if (byte < 0x80) {
            output[written++] = byte;
        } else if (!beginCharacter(stream, byte)) {
            written += writeReplacement(output + written);
        }
    }
    return written;
}

size_t UTF8StreamFinish(UTF8Stream *stream, uint8_t *output) {
    if (stream->needed == 0) { return 0; }
    stream->needed = 0;
    stream->heldCount = 0;
    return writeReplacement(output);
}
