#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>
#import "FGNetwork.h"
#import "FGInstallFingerprint.h"
#import "../Constants.h"
#import "../UI/TGExtraFeatures.h"

#ifndef FG_CORE_BUILD
#define FG_CORE_BUILD 0
#endif
#ifndef FG_CORE_VERSION
#define FG_CORE_VERSION 0.0.0
#endif
// The server's publish command reads this marker; the tweak itself no longer
// installs cores (iOS rejects code outside the app bundle for this signing).
#define FG_MIN_LOADER_ABI 1
#define FG_STR2(x) #x
#define FG_STR(x) FG_STR2(x)

__attribute__((used)) static const char kFGBuildMarker[] =
    "FGCORE-BUILD:" FG_STR(FG_CORE_BUILD) ";VERSION:" FG_STR(FG_CORE_VERSION)
    ";ABI:" FG_STR(FG_MIN_LOADER_ABI) ";";

NSString *const FGNetworkStateChangedNotification = @"FGNetworkStateChanged";
NSString *const FGNetworkAutoSyncKey = @"FGNetworkAutoSync";
static NSString *const kServerURLKey = @"FGNetworkServerURL";
static NSString *const kSyncKeyKey = @"FGNetworkSyncKey";
static NSString *const kBaseRevisionKey = @"FGSyncBaseRevision";
static NSString *const kBaseHashKey = @"FGSyncBaseHash";
static NSString *const kLastSyncKey = @"FGSyncLastDate";
static NSString *const kDefaultServer = @"https://fuckmmw.space/fuckgram";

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
        TGExtraCopyEverythingKey,
    ];
}

static NSString *FGHex(const unsigned char *bytes, size_t length) {
    NSMutableString *hex = [NSMutableString stringWithCapacity:length * 2];
    for (size_t i = 0; i < length; ++i) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

static NSString *FGRelativeDate(NSDate *date) {
    if (!date) return @"never";
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.dateStyle = NSDateFormatterShortStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    formatter.doesRelativeDateFormatting = YES;
    return [formatter stringFromDate:date];
}

@interface FGNetwork ()
@property (nonatomic, readwrite) FGSyncState syncState;
@property (nonatomic, readwrite, copy) NSString *syncStatus;
@property (nonatomic, readwrite) FGUpdateState updateState;
@property (nonatomic, readwrite, copy) NSString *updateStatus;
@property (nonatomic, readwrite) NSURL *installURL;
@end

@implementation FGNetwork {
    NSURLSession *_session;
    NSDictionary *_conflictRemote;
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
        _updateStatus = [NSString stringWithFormat:@"Fuckgram %s (build %lld)", FG_STR(FG_CORE_VERSION),
                         (long long)FG_CORE_BUILD];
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

#pragma mark - App update

- (void)setUpdate:(FGUpdateState)state status:(NSString *)status {
    self.updateState = state;
    self.updateStatus = status;
    [self announce];
}

- (void)requestUpdate:(BOOL)force {
    if (!self.isConfigured) return [self setUpdate:FGUpdateStateFailed status:@"Set the server and sync key first."];
    if (self.updateState == FGUpdateStateBuilding) return;
    self.installURL = nil;
    [self setUpdate:FGUpdateStateBuilding status:@"Describing this install…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *fingerprint = FGInstallFingerprint((long long)FG_CORE_BUILD);
        NSMutableURLRequest *request = [self requestForPath:@"/ota/build"];
        request.HTTPMethod = @"POST";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"fingerprint": fingerprint, @"force": @(force)}
                                                           options:0 error:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self send:request completion:^(NSDictionary *json, NSInteger status, NSString *error) {
                if (error) return [self setUpdate:FGUpdateStateFailed status:error];
                [self pollUpdateJob:json[@"id"]];
            }];
        });
    });
}

// The server builds in the background (about half a minute); poll its job.
- (void)pollUpdateJob:(NSString *)job {
    if (![job isKindOfClass:NSString.class]) return [self setUpdate:FGUpdateStateFailed status:@"Server did not start a build"];
    [self send:[self requestForPath:[@"/ota/job/" stringByAppendingString:job]]
    completion:^(NSDictionary *json, NSInteger status, NSString *error) {
        if (error) return [self setUpdate:FGUpdateStateFailed status:error];
        NSString *state = json[@"state"];
        if ([state isEqualToString:@"ready"]) {
            self.installURL = [NSURL URLWithString:json[@"install_url"]];
            return [self setUpdate:self.installURL ? FGUpdateStateReady : FGUpdateStateFailed
                            status:[NSString stringWithFormat:@"Fuckgram %@ (build %@) is ready. Tap to install.",
                                    json[@"latest_version"], json[@"latest_build"]]];
        }
        if ([state isEqualToString:@"up_to_date"]) {
            return [self setUpdate:FGUpdateStateUpToDate
                            status:[NSString stringWithFormat:@"Up to date (build %lld). Tap to rebuild anyway.",
                                    (long long)FG_CORE_BUILD]];
        }
        if ([state isEqualToString:@"error"]) return [self setUpdate:FGUpdateStateFailed status:json[@"message"] ?: @"Build failed"];
        [self setUpdate:FGUpdateStateBuilding status:[NSString stringWithFormat:@"%@…", json[@"step"] ?: @"Building"]];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [self pollUpdateJob:job];
        });
    }];
}

#pragma mark - Startup

// Cores downloaded by earlier builds could never be loaded; free the space.
- (void)removeLeftoverCores {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                         inDomains:NSUserDomainMask].firstObject;
    NSURL *folder = [support URLByAppendingPathComponent:@"Fuckgram" isDirectory:YES];
    for (NSString *name in @[@"core", @"diag"]) {
        [NSFileManager.defaultManager removeItemAtURL:[folder URLByAppendingPathComponent:name] error:NULL];
    }
}

- (void)start {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [self removeLeftoverCores]; });
    // Posted on whichever thread changed the defaults.
    [[NSNotificationCenter defaultCenter] addObserverForName:NSUserDefaultsDidChangeNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            [self defaultsDidChange];
        }];
    if (self.isConfigured && [self.defaults boolForKey:FGNetworkAutoSyncKey]) [self syncNow];
}

@end

__attribute__((constructor)) static void FGNetworkInit(void) {
    // Extensions never sync.
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [[FGNetwork shared] start];
    });
}
