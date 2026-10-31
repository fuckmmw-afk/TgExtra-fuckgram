#import "TGExtraFeatures.h"

NSString *const TGExtraReactionGlowKey = @"TGExtraReactionGlowEnabled";
NSString *const TGExtraFeaturesChangedNotification = @"TGExtraFeaturesChanged";

BOOL TGExtraReactionGlowEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:TGExtraReactionGlowKey];
}

