#import "Headers.h"
#import "Core/FGCoreGate.h"

// Telegram 12.9.x keeps this Objective-C model class in the main binary.  The
// hook changes only the local content gate; server data and account settings
// remain untouched.  It is opt-in and therefore safe for normal installs.
#define TGExtraAllowExplicitContentKey @"TGExtraAllowExplicitContent"

%hook TGConversation
- (BOOL)hasExplicitContent {
    if ([[NSUserDefaults standardUserDefaults] boolForKey:TGExtraAllowExplicitContentKey]) return NO;
    return %orig;
}
%end

// Explicit so the hooks stay off when a downloaded core takes over.
%ctor {
	if (!FGCoreShouldRun()) return;
	%init;
}
