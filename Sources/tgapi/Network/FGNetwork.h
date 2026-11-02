#pragma once
#import <Foundation/Foundation.h>

// Talks to the owner's Fuckgram server: settings sync and app updates.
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

typedef NS_ENUM(NSInteger, FGUpdateState) {
    FGUpdateStateIdle,
    FGUpdateStateBuilding,
    FGUpdateStateReady,
    FGUpdateStateUpToDate,
    FGUpdateStateFailed,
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

// The server rebuilds this installed copy of Telegram with the newest tweak
// from CI, signs it and returns an itms-services:// link to install it.
@property (nonatomic, readonly) FGUpdateState updateState;
@property (nonatomic, readonly, copy) NSString *updateStatus;
@property (nonatomic, readonly) NSURL *installURL;
// force rebuilds even when the installed tweak is the newest one.
- (void)requestUpdate:(BOOL)force;
@end
