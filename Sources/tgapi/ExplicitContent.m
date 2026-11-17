#import "Headers.h"

// "Allow explicit content".  Telegram decides what to hide from the
// restrictionReason objects the server attaches to channels, users and
// messages (reason "porn" on platform "ios" hides a whole channel, reason
// "sensitive" on platform "all" blurs media behind the 18+ gate).  A rule only
// applies when its platform names "all" or the current platform, so the
// platform string of every such object is overwritten in place with a value
// that matches nothing.  Patching in place keeps the byte layout, so this does
// not depend on the TL schema of the installed Telegram version.

#define kRestrictionReason          ((uint32_t)0xd0812f54) // restrictionReason#d0812f54
#define kAccountGetContentSettings  ((int32_t)0x8b9b4dae)  // account.getContentSettings
#define kAccountContentSettings     ((uint32_t)0x57e28221) // account.contentSettings#57e28221

BOOL FGAllowExplicitContentEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:TGExtraAllowExplicitContentKey];
}

// Reads a TL string at offset; returns NO when it does not fit the buffer.
static BOOL readTLString(const uint8_t *bytes, NSUInteger length, NSUInteger offset,
                         NSUInteger *dataOffset, NSUInteger *dataLength, NSUInteger *totalLength) {
    if (offset >= length) return NO;
    NSUInteger headerLength = 1;
    NSUInteger stringLength = bytes[offset];
    if (stringLength == 254) {
        if (length - offset < 4) return NO;
        stringLength = bytes[offset + 1] | (bytes[offset + 2] << 8) | (bytes[offset + 3] << 16);
        if (stringLength < 254) return NO;
        headerLength = 4;
    } else if (stringLength == 255) {
        return NO;
    }
    NSUInteger total = (headerLength + stringLength + 3) & ~(NSUInteger)3;
    if (length - offset < total) return NO;
    *dataOffset = offset + headerLength;
    *dataLength = stringLength;
    *totalLength = total;
    return YES;
}

// Platform ("ios", "all", "ios-android") and reason ("porn", "sensitive")
// are short lowercase tokens; anything else is not a restrictionReason.
static BOOL isToken(const uint8_t *bytes, NSUInteger offset, NSUInteger length) {
    if (length == 0 || length > 64) return NO;
    for (NSUInteger i = 0; i < length; i++) {
        uint8_t c = bytes[offset + i];
        if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_')) return NO;
    }
    return YES;
}

static BOOL isFileResponse(const uint8_t *bytes, NSUInteger length) {
    if (length < 4) return NO;
    uint32_t signature = 0;
    memcpy(&signature, bytes, 4);
    return signature == 0x096a18d5   // upload.file
        || signature == 0xf18cda44   // upload.fileCdnRedirect
        || signature == 0xa99fca4f   // upload.cdnFile
        || signature == 0x21e753bc;  // upload.webFile
}

static NSUInteger neutralizeRestrictionReasons(uint8_t *bytes, NSUInteger length) {
    NSUInteger patched = 0;
    for (NSUInteger offset = 0; offset + 8 <= length; offset += 4) {
        uint32_t signature = 0;
        memcpy(&signature, bytes + offset, 4);
        if (signature != kRestrictionReason) continue;

        NSUInteger platformOffset, platformLength, platformTotal;
        NSUInteger reasonOffset, reasonLength, reasonTotal;
        NSUInteger textOffset, textLength, textTotal;
        NSUInteger cursor = offset + 4;
        if (!readTLString(bytes, length, cursor, &platformOffset, &platformLength, &platformTotal)) continue;
        if (!isToken(bytes, platformOffset, platformLength)) continue;
        cursor += platformTotal;
        if (!readTLString(bytes, length, cursor, &reasonOffset, &reasonLength, &reasonTotal)) continue;
        if (!isToken(bytes, reasonOffset, reasonLength)) continue;
        cursor += reasonTotal;
        if (!readTLString(bytes, length, cursor, &textOffset, &textLength, &textTotal)) continue;

        memset(bytes + platformOffset, '_', platformLength);
        patched++;
        offset = cursor + textTotal - 4;
    }
    return patched;
}

NSData *FGPatchExplicitContent(NSData *data, int32_t functionID) {
    if (data.length < 4) return nil;
    const uint8_t *source = data.bytes;
    if (isFileResponse(source, data.length)) return nil;

    BOOL isContentSettings = NO;
    if (functionID == kAccountGetContentSettings && data.length >= 8) {
        uint32_t signature = 0;
        memcpy(&signature, source, 4);
        isContentSettings = signature == kAccountContentSettings;
    }

    NSMutableData *copy = nil;
    if (isContentSettings) {
        // sensitive_enabled:flags.0, sensitive_can_change:flags.1
        copy = [data mutableCopy];
        uint32_t flags = 0;
        memcpy(&flags, (uint8_t *)copy.mutableBytes + 4, 4);
        flags |= 0x3;
        memcpy((uint8_t *)copy.mutableBytes + 4, &flags, 4);
        return copy;
    }

    // Look for the constructor before copying: most payloads carry none.
    BOOL found = NO;
    for (NSUInteger offset = 0; offset + 8 <= data.length; offset += 4) {
        uint32_t signature = 0;
        memcpy(&signature, source + offset, 4);
        if (signature == kRestrictionReason) { found = YES; break; }
    }
    if (!found) return nil;

    copy = [data mutableCopy];
    if (neutralizeRestrictionReasons(copy.mutableBytes, copy.length) == 0) return nil;
    return copy;
}
