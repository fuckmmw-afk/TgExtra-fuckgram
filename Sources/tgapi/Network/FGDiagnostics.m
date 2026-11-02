#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <mach-o/dyld.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
#import <sys/utsname.h>
#import <unistd.h>
#import "FGDiagnostics.h"
#import "../Core/FGCoreGate.h"

// Asks the kernel to accept each slice's code signature the way dyld does
// before mapping (F_ADDFILESIGS_RETURN), then asks for the library validation
// verdict (F_CHECK_LV). Nothing from the file is executed.
static NSDictionary *FGCheckSlice(int fd, off_t offset, NSData *file, BOOL includeBlob) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    const struct mach_header_64 *header = (const void *)((const uint8_t *)file.bytes + offset);
    if ((NSUInteger)offset + sizeof *header > file.length || header->magic != MH_MAGIC_64) {
        result[@"error"] = @"not a 64-bit Mach-O slice";
        return result;
    }
    result[@"cpusubtype"] = @(header->cpusubtype & ~CPU_SUBTYPE_MASK);
    const uint8_t *command = (const uint8_t *)(header + 1);
    const struct linkedit_data_command *signature = NULL;
    for (uint32_t i = 0; i < header->ncmds; ++i) {
        const struct load_command *lc = (const void *)command;
        if (lc->cmd == LC_CODE_SIGNATURE) signature = (const void *)lc;
        command += lc->cmdsize;
    }
    if (!signature) {
        result[@"addsigs"] = @"no LC_CODE_SIGNATURE";
        return result;
    }
    fsignatures_t sigs = {
        .fs_file_start = offset,
        .fs_blob_start = (void *)(uintptr_t)signature->dataoff,
        .fs_blob_size = signature->datasize,
    };
    result[@"addsigs"] = fcntl(fd, F_ADDFILESIGS_RETURN, &sigs) == -1
        ? [NSString stringWithFormat:@"errno %d (%s)", errno, strerror(errno)] : @"ok";
    char message[1024] = {0};
    fchecklv_t lv = {.lv_file_start = offset, .lv_error_message_size = sizeof message, .lv_error_message = message};
    result[@"library_validation"] = fcntl(fd, F_CHECK_LV, &lv) == -1
        ? [NSString stringWithFormat:@"errno %d: %s", errno, message] : @"ok";
    if (includeBlob && (NSUInteger)offset + signature->dataoff + signature->datasize <= file.length) {
        NSData *blob = [file subdataWithRange:NSMakeRange((NSUInteger)offset + signature->dataoff, signature->datasize)];
        result[@"signature_base64"] = [blob base64EncodedStringWithOptions:0];
    }
    return result;
}

NSDictionary *FGSignatureReport(NSString *path, BOOL includeBlobs) {
    NSMutableDictionary *report = [NSMutableDictionary dictionaryWithObject:path.lastPathComponent forKey:@"file"];
    NSData *file = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (!file || fd < 0) {
        report[@"error"] = @"cannot read";
        if (fd >= 0) close(fd);
        return report;
    }
    NSMutableArray *slices = [NSMutableArray array];
    const struct fat_header *fat = file.bytes;
    if (file.length >= sizeof *fat && OSSwapBigToHostInt32(fat->magic) == FAT_MAGIC) {
        const struct fat_arch *archs = (const void *)(fat + 1);
        for (uint32_t i = 0; i < OSSwapBigToHostInt32(fat->nfat_arch); ++i) {
            off_t offset = OSSwapBigToHostInt32(archs[i].offset);
            [slices addObject:FGCheckSlice(fd, offset, file, includeBlobs)];
        }
    } else {
        [slices addObject:FGCheckSlice(fd, 0, file, includeBlobs)];
    }
    close(fd);
    report[@"slices"] = slices;
    return report;
}

NSString *FGInjectedImagePath(void) {
    Dl_info info;
    return dladdr((const void *)&FGCoreShouldRun, &info) && info.dli_fname ? @(info.dli_fname) : nil;
}

NSDictionary *FGProcessInfo(void) {
    struct utsname name;
    uname(&name);
    const struct mach_header *main = _dyld_get_image_header(0);
    return @{
        @"machine": @(name.machine),
        @"os": NSProcessInfo.processInfo.operatingSystemVersionString,
        @"process_cpusubtype": @(main ? (main->cpusubtype & ~CPU_SUBTYPE_MASK) : -1),
        @"image": FGInjectedImagePath() ?: @"?",
        @"core_source": @(getenv("FUCKGRAM_CORE_SOURCE") ?: "?"),
        @"loader_error": @(getenv("FUCKGRAM_LOADER_ERROR") ?: ""),
    };
}
