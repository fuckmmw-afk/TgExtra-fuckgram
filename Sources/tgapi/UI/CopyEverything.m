#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TGExtraFeatures.h"

// "Copy everything": a Copy row in the media viewer's "…" menu that puts the
// original photo, video, GIF or file on the clipboard.
//
// The menu items are Swift values built in a private method, so the row is
// added to the shown menu instead: after the gallery's moreButtonPressed, the
// actions list is found, a row styled after its last row is appended, and
// the list with its containers grows by one row. The file comes from
// FGMediaLocator (Swift, Mirror over the gallery node).

NSString *const TGExtraCopyEverythingKey = @"FuckgramCopyEverything";

static NSString *const kListNodeClass = @"_TtCC21ContextControllerImpl37ContextControllerActionsListStackItem4Node";
static NSString *const kRowNodeClass = @"_TtC21ContextControllerImpl42ContextControllerActionsListActionItemNode";
static NSString *const kStackNodeClass = @"_TtC21ContextControllerImpl37ContextControllerActionsStackNodeImpl";
static const char *const kGalleryNodeClasses[] = {
    "_TtC9GalleryUI24ChatImageGalleryItemNode",
    "_TtC9GalleryUI29UniversalVideoGalleryItemNode",
    "_TtC9GalleryUI28ChatAnimationGalleryItemNode",
    "_TtC9GalleryUI27ChatDocumentGalleryItemNode",
    "_TtC9GalleryUI31ChatExternalFileGalleryItemNode",
};
static const void *kInjectedKey = &kInjectedKey;
static NSMapTable<Class, NSValue *> *gOriginals;
static __weak id gGalleryNode;

@interface FGDismissRecognizer : UITapGestureRecognizer
@end
@implementation FGDismissRecognizer
- (UIGestureRecognizerState)state { return UIGestureRecognizerStateEnded; }
@end

@interface FGCopyRow : UIControl <UIGestureRecognizerDelegate>
@property (nonatomic, weak) id galleryNode;
@end

static id FGNodeOfView(UIView *view) {
    return [view respondsToSelector:NSSelectorFromString(@"asyncdisplaykit_node")]
        ? [view valueForKey:@"asyncdisplaykit_node"] : nil;
}

static BOOL FGViewIsNode(UIView *view, NSString *className) {
    id node = FGNodeOfView(view);
    return node && [NSStringFromClass([node class]) isEqualToString:className];
}

static void FGCollectViews(UIView *root, NSString *className, NSMutableArray *found) {
    if (FGViewIsNode(root, className)) [found addObject:root];
    for (UIView *child in root.subviews) FGCollectViews(child, className, found);
}

static void FGShowToast(NSString *text) {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.isKeyWindow) window = candidate;
        }
    }
    if (!window) return;
    UILabel *label = [UILabel new];
    label.text = text;
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    label.textAlignment = NSTextAlignmentCenter;
    label.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.92];
    label.layer.cornerRadius = 18;
    label.layer.masksToBounds = YES;
    CGSize size = [label sizeThatFits:CGSizeMake(window.bounds.size.width - 64, 36)];
    CGFloat width = MIN(window.bounds.size.width - 32, size.width + 32);
    label.frame = CGRectMake((window.bounds.size.width - width) / 2,
                             window.bounds.size.height - window.safeAreaInsets.bottom - 90, width, 36);
    label.alpha = 0;
    [window addSubview:label];
    [UIView animateWithDuration:0.2 animations:^{ label.alpha = 1; } completion:^(BOOL done) {
        [UIView animateWithDuration:0.3 delay:1.4 options:0 animations:^{ label.alpha = 0; }
                         completion:^(BOOL finished) { [label removeFromSuperview]; }];
    }];
}

static NSString *FGExtension(NSString *mime, NSString *name) {
    if (name.pathExtension.length) return name.pathExtension;
    NSDictionary *known = @{@"video/mp4": @"mp4", @"video/quicktime": @"mov", @"image/jpeg": @"jpg",
                            @"image/png": @"png", @"image/gif": @"gif", @"image/webp": @"webp",
                            @"image/heic": @"heic", @"audio/mpeg": @"mp3", @"audio/ogg": @"ogg"};
    return known[mime] ?: @"bin";
}

// Images go on the clipboard as data; videos and other files as a file
// provider, so a large video is not loaded into memory.
static NSString *FGCopyFile(NSString *path, NSString *mime, NSString *name) {
    if ([mime hasPrefix:@"image/"] && ![mime isEqualToString:@"image/gif"]) {
        NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
        if (!data.length) return @"Could not read the file";
        const uint8_t *bytes = data.bytes;
        if (data.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
            UIPasteboard.generalPasteboard.items = @[@{@"public.jpeg": data}];
        } else if (data.length > 4 && bytes[0] == 0x89 && bytes[1] == 'P') {
            UIPasteboard.generalPasteboard.items = @[@{@"public.png": data}];
        } else {
            UIImage *image = [UIImage imageWithData:data];
            NSData *png = image ? UIImagePNGRepresentation(image) : nil;
            if (!png) return @"Unsupported image format";
            UIPasteboard.generalPasteboard.items = @[@{@"public.png": png}];
        }
        return nil;
    }
    // Telegram's cache file has no extension and may be evicted: copy it out.
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:@"FuckgramCopy"];
    [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *base = name.length ? name.stringByDeletingPathExtension : @"Telegram";
    NSString *target = [folder stringByAppendingPathComponent:
        [base stringByAppendingPathExtension:FGExtension(mime, name)]];
    NSError *error = nil;
    if (![NSFileManager.defaultManager copyItemAtPath:path toPath:target error:&error]) {
        return error.localizedDescription ?: @"Could not copy the file";
    }
    NSItemProvider *provider = [[NSItemProvider alloc] initWithContentsOfURL:[NSURL fileURLWithPath:target]];
    if (!provider) return @"Could not copy the file";
    provider.suggestedName = target.lastPathComponent.stringByDeletingPathExtension;
    UIPasteboard.generalPasteboard.itemProviders = @[provider];
    return nil;
}

static void FGCopyMedia(id galleryNode) {
    Class locator = NSClassFromString(@"FGMediaLocator");
    SEL selector = NSSelectorFromString(@"locateMediaInGalleryNode:");
    if (!galleryNode || ![locator respondsToSelector:selector]) {
        FGShowToast(@"Nothing to copy");
        return;
    }
    NSDictionary *media = ((NSDictionary *(*)(id, SEL, id))objc_msgSend)(locator, selector, galleryNode);
    if (media[@"error"]) {
        FGShowToast(media[@"error"]);
        return;
    }
    NSString *path = media[@"path"], *mime = media[@"mime"], *name = media[@"name"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error = FGCopyFile(path, mime, name);
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL video = [mime hasPrefix:@"video/"];
            FGShowToast(error ?: (video ? @"Video copied" : [mime hasPrefix:@"image/"] ? @"Image copied" : @"File copied"));
        });
    });
}

// Closes the menu the way a tap outside it does.
static void FGDismissMenu(UIView *view) {
    SEL dismissTap = NSSelectorFromString(@"dismissTapGesture:");
    SEL dimTap = NSSelectorFromString(@"dimNodeTapped");
    for (UIView *current = view; current; current = current.superview) {
        id node = FGNodeOfView(current);
        if ([node respondsToSelector:dismissTap]) {
            ((void (*)(id, SEL, id))objc_msgSend)(node, dismissTap, [FGDismissRecognizer new]);
            return;
        }
        if ([node respondsToSelector:dimTap]) {
            ((void (*)(id, SEL))objc_msgSend)(node, dimTap);
            return;
        }
    }
}

@implementation FGCopyRow {
    UIView *_highlight;
}

- (instancetype)initWithFrame:(CGRect)frame template:(UIView *)row {
    if ((self = [super initWithFrame:frame])) {
        _highlight = [[UIView alloc] initWithFrame:self.bounds];
        _highlight.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
        _highlight.layer.cornerRadius = 12;
        _highlight.alpha = 0;
        _highlight.userInteractionEnabled = NO;
        [self addSubview:_highlight];

        // The template row's icon is its small square subview, its title the
        // widest one; the Copy row reuses their positions.
        CGRect iconFrame = CGRectNull, titleFrame = CGRectNull;
        for (UIView *subview in row.subviews) {
            CGRect f = subview.frame;
            if (f.size.width >= 14 && f.size.width <= 36 && fabs(f.size.width - f.size.height) < 4) {
                iconFrame = f;
            } else if (f.size.width > 40 && (CGRectIsNull(titleFrame) || f.size.width > titleFrame.size.width)) {
                titleFrame = f;
            }
        }
        if (CGRectIsNull(titleFrame)) titleFrame = CGRectMake(16, 0, frame.size.width - 60, frame.size.height);
        UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(titleFrame.origin.x, 0,
            frame.size.width - titleFrame.origin.x - 12, frame.size.height)];
        title.text = @"Copy";
        title.textColor = UIColor.whiteColor;
        title.font = [UIFont systemFontOfSize:17];
        title.userInteractionEnabled = NO;
        [self addSubview:title];
        if (!CGRectIsNull(iconFrame)) {
            UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:17
                                                                                                 weight:UIImageSymbolWeightRegular];
            UIImageView *icon = [[UIImageView alloc] initWithImage:
                [UIImage systemImageNamed:@"doc.on.doc" withConfiguration:config]];
            icon.tintColor = UIColor.whiteColor;
            icon.contentMode = UIViewContentModeCenter;
            icon.frame = CGRectMake(iconFrame.origin.x, (frame.size.height - iconFrame.size.height) / 2,
                                    iconFrame.size.width, iconFrame.size.height);
            icon.userInteractionEnabled = NO;
            [self addSubview:icon];
        }
        // The list tracks touches with its own recognizer; ours runs alongside.
        UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(pressed:)];
        press.minimumPressDuration = 0;
        press.cancelsTouchesInView = NO;
        press.delegate = self;
        [self addGestureRecognizer:press];
    }
    return self;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

- (void)pressed:(UILongPressGestureRecognizer *)press {
    BOOL inside = CGRectContainsPoint(self.bounds, [press locationInView:self]);
    switch (press.state) {
        case UIGestureRecognizerStateBegan:
        case UIGestureRecognizerStateChanged:
            _highlight.alpha = inside ? 1 : 0;
            break;
        case UIGestureRecognizerStateEnded:
            _highlight.alpha = 0;
            if (inside) {
                id node = self.galleryNode;
                FGDismissMenu(self);
                FGCopyMedia(node);
            }
            break;
        default:
            _highlight.alpha = 0;
            break;
    }
}
@end

// Grows `view` by `delta` at the bottom, with a layer mask of the same size.
static void FGGrow(UIView *view, CGFloat delta, NSHashTable *grown) {
    if ([grown containsObject:view]) return;
    [grown addObject:view];
    CGRect old = view.frame;
    view.frame = CGRectMake(old.origin.x, old.origin.y, old.size.width, old.size.height + delta);
    CALayer *mask = view.layer.mask;
    if (mask && fabs(mask.frame.size.height - old.size.height) < 1) {
        mask.frame = CGRectMake(mask.frame.origin.x, mask.frame.origin.y, mask.frame.size.width,
                                mask.frame.size.height + delta);
    }
    view.layer.shadowPath = nil;
}

// Grows every view under `root` whose bottom edge is the menu's bottom edge,
// so backgrounds, blur and clipping containers follow the new row. Telegram's
// own rows are left alone.
static void FGGrowBottomAligned(UIView *root, UIView *view, CGFloat bottom, CGFloat delta, NSHashTable *grown) {
    if (FGViewIsNode(view, kRowNodeClass)) return;
    for (UIView *child in view.subviews) FGGrowBottomAligned(root, child, bottom, delta, grown);
    if (view == root) return;
    CGRect inRoot = [view.superview convertRect:view.frame toView:root];
    if (fabs(CGRectGetMaxY(inRoot) - bottom) < 1.5 && view.frame.size.height >= delta) FGGrow(view, delta, grown);
}

static BOOL FGInjectCopyRow(UIView *list, id galleryNode) {
    if (objc_getAssociatedObject(list, kInjectedKey)) return YES;
    NSMutableArray<UIView *> *rows = [NSMutableArray array];
    for (UIView *subview in list.subviews) {
        if (FGViewIsNode(subview, kRowNodeClass)) [rows addObject:subview];
    }
    if (!rows.count) return NO;
    [rows sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        return [@(a.frame.origin.y) compare:@(b.frame.origin.y)];
    }];
    UIView *last = rows.lastObject;
    CGFloat height = last.frame.size.height;
    if (height < 30 || height > 80) return NO;
    UIView *stack = nil;
    for (UIView *current = list.superview; current && !stack; current = current.superview) {
        if (FGViewIsNode(current, kStackNodeClass)) stack = current;
    }
    if (!stack) return NO;
    objc_setAssociatedObject(list, kInjectedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    NSHashTable *grown = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    FGGrowBottomAligned(stack, stack, stack.bounds.size.height, height, grown);
    FGGrow(list, height, grown);  // even if inset from the menu's bottom edge
    // The menu itself and the containers above it that end where it ends.
    CGFloat childBottom = CGRectGetMaxY(stack.frame);
    FGGrow(stack, height, grown);
    for (UIView *parent = stack.superview; parent; parent = parent.superview) {
        if (parent.bounds.size.height > UIScreen.mainScreen.bounds.size.height * 0.9) break;
        if (fabs(childBottom - parent.bounds.size.height) >= 1.5) break;
        childBottom = CGRectGetMaxY(parent.frame);
        FGGrow(parent, height, grown);
    }
    FGCopyRow *row = [[FGCopyRow alloc] initWithFrame:CGRectMake(last.frame.origin.x, CGRectGetMaxY(last.frame),
                                                                  last.frame.size.width, height)
                                             template:last];
    row.galleryNode = galleryNode;
    [list addSubview:row];
    [CATransaction commit];
    return YES;
}

// The menu appears asynchronously after the button press; look for it a few
// times, and only once its rows have stopped changing.
static void FGFindMenu(NSUInteger attempt, NSUInteger lastCount) {
    if (attempt > 30 || !TGExtraFeatureEnabled(TGExtraCopyEverythingKey)) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        NSMutableArray<UIView *> *lists = [NSMutableArray array];
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) FGCollectViews(window, kListNodeClass, lists);
        }
        UIView *list = nil;
        for (UIView *candidate in lists) {
            if (!objc_getAssociatedObject(candidate, kInjectedKey)) list = candidate;
        }
        NSUInteger count = 0;
        for (UIView *subview in list.subviews) count += FGViewIsNode(subview, kRowNodeClass);
        if (list && count > 0 && count == lastCount) {
            FGInjectCopyRow(list, gGalleryNode);
            return;
        }
        FGFindMenu(attempt + 1, count);
    });
}

static void FGMoreButtonPressed(id self, SEL command) {
    IMP original = [[gOriginals objectForKey:object_getClass(self)] pointerValue];
    for (Class cls = object_getClass(self); !original && cls; cls = class_getSuperclass(cls)) {
        original = [[gOriginals objectForKey:cls] pointerValue];
    }
    if (original) ((void (*)(id, SEL))original)(self, command);
    if (!TGExtraFeatureEnabled(TGExtraCopyEverythingKey)) return;
    gGalleryNode = self;
    FGFindMenu(0, NSUIntegerMax);
}

static void FGInstallCopyEverything(unsigned attempt) {
    if (!objc_getClass(kGalleryNodeClasses[0])) {
        if (attempt < 40) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                FGInstallCopyEverything(attempt + 1);
            });
        }
        return;
    }
    gOriginals = [NSMapTable strongToStrongObjectsMapTable];
    SEL selector = NSSelectorFromString(@"moreButtonPressed");
    for (size_t i = 0; i < sizeof kGalleryNodeClasses / sizeof *kGalleryNodeClasses; ++i) {
        Class cls = objc_getClass(kGalleryNodeClasses[i]);
        if (!cls) continue;
        // Only classes that declare the method themselves.
        unsigned count = 0;
        Method *methods = class_copyMethodList(cls, &count);
        for (unsigned m = 0; m < count; ++m) {
            if (method_getName(methods[m]) != selector) continue;
            if (method_getNumberOfArguments(methods[m]) == 2) {
                IMP original = method_setImplementation(methods[m], (IMP)FGMoreButtonPressed);
                [gOriginals setObject:[NSValue valueWithPointer:(const void *)original] forKey:cls];
            }
        }
        free(methods);
    }
}

__attribute__((constructor)) static void FGCopyEverythingStart(void) {
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{TGExtraCopyEverythingKey: @YES}];
    dispatch_async(dispatch_get_main_queue(), ^{ FGInstallCopyEverything(0); });
}
