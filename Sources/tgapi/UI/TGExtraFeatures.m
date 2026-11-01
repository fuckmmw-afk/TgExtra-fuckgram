#import "TGExtraFeatures.h"

NSString *const TGExtraReactionGlowKey = @"TGExtraReactionGlowEnabled";
NSString *const TGExtraUseIPhoneMicKey = @"FuckgramUseIPhoneMic";
NSString *const TGExtraNeverStopMusicKey = @"FuckgramNeverStopMusic";
NSString *const TGExtraFeaturesChangedNotification = @"TGExtraFeaturesChanged";

BOOL TGExtraFeatureEnabled(NSString *key) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:key];
}

BOOL TGExtraReactionGlowEnabled(void) {
    return TGExtraFeatureEnabled(TGExtraReactionGlowKey);
}

