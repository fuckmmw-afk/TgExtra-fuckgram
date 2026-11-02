#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#import <stdint.h>
#import <stdlib.h>
#import "TGExtraFeatures.h"
#import "../Core/FGCoreGate.h"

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

static void TGFreeGlowPixels(__unused void *info, const void *data,
                             __unused size_t size);
static CGImageRef TGImageFromPixels(uint8_t *pixels, size_t width, size_t height);

// Telegram draws the reaction count over the oval in the same bitmap. Each
// pixel is a mix a*text + (1-a)*oval, so with the oval color taken from the
// icon area and the text color from the pixel farthest from it, the oval is
// subtracted and only the count remains. Capsule edge pixels are dropped.
static CGImageRef TGCreateCounterOnlyImage(id contents) {
    if (!contents || CFGetTypeID((__bridge CFTypeRef)contents) != CGImageGetTypeID()) {
        return NULL;
    }
    CGImageRef source = (__bridge CGImageRef)contents;
    size_t width = CGImageGetWidth(source), height = CGImageGetHeight(source);
    if (width < 4 || height < 4 || width > 4096 || height > 1024) return NULL;
    uint8_t *pixels = calloc(width * height, 4);
    if (!pixels) return NULL;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, width, height, 8, width * 4,
        space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) { free(pixels); return NULL; }
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), source);
    CGContextRelease(ctx);

    double radius = height / 2.0;
    const uint8_t *bg = pixels + ((height / 2) * width + height / 2) * 4;
    double background[4] = {bg[0], bg[1], bg[2], bg[3]};
    BOOL (^inside)(size_t, size_t) = ^BOOL(size_t x, size_t y) {
        double px = x + 0.5, py = y + 0.5 - radius;
        double cx = px < radius ? radius : (px > width - radius ? width - radius : px);
        double dx = px - cx;
        return sqrt(dx * dx + py * py) <= radius - 1.5;
    };
    double farthest = 0, text[4] = {0, 0, 0, 0};
    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            if (!inside(x, y)) continue;
            const uint8_t *p = pixels + (y * width + x) * 4;
            double d = 0;
            for (int c = 0; c < 4; ++c) d += (p[c] - background[c]) * (p[c] - background[c]);
            if (d > farthest) {
                farthest = d;
                for (int c = 0; c < 4; ++c) text[c] = p[c];
            }
        }
    }
    // No count (e.g. avatars instead) leaves only the oval: draw nothing.
    BOOL hasText = farthest > 48.0 * 48.0;
    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            uint8_t *p = pixels + (y * width + x) * 4;
            double a = 0;
            if (hasText && inside(x, y)) {
                double dot = 0;
                for (int c = 0; c < 4; ++c) dot += (p[c] - background[c]) * (text[c] - background[c]);
                a = fmax(0.0, fmin(1.0, dot / farthest));
            }
            if (a < 0.04) a = 0;
            for (int c = 0; c < 4; ++c) p[c] = (uint8_t)lrint(text[c] * a);
        }
    }
    return TGImageFromPixels(pixels, width, height);
}

static void TGSetCounterOnly(CALayer *layer, SEL command, id contents) {
    CGImageRef counter = TGCreateCounterOnlyImage(contents);
    tgOriginalSetContents(layer, command, (__bridge id)counter);
    if (counter) CGImageRelease(counter);
}

// Telegram draws the oval and the reaction count into the button's
// layer.contents. Only layers explicitly marked for this feature are changed.
static void TGSetContents(CALayer *layer, SEL command, id contents) {
    if (objc_getAssociatedObject(layer, kPillSuppressedKey)) {
        TGReactionContentsBox *box = objc_getAssociatedObject(layer, kPillContentsKey);
        @synchronized (box) { [box remember:contents]; }
        TGSetCounterOnly(layer, command, contents);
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
    TGSetCounterOnly(background, @selector(setContents:), (__bridge id)box.image);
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
// Light reads as light only when it is bright: dark and grey averages are
// lifted, saturated ones keep their hue at a high brightness.
static void TGGlowRGB(UIColor *average, CGFloat *red, CGFloat *green, CGFloat *blue) {
    CGFloat hue = 0, saturation = 0, brightness = 0, alpha = 0;
    UIColor *visible = average;
    if ([average getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha]) {
        if (saturation < 0.12) {
            visible = [UIColor colorWithWhite:fmax(0.75, brightness) alpha:1.0];
        } else {
            visible = [UIColor colorWithHue:hue saturation:fmin(1.0, saturation * 1.1)
                                brightness:fmax(0.85, brightness) alpha:1.0];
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

static UIColor *TGAverageColorFromPixels(const uint8_t *pixels, uint8_t *alphaMask,
                                         size_t side, uint64_t *maskHash);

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
    // renderInContext draws in UIKit's top-left space; a bare bitmap context
    // is bottom-left, so flip it or the halo comes out upside down.
    CGContextTranslateCTM(ctx, 0, side);
    CGContextScaleCTM(ctx, side / size.width, -(CGFloat)side / size.height);
    [icon.layer renderInContext:ctx];
    CGContextRelease(ctx);
    UIColor *color = TGAverageColorFromPixels(pixels, alphaMask, side, maskHash);
    free(pixels);
    return color;
}

static UIColor *TGAverageColorFromPixels(const uint8_t *pixels, uint8_t *alphaMask,
                                         size_t side, uint64_t *maskHash) {
    double red = 0, green = 0, blue = 0, weight = 0;
    uint64_t hash = UINT64_C(1469598103934665603);
    for (size_t i = 0; i < side * side; ++i) {
        const uint8_t *p = pixels + i * 4;
        alphaMask[i] = p[3];
        hash = (hash ^ (p[3] >> 3)) * UINT64_C(1099511628211);
        if (p[3] < 28) continue;
        red += p[0]; green += p[1]; blue += p[2]; weight += p[3];
    }
    if (maskHash) *maskHash = hash;
    if (weight < 255.0 * (double)(side * side) / 96.0) return nil;
    return [UIColor colorWithRed:fmin(1.0, red / weight)
                          green:fmin(1.0, green / weight)
                           blue:fmin(1.0, blue / weight) alpha:1.0];
}

// The halo is computed on a fixed 32px grid: a glow has no fine detail, and
// the layer scales it up with linear filtering. Two Gaussians are summed, a
// tight core that hugs the silhouette and a wide one that carries the light
// outwards, then passed through 1 - exp(-k*v) so the opacity rolls off
// smoothly instead of clipping into a flat colored plate.
enum { kGlowGrid = 32 };

static float TGGlowOuterSigma(double size) { return (float)kGlowGrid * 0.20f * (float)size; }
static float TGGlowInnerSigma(double size) {
    return fmaxf(1.0f, (float)kGlowGrid * 0.06f * (float)size);
}
static int TGGlowGridPad(double size) { return (int)ceilf(TGGlowOuterSigma(size) * 3.0f); }
static double TGGlowPadFraction(double size) { return (double)TGGlowGridPad(size) / kGlowGrid; }

static BOOL TGGaussianBlur(const float *source, float *target, int side, float sigma) {
    int radius = (int)ceilf(sigma * 3.0f);
    float *kernel = malloc(sizeof(float) * (radius * 2 + 1));
    float *row = malloc(sizeof(float) * (size_t)side * side);
    if (!kernel || !row) { free(kernel); free(row); return NO; }
    float total = 0;
    for (int k = -radius; k <= radius; ++k) {
        kernel[k + radius] = expf(-(float)(k * k) / (2.0f * sigma * sigma));
        total += kernel[k + radius];
    }
    for (int k = 0; k <= radius * 2; ++k) kernel[k] /= total;
    for (int y = 0; y < side; ++y) {
        for (int x = 0; x < side; ++x) {
            float sum = 0;
            for (int k = -radius; k <= radius; ++k) {
                int sx = x + k;
                if (sx >= 0 && sx < side) sum += source[y * side + sx] * kernel[k + radius];
            }
            row[y * side + x] = sum;
        }
    }
    for (int y = 0; y < side; ++y) {
        for (int x = 0; x < side; ++x) {
            float sum = 0;
            for (int k = -radius; k <= radius; ++k) {
                int sy = y + k;
                if (sy >= 0 && sy < side) sum += row[sy * side + x] * kernel[k + radius];
            }
            target[y * side + x] = sum;
        }
    }
    free(kernel);
    free(row);
    return YES;
}

static CGImageRef TGCreateIconHalo(const uint8_t *alphaMask, size_t side,
                                   UIColor *average, double size, double brightness) {
    int pad = TGGlowGridPad(size);
    int output = kGlowGrid + pad * 2;
    size_t count = (size_t)output * output;
    float *mask = calloc(count, sizeof(float));
    float *inner = calloc(count, sizeof(float));
    float *outer = calloc(count, sizeof(float));
    uint8_t *pixels = calloc(count, 4);
    BOOL ok = mask && inner && outer && pixels;
    if (ok) {
        // Box-resample the icon's alpha onto the grid, centered in the padding.
        for (int gy = 0; gy < kGlowGrid; ++gy) {
            size_t y0 = gy * side / kGlowGrid, y1 = MAX(y0 + 1, (gy + 1) * side / kGlowGrid);
            for (int gx = 0; gx < kGlowGrid; ++gx) {
                size_t x0 = gx * side / kGlowGrid, x1 = MAX(x0 + 1, (gx + 1) * side / kGlowGrid);
                float sum = 0;
                for (size_t y = y0; y < y1; ++y) {
                    for (size_t x = x0; x < x1; ++x) sum += alphaMask[y * side + x];
                }
                mask[(gy + pad) * output + gx + pad] = sum / (255.0f * (y1 - y0) * (x1 - x0));
            }
        }
        ok = TGGaussianBlur(mask, inner, output, TGGlowInnerSigma(size)) &&
             TGGaussianBlur(mask, outer, output, TGGlowOuterSigma(size));
    }
    if (!ok) {
        free(mask); free(inner); free(outer); free(pixels);
        return NULL;
    }
    CGFloat red = 0, green = 0, blue = 0;
    TGGlowRGB(average, &red, &green, &blue);
    float k = 1.6f * (float)brightness;
    for (size_t i = 0; i < count; ++i) {
        float v = 0.5f * inner[i] + 1.2f * outer[i];
        float a = 1.0f - expf(-k * v);
        uint8_t alpha = (uint8_t)lrintf(fminf(255.0f, a * 255.0f));
        pixels[i * 4] = (uint8_t)lrint(red * alpha);
        pixels[i * 4 + 1] = (uint8_t)lrint(green * alpha);
        pixels[i * 4 + 2] = (uint8_t)lrint(blue * alpha);
        pixels[i * 4 + 3] = alpha;
    }
    free(mask); free(inner); free(outer);
    return TGImageFromPixels(pixels, output, output);
}

UIImage *TGExtraReactionGlowImage(UIImage *icon, double size, double brightness,
                                  double *padFraction) {
    CGImageRef source = icon.CGImage;
    if (!source) return nil;
    size_t side = (size_t)ceil(fmax(icon.size.width, icon.size.height) * icon.scale);
    if (side < kGlowMinSide) side = kGlowMinSide;
    if (side > kGlowMaxSide) side = kGlowMaxSide;
    uint8_t *pixels = calloc(side * side, 4);
    uint8_t *alphaMask = calloc(side * side, 1);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = pixels ? CGBitmapContextCreate(pixels, side, side, 8, side * 4,
        space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big) : NULL;
    CGColorSpaceRelease(space);
    if (!ctx || !alphaMask) {
        if (ctx) CGContextRelease(ctx);
        free(pixels); free(alphaMask);
        return nil;
    }
    CGContextDrawImage(ctx, CGRectMake(0, 0, side, side), source);
    CGContextRelease(ctx);
    UIColor *color = TGAverageColorFromPixels(pixels, alphaMask, side, NULL);
    free(pixels);
    CGImageRef halo = color ? TGCreateIconHalo(alphaMask, side, color, size, brightness) : NULL;
    free(alphaMask);
    if (!halo) return nil;
    if (padFraction) *padFraction = TGGlowPadFraction(size);
    UIImage *image = [UIImage imageWithCGImage:halo];
    CGImageRelease(halo);
    return image;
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
    double glowSize = TGExtraReactionGlowSize();
    double glowBrightness = TGExtraReactionGlowBrightness();
    maskHash = (maskHash ^ (uint64_t)llround(glowSize * 1000.0)) * UINT64_C(1099511628211);
    maskHash = (maskHash ^ (uint64_t)llround(glowBrightness * 1000.0)) * UINT64_C(1099511628211);
    double padFraction = TGGlowPadFraction(glowSize);
    CGRect glowFrame = CGRectInset(iconFrame,
        -iconFrame.size.width * padFraction, -iconFrame.size.height * padFraction);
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
    CGImageRef halo = TGCreateIconHalo(alphaMask, side, color, glowSize, glowBrightness);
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
    if (!FGCoreShouldRun()) return;
    dispatch_async(dispatch_get_main_queue(), ^{ TGInstallReactionGlow(); });
}
