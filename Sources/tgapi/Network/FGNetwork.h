#pragma once
#import <Foundation/Foundation.h>

// Talks to the owner's Fuckgram server: settings sync.
// All state changes are announced on the main thread with this notification.
FOUNDATION_EXPORT NSString *const FGNetworkStateChangedNotification;
FOUNDATION_EXPORT NSString *const FGNetworkAutoSyncKey;

typedef NS_ENUM(NSInteger, FGSyncState) {
    FGSyncStateIdle,
    FGSyncStateBusy,
    FGSyncStateDone,
    FGSyncStateConflict,
    FGSyncStateFailed,
};

@interface FGNetwork : NSObject
+ (instancetype)shared;

@property (nonatomic, copy) NSString *serverURL;
@property (nonatomic, copy) NSString *syncKey;
@property (nonatomic, readonly) BOOL isConfigured;

@property (nonatomic, readonly) FGSyncState syncState;
@property (nonatomic, readonly, copy) NSString *syncStatus;

- (void)testConnection:(void (^)(NSString *error))completion;
- (void)syncNow;
- (void)resolveConflictByUploading:(BOOL)upload;
@end
