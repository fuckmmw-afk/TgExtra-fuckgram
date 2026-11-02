#import "TGExtraFeatures.h"

NSString *const TGExtraReactionGlowKey = @"TGExtraReactionGlowEnabled";
NSString *const TGExtraReactionGlowSizeKey = @"FuckgramReactionGlowRadius";
NSString *const TGExtraReactionGlowBrightnessKey = @"FuckgramReactionGlowIntensity";
NSString *const TGExtraUseIPhoneMicKey = @"FuckgramUseIPhoneMic";
NSString *const TGExtraNeverStopMusicKey = @"FuckgramNeverStopMusic";
NSString *const TGExtraFeaturesChangedNotification = @"TGExtraFeaturesChanged";

const double TGExtraReactionGlowSizeMin = 0.4;
const double TGExtraReactionGlowSizeMax = 2.5;
const double TGExtraReactionGlowSizeDefault = 1.2;
const double TGExtraReactionGlowBrightnessMin = 0.3;
const double TGExtraReactionGlowBrightnessMax = 3.0;
const double TGExtraReactionGlowBrightnessDefault = 1.4;

BOOL TGExtraFeatureEnabled(NSString *key) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:key];
}

BOOL TGExtraReactionGlowEnabled(void) {
    return TGExtraFeatureEnabled(TGExtraReactionGlowKey);
}

static double TGExtraClampedDouble(NSString *key, double fallback, double low, double high) {
    NSNumber *value = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    if (![value isKindOfClass:NSNumber.class]) return fallback;
    return fmin(high, fmax(low, value.doubleValue));
}

double TGExtraReactionGlowSize(void) {
    return TGExtraClampedDouble(TGExtraReactionGlowSizeKey, TGExtraReactionGlowSizeDefault,
        TGExtraReactionGlowSizeMin, TGExtraReactionGlowSizeMax);
}

double TGExtraReactionGlowBrightness(void) {
    return TGExtraClampedDouble(TGExtraReactionGlowBrightnessKey,
        TGExtraReactionGlowBrightnessDefault, TGExtraReactionGlowBrightnessMin,
        TGExtraReactionGlowBrightnessMax);
}
