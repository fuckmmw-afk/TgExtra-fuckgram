#import "Headers.h"
#import <objc/runtime.h>

// Request responses are patched in Hooks.xm (MTRequest).  Updates the server
// pushes (new messages, chats in updates) never go through a request: MTProto
// hands them to TelegramCore's Serialization.parseMessage(_:), so the same
// patch is applied there.  The old TGConversation hook targeted a class that
// no longer exists in Telegram 12.x/13.x.

%group ExplicitContentUpdates

%hook Serialization
- (id)parseMessage:(NSData *)data {
    if (data && FGAllowExplicitContentEnabled()) {
        NSData *patched = FGPatchExplicitContent(data, 0);
        if (patched) return %orig(patched);
    }
    return %orig;
}
%end

%end

static int serializationInstallAttempts = 0;

static void FGInstallExplicitContentHooks(void) {
    Class serializationClass = objc_getClass("_TtC12TelegramCore13Serialization");
    if (!serializationClass) {
        if (++serializationInstallAttempts <= 40) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{ FGInstallExplicitContentHooks(); });
        } else {
            customLog(@"ERROR Fuckgram explicit content hook: Serialization class not found");
        }
        return;
    }
    %init(ExplicitContentUpdates, Serialization = serializationClass);
}

%ctor {
    FGInstallExplicitContentHooks();
}
