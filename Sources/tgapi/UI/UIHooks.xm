#import <UIKit/UIKit.h>
#import "Headers.h"
#import "../Logger/Logger.h"

// Menu Open
@interface ASDisplayNode : NSObject
@property (atomic, assign, readonly) UIView *view;
@property (atomic, copy, readonly) NSArray *subnodes;
@property (atomic, copy, readwrite) NSString *accessibilityLabel;
@property (nonatomic, strong) UILongPressGestureRecognizer *longPressGesture;
@property (nonatomic, strong) UITapGestureRecognizer *tapGesture;
- (void)__handleSettingsTabLongPress:(UILongPressGestureRecognizer *)gesture;
- (void)__handle5PleTap;
@end

static ThreeFingerGestureHandler *gestureHandler = nil;
static __weak TGLocalization *TGLocalizationShared = nil;
static UINavigationController *TGExtraPresentedMenu = nil;
static const void *TGExtraGestureKey = &TGExtraGestureKey;
static unsigned menuInstallAttempts;

static BOOL TGMenuLabelMatches(NSString *label, NSArray<NSString *> *candidates) {
    if (!label.length) return NO;
    for (NSString *candidate in candidates) {
        if (candidate.length && [label caseInsensitiveCompare:candidate] == NSOrderedSame) return YES;
    }
    return NO;
}

%hook TGLocalization

- (id)initWithVersion:(int)a code:(id)b dict:(id)c isActive:(BOOL)d {
    TGLocalization *instance = %orig;
    if (a != 96929692 && instance) {
        TGLocalizationShared = instance;
    }
    return instance;
}

%end

void showUI() {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = UIApplication.sharedApplication.keyWindow;
        if (!window) {
            for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                if (![scene isKindOfClass:[UIWindowScene class]] ||
                    scene.activationState != UISceneActivationStateForegroundActive) continue;
                for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
                    if (candidate.isKeyWindow) { window = candidate; break; }
                }
                if (window) break;
            }
        }
        UIViewController *presenter = window.rootViewController;
        while (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed) {
            presenter = presenter.presentedViewController;
        }
        if (!presenter) {
            customLog(@"ERROR Fuckgram menu presenter unavailable");
            return;
        }
        if (TGExtraPresentedMenu.presentingViewController || [presenter isKindOfClass:[UINavigationController class]]) {
            if (TGExtraPresentedMenu.presentingViewController) return;
        }
        customLog(@"Fuckgram menu show requested keyWindow=%p", window);
        TGExtraPresentedMenu = [[UINavigationController alloc] initWithRootViewController:[TGExtra new]];
        TGExtraPresentedMenu.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
        [presenter presentViewController:TGExtraPresentedMenu animated:YES completion:nil];
    });
}

void handleThreeFingerLongPress(UILongPressGestureRecognizer *gesture) {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        showUI();
    }
}

@implementation ThreeFingerGestureHandler
- (void)handleThreeFingerLongPress:(UILongPressGestureRecognizer *)gesture {
    handleThreeFingerLongPress(gesture);
}
@end

%hook ASDisplayNode
%property (nonatomic, strong) UILongPressGestureRecognizer *longPressGesture;
%property (nonatomic, strong) UITapGestureRecognizer *tapGesture;

%new
- (void)__handleSettingsTabLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
		showUI();
    }
}

%new
- (void)__handle5PleTap {
	showUI();
}

%end

%hook TabBarNode

- (void)didEnterHierarchy {
	%orig;

	ASDisplayNode *mainNode = self;

    for (ASDisplayNode *child in mainNode.subnodes) {
		NSString *localizedTitle = @"Chats";

		NSString *resultTitle = [TGLocalizationShared get:@"DialogList.TabTitle"];
		if (resultTitle.length > 0 && ![resultTitle isEqualToString:@"DialogList.TabTitle"]) {
			localizedTitle = resultTitle;
		}

        if (TGMenuLabelMatches(child.accessibilityLabel,
            @[localizedTitle, @"Chats", @"Чаты"])) {

			if (!child.tapGesture) {
				child.tapGesture = [[UITapGestureRecognizer alloc] initWithTarget:child action:@selector(__handle5PleTap)];
				child.tapGesture.numberOfTapsRequired = 5;
			}

			if (![child.view.gestureRecognizers containsObject:child.tapGesture]) {
                [child.view addGestureRecognizer:child.tapGesture];
				customLog(@"Fuckgram Chats gesture attached label=%@", child.accessibilityLabel);
			}
        }
    }
}

%end

%hook PeerInfoScreenItemNode

- (void)didEnterHierarchy {
    %orig;

    ASDisplayNode *mainNode = self;

	if (!mainNode.longPressGesture) {
		 mainNode.longPressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:mainNode action:@selector(__handleSettingsTabLongPress:)];
	}

    // Check children for specific node
    for (ASDisplayNode *child in mainNode.subnodes) {
        if ([NSStringFromClass([child class]) isEqualToString:@"Display.AccessibilityAreaNode"]) {
			NSString *localizedTitle = @"Telegram Features";

			NSString *resultTitle = [TGLocalizationShared get:@"Settings.Support"];
			if (resultTitle.length > 0 && ![resultTitle isEqualToString:@"Settings.Support"]) {
				localizedTitle = resultTitle;
			}

            if (TGMenuLabelMatches(child.accessibilityLabel,
                @[localizedTitle, @"Telegram Features", @"Ask a question",
                  @"Ask a Question", @"Задать вопрос"])) {

				if (![mainNode.view.gestureRecognizers containsObject:mainNode.longPressGesture]) {
					[mainNode.view addGestureRecognizer:mainNode.longPressGesture];
					customLog(@"Fuckgram support long press attached label=%@", child.accessibilityLabel);
				}
            }
        }
    }
}

%end

// Telegram 13.5 draws Settings with ProfileScreen.ProfileInfoRowView (a plain
// UIView) instead of PeerInfoScreenItemNode; its accessibility label is the
// row title. Long press on "Ask a Question" there opens the menu too.
static const void *TGExtraRowGestureKey = &TGExtraRowGestureKey;
static IMP origRowSetAccessibilityLabel;
static IMP origRowDidMoveToWindow;

@interface TGExtraRowLongPressTarget : NSObject
@end

@implementation TGExtraRowLongPressTarget
- (void)longPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) showUI();
}
@end

static TGExtraRowLongPressTarget *rowLongPressTarget;

static BOOL TGIsSupportRowLabel(NSString *label) {
    if (!label.length) return NO;
    NSString *localized = [TGLocalizationShared get:@"Settings.Support"];
    if ([localized isEqualToString:@"Settings.Support"]) localized = nil;
    return TGMenuLabelMatches(label, @[localized ?: @"", @"Ask a Question", @"Ask a question",
                                       @"Задать вопрос", @"Telegram Features"]);
}

static void TGUpdateRowGesture(UIView *row) {
    UILongPressGestureRecognizer *gesture = objc_getAssociatedObject(row, TGExtraRowGestureKey);
    BOOL isSupport = TGIsSupportRowLabel(row.accessibilityLabel);
    if (isSupport && !gesture) {
        if (!rowLongPressTarget) rowLongPressTarget = [TGExtraRowLongPressTarget new];
        gesture = [[UILongPressGestureRecognizer alloc] initWithTarget:rowLongPressTarget action:@selector(longPress:)];
        gesture.minimumPressDuration = 0.5;
        objc_setAssociatedObject(row, TGExtraRowGestureKey, gesture, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [row addGestureRecognizer:gesture];
        customLog(@"Fuckgram support long press attached (ProfileInfoRowView) label=%@", row.accessibilityLabel);
    } else if (!isSupport && gesture) {
        // Rows are reused for other titles.
        [row removeGestureRecognizer:gesture];
        objc_setAssociatedObject(row, TGExtraRowGestureKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void TGRowSetAccessibilityLabel(UIView *self, SEL _cmd, NSString *label) {
    ((void (*)(id, SEL, NSString *))origRowSetAccessibilityLabel)(self, _cmd, label);
    TGUpdateRowGesture(self);
}

static void TGRowDidMoveToWindow(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))origRowDidMoveToWindow)(self, _cmd);
    if (self.window) TGUpdateRowGesture(self);
}

static BOOL TGOverride(Class cls, SEL selector, IMP replacement, IMP *original) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    *original = method_getImplementation(method);
    // Adds an override on the subclass when the method is inherited.
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method))) {
        *original = method_setImplementation(method, replacement);
    }
    return YES;
}

static void TGInstallProfileRowHook(void) {
    static BOOL installed;
    if (installed) return;
    Class rowClass = objc_getClass("ProfileScreen.ProfileInfoRowView");
    if (!rowClass) return;
    installed = YES;
    BOOL label = TGOverride(rowClass, @selector(setAccessibilityLabel:), (IMP)TGRowSetAccessibilityLabel,
                            &origRowSetAccessibilityLabel);
    BOOL window = TGOverride(rowClass, @selector(didMoveToWindow), (IMP)TGRowDidMoveToWindow,
                             &origRowDidMoveToWindow);
    customLog(@"Fuckgram ProfileInfoRowView hooks label=%d window=%d", label, window);
}

static void TGInstallMenuHooks(void) {
	TGInstallProfileRowHook();
	Class tabClass = objc_getClass("TabBarUI.TabBarNode");
	Class supportClass = objc_getClass("PeerInfoScreen.PeerInfoScreenItemNode");
	if (!tabClass || !supportClass) {
		if (++menuInstallAttempts <= 80) {
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC),
			               dispatch_get_main_queue(), ^{ TGInstallMenuHooks(); });
		} else {
			customLog(@"ERROR Fuckgram menu hooks unavailable tab=%d support=%d",
			                  tabClass != Nil, supportClass != Nil);
		}
		return;
	}
	%init(TabBarNode = tabClass, PeerInfoScreenItemNode = supportClass);
	customLog(@"Fuckgram menu hooks installed tab=1 support=1");

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIWindow *window = UIApplication.sharedApplication.keyWindow;
            if (window) {
                if (!gestureHandler) {
                    gestureHandler = [[ThreeFingerGestureHandler alloc] init];
                }

                if (!objc_getAssociatedObject(window, TGExtraGestureKey)) {
                    UILongPressGestureRecognizer *threeFingerLongPress = [[UILongPressGestureRecognizer alloc]
                        initWithTarget:gestureHandler
                        action:@selector(handleThreeFingerLongPress:)];
                    threeFingerLongPress.numberOfTouchesRequired = 3;
                    threeFingerLongPress.minimumPressDuration = 0.5;
                    objc_setAssociatedObject(window, TGExtraGestureKey, threeFingerLongPress,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    [window addGestureRecognizer:threeFingerLongPress];
                }
            }
        });
}

__attribute__((constructor))
static void hook() {
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
	               dispatch_get_main_queue(), ^{ TGInstallMenuHooks(); });
}
