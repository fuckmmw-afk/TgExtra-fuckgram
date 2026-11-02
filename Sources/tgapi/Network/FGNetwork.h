#pragma once
#import <Foundation/Foundation.h>

// Talks to the owner's Fuckgram server: settings sync and core updates.
// All state changes are announced on the main thread with this notification.
FOUNDATION_EXPORT NSString *const FGNetworkStateChangedNotification;
FOUNDATION_EXPORT NSString *const FGNetworkAutoSyncKey;
FOUNDATION_EXPORT NSString *const FGNetworkAutoUpdateKey;

typedef NS_ENUM(NSInteger, FGSyncState) {
    FGSyncStateIdle,
    FGSyncStateBusy,
    FGSyncStateDone,
    FGSyncStateConflict,
    FGSyncStateFailed,
};

typedef NS_ENUM(NSInteger, FGUpdateState) {
    FGUpdateStateIdle,
    FGUpdateStateChecking,
    FGUpdateStateUpToDate,
    FGUpdateStateAvailable,
    FGUpdateStateDownloading,
    FGUpdateStateInstalled,
    FGUpdateStateFailed,
};

@interface FGNetwork : NSObject
+ (instancetype)shared;

@property (nonatomic, copy) NSString *serverURL;
@property (nonatomic, copy) NSString *syncKey;
@property (nonatomic, readonly) BOOL isConfigured;

@property (nonatomic, readonly) FGSyncState syncState;
@property (nonatomic, readonly, copy) NSString *syncStatus;
@property (nonatomic, readonly) FGUpdateState updateState;
@property (nonatomic, readonly, copy) NSString *updateStatus;

// "1.4.0 (build 1762070000), downloaded"
@property (nonatomic, readonly, copy) NSString *coreDescription;
// Why the injected copy did not hand off to a downloaded core, if it did not.
@property (nonatomic, readonly, copy) NSString *loaderError;
@property (nonatomic, readonly) BOOL canRevertToBundled;

- (void)testConnection:(void (^)(NSString *error))completion;
- (void)syncNow;
- (void)resolveConflictByUploading:(BOOL)upload;
- (void)checkForUpdate;
- (void)installUpdate;
- (void)revertToBundledCore;
// Checks whether iOS accepts code signatures of files in the app's data
// folder (test files from the server, a copy of the injected dylib, the
// downloaded core), uploads the report and returns a short summary.
- (void)diagnoseUpdateLoading:(void (^)(NSString *summary))completion;
@end
