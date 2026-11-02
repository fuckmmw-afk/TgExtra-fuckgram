#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import "UI/TGExtraFeatures.h"
#import "Core/FGCoreGate.h"

// "Use iPhone mic" and "Never stop music" for voice and video messages.
//
// Telegram records in PlayAndRecord with AllowBluetooth (HFP): AirPods become
// the microphone, and HFP drags the output off A2DP, so music stops or moves
// to the phone. Both features drop HFP and pin the input to the built-in mic;
// A2DP stays allowed, so Bluetooth output keeps playing. "Never stop music"
// also makes the session mixable so other apps' playback isn't interrupted.
//
// Calls use the VoiceChat/VideoChat/GameChat modes and are never touched.

static const NSUInteger kOptMixWithOthers = 0x1;
static const NSUInteger kOptDuckOthers = 0x2;
static const NSUInteger kOptAllowBluetoothHFP = 0x4;
static const NSUInteger kOptInterruptSpoken = 0x10;
static const NSUInteger kOptAllowBluetoothA2DP = 0x20;
static const NSUInteger kPortOverrideSpeaker = 0x73706b72; // 'spkr'

typedef BOOL (*SetCategory_t)(id, SEL, NSString *, NSError **);
typedef BOOL (*SetCategoryOpts_t)(id, SEL, NSString *, NSUInteger, NSError **);
typedef BOOL (*SetCategoryModeOpts_t)(id, SEL, NSString *, NSString *, NSUInteger, NSError **);
typedef BOOL (*SetCategoryModePolicyOpts_t)(id, SEL, NSString *, NSString *, NSUInteger, NSUInteger, NSError **);
typedef BOOL (*OverridePort_t)(id, SEL, NSUInteger, NSError **);
typedef BOOL (*SetPreferredInput_t)(id, SEL, AVAudioSessionPortDescription *, NSError **);
typedef BOOL (*SetActive_t)(id, SEL, BOOL, NSError **);
typedef BOOL (*SetActiveOpts_t)(id, SEL, BOOL, NSUInteger, NSError **);
typedef void (*Void_t)(id, SEL);

static SetCategory_t orig_setCategory;
static SetCategoryOpts_t orig_setCategoryOpts;
static SetCategoryModeOpts_t orig_setCategoryModeOpts;
static SetCategoryModePolicyOpts_t orig_setCategoryModePolicyOpts;
static OverridePort_t orig_overridePort;
static SetPreferredInput_t orig_setPreferredInput;
static SetActive_t orig_setActive;
static SetActiveOpts_t orig_setActiveOpts;
static Void_t orig_captureStartRunning;

// AVFoundation may forward one setter into another; only the outer call is rewritten.
static __thread int sDepth;

static BOOL FGUseIPhoneMic(void) {
    return TGExtraFeatureEnabled(TGExtraUseIPhoneMicKey) || TGExtraFeatureEnabled(TGExtraNeverStopMusicKey);
}

static BOOL FGNeverStopMusic(void) {
    return TGExtraFeatureEnabled(TGExtraNeverStopMusicKey);
}

static BOOL FGIsCallMode(NSString *mode) {
    return [mode isEqualToString:AVAudioSessionModeVoiceChat] ||
           [mode isEqualToString:AVAudioSessionModeVideoChat] ||
           [mode isEqualToString:AVAudioSessionModeGameChat];
}

// Only message recording: PlayAndRecord outside of a call.
static BOOL FGAppliesTo(NSString *category, NSString *mode) {
    return FGUseIPhoneMic() && [category isEqualToString:AVAudioSessionCategoryPlayAndRecord] &&
           !FGIsCallMode(mode);
}

static NSUInteger FGFixOptions(NSUInteger options) {
    options &= ~kOptAllowBluetoothHFP;
    options |= kOptAllowBluetoothA2DP;
    if (FGNeverStopMusic()) {
        options |= kOptMixWithOthers;
        options &= ~(kOptDuckOthers | kOptInterruptSpoken);
    }
    return options;
}

static BOOL FGOutputIsBluetooth(AVAudioSession *session) {
    for (AVAudioSessionPortDescription *port in session.currentRoute.outputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortBluetoothA2DP] ||
            [port.portType isEqualToString:AVAudioSessionPortBluetoothLE] ||
            [port.portType isEqualToString:AVAudioSessionPortBluetoothHFP]) {
            return YES;
        }
    }
    return NO;
}

static AVAudioSessionPortDescription *FGBuiltInMic(AVAudioSession *session) {
    for (AVAudioSessionPortDescription *port in session.availableInputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortBuiltInMic]) return port;
    }
    return nil;
}

static void FGPreferBuiltInMic(AVAudioSession *session) {
    if (!FGAppliesTo(session.category, session.mode) || !orig_setPreferredInput) return;
    AVAudioSessionPortDescription *mic = FGBuiltInMic(session);
    if (!mic || [session.preferredInput.UID isEqualToString:mic.UID]) return;
    NSError *error = nil;
    if (!orig_setPreferredInput(session, @selector(setPreferredInput:error:), mic, &error)) {
        NSLog(@"[fuckgram] built-in mic not accepted: %@", error);
    }
}

static BOOL FGHook(Class cls, SEL selector, id block, IMP *original) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    IMP replacement = imp_implementationWithBlock(block);
    *original = method_getImplementation(method);
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method))) {
        *original = method_setImplementation(method, replacement);
    }
    return YES;
}

static void FGInstallAudioSessionHooks(void) {
    Class cls = [AVAudioSession class];

    SEL setCategory = @selector(setCategory:error:);
    FGHook(cls, setCategory, ^BOOL(AVAudioSession *s, NSString *category, NSError **error) {
        if (sDepth || !orig_setCategoryOpts || !FGAppliesTo(category, s.mode)) {
            return orig_setCategory(s, setCategory, category, error);
        }
        sDepth++;
        // This variant resets the options to None; reissue it with ours.
        BOOL ok = orig_setCategoryOpts(s, @selector(setCategory:withOptions:error:), category,
                                       FGFixOptions(0), error);
        FGPreferBuiltInMic(s);
        sDepth--;
        return ok;
    }, (IMP *)&orig_setCategory);

    SEL setCategoryOpts = @selector(setCategory:withOptions:error:);
    FGHook(cls, setCategoryOpts, ^BOOL(AVAudioSession *s, NSString *category, NSUInteger options, NSError **error) {
        if (sDepth || !FGAppliesTo(category, s.mode)) {
            return orig_setCategoryOpts(s, setCategoryOpts, category, options, error);
        }
        sDepth++;
        BOOL ok = orig_setCategoryOpts(s, setCategoryOpts, category, FGFixOptions(options), error);
        FGPreferBuiltInMic(s);
        sDepth--;
        return ok;
    }, (IMP *)&orig_setCategoryOpts);

    SEL setCategoryModeOpts = @selector(setCategory:mode:options:error:);
    FGHook(cls, setCategoryModeOpts, ^BOOL(AVAudioSession *s, NSString *category, NSString *mode,
                                           NSUInteger options, NSError **error) {
        if (sDepth || !FGAppliesTo(category, mode)) {
            return orig_setCategoryModeOpts(s, setCategoryModeOpts, category, mode, options, error);
        }
        sDepth++;
        BOOL ok = orig_setCategoryModeOpts(s, setCategoryModeOpts, category, mode, FGFixOptions(options), error);
        FGPreferBuiltInMic(s);
        sDepth--;
        return ok;
    }, (IMP *)&orig_setCategoryModeOpts);

    SEL setCategoryPolicy = @selector(setCategory:mode:routeSharingPolicy:options:error:);
    FGHook(cls, setCategoryPolicy, ^BOOL(AVAudioSession *s, NSString *category, NSString *mode,
                                         NSUInteger policy, NSUInteger options, NSError **error) {
        if (sDepth || !FGAppliesTo(category, mode)) {
            return orig_setCategoryModePolicyOpts(s, setCategoryPolicy, category, mode, policy, options, error);
        }
        sDepth++;
        BOOL ok = orig_setCategoryModePolicyOpts(s, setCategoryPolicy, category, mode, policy,
                                                 FGFixOptions(options), error);
        FGPreferBuiltInMic(s);
        sDepth--;
        return ok;
    }, (IMP *)&orig_setCategoryModePolicyOpts);

    // Telegram moves recording to the loudspeaker; keep Bluetooth output instead.
    SEL overridePort = @selector(overrideOutputAudioPort:error:);
    FGHook(cls, overridePort, ^BOOL(AVAudioSession *s, NSUInteger port, NSError **error) {
        if (!sDepth && FGNeverStopMusic() && port == kPortOverrideSpeaker &&
            FGAppliesTo(s.category, s.mode) && FGOutputIsBluetooth(s)) {
            if (error) *error = nil;
            return YES;
        }
        return orig_overridePort(s, overridePort, port, error);
    }, (IMP *)&orig_overridePort);

    // Telegram picks the headset mic itself on route changes.
    SEL preferredInput = @selector(setPreferredInput:error:);
    FGHook(cls, preferredInput, ^BOOL(AVAudioSession *s, AVAudioSessionPortDescription *port, NSError **error) {
        if (!sDepth && FGAppliesTo(s.category, s.mode) &&
            ![port.portType isEqualToString:AVAudioSessionPortBuiltInMic]) {
            AVAudioSessionPortDescription *mic = FGBuiltInMic(s);
            if (mic) port = mic;
        }
        return orig_setPreferredInput(s, preferredInput, port, error);
    }, (IMP *)&orig_setPreferredInput);

    SEL setActive = @selector(setActive:error:);
    FGHook(cls, setActive, ^BOOL(AVAudioSession *s, BOOL active, NSError **error) {
        BOOL ok = orig_setActive(s, setActive, active, error);
        if (ok && active && !sDepth) FGPreferBuiltInMic(s);
        return ok;
    }, (IMP *)&orig_setActive);

    SEL setActiveOpts = @selector(setActive:withOptions:error:);
    FGHook(cls, setActiveOpts, ^BOOL(AVAudioSession *s, BOOL active, NSUInteger options, NSError **error) {
        BOOL ok = orig_setActiveOpts(s, setActiveOpts, active, options, error);
        if (ok && active && !sDepth) FGPreferBuiltInMic(s);
        return ok;
    }, (IMP *)&orig_setActiveOpts);
}

// Video messages: a capture session that configures the audio session itself
// would reset it to non-mixable HFP. When Telegram has already set up
// PlayAndRecord, keep its (rewritten) session.
static void FGInstallCaptureHook(void) {
    SEL start = @selector(startRunning);
    FGHook([AVCaptureSession class], start, ^(AVCaptureSession *capture) {
        AVAudioSession *s = AVAudioSession.sharedInstance;
        if (capture.automaticallyConfiguresApplicationAudioSession && FGAppliesTo(s.category, s.mode)) {
            capture.automaticallyConfiguresApplicationAudioSession = NO;
            FGPreferBuiltInMic(s);
        }
        orig_captureStartRunning(capture, start);
    }, (IMP *)&orig_captureStartRunning);
}

__attribute__((constructor)) static void FGAudioRoutingInit(void) {
    if (!FGCoreShouldRun()) return;
    @autoreleasepool {
        if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;
        FGInstallAudioSessionHooks();
        FGInstallCaptureHook();
    }
}
