#pragma once
#import <Foundation/Foundation.h>

@class UIImage;

FOUNDATION_EXPORT NSString *const TGExtraReactionGlowKey;
FOUNDATION_EXPORT NSString *const TGExtraReactionGlowSizeKey;
FOUNDATION_EXPORT NSString *const TGExtraReactionGlowBrightnessKey;
FOUNDATION_EXPORT NSString *const TGExtraUseIPhoneMicKey;
FOUNDATION_EXPORT NSString *const TGExtraNeverStopMusicKey;
FOUNDATION_EXPORT NSString *const TGExtraCopyEverythingKey;
FOUNDATION_EXPORT NSString *const TGExtraFeaturesChangedNotification;
FOUNDATION_EXPORT BOOL TGExtraReactionGlowEnabled(void);
FOUNDATION_EXPORT BOOL TGExtraFeatureEnabled(NSString *key);

// Glow size scales the blur radius, brightness scales the halo opacity.
FOUNDATION_EXPORT const double TGExtraReactionGlowSizeMin, TGExtraReactionGlowSizeMax,
    TGExtraReactionGlowSizeDefault;
FOUNDATION_EXPORT const double TGExtraReactionGlowBrightnessMin,
    TGExtraReactionGlowBrightnessMax, TGExtraReactionGlowBrightnessDefault;
FOUNDATION_EXPORT double TGExtraReactionGlowSize(void);
FOUNDATION_EXPORT double TGExtraReactionGlowBrightness(void);

// Halo for an arbitrary icon image, as drawn behind reactions. padFraction
// is the margin on each side relative to the icon size.
FOUNDATION_EXPORT UIImage *TGExtraReactionGlowImage(UIImage *icon, double size,
    double brightness, double *padFraction);
