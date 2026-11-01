#pragma once
#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSString *const TGExtraReactionGlowKey;
FOUNDATION_EXPORT NSString *const TGExtraUseIPhoneMicKey;
FOUNDATION_EXPORT NSString *const TGExtraNeverStopMusicKey;
FOUNDATION_EXPORT NSString *const TGExtraFeaturesChangedNotification;
FOUNDATION_EXPORT BOOL TGExtraReactionGlowEnabled(void);
FOUNDATION_EXPORT BOOL TGExtraFeatureEnabled(NSString *key);
