#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#import <stdint.h>
#import <stdlib.h>
#import "TGExtraFeatures.h"

// The two Swift UIView classes and their UIKit ancestry are present in the
// decrypted Telegram 12.9.4 Objective-C metadata. No Swift ivar is read.
static const char *const kIconClass = "_TtC27ReactionButtonListComponent16ReactionIconView";
static const char *const kButtonClass = "_TtC27ReactionButtonListComponent23ReactionButtonAsyncNode";
static const void *kGlowLayerKey = &kGlowLayerKey;
static const void *kGlowColorKey = &kGlowColorKey;
static const void *kGlowMaskKey = &kGlowMaskKey;
static const void *kPillViewKey = &kPillViewKey;
static const void *kPillSuppressedKey = &kPillSuppressedKey;
static const void *kPillContentsKey = &kPillContentsKey;
static const void *kPriorViewHiddenKey = &kPriorViewHiddenKey;
static const void *kPriorLayerHiddenKey = &kPriorLayerHiddenKey;
static const void *kLastSampleKey = &kLastSampleKey;
static const void *kOwnerButtonKey = &kOwnerButtonKey;
static NSHashTable<UIView *> *tgReactionIcons;
static unsigned tgInstallRetries;
static void (*tgOriginalSetContents)(CALayer *, SEL, id);
static void (*tgOriginalAddAnimation)(CALayer *, SEL, CAAnimation *, NSString *);

@interface TGReactionWeakViewBox : NSObject
@property (nonatomic, weak) UIView *view;
@end
@implementation TGReactionWeakViewBox
@end

@interface TGReactionContentsBox : NSObject
@property (nonatomic, readonly) CGImageRef image;
- (void)remember:(id)contents;
@end

@implementation TGReactionContentsBox {
    CGImageRef _image;
}
- (CGImageRef)image { return _image; }
- (void)remember:(id)contents {
    CGImageRef next = (__bridge CGImageRef)contents;
    if (next) CGImageRetain(next);
    if (_image) CGImageRelease(_image);
    _image = next;
}
- (void)dealloc {
    if (_image) CGImageRelease(_image);
}
@end

// Telegram draws the oval and the reaction count into the button's
// layer.contents. Only layers explicitly marked for this feature are changed.
static void TGSetContents(CALayer *layer, SEL command, id contents) {
    if (objc_getAssociatedObject(layer, kPillSuppressedKey)) {
        TGReactionContentsBox *box = objc_getAssociatedObject(layer, kPillContentsKey);
        @synchronized (box) { [box remember:contents]; }
        tgOriginalSetContents(layer, command, nil);
    } else {
        tgOriginalSetContents(layer, command, contents);
    }
}

static void TGAddAnimation(CALayer *layer, SEL command, CAAnimation *animation,
                           NSString *key) {
    if (objc_getAssociatedObject(layer, kPillSuppressedKey) &&
        [animation isKindOfClass:CAPropertyAnimation.class] &&
        [((CAPropertyAnimation *)animation).keyPath isEqualToString:@"contents"]) {
        return;
    }
    tgOriginalAddAnimation(layer, command, animation, key);
}

static UIView *TGReactionButtonForIcon(UIView *icon) {
    Class cls = objc_getClass(kButtonClass);
    if (!cls) return nil;
    for (UIView *view = icon.superview; view; view = view.superview) {
        if ([view isKindOfClass:cls]) return view;
    }
    return nil;
}

static void TGRestoreExtras(UIView *pill) {
    for (UIView *view in pill.subviews) {
        NSNumber *prior = objc_getAssociatedObject(view, kPriorViewHiddenKey);
        if (prior) {
            view.hidden = prior.boolValue;
            objc_setAssociatedObject(view, kPriorViewHiddenKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    for (CALayer *layer in pill.layer.sublayers) {
        NSNumber *prior = objc_getAssociatedObject(layer, kPriorLayerHiddenKey);
        if (prior) {
            layer.hidden = prior.boolValue;
            objc_setAssociatedObject(layer, kPriorLayerHiddenKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void TGRemoveGlow(UIView *button) {
    CALayer *glow = objc_getAssociatedObject(button, kGlowLayerKey);
    [glow removeFromSuperlayer];
    UIView *pill = objc_getAssociatedObject(button, kPillViewKey);
    if (pill) {
        TGRestoreExtras(pill);
        CALayer *background = pill.layer;
        TGReactionContentsBox *box = objc_getAssociatedObject(background, kPillContentsKey);
        objc_setAssociatedObject(background, kPillSuppressedKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (box && tgOriginalSetContents) {
            @synchronized (box) {
                tgOriginalSetContents(background, @selector(setContents:),
                                      (__bridge id)box.image);
            }
        }
        objc_setAssociatedObject(background, kPillContentsKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    objc_setAssociatedObject(button, kGlowLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, kGlowColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, kGlowMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, kPillViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void TGSuppressPillBackground(UIView *button, UIView *pill) {
    if (objc_getAssociatedObject(button, kPillViewKey) != pill) {
        TGRemoveGlow(button);
        objc_setAssociatedObject(button, kPillViewKey, pill,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CALayer *background = pill.layer;
    if (objc_getAssociatedObject(background, kPillSuppressedKey)) return;
    TGReactionContentsBox *box = [TGReactionContentsBox new];
    [box remember:background.contents];
    objc_setAssociatedObject(background, kPillContentsKey, box,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(background, kPillSuppressedKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (NSString *key in background.animationKeys) {
        CAAnimation *animation = [background animationForKey:key];
        if ([animation isKindOfClass:CAPropertyAnimation.class] &&
            [((CAPropertyAnimation *)animation).keyPath isEqualToString:@"contents"]) {
            [background removeAnimationForKey:key];
        }
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    tgOriginalSetContents(background, @selector(setContents:), nil);
    [CATransaction commit];
}

static void TGHideExtras(UIView *pill, UIView *icon, CALayer *glow) {
    for (UIView *view in pill.subviews) {
        if (view == icon) continue;
        if (!objc_getAssociatedObject(view, kPriorViewHiddenKey)) {
            objc_setAssociatedObject(view, kPriorViewHiddenKey, @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
    }
    for (CALayer *layer in pill.layer.sublayers) {
        if (layer == icon.layer || layer == glow) continue;
        if (!objc_getAssociatedObject(layer, kPriorLayerHiddenKey)) {
            objc_setAssociatedObject(layer, kPriorLayerHiddenKey, @(layer.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        layer.hidden = YES;
    }
}

static void TGFreeGlowPixels(__unused void *info, const void *data,
                             __unused size_t size) {
    free((void *)data);
}

static CGImageRef TGImageFromPixels(uint8_t *pixels, size_t width, size_t height) {
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, pixels,
        width * height * 4, TGFreeGlowPixels);
    CGImageRef image = provider ? CGImageCreate(width, height, 8, 32, width * 4,
        space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big,
        provider, NULL, YES, kCGRenderingIntentDefault) : NULL;
    if (provider) CGDataProviderRelease(provider);
    else free(pixels);
    CGColorSpaceRelease(space);
    return image;
}

// The color transform is unchanged from the preceding diagnostic build.
static void TGGlowRGB(UIColor *average, CGFloat *red, CGFloat *green, CGFloat *blue) {
    CGFloat hue = 0, saturation = 0, brightness = 0, alpha = 0;
    UIColor *visible = average;
    if ([average getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha]) {
        if (saturation < 0.12) {
            visible = [UIColor colorWithWhite:fmax(0.48, brightness) alpha:1.0];
        } else if (brightness < 0.48) {
            visible = [UIColor colorWithHue:hue saturation:saturation
                                brightness:0.48 alpha:1.0];
        }
    }
    [visible getRed:red green:green blue:blue alpha:&alpha];
}

// The icon's alpha is sampled at its on-screen pixel size, so the halo keeps
// the outline of the reaction art instead of a coarse 24px blob.
enum { kGlowMinSide = 24, kGlowMaxSide = 96 };

static size_t TGGlowSampleSide(UIView *icon) {
    CGSize size = icon.bounds.size;
    CGFloat scale = icon.window.screen.scale ?: UIScreen.mainScreen.scale;
    size_t side = (size_t)ceil(fmax(size.width, size.height) * scale);
    if (side < kGlowMinSide) side = kGlowMinSide;
    if (side > kGlowMaxSide) side = kGlowMaxSide;
    return side;
}

static UIColor *TGAverageIconColor(UIView *icon, uint8_t *alphaMask, size_t side,
                                   uint64_t *maskHash) {
    CGSize size = icon.bounds.size;
    if (size.width < 1.0 || size.height < 1.0) return nil;
    uint8_t *pixels = calloc(side * side, 4);
    if (!pixels) return nil;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, side, side, 8, side * 4,
        space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) { free(pixels); return nil; }
    CGContextScaleCTM(ctx, side / size.width, side / size.height);
    [icon.layer renderInContext:ctx];
    CGContextRelease(ctx);

    double red = 0, green = 0, blue = 0, weight = 0;
    uint64_t hash = UINT64_C(1469598103934665603);
    for (size_t i = 0; i < side * side; ++i) {
        const uint8_t *p = pixels + i * 4;
        alphaMask[i] = p[3];
        hash = (hash ^ (p[3] >> 3)) * UINT64_C(1099511628211);
        if (p[3] < 28) continue;
        red += p[0]; green += p[1]; blue += p[2]; weight += p[3];
    }
    free(pixels);
    if (maskHash) *maskHash = hash;
    if (weight < 255.0 * (double)(side * side) / 96.0) return nil;
    return [UIColor colorWithRed:fmin(1.0, red / weight)
                          green:fmin(1.0, green / weight)
                           blue:fmin(1.0, blue / weight) alpha:1.0];
}

static float TGGlowSigma(size_t side) { return fmaxf(1.5f, (float)side * 0.09f); }
static size_t TGGlowPad(size_t side) { return (size_t)ceilf(TGGlowSigma(side) * 3.0f); }

// Blur the alpha silhouette with a small Gaussian (about 9% of the icon) so
// the halo hugs the art, with TGGlowPad() of margin on each side.
static CGImageRef TGCreateIconHalo(const uint8_t *alphaMask, size_t side,
                                   UIColor *average) {
    float sigma = TGGlowSigma(side);
    int radius = (int)TGGlowPad(side);
    int pad = radius;
    int output = (int)side + pad * 2;
    CGFloat red = 0, green = 0, blue = 0;
    TGGlowRGB(average, &red, &green, &blue);
    float *kernel = malloc(sizeof(float) * (radius * 2 + 1));
    float *horizontal = calloc((size_t)output * output, sizeof(float));
    uint8_t *pixels = calloc((size_t)output * output, 4);
    if (!kernel || !horizontal || !pixels) {
        free(kernel); free(horizontal); free(pixels);
        return NULL;
    }
    float kernelTotal = 0;
    for (int k = -radius; k <= radius; ++k) {
        float value = expf(-(float)(k * k) / (2.0f * sigma * sigma));
        kernel[k + radius] = value;
        kernelTotal += value;
    }
    for (int y = 0; y < output; ++y) {
        int sampleY = y - pad;
        if (sampleY < 0 || sampleY >= (int)side) continue;
        for (int x = 0; x < output; ++x) {
            float sum = 0;
            for (int k = -radius; k <= radius; ++k) {
                int sampleX = x + k - pad;
                if (sampleX >= 0 && sampleX < (int)side) {
                    sum += alphaMask[sampleY * side + sampleX] * kernel[k + radius];
                }
            }
            horizontal[y * output + x] = sum / kernelTotal;
        }
    }
    for (int y = 0; y < output; ++y) {
        for (int x = 0; x < output; ++x) {
            float sum = 0;
            for (int k = -radius; k <= radius; ++k) {
                int sampleY = y + k;
                if (sampleY >= 0 && sampleY < output) {
                    sum += horizontal[sampleY * output + x] * kernel[k + radius];
                }
            }
            uint8_t a = (uint8_t)lrintf(fminf(255.0f, 2.4f * sum / kernelTotal));
            size_t offset = ((size_t)y * output + x) * 4;
            pixels[offset] = (uint8_t)lrint(red * a);
            pixels[offset + 1] = (uint8_t)lrint(green * a);
            pixels[offset + 2] = (uint8_t)lrint(blue * a);
            pixels[offset + 3] = a;
        }
    }
    free(kernel);
    free(horizontal);
    return TGImageFromPixels(pixels, output, output);
}

static CALayer *TGGlowHostLayer(UIView *pill, UIView *icon, CALayer **anchor) {
    CALayer *host = pill.layer;
    CALayer *below = icon.layer;
    while (host && (host.masksToBounds || host.mask)) {
        below = host;
        host = host.superlayer;
    }
    *anchor = below;
    return host;
}

static BOOL TGGlowColorsClose(UIColor *lhs, UIColor *rhs) {
    if (!lhs || !rhs) return NO;
    CGFloat lr = 0, lg = 0, lb = 0, la = 0;
    CGFloat rr = 0, rg = 0, rb = 0, ra = 0;
    if (![lhs getRed:&lr green:&lg blue:&lb alpha:&la] ||
        ![rhs getRed:&rr green:&rg blue:&rb alpha:&ra]) return NO;
    return fabs(lr - rr) < 0.04 && fabs(lg - rg) < 0.04 && fabs(lb - rb) < 0.04;
}

static void TGUpdateGlow(UIView *icon) {
    NSCAssert([NSThread isMainThread], @"Reaction glow requires main thread");
    UIView *button = TGReactionButtonForIcon(icon);
    if (!button) return;
    if (!TGExtraReactionGlowEnabled() || !icon.window) {
        TGRemoveGlow(button);
        return;
    }
    UIView *pill = icon.superview;
    if (!pill || ![pill isDescendantOfView:button] || !tgOriginalSetContents) return;
    TGReactionWeakViewBox *owner = objc_getAssociatedObject(icon, kOwnerButtonKey);
    if (!owner) {
        owner = [TGReactionWeakViewBox new];
        objc_setAssociatedObject(icon, kOwnerButtonKey, owner,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    owner.view = button;
    TGSuppressPillBackground(button, pill);
    TGHideExtras(pill, icon, objc_getAssociatedObject(button, kGlowLayerKey));
    size_t side = TGGlowSampleSide(icon);
    uint8_t *alphaMask = calloc(side * side, 1);
    if (!alphaMask) return;
    uint64_t maskHash = 0;
    UIColor *color = TGAverageIconColor(icon, alphaMask, side, &maskHash);
    if (!color) { free(alphaMask); return; }
    objc_setAssociatedObject(icon, kLastSampleKey, @(CACurrentMediaTime()),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CALayer *anchor = nil;
    CALayer *host = TGGlowHostLayer(pill, icon, &anchor);
    if (!host || !anchor) { free(alphaMask); return; }
    CGRect iconFrame = [icon.layer convertRect:icon.bounds toLayer:host];
    size_t pad = TGGlowPad(side);
    CGRect glowFrame = CGRectInset(iconFrame,
        -iconFrame.size.width * pad / side, -iconFrame.size.height * pad / side);
    CALayer *glow = objc_getAssociatedObject(button, kGlowLayerKey);
    UIColor *oldColor = objc_getAssociatedObject(button, kGlowColorKey);
    NSNumber *oldMask = objc_getAssociatedObject(button, kGlowMaskKey);
    if (glow && glow.superlayer == host &&
        CGRectEqualToRect(glow.frame, glowFrame) &&
        TGGlowColorsClose(color, oldColor) &&
        oldMask.unsignedLongLongValue == maskHash) {
        free(alphaMask);
        TGHideExtras(pill, icon, glow);
        return;
    }
    CGImageRef halo = TGCreateIconHalo(alphaMask, side, color);
    free(alphaMask);
    if (!halo) return;
    if (!glow) {
        glow = [CALayer layer];
        glow.name = @"TGExtraReactionIconGlow";
        objc_setAssociatedObject(button, kGlowLayerKey, glow,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [host insertSublayer:glow below:anchor];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    glow.frame = glowFrame;
    glow.contents = (__bridge id)halo;
    glow.contentsGravity = kCAGravityResize;
    glow.magnificationFilter = kCAFilterLinear;
    [CATransaction commit];
    CGImageRelease(halo);
    TGHideExtras(pill, icon, glow);
    objc_setAssociatedObject(button, kGlowColorKey, color,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, kGlowMaskKey, @(maskHash),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void TGScheduleIconSamples(UIView *icon) {
    if (!TGExtraReactionGlowEnabled() || !icon.window) return;
    NSTimeInterval delays[] = {0.0, 0.20, 0.75, 1.50, 3.0, 6.0};
    for (NSUInteger i = 0; i < sizeof(delays) / sizeof(delays[0]); ++i) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(delays[i] * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ TGUpdateGlow(icon); });
    }
}

static void TGIconDidMoveToWindow(UIView *icon, SEL command) {
    struct objc_super sup = {icon, class_getSuperclass(object_getClass(icon))};
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, command);
    if (icon.window) {
        [tgReactionIcons addObject:icon];
        TGUpdateGlow(icon);
        TGScheduleIconSamples(icon);
    } else {
        UIView *button = TGReactionButtonForIcon(icon);
        if (!button) {
            TGReactionWeakViewBox *owner = objc_getAssociatedObject(icon, kOwnerButtonKey);
            button = owner.view;
        }
        if (button) TGRemoveGlow(button);
        objc_setAssociatedObject(icon, kOwnerButtonKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [tgReactionIcons removeObject:icon];
    }
}

static void TGIconLayoutSubviews(UIView *icon, SEL command) {
    struct objc_super sup = {icon, class_getSuperclass(object_getClass(icon))};
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, command);
    if (!icon.window || !TGExtraReactionGlowEnabled()) return;
    NSNumber *last = objc_getAssociatedObject(icon, kLastSampleKey);
    if (!last || CACurrentMediaTime() - last.doubleValue > 3.0) TGUpdateGlow(icon);
}

static void TGInstallReactionGlow(void) {
    Class cls = objc_getClass(kIconClass);
    if (!cls || !objc_getClass(kButtonClass)) {
        if (tgInstallRetries++ < 40) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                dispatch_get_main_queue(), ^{ TGInstallReactionGlow(); });
        }
        return;
    }
    Method contents = class_getInstanceMethod(CALayer.class, @selector(setContents:));
    Method addAnimation = class_getInstanceMethod(CALayer.class, @selector(addAnimation:forKey:));
    Method moved = class_getInstanceMethod(cls, @selector(didMoveToWindow));
    Method layout = class_getInstanceMethod(cls, @selector(layoutSubviews));
    char *returnType = contents ? method_copyReturnType(contents) : NULL;
    char *argumentType = contents ? method_copyArgumentType(contents, 2) : NULL;
    char *animationType = addAnimation ? method_copyArgumentType(addAnimation, 2) : NULL;
    char *keyType = addAnimation ? method_copyArgumentType(addAnimation, 3) : NULL;
    BOOL valid = contents && addAnimation && moved && layout && returnType &&
        argumentType && animationType && keyType &&
        strcmp(returnType, "v") == 0 && argumentType[0] == '@' &&
        animationType[0] == '@' && keyType[0] == '@' &&
        method_getNumberOfArguments(contents) == 3 &&
        method_getNumberOfArguments(addAnimation) == 4 &&
        method_getNumberOfArguments(moved) == 2 &&
        method_getNumberOfArguments(layout) == 2;
    if (returnType) free(returnType);
    if (argumentType) free(argumentType);
    if (animationType) free(animationType);
    if (keyType) free(keyType);
    if (!valid) {
        NSLog(@"[TGExtra] reaction glow hook unavailable: UIKit/CoreAnimation signature");
        return;
    }
    tgOriginalSetContents = (void (*)(CALayer *, SEL, id))
        method_setImplementation(contents, (IMP)TGSetContents);
    tgOriginalAddAnimation = (void (*)(CALayer *, SEL, CAAnimation *, NSString *))
        method_setImplementation(addAnimation, (IMP)TGAddAnimation);
    if (!class_addMethod(cls, @selector(didMoveToWindow),
                         (IMP)TGIconDidMoveToWindow, method_getTypeEncoding(moved)) ||
        !class_addMethod(cls, @selector(layoutSubviews),
                         (IMP)TGIconLayoutSubviews, method_getTypeEncoding(layout))) {
        NSLog(@"[TGExtra] reaction icon lifecycle hook unavailable");
        return;
    }
    tgReactionIcons = [NSHashTable weakObjectsHashTable];
    [[NSNotificationCenter defaultCenter] addObserverForName:TGExtraFeaturesChangedNotification
        object:TGExtraReactionGlowKey queue:NSOperationQueue.mainQueue
        usingBlock:^(__unused NSNotification *note) {
            for (UIView *icon in tgReactionIcons.allObjects) {
                UIView *button = TGReactionButtonForIcon(icon);
                if (TGExtraReactionGlowEnabled()) TGScheduleIconSamples(icon);
                else if (button) TGRemoveGlow(button);
            }
        }];
    NSLog(@"[TGExtra] reaction icon glow hook installed");
}

__attribute__((constructor)) static void TGReactionGlowStart(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ TGInstallReactionGlow(); });
}
