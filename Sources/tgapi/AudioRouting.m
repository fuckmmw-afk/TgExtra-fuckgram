#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import "UI/TGExtraFeatures.h"

// "Use iPhone mic" and "Never stop music" for voice and video messages.
//
// Telegram records in PlayAndRecord with AllowBluetooth (HFP): AirPods become
// the microphone, and HFP drags the output off A2DP, so music stops or moves
// to the phone. Both features drop HFP and pin the input to the built-in mic;
// A2DP stays allowed, so Bluetooth output keeps playing. "Never stop music"
// also makes the session mixable so other apps' playback isn't interrupted.
//
// Calls use the VoiceChat/VideoChat/GameChat modes and are never touched.
//
// Telegram 13.5 (ConcurrentManagedAudioSession) sets the category and the mode
// separately and, for a recording it thinks has no headset, resets the output
// override to None instead of forcing the speaker. With the built-in mic pinned
// that left the output on the receiver, music included. So the mic is pinned
// only when another input competes with it, a mode switch re-applies our
// options, and a route that lands on the receiver or speaker while headphones
// are connected is moved back to them.

static const NSUInteger kOptMixWithOthers = 0x1;
static const NSUInteger kOptDuckOthers = 0x2;
static const NSUInteger kOptAllowBluetoothHFP = 0x4;
static const NSUInteger kOptInterruptSpoken = 0x10;
static const NSUInteger kOptAllowBluetoothA2DP = 0x20;
static const NSUInteger kOptAllowAirPlay = 0x40;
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

typedef BOOL (*SetMode_t)(id, SEL, NSString *, NSError **);
static SetMode_t orig_setMode;

// AVFoundation may forward one setter into another; only the outer call is rewritten.
static __thread int sDepth;

// Headphones or a speaker (Bluetooth, wired, USB, AirPlay, CarPlay) are connected: set when a route shows them,
// cleared only when the system reports the device gone.
static volatile BOOL sExternalOutputConnected;

#pragma mark - Log (Settings > Fuckgram > Audio log)

static NSMutableArray<NSString *> *sLogLines;
static dispatch_queue_t sLogQueue;
static const NSUInteger kLogLimit = 600;

static BOOL FGUseIPhoneMic(void);

void FGAudioLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
void FGAudioLog(NSString *format, ...) {
    if (!FGUseIPhoneMic() || !sLogQueue) return;
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"HH:mm:ss.SSS";
    });
    NSDate *now = [NSDate date];
    dispatch_async(sLogQueue, ^{
        [sLogLines addObject:[NSString stringWithFormat:@"%@ %@", [formatter stringFromDate:now], line]];
        if (sLogLines.count > kLogLimit) [sLogLines removeObjectsInRange:NSMakeRange(0, sLogLines.count - kLogLimit)];
    });
}

NSString *FGAudioLogText(void) {
    if (!sLogQueue) return @"";
    __block NSString *text;
    dispatch_sync(sLogQueue, ^{ text = [sLogLines componentsJoinedByString:@"\n"]; });
    return text;
}

void FGAudioLogClear(void) {
    if (!sLogQueue) return;
    dispatch_sync(sLogQueue, ^{ [sLogLines removeAllObjects]; });
}

static NSString *FGShortPort(NSString *type) {
    if ([type isEqualToString:AVAudioSessionPortBuiltInReceiver]) return @"Receiver";
    if ([type isEqualToString:AVAudioSessionPortBuiltInSpeaker]) return @"Speaker";
    if ([type isEqualToString:AVAudioSessionPortBuiltInMic]) return @"iPhoneMic";
    if ([type isEqualToString:AVAudioSessionPortBluetoothA2DP]) return @"A2DP";
    if ([type isEqualToString:AVAudioSessionPortBluetoothHFP]) return @"HFP";
    if ([type isEqualToString:AVAudioSessionPortBluetoothLE]) return @"BLE";
    return type ?: @"nil";
}

static NSString *FGPorts(NSArray<AVAudioSessionPortDescription *> *ports) {
    NSMutableArray *names = [NSMutableArray array];
    for (AVAudioSessionPortDescription *port in ports) [names addObject:FGShortPort(port.portType)];
    return [names componentsJoinedByString:@","];
}

static NSString *FGRouteDescription(AVAudioSessionRouteDescription *route) {
    return [NSString stringWithFormat:@"out=[%@] in=[%@]", FGPorts(route.outputs), FGPorts(route.inputs)];
}

static NSString *FGSessionDescription(AVAudioSession *s) {
    NSString *mode = [s.mode hasPrefix:@"AVAudioSessionMode"] ? [s.mode substringFromIndex:18] : s.mode;
    NSString *category = [s.category hasPrefix:@"AVAudioSessionCategory"] ? [s.category substringFromIndex:22] : s.category;
    return [NSString stringWithFormat:@"%@/%@ opts=0x%lx %@ pref=%@ avail=[%@]", category, mode,
            (unsigned long)s.categoryOptions, FGRouteDescription(s.currentRoute),
            FGShortPort(s.preferredInput.portType), FGPorts(s.availableInputs)];
}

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
    // Without AllowAirPlay PlayAndRecord can't use an AirPlay speaker, and the
    // route falls back to the receiver.
    options |= kOptAllowBluetoothA2DP | kOptAllowAirPlay;
    if (FGNeverStopMusic()) {
        options |= kOptMixWithOthers;
        options &= ~(kOptDuckOthers | kOptInterruptSpoken);
    }
    return options;
}

static BOOL FGIsExternalOutput(NSString *type) {
    return [type isEqualToString:AVAudioSessionPortBluetoothA2DP] ||
           [type isEqualToString:AVAudioSessionPortBluetoothLE] ||
           [type isEqualToString:AVAudioSessionPortBluetoothHFP] ||
           [type isEqualToString:AVAudioSessionPortHeadphones] ||
           [type isEqualToString:AVAudioSessionPortUSBAudio] ||
           [type isEqualToString:AVAudioSessionPortAirPlay] ||
           [type isEqualToString:AVAudioSessionPortCarAudio];
}

static BOOL FGRouteHasExternalOutput(AVAudioSessionRouteDescription *route) {
    for (AVAudioSessionPortDescription *port in route.outputs) {
        if (FGIsExternalOutput(port.portType)) return YES;
    }
    return NO;
}

static BOOL FGRouteIsBuiltInOutput(AVAudioSessionRouteDescription *route) {
    for (AVAudioSessionPortDescription *port in route.outputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortBuiltInReceiver] ||
            [port.portType isEqualToString:AVAudioSessionPortBuiltInSpeaker]) return YES;
    }
    return NO;
}

static void FGNoteRoute(AVAudioSession *session) {
    if (FGRouteHasExternalOutput(session.currentRoute)) sExternalOutputConnected = YES;
}

// The built-in mic is pinned only when another input competes with it (a wired
// headset, or a Bluetooth one if HFP slipped through). When it is the only input
// the preference stays empty: an explicit built-in pin pairs the route with the
// receiver.
static AVAudioSessionPortDescription *FGDesiredInput(AVAudioSession *session, BOOL *pin) {
    AVAudioSessionPortDescription *mic = nil;
    BOOL competitor = NO;
    for (AVAudioSessionPortDescription *port in session.availableInputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortBuiltInMic]) mic = port;
        else competitor = YES;
    }
    *pin = competitor && mic;
    return *pin ? mic : nil;
}

static void FGPreferBuiltInMic(AVAudioSession *session) {
    if (!FGAppliesTo(session.category, session.mode) || !orig_setPreferredInput) return;
    FGNoteRoute(session);
    BOOL pin = NO;
    AVAudioSessionPortDescription *wanted = FGDesiredInput(session, &pin);
    AVAudioSessionPortDescription *current = session.preferredInput;
    if (pin ? [current.UID isEqualToString:wanted.UID] : current == nil) return;
    NSError *error = nil;
    if (!orig_setPreferredInput(session, @selector(setPreferredInput:error:), wanted, &error)) {
        FGAudioLog(@"preferred input %@ not accepted: %@", FGShortPort(wanted.portType), error.localizedDescription);
    } else {
        FGAudioLog(@"preferred input %@ -> %@", FGShortPort(current.portType), FGShortPort(wanted.portType));
    }
}

// Headphones are connected but the route went to the receiver or the speaker:
// drop the override and the input preference and re-apply our options.
static void FGRepairRoute(AVAudioSession *s, NSString *why) {
    if (sDepth || !FGAppliesTo(s.category, s.mode) || !sExternalOutputConnected) return;
    if (!FGRouteIsBuiltInOutput(s.currentRoute) || FGRouteHasExternalOutput(s.currentRoute)) return;

    static CFAbsoluteTime windowStart;
    static int attempts;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - windowStart > 3.0) { windowStart = now; attempts = 0; }
    if (++attempts > 4) return;

    FGAudioLog(@"repair (%@): %@", why, FGSessionDescription(s));
    sDepth++;
    NSError *error = nil;
    if (orig_overridePort) orig_overridePort(s, @selector(overrideOutputAudioPort:error:), 0, &error);
    BOOL pin = NO;
    AVAudioSessionPortDescription *wanted = FGDesiredInput(s, &pin);
    if (orig_setPreferredInput) orig_setPreferredInput(s, @selector(setPreferredInput:error:), wanted, &error);
    if (FGRouteIsBuiltInOutput(s.currentRoute) && orig_setCategoryModeOpts) {
        error = nil;
        if (!orig_setCategoryModeOpts(s, @selector(setCategory:mode:options:error:), s.category, s.mode,
                                      FGFixOptions(s.categoryOptions), &error)) {
            FGAudioLog(@"repair: category not accepted: %@", error.localizedDescription);
        }
    }
    sDepth--;
    FGAudioLog(@"repair done: %@", FGRouteDescription(s.currentRoute));
}

static void FGRouteChanged(NSNotification *note) {
    AVAudioSession *s = AVAudioSession.sharedInstance;
    NSUInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
    AVAudioSessionRouteDescription *previous = note.userInfo[AVAudioSessionRouteChangePreviousRouteKey];
    if (FGRouteHasExternalOutput(s.currentRoute) ||
        (reason != AVAudioSessionRouteChangeReasonOldDeviceUnavailable && FGRouteHasExternalOutput(previous))) {
        // A category change that moves the sound off the device doesn't mean it left.
        sExternalOutputConnected = YES;
    } else if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable && FGRouteHasExternalOutput(previous)) {
        sExternalOutputConnected = NO;
    }
    if (!FGUseIPhoneMic()) return;
    FGAudioLog(@"route change %lu: %@ -> %@ (%@/%@ opts=0x%lx)", (unsigned long)reason,
               FGRouteDescription(previous), FGRouteDescription(s.currentRoute),
               [s.category substringFromIndex:MIN((NSUInteger)22, s.category.length)],
               [s.mode substringFromIndex:MIN((NSUInteger)18, s.mode.length)], (unsigned long)s.categoryOptions);
    if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) return;
    FGRepairRoute(s, @"route change");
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
        FGAudioLog(@"setCategory 0x0 -> 0x%lx ok=%d", (unsigned long)FGFixOptions(0), ok);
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
        FGAudioLog(@"setCategory:withOptions 0x%lx -> 0x%lx ok=%d", (unsigned long)options,
                   (unsigned long)FGFixOptions(options), ok);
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
        FGAudioLog(@"setCategory:mode:options %@ 0x%lx -> 0x%lx ok=%d", mode, (unsigned long)options,
                   (unsigned long)FGFixOptions(options), ok);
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
        FGAudioLog(@"setCategory:policy %@ 0x%lx -> 0x%lx ok=%d", mode, (unsigned long)options,
                   (unsigned long)FGFixOptions(options), ok);
        FGPreferBuiltInMic(s);
        sDepth--;
        return ok;
    }, (IMP *)&orig_setCategoryModePolicyOpts);

    // Telegram 13.5 sets the mode after the category. A category set while the
    // mode was still a call's was left alone; fix its options once the mode
    // stops being a call's.
    SEL setMode = @selector(setMode:error:);
    FGHook(cls, setMode, ^BOOL(AVAudioSession *s, NSString *mode, NSError **error) {
        NSString *category = s.category;
        if (sDepth || !orig_setCategoryModeOpts || !FGAppliesTo(category, mode)) {
            return orig_setMode(s, setMode, mode, error);
        }
        NSUInteger options = s.categoryOptions;
        if (FGFixOptions(options) == options) {
            BOOL ok = orig_setMode(s, setMode, mode, error);
            FGAudioLog(@"setMode %@ ok=%d", mode, ok);
            return ok;
        }
        sDepth++;
        BOOL ok = orig_setCategoryModeOpts(s, @selector(setCategory:mode:options:error:), category, mode,
                                           FGFixOptions(options), error);
        FGAudioLog(@"setMode %@ with options 0x%lx -> 0x%lx ok=%d", mode, (unsigned long)options,
                   (unsigned long)FGFixOptions(options), ok);
        FGPreferBuiltInMic(s);
        sDepth--;
        return ok;
    }, (IMP *)&orig_setMode);

    // Telegram moves recording to the loudspeaker; keep the headphones instead.
    SEL overridePort = @selector(overrideOutputAudioPort:error:);
    FGHook(cls, overridePort, ^BOOL(AVAudioSession *s, NSUInteger port, NSError **error) {
        if (sDepth || !FGAppliesTo(s.category, s.mode)) {
            return orig_overridePort(s, overridePort, port, error);
        }
        FGNoteRoute(s);
        if (FGNeverStopMusic() && port == kPortOverrideSpeaker && sExternalOutputConnected) {
            FGAudioLog(@"override speaker blocked: %@", FGRouteDescription(s.currentRoute));
            if (error) *error = nil;
            return YES;
        }
        BOOL ok = orig_overridePort(s, overridePort, port, error);
        FGAudioLog(@"override %@ ok=%d: %@", port ? @"speaker" : @"none", ok, FGRouteDescription(s.currentRoute));
        if (ok && port == 0) FGRepairRoute(s, @"override none");
        return ok;
    }, (IMP *)&orig_overridePort);

    // Telegram picks the headset mic itself on route changes.
    SEL preferredInput = @selector(setPreferredInput:error:);
    FGHook(cls, preferredInput, ^BOOL(AVAudioSession *s, AVAudioSessionPortDescription *port, NSError **error) {
        if (sDepth || !FGAppliesTo(s.category, s.mode)) {
            return orig_setPreferredInput(s, preferredInput, port, error);
        }
        BOOL pin = NO;
        AVAudioSessionPortDescription *wanted = FGDesiredInput(s, &pin);
        BOOL ok = orig_setPreferredInput(s, preferredInput, wanted, error);
        FGAudioLog(@"preferred input asked %@, set %@ ok=%d", FGShortPort(port.portType),
                   FGShortPort(wanted.portType), ok);
        return ok;
    }, (IMP *)&orig_setPreferredInput);

    SEL setActive = @selector(setActive:error:);
    FGHook(cls, setActive, ^BOOL(AVAudioSession *s, BOOL active, NSError **error) {
        BOOL ok = orig_setActive(s, setActive, active, error);
        if (ok && active && !sDepth && FGAppliesTo(s.category, s.mode)) {
            FGAudioLog(@"activate: %@", FGSessionDescription(s));
            FGPreferBuiltInMic(s);
            FGRepairRoute(s, @"activate");
        }
        return ok;
    }, (IMP *)&orig_setActive);

    SEL setActiveOpts = @selector(setActive:withOptions:error:);
    FGHook(cls, setActiveOpts, ^BOOL(AVAudioSession *s, BOOL active, NSUInteger options, NSError **error) {
        BOOL ok = orig_setActiveOpts(s, setActiveOpts, active, options, error);
        if (ok && active && !sDepth && FGAppliesTo(s.category, s.mode)) {
            FGAudioLog(@"activate: %@", FGSessionDescription(s));
            FGPreferBuiltInMic(s);
            FGRepairRoute(s, @"activate");
        }
        return ok;
    }, (IMP *)&orig_setActiveOpts);

    [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(NSNotification *note) {
        FGRouteChanged(note);
    }];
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
    @autoreleasepool {
        if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;
        sLogLines = [NSMutableArray array];
        sLogQueue = dispatch_queue_create("fuckgram.audio-log", DISPATCH_QUEUE_SERIAL);
        FGInstallAudioSessionHooks();
        dispatch_async(dispatch_get_main_queue(), ^{
            FGNoteRoute(AVAudioSession.sharedInstance);
        });
        FGInstallCaptureHook();
    }
}
