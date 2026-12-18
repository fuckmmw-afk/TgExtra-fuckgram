#pragma once
#import <UIKit/UIKit.h>

FOUNDATION_EXPORT NSString *FGAudioLogText(void);
FOUNDATION_EXPORT void FGAudioLogClear(void);

// Settings > Fuckgram > Audio log: what the audio routing did while recording.
@interface FGAudioLogViewController : UIViewController
@end
