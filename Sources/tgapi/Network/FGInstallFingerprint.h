#pragma once
#import <Foundation/Foundation.h>

// Describes the installed, signer-made copy of the app so the server can
// rebuild it with a newer tweak: per bundle (the app and each PlugIns/*.appex)
// the raw Info.plist, executable, entitlements and non-system load commands,
// plus the full file list, where fuckgram.dylib lies and the profile hash.
FOUNDATION_EXPORT NSDictionary *FGInstallFingerprint(long long tweakBuild);
