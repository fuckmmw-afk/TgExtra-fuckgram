#import <CommonCrypto/CommonDigest.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
#import "FGInstallFingerprint.h"

// First slice of a thin or fat Mach-O, or NSNotFound.
static NSUInteger FGFirstSlice(NSData *data) {
    if (data.length < sizeof(struct fat_header)) return NSNotFound;
    const struct fat_header *fat = data.bytes;
    if (OSSwapBigToHostInt32(fat->magic) == FAT_MAGIC) {
        const struct fat_arch *arch = (const void *)(fat + 1);
        if (data.length < sizeof *fat + sizeof *arch) return NSNotFound;
        return OSSwapBigToHostInt32(arch->offset);
    }
    return ((const struct mach_header_64 *)data.bytes)->magic == MH_MAGIC_64 ? 0 : NSNotFound;
}

// Fills the non-system libraries ([kind, path]) and the XML entitlements.
static void FGReadBinary(NSString *path, NSMutableArray *dylibs, NSString **entitlements) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
    NSUInteger base = data ? FGFirstSlice(data) : NSNotFound;
    if (base == NSNotFound || base + sizeof(struct mach_header_64) > data.length) return;
    const uint8_t *bytes = data.bytes;
    const struct mach_header_64 *header = (const void *)(bytes + base);
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    const uint8_t *end = cursor + header->sizeofcmds;
    if (end > bytes + data.length) return;
    for (uint32_t i = 0; i < header->ncmds && cursor + sizeof(struct load_command) <= end; ++i) {
        const struct load_command *command = (const void *)cursor;
        if (command->cmdsize == 0) break;
        NSString *kind = nil;
        switch (command->cmd) {
            case LC_LOAD_DYLIB: kind = @"load"; break;
            case LC_LOAD_WEAK_DYLIB: kind = @"weak"; break;
            case LC_REEXPORT_DYLIB: kind = @"reexport"; break;
            case LC_LOAD_UPWARD_DYLIB: kind = @"upward"; break;
        }
        if (kind) {
            const struct dylib_command *dylib = (const void *)command;
            NSString *name = @((const char *)command + dylib->dylib.name.offset);
            if (![name hasPrefix:@"/System/"] && ![name hasPrefix:@"/usr/"]) [dylibs addObject:@[kind, name]];
        }
        if (command->cmd == LC_CODE_SIGNATURE) {
            const struct linkedit_data_command *signature = (const void *)command;
            NSUInteger start = base + signature->dataoff;
            if (start + 12 <= data.length) {
                uint32_t count = OSSwapBigToHostInt32(*(const uint32_t *)(bytes + start + 8));
                for (uint32_t k = 0; k < count && start + 12 + (k + 1) * 8 <= data.length; ++k) {
                    uint32_t offset = OSSwapBigToHostInt32(*(const uint32_t *)(bytes + start + 12 + k * 8 + 4));
                    if (start + offset + 8 > data.length) continue;
                    uint32_t magic = OSSwapBigToHostInt32(*(const uint32_t *)(bytes + start + offset));
                    uint32_t length = OSSwapBigToHostInt32(*(const uint32_t *)(bytes + start + offset + 4));
                    if (magic == 0xfade7171 && length > 8 && start + offset + length <= data.length) {
                        *entitlements = [[NSString alloc] initWithBytes:bytes + start + offset + 8
                                                                 length:length - 8 encoding:NSUTF8StringEncoding];
                    }
                }
            }
        }
        cursor += command->cmdsize;
    }
}

static NSString *FGSHA256(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString string];
    for (size_t i = 0; i < sizeof digest; ++i) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

NSDictionary *FGInstallFingerprint(long long tweakBuild) {
    NSString *root = NSBundle.mainBundle.bundlePath;
    NSFileManager *files = NSFileManager.defaultManager;
    NSMutableArray *bundlePaths = [NSMutableArray arrayWithObject:@""];
    for (NSString *name in [[files contentsOfDirectoryAtPath:[root stringByAppendingPathComponent:@"PlugIns"] error:NULL]
                            sortedArrayUsingSelector:@selector(compare:)]) {
        if ([name hasSuffix:@".appex"]) [bundlePaths addObject:[@"PlugIns" stringByAppendingPathComponent:name]];
    }
    NSMutableArray *bundles = [NSMutableArray array];
    for (NSString *relative in bundlePaths) {
        NSString *folder = [root stringByAppendingPathComponent:relative];
        NSData *info = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"Info.plist"]];
        NSDictionary *plist = info ? [NSPropertyListSerialization propertyListWithData:info options:0 format:NULL error:NULL] : nil;
        NSString *executable = [plist isKindOfClass:NSDictionary.class] ? plist[@"CFBundleExecutable"] : nil;
        if (!executable) continue;
        NSMutableArray *dylibs = [NSMutableArray array];
        NSString *entitlements = @"";
        FGReadBinary([folder stringByAppendingPathComponent:executable], dylibs, &entitlements);
        [bundles addObject:@{
            @"path": relative,
            @"executable": executable,
            @"info_plist": [info base64EncodedStringWithOptions:0],
            @"entitlements": entitlements ?: @"",
            @"dylibs": dylibs,
            @"has_profile": @([files fileExistsAtPath:[folder stringByAppendingPathComponent:@"embedded.mobileprovision"]]),
        }];
    }
    NSMutableArray *list = [NSMutableArray array];
    NSMutableArray *dylibLocations = [NSMutableArray array];
    NSDirectoryEnumerator *walker = [files enumeratorAtPath:root];
    for (NSString *relative in walker) {
        NSDictionary *attributes = walker.fileAttributes;
        if (![attributes.fileType isEqualToString:NSFileTypeRegular]) continue;
        [list addObject:@{@"path": relative, @"size": @(attributes.fileSize)}];
        if ([relative.lastPathComponent isEqualToString:@"fuckgram.dylib"]) [dylibLocations addObject:relative];
    }
    NSData *profile = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"embedded.mobileprovision"]];
    return @{
        @"bundles": bundles,
        @"files": list,
        @"dylib_locations": dylibLocations,
        @"profile_sha256": profile ? FGSHA256(profile) : @"",
        @"tweak_build": @(tweakBuild),
    };
}
