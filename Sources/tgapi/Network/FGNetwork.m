#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/message.h>
#import "FGNetwork.h"
#import "FGServerKey.h"
#import "FGDiagnostics.h"
#import "../Constants.h"
#import "../UI/TGExtraFeatures.h"
#import "../Core/FGCoreGate.h"

#ifndef FG_CORE_BUILD
#define FG_CORE_BUILD 0
#endif
#ifndef FG_CORE_VERSION
#define FG_CORE_VERSION 0.0.0
#endif
// Lowest hand-off ABI (FG_LOADER_ABI in FGCoreGate.c) of the injected copy
// this core works with; the server only offers a core to copies that satisfy it.
#define FG_MIN_LOADER_ABI 1
#define FG_STR2(x) #x
#define FG_STR(x) FG_STR2(x)

// Read by the server when a core is published.
__attribute__((used)) static const char kFGBuildMarker[] =
    "FGCORE-BUILD:" FG_STR(FG_CORE_BUILD) ";VERSION:" FG_STR(FG_CORE_VERSION)
    ";ABI:" FG_STR(FG_MIN_LOADER_ABI) ";";

NSString *const FGNetworkStateChangedNotification = @"FGNetworkStateChanged";
NSString *const FGNetworkAutoSyncKey = @"FGNetworkAutoSync";
NSString *const FGNetworkAutoUpdateKey = @"FGNetworkAutoUpdate";
static NSString *const kServerURLKey = @"FGNetworkServerURL";
static NSString *const kSyncKeyKey = @"FGNetworkSyncKey";
static NSString *const kBaseRevisionKey = @"FGSyncBaseRevision";
static NSString *const kBaseHashKey = @"FGSyncBaseHash";
static NSString *const kLastSyncKey = @"FGSyncLastDate";
static NSString *const kLastUpdateCheckKey = @"FGUpdateLastCheck";
static NSString *const kDefaultServer = @"https://fuckmmw.space/fuckgram";
static const NSTimeInterval kUpdateCheckInterval = 6 * 3600;

// Tweak settings that follow the owner across devices. Network settings
// themselves stay per device.
static NSArray<NSString *> *FGSyncedKeys(void) {
    return @[
        kDisableOnlineStatus, kDisableTypingStatus, kDisableRecordingVideoStatus,
        kDisableUploadingVideoStatus, kDisableRecordingVoiceStatus, kDisableUploadingVoiceStatus,
        kDisableUploadingPhotoStatus, kDisableUploadingFileStatus, kDisableChoosingLocationStatus,
        kDisableChoosingContactStatus, kDisablePlayingGameStatus, kDisableRecordingRoundVideoStatus,
        kDisableUploadingRoundVideoStatus, kDisableSpeakingInGroupCallStatus,
        kDisableChoosingStickerStatus, kDisableEmojiInteractionStatus,
        kDisableEmojiAcknowledgementStatus, kDisableMessageReadReceipt, kDisableStoriesReadReceipt,
        kDisableAllAds, kDisableForwardRestriction, FAKE_LOCATION_ENABLED_KEY, FAKE_LATITUDE_KEY,
        FAKE_LONGITUDE_KEY, FILE_PICKER_FIX_KEY, @"TGExtraLanguage", TGExtraReactionGlowKey,
        TGExtraReactionGlowSizeKey, TGExtraReactionGlowBrightnessKey,
        @"TGExtraAllowExplicitContent", TGExtraUseIPhoneMicKey, TGExtraNeverStopMusicKey,
    ];
}

static NSString *FGHex(const unsigned char *bytes, size_t length) {
    NSMutableString *hex = [NSMutableString stringWithCapacity:length * 2];
    for (size_t i = 0; i < length; ++i) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

static NSString *FGFileSHA256(NSURL *url) {
    NSInputStream *stream = [NSInputStream inputStreamWithURL:url];
    [stream open];
    if (stream.streamStatus != NSStreamStatusOpen) return nil;
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t *buffer = malloc(1 << 20);
    NSInteger read;
    while ((read = [stream read:buffer maxLength:1 << 20]) > 0) CC_SHA256_Update(&context, buffer, (CC_LONG)read);
    free(buffer);
    [stream close];
    if (read < 0) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    return FGHex(digest, sizeof digest);
}

static NSString *FGRelativeDate(NSDate *date) {
    if (!date) return @"never";
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.dateStyle = NSDateFormatterShortStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    formatter.doesRelativeDateFormatting = YES;
    return [formatter stringFromDate:date];
}

// Team of the signature the app was installed with, from the provisioning
// profile's plist inside its CMS wrapper.
static NSString *FGInstalledTeamID(void) {
    NSString *file = [NSBundle.mainBundle pathForResource:@"embedded" ofType:@"mobileprovision"];
    NSData *data = file ? [NSData dataWithContentsOfFile:file] : nil;
    if (!data) return nil;
    NSData *open = [@"<?xml" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *close = [@"</plist>" dataUsingEncoding:NSUTF8StringEncoding];
    NSRange start = [data rangeOfData:open options:0 range:NSMakeRange(0, data.length)];
    if (start.location == NSNotFound) return nil;
    NSRange end = [data rangeOfData:close options:0
                              range:NSMakeRange(start.location, data.length - start.location)];
    if (end.location == NSNotFound) return nil;
    NSData *plist = [data subdataWithRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)];
    NSDictionary *profile = [NSPropertyListSerialization propertyListWithData:plist options:0
                                                                       format:NULL error:NULL];
    NSArray *teams = [profile isKindOfClass:NSDictionary.class] ? profile[@"TeamIdentifier"] : nil;
    return [teams.firstObject isKindOfClass:NSString.class] ? teams.firstObject : nil;
}

@interface FGNetwork () <NSURLSessionDownloadDelegate>
@property (nonatomic, readwrite) FGSyncState syncState;
@property (nonatomic, readwrite, copy) NSString *syncStatus;
@property (nonatomic, readwrite) FGUpdateState updateState;
@property (nonatomic, readwrite, copy) NSString *updateStatus;
@end

@implementation FGNetwork {
    NSURLSession *_session;
    NSURLSession *_downloadSession;
    NSDictionary *_conflictRemote;
    NSDictionary *_availableManifest;
    NSString *_observedHash;
    NSUInteger _changeGeneration;
    BOOL _applyingRemote;
}

+ (instancetype)shared {
    static FGNetwork *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [FGNetwork new]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        [NSUserDefaults.standardUserDefaults registerDefaults:@{FGNetworkAutoSyncKey: @YES}];
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.timeoutIntervalForRequest = 20;
        _session = [NSURLSession sessionWithConfiguration:configuration];
        _syncStatus = self.isConfigured ? [self lastSyncDescription] : @"Not configured";
        _updateStatus = @"Not checked yet";
        [self restorePendingUpdateState];
        _observedHash = [self snapshotHash:[self localSnapshot]];
    }
    return self;
}

#pragma mark - Configuration

- (NSUserDefaults *)defaults { return NSUserDefaults.standardUserDefaults; }

- (NSString *)serverURL {
    NSString *value = [self.defaults stringForKey:kServerURLKey];
    return value.length ? value : kDefaultServer;
}

- (void)setServerURL:(NSString *)serverURL {
    NSString *trimmed = [serverURL stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    while ([trimmed hasSuffix:@"/"]) trimmed = [trimmed substringToIndex:trimmed.length - 1];
    if (trimmed.length && ![trimmed isEqualToString:kDefaultServer]) [self.defaults setObject:trimmed forKey:kServerURLKey];
    else [self.defaults removeObjectForKey:kServerURLKey];
}

- (NSString *)syncKey { return [self.defaults stringForKey:kSyncKeyKey] ?: @""; }

- (void)setSyncKey:(NSString *)syncKey {
    NSString *trimmed = [syncKey stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length) [self.defaults setObject:trimmed forKey:kSyncKeyKey];
    else [self.defaults removeObjectForKey:kSyncKeyKey];
}

- (BOOL)isConfigured { return self.syncKey.length > 0; }

- (void)announce {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:FGNetworkStateChangedNotification object:self];
    });
}

#pragma mark - HTTP

- (NSMutableURLRequest *)requestForPath:(NSString *)path {
    NSURL *url = [NSURL URLWithString:[self.serverURL stringByAppendingFormat:@"/api/v1%@", path]];
    if (!url) return nil;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    [request setValue:[@"Bearer " stringByAppendingString:self.syncKey] forHTTPHeaderField:@"Authorization"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    return request;
}

// Completion runs on the main queue with the decoded JSON object and the
// HTTP status, or with an error message.
- (void)send:(NSURLRequest *)request
  completion:(void (^)(NSDictionary *json, NSInteger status, NSString *error))completion {
    if (!request) {
        completion(nil, 0, @"Invalid server URL");
        return;
    }
    [[_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        NSString *message = nil;
        if (error) message = error.localizedDescription;
        else if (status == 401) message = @"Wrong sync key";
        else if (![json isKindOfClass:NSDictionary.class]) message = [NSString stringWithFormat:@"Unexpected reply (HTTP %ld)", (long)status];
        else if (status >= 400 && status != 409) message = json[@"error"] ?: [NSString stringWithFormat:@"HTTP %ld", (long)status];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(message ? nil : json, status, message);
        });
    }] resume];
}

- (void)testConnection:(void (^)(NSString *error))completion {
    [self send:[self requestForPath:@"/settings"] completion:^(NSDictionary *json, NSInteger status, NSString *error) {
        completion(error);
    }];
}

#pragma mark - Settings sync

- (NSDictionary *)localSnapshot {
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    for (NSString *key in FGSyncedKeys()) {
        id value = [self.defaults objectForKey:key];
        if ([value isKindOfClass:NSNumber.class] || [value isKindOfClass:NSString.class]) snapshot[key] = value;
    }
    return snapshot;
}

- (NSString *)snapshotHash:(NSDictionary *)snapshot {
    NSData *json = [NSJSONSerialization dataWithJSONObject:snapshot ?: @{}
                                                   options:NSJSONWritingSortedKeys error:NULL];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(json.bytes, (CC_LONG)json.length, digest);
    return FGHex(digest, sizeof digest);
}

- (NSString *)lastSyncDescription {
    NSDate *date = [self.defaults objectForKey:kLastSyncKey];
    if (![date isKindOfClass:NSDate.class]) return @"Never synced";
    return [NSString stringWithFormat:@"Synced %@, revision %ld", FGRelativeDate(date),
            (long)[self.defaults integerForKey:kBaseRevisionKey]];
}

- (void)setSync:(FGSyncState)state status:(NSString *)status {
    self.syncState = state;
    self.syncStatus = status;
    [self announce];
}

- (void)rememberBase:(NSDictionary *)server {
    [self.defaults setInteger:[server[@"revision"] integerValue] forKey:kBaseRevisionKey];
    [self.defaults setObject:[self snapshotHash:[self localSnapshot]] forKey:kBaseHashKey];
    [self.defaults setObject:NSDate.date forKey:kLastSyncKey];
    _observedHash = [self.defaults stringForKey:kBaseHashKey];
}

- (void)applyRemote:(NSDictionary *)server {
    NSDictionary *remote = [server[@"settings"] isKindOfClass:NSDictionary.class] ? server[@"settings"] : @{};
    _applyingRemote = YES;
    NSMutableArray *changed = [NSMutableArray array];
    for (NSString *key in FGSyncedKeys()) {
        id value = remote[key];
        id current = [self.defaults objectForKey:key];
        if ([value isKindOfClass:NSNumber.class] || [value isKindOfClass:NSString.class]) {
            if (![value isEqual:current]) {
                [self.defaults setObject:value forKey:key];
                [changed addObject:key];
            }
        } else if (current) {
            [self.defaults removeObjectForKey:key];
            [changed addObject:key];
        }
    }
    _applyingRemote = NO;
    [self rememberBase:server];
    for (NSString *key in changed) {
        [NSNotificationCenter.defaultCenter postNotificationName:TGExtraFeaturesChangedNotification object:key];
    }
    if ([changed containsObject:FAKE_LATITUDE_KEY] || [changed containsObject:FAKE_LONGITUDE_KEY]) {
        [NSNotificationCenter.defaultCenter postNotificationName:@"TGExtraLocationChanged" object:nil];
    }
}

- (void)upload:(NSDictionary *)snapshot baseRevision:(NSInteger)base force:(BOOL)force {
    NSMutableURLRequest *request = [self requestForPath:@"/settings"];
    request.HTTPMethod = @"PUT";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSString *device = [NSString stringWithFormat:@"%@ (%@)", UIDevice.currentDevice.name, UIDevice.currentDevice.model];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{
        @"base_revision": @(base), @"force": @(force), @"device": device, @"settings": snapshot,
    } options:0 error:NULL];
    [self send:request completion:^(NSDictionary *json, NSInteger status, NSString *error) {
        if (error) return [self setSync:FGSyncStateFailed status:error];
        if (status == 409) return [self handleServer:json];  // someone uploaded meanwhile
        [self rememberBase:json];
        [self setSync:FGSyncStateDone status:[self lastSyncDescription]];
    }];
}

// Three-way decision between the local settings, the last synced base and
// the server copy.
- (void)handleServer:(NSDictionary *)server {
    NSDictionary *local = [self localSnapshot];
    NSString *localHash = [self snapshotHash:local];
    NSInteger base = [self.defaults integerForKey:kBaseRevisionKey];
    BOOL synced = [self.defaults objectForKey:kBaseHashKey] != nil;
    BOOL localChanged = !synced || ![localHash isEqualToString:[self.defaults stringForKey:kBaseHashKey]];
    NSInteger revision = [server[@"revision"] integerValue];
    BOOL remoteChanged = revision != base;
    NSDictionary *remote = [server[@"settings"] isKindOfClass:NSDictionary.class] ? server[@"settings"] : @{};

    if (revision == 0) {
        [self upload:local baseRevision:0 force:NO];
    } else if (!remoteChanged && !localChanged) {
        [self.defaults setObject:NSDate.date forKey:kLastSyncKey];
        [self setSync:FGSyncStateDone status:[self lastSyncDescription]];
    } else if (!localChanged) {
        [self applyRemote:server];
        [self setSync:FGSyncStateDone status:[NSString stringWithFormat:@"Downloaded revision %ld", (long)revision]];
    } else if (!remoteChanged) {
        [self upload:local baseRevision:base force:NO];
    } else if ([[self snapshotHash:remote] isEqualToString:localHash]) {
        [self rememberBase:server];
        [self setSync:FGSyncStateDone status:[self lastSyncDescription]];
    } else {
        _conflictRemote = server;
        NSString *device = [server[@"device"] length] ? server[@"device"] : @"another device";
        [self setSync:FGSyncStateConflict
               status:[NSString stringWithFormat:@"Conflict: changed here and on %@. Tap to choose.", device]];
    }
}

- (void)syncNow {
    if (!self.isConfigured) return [self setSync:FGSyncStateIdle status:@"Not configured"];
    if (self.syncState == FGSyncStateBusy) return;
    [self setSync:FGSyncStateBusy status:@"Syncing…"];
    [self send:[self requestForPath:@"/settings"] completion:^(NSDictionary *json, NSInteger status, NSString *error) {
        if (error) return [self setSync:FGSyncStateFailed status:error];
        [self handleServer:json];
    }];
}

- (void)resolveConflictByUploading:(BOOL)upload {
    NSDictionary *server = _conflictRemote;
    _conflictRemote = nil;
    if (!server) return [self syncNow];
    if (upload) {
        [self setSync:FGSyncStateBusy status:@"Uploading…"];
        [self upload:[self localSnapshot] baseRevision:[server[@"revision"] integerValue] force:YES];
    } else {
        [self applyRemote:server];
        [self setSync:FGSyncStateDone status:[self lastSyncDescription]];
    }
}

// Local edits are uploaded a few seconds after the last change.
- (void)defaultsDidChange {
    if (_applyingRemote || !self.isConfigured || ![self.defaults boolForKey:FGNetworkAutoSyncKey]) return;
    NSString *hash = [self snapshotHash:[self localSnapshot]];
    if ([hash isEqualToString:_observedHash]) return;
    _observedHash = hash;
    NSUInteger generation = ++_changeGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (generation == self->_changeGeneration) [self syncNow];
    });
}

#pragma mark - Core updates

+ (NSURL *)coreDirectory {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                         inDomains:NSUserDomainMask].firstObject;
    return [[support URLByAppendingPathComponent:@"Fuckgram" isDirectory:YES]
            URLByAppendingPathComponent:@"core" isDirectory:YES];
}

- (NSString *)readCoreFile:(NSString *)name {
    NSURL *url = [FGNetwork.coreDirectory URLByAppendingPathComponent:name];
    NSString *text = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:NULL];
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

- (long long)pendingBuild {
    long long build = [self readCoreFile:@"current"].longLongValue;
    if (build <= 0) return 0;
    NSURL *bad = [[FGNetwork.coreDirectory URLByAppendingPathComponent:@(build).stringValue]
                  URLByAppendingPathComponent:@"bad"];
    return [NSFileManager.defaultManager fileExistsAtPath:bad.path] ? 0 : build;
}

- (NSString *)coreSource {
    const char *source = getenv("FUCKGRAM_CORE_SOURCE");
    return source ? @(source) : @"bundled";
}

- (int)loaderABI {
    const char *abi = getenv("FUCKGRAM_LOADER_ABI");
    return abi ? atoi(abi) : 0;
}

- (NSString *)coreDescription {
    return [NSString stringWithFormat:@"%s (build %lld), %@", FG_STR(FG_CORE_VERSION),
            (long long)FG_CORE_BUILD, self.coreSource];
}

- (NSString *)loaderError {
    const char *error = getenv("FUCKGRAM_LOADER_ERROR");
    return error ? @(error) : nil;
}

- (BOOL)canRevertToBundled {
    return [self.coreSource isEqualToString:@"downloaded"] || self.pendingBuild > (long long)FG_CORE_BUILD;
}

- (void)setUpdate:(FGUpdateState)state status:(NSString *)status {
    self.updateState = state;
    self.updateStatus = status;
    [self announce];
}

- (void)restorePendingUpdateState {
    long long pending = self.pendingBuild;
    if (pending > (long long)FG_CORE_BUILD) {
        _updateState = FGUpdateStateInstalled;
        _updateStatus = [NSString stringWithFormat:@"Build %lld installed. Restart Telegram to apply.", pending];
    }
}

- (void)checkForUpdate {
    if (!self.isConfigured) return [self setUpdate:FGUpdateStateIdle status:@"Not configured"];
    if (self.updateState == FGUpdateStateChecking || self.updateState == FGUpdateStateDownloading) return;
    [self setUpdate:FGUpdateStateChecking status:@"Checking…"];
    long long current = MAX((long long)FG_CORE_BUILD, self.pendingBuild);
    NSString *team = FGInstalledTeamID() ?: @"";
    NSString *path = [NSString stringWithFormat:@"/core/latest?build=%lld&abi=%d&team=%@", current,
                      self.loaderABI, [team stringByAddingPercentEncodingWithAllowedCharacters:
                                       NSCharacterSet.URLQueryAllowedCharacterSet]];
    [self send:[self requestForPath:path] completion:^(NSDictionary *json, NSInteger status, NSString *error) {
        [self.defaults setObject:NSDate.date forKey:kLastUpdateCheckKey];
        if (error) return [self setUpdate:FGUpdateStateFailed status:error];
        if ([json[@"error"] isEqual:@"team_mismatch"]) {
            return [self setUpdate:FGUpdateStateFailed status:[NSString stringWithFormat:
                @"Server signs for team %@, this install is team %@. Upload the matching .p12 to the server.",
                json[@"server_team"], json[@"device_team"]]];
        }
        if (![json[@"available"] boolValue]) {
            if (self.pendingBuild > (long long)FG_CORE_BUILD) return [self restorePendingUpdateStateAndAnnounce];
            return [self setUpdate:FGUpdateStateUpToDate status:@"Up to date"];
        }
        NSString *problem = nil;
        NSDictionary *manifest = [self verifiedManifest:json problem:&problem];
        if (!manifest) return [self setUpdate:FGUpdateStateFailed status:problem];
        self->_availableManifest = manifest;
        NSString *notes = [manifest[@"notes"] length] ? [@" — " stringByAppendingString:manifest[@"notes"]] : @"";
        [self setUpdate:FGUpdateStateAvailable status:[NSString stringWithFormat:@"%@ (build %@) available, %.1f MB%@. Tap to install.",
            manifest[@"version"], manifest[@"build"], [manifest[@"size"] doubleValue] / 1e6, notes]];
        if ([self.defaults boolForKey:FGNetworkAutoUpdateKey]) [self installUpdate];
    }];
}

- (void)restorePendingUpdateStateAndAnnounce {
    [self restorePendingUpdateState];
    [self announce];
}

// The manifest bytes are signed by the server's Ed25519 key, which is built
// into the core, so a compromised connection cannot offer arbitrary code.
- (NSDictionary *)verifiedManifest:(NSDictionary *)json problem:(NSString **)problem {
    NSData *bytes = [[NSData alloc] initWithBase64EncodedString:json[@"manifest"] ?: @"" options:0];
    NSData *signature = [[NSData alloc] initWithBase64EncodedString:json[@"signature"] ?: @"" options:0];
    NSData *key = [[NSData alloc] initWithBase64EncodedString:FGServerPublicKey options:0];
    Class verifier = NSClassFromString(@"FGSignature");
    SEL selector = NSSelectorFromString(@"verify:message:publicKey:");
    BOOL valid = bytes && signature && key.length == 32 && verifier &&
        ((BOOL (*)(id, SEL, NSData *, NSData *, NSData *))objc_msgSend)(verifier, selector, signature, bytes, key);
    if (!valid) {
        *problem = @"Update rejected: manifest signature is invalid";
        return nil;
    }
    NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:NULL];
    if (![manifest isKindOfClass:NSDictionary.class] || [manifest[@"build"] longLongValue] <= (long long)FG_CORE_BUILD ||
        [manifest[@"sha256"] length] != 64 || [manifest[@"size"] longLongValue] <= 0) {
        *problem = @"Update rejected: malformed manifest";
        return nil;
    }
    if ([manifest[@"min_loader_abi"] intValue] > self.loaderABI) {
        *problem = @"This update needs a newer injected fuckgram.dylib: re-inject the IPA once";
        return nil;
    }
    return manifest;
}

- (void)installUpdate {
    NSDictionary *manifest = _availableManifest;
    if (!manifest || self.updateState == FGUpdateStateDownloading) return;
    NSMutableURLRequest *request = [self requestForPath:
        [NSString stringWithFormat:@"/core/%@/FuckgramCore.dylib", manifest[@"build"]]];
    request.timeoutInterval = 600;
    if (!_downloadSession) {
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        _downloadSession = [NSURLSession sessionWithConfiguration:configuration delegate:self
                                                    delegateQueue:NSOperationQueue.mainQueue];
    }
    [self setUpdate:FGUpdateStateDownloading status:@"Downloading… 0%"];
    [[_downloadSession downloadTaskWithRequest:request] resume];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
      didWriteData:(int64_t)bytes totalBytesWritten:(int64_t)written totalBytesExpectedToWrite:(int64_t)total {
    long long size = [_availableManifest[@"size"] longLongValue];
    if (size > 0) {
        [self setUpdate:FGUpdateStateDownloading
                 status:[NSString stringWithFormat:@"Downloading… %d%%", (int)MIN(100, written * 100 / size)]];
    }
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
didFinishDownloadingToURL:(NSURL *)location {
    NSInteger status = [task.response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)task.response).statusCode : 0;
    NSString *error = status == 200 ? [self installDownloadedCore:location manifest:_availableManifest]
                                    : [NSString stringWithFormat:@"Download failed (HTTP %ld)", (long)status];
    if (error) return [self setUpdate:FGUpdateStateFailed status:error];
    _availableManifest = nil;
    [self restorePendingUpdateStateAndAnnounce];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (error) [self setUpdate:FGUpdateStateFailed status:error.localizedDescription];
}

// Puts a verified download at core/<build>/ and points core/current at it;
// the injected copy hands off to it on the next launch.
- (NSString *)installDownloadedCore:(NSURL *)location manifest:(NSDictionary *)manifest {
    NSFileManager *files = NSFileManager.defaultManager;
    NSNumber *size = [files attributesOfItemAtPath:location.path error:NULL][NSFileSize];
    if (size.longLongValue != [manifest[@"size"] longLongValue]) return @"Update rejected: size mismatch";
    if (![FGFileSHA256(location) isEqualToString:[manifest[@"sha256"] lowercaseString]]) {
        return @"Update rejected: checksum mismatch";
    }
    NSURL *root = FGNetwork.coreDirectory;
    NSString *build = [manifest[@"build"] description];
    NSURL *folder = [root URLByAppendingPathComponent:build isDirectory:YES];
    NSError *error = nil;
    [files removeItemAtURL:folder error:NULL];
    if (![files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:&error] ||
        ![files moveItemAtURL:location toURL:[folder URLByAppendingPathComponent:@"FuckgramCore.dylib"] error:&error]) {
        return error.localizedDescription;
    }
    [manifest[@"sha256"] writeToURL:[folder URLByAppendingPathComponent:@"sha256"] atomically:YES
                           encoding:NSUTF8StringEncoding error:NULL];
    NSURL *fuckgram = root.URLByDeletingLastPathComponent;
    [fuckgram setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    // Older downloads are no longer needed.
    for (NSURL *entry in [files contentsOfDirectoryAtURL:root includingPropertiesForKeys:nil options:0 error:NULL]) {
        long long number = entry.lastPathComponent.longLongValue;
        if (number > 0 && number != build.longLongValue && number != (long long)FG_CORE_BUILD) {
            [files removeItemAtURL:entry error:NULL];
        }
    }
    if (![build writeToURL:[root URLByAppendingPathComponent:@"current"] atomically:YES
                  encoding:NSUTF8StringEncoding error:&error]) {
        return error.localizedDescription;
    }
    return nil;
}

- (void)revertToBundledCore {
    [NSFileManager.defaultManager removeItemAtURL:[FGNetwork.coreDirectory URLByAppendingPathComponent:@"current"] error:NULL];
    _availableManifest = nil;
    BOOL running = [self.coreSource isEqualToString:@"downloaded"];
    [self setUpdate:FGUpdateStateIdle status:running ? @"Bundled core selected. Restart Telegram to apply."
                                                     : @"Using the bundled core"];
}

#pragma mark - Diagnostics

- (void)diagnoseUpdateLoading:(void (^)(NSString *summary))completion {
    if (!self.isConfigured) return completion(@"Set the server and sync key first.");
    NSURL *folder = [FGNetwork.coreDirectory.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"diag" isDirectory:YES];
    NSFileManager *files = NSFileManager.defaultManager;
    [files removeItemAtURL:folder error:NULL];
    [files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    [self send:[self requestForPath:@"/diag"] completion:^(NSDictionary *json, NSInteger status, NSString *error) {
        if (error) return completion(error);
        NSArray *names = [json[@"files"] isKindOfClass:NSArray.class] ? json[@"files"] : @[];
        dispatch_group_t group = dispatch_group_create();
        for (NSString *name in names) {
            if (![name isKindOfClass:NSString.class] || [name containsString:@"/"]) continue;
            dispatch_group_enter(group);
            NSURLRequest *request = [self requestForPath:[@"/diag/" stringByAppendingString:name]];
            [[self->_session downloadTaskWithRequest:request completionHandler:^(NSURL *location, NSURLResponse *response, NSError *taskError) {
                if (location) [files moveItemAtURL:location toURL:[folder URLByAppendingPathComponent:name] error:NULL];
                dispatch_group_leave(group);
            }] resume];
        }
        dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [self finishDiagnostics:folder names:names completion:completion];
        });
    }];
}

- (void)finishDiagnostics:(NSURL *)folder names:(NSArray *)names completion:(void (^)(NSString *summary))completion {
    NSMutableArray *reports = [NSMutableArray array];
    // The injected dylib, signed by the user's signer: in the app bundle and
    // as a copy in the data folder, where downloaded cores live.
    NSString *injected = FGInjectedImagePath();
    if (injected) {
        NSMutableDictionary *original = [FGSignatureReport(injected, NO) mutableCopy];
        original[@"file"] = @"injected (app bundle)";
        [reports addObject:original];
        NSURL *copy = [folder URLByAppendingPathComponent:@"injected-copy.dylib"];
        [NSFileManager.defaultManager copyItemAtURL:[NSURL fileURLWithPath:injected] toURL:copy error:NULL];
        [reports addObject:FGSignatureReport(copy.path, YES)];
    }
    long long pending = [self readCoreFile:@"current"].longLongValue;
    if (pending > 0) {
        NSURL *core = [[FGNetwork.coreDirectory URLByAppendingPathComponent:@(pending).stringValue]
                       URLByAppendingPathComponent:@"FuckgramCore.dylib"];
        if ([NSFileManager.defaultManager fileExistsAtPath:core.path]) {
            NSMutableDictionary *report = [FGSignatureReport(core.path, NO) mutableCopy];
            report[@"file"] = [NSString stringWithFormat:@"downloaded core %lld", pending];
            [reports addObject:report];
        }
    }
    for (NSString *name in names) {
        NSString *file = [folder URLByAppendingPathComponent:name].path;
        if ([NSFileManager.defaultManager fileExistsAtPath:file]) [reports addObject:FGSignatureReport(file, NO)];
    }

    NSMutableArray *lines = [NSMutableArray array];
    for (NSDictionary *report in reports) {
        NSMutableArray *verdicts = [NSMutableArray array];
        for (NSDictionary *slice in report[@"slices"]) {
            [verdicts addObject:[NSString stringWithFormat:@"%@: %@", [slice[@"cpusubtype"] intValue] == 2 ? @"arm64e" : @"arm64",
                                 slice[@"addsigs"] ?: slice[@"error"]]];
        }
        [lines addObject:[NSString stringWithFormat:@"%@ — %@", report[@"file"],
                          verdicts.count ? [verdicts componentsJoinedByString:@", "] : report[@"error"]]];
    }
    NSMutableURLRequest *request = [self requestForPath:@"/diagnostics"];
    request.HTTPMethod = @"PUT";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"process": FGProcessInfo(), @"reports": reports}
                                                       options:0 error:NULL];
    [self send:request completion:^(NSDictionary *json, NSInteger status, NSString *error) {
        NSString *upload = error ? [@"Report upload failed: " stringByAppendingString:error] : @"Report sent to the server.";
        completion([[lines componentsJoinedByString:@"\n\n"] stringByAppendingFormat:@"\n\n%@", upload]);
    }];
}

#pragma mark - Startup

// Tells the injected copy that this downloaded core started fine, so it is
// not rolled back (see FGCoreGate.c).
- (void)markHealthy {
    [NSFileManager.defaultManager removeItemAtURL:[FGNetwork.coreDirectory URLByAppendingPathComponent:@"booting"]
                                            error:NULL];
}

- (void)start {
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(markHealthy)
                                                 name:UIApplicationDidEnterBackgroundNotification object:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self markHealthy];
    });
    // Posted on whichever thread changed the defaults.
    [[NSNotificationCenter defaultCenter] addObserverForName:NSUserDefaultsDidChangeNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            [self defaultsDidChange];
        }];
    if (!self.isConfigured) return;
    if ([self.defaults boolForKey:FGNetworkAutoSyncKey]) [self syncNow];
    NSDate *last = [self.defaults objectForKey:kLastUpdateCheckKey];
    if (![last isKindOfClass:NSDate.class] || -last.timeIntervalSinceNow > kUpdateCheckInterval) {
        [self checkForUpdate];
    }
}

@end

__attribute__((constructor)) static void FGNetworkInit(void) {
    // Extensions only run the injected copy and never sync or update.
    if (!FGCoreShouldRun() || [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [[FGNetwork shared] start];
    });
}
