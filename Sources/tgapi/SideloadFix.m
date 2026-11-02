/**
 * All credit goes to the original authors of these tweaks:
 *      https://github.com/w3ltyyy/lead (SideloadFix.m, the app group fix ported here)
 *      https://github.com/yandevelop/Bea
 *      https://github.com/opa334/IGSideloadFix
 *      https://github.com/level3tjg/RedditSideloadFix
 */

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import "Core/FGCoreGate.h"

// Fixes Telegram 13.x crashing on launch when the IPA is signed with your own
// certificate.
//
// A re-signed Telegram usually lacks its App Group (group.<bundle id>) and iCloud
// entitlements: -containerURLForSecurityApplicationGroupIdentifier: returns nil and
// CKContainer setup throws, and Telegram crashes on launch. The old fixers pointed
// every group at a folder in the calling process' Documents, even when the real
// group worked. App and notification extension then each got a private folder, the
// extension never saw the account, and pushes showed "You have a new message".
//
// Here the real container wins: the requested group if the signature has it, else
// any group the signature does have (shared by the app and its extensions when the
// signer sets one), and only then the private folder. CloudKit is stubbed only when
// there is no iCloud entitlement. Inject it into the app and into its notification
// service extension (tools/inject_ipa.py does both).

typedef struct __SecTask *SFSecTaskRef;

static id SFEntitlement(NSString *key) {
  static SFSecTaskRef (*createFromSelf)(CFAllocatorRef);
  static CFTypeRef (*copyValue)(SFSecTaskRef, CFStringRef, CFErrorRef *);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
    if (!security) return;
    createFromSelf = (SFSecTaskRef (*)(CFAllocatorRef))dlsym(security, "SecTaskCreateFromSelf");
    copyValue = (CFTypeRef (*)(SFSecTaskRef, CFStringRef, CFErrorRef *))dlsym(security, "SecTaskCopyValueForEntitlement");
  });
  if (!createFromSelf || !copyValue) return nil;
  SFSecTaskRef task = createFromSelf(kCFAllocatorDefault);
  if (!task) return nil;
  CFTypeRef value = copyValue(task, (__bridge CFStringRef)key, NULL);
  CFRelease(task);
  return CFBridgingRelease(value);
}

static NSArray<NSString *> *SFEntitledAppGroups(void) {
  static NSArray<NSString *> *groups;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    id value = SFEntitlement(@"com.apple.security.application-groups");
    NSMutableArray *result = [NSMutableArray array];
    if ([value isKindOfClass:[NSArray class]]) {
      for (id group in value) {
        if ([group isKindOfClass:[NSString class]] && [group length]) [result addObject:group];
      }
    }
    groups = result;
  });
  return groups;
}

static BOOL SFHasICloudEntitlement(void) {
  id containers = SFEntitlement(@"com.apple.developer.icloud-container-identifiers");
  return [containers isKindOfClass:[NSArray class]] && [containers count] > 0;
}

static BOOL SFIsAppExtension(void) {
  return [[NSBundle mainBundle].bundlePath hasSuffix:@".appex"];
}

// Swaps `selector` on `cls`. When the method is inherited, it's added to `cls`
// instead so the superclass keeps its own implementation.
static BOOL SFSwizzle(Class cls, SEL selector, IMP replacement, IMP *original) {
  if (!cls) return NO;
  Method method = class_getInstanceMethod(cls, selector);
  if (!method) return NO;
  IMP previous = method_getImplementation(method);
  if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method))) {
    previous = method_setImplementation(method, replacement);
  }
  if (original) *original = previous;
  return YES;
}

#pragma mark - App Group

static NSURL *(*sOrigContainerURL)(id, SEL, NSString *);
static NSMutableDictionary<NSString *, NSURL *> *sResolvedGroups;
static os_unfair_lock sResolvedLock = OS_UNFAIR_LOCK_INIT;

static NSURL *SFDocumentsURL(void) {
  return [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
}

static NSURL *SFPrivateGroupFolder(void) {
  NSURL *folder = [SFDocumentsURL() URLByAppendingPathComponent:@"AppGroup" isDirectory:YES];
  [[NSFileManager defaultManager] createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
  return folder;
}

// An install that ran with an old fixer keeps its account in its Documents:
// <Documents>/AppGroup (sideloadFixer, and this tweak's own fallback) or
// <Documents>/FakeGroupContainers/<group> (SideloadFix 1.x). Once a real, shared
// container is available, move it there (once, before Telegram opens anything)
// so the user stays logged in and the extension can read it.
static void SFMigratePrivateFolderIfNeeded(NSURL *container, NSString *group) {
  if (SFIsAppExtension()) return;
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *targetData = [container.path stringByAppendingPathComponent:@"telegram-data"];
  if ([fm fileExistsAtPath:targetData]) return;
  NSURL *documents = SFDocumentsURL();
  NSArray<NSURL *> *legacyFolders = @[
    [documents URLByAppendingPathComponent:@"AppGroup" isDirectory:YES],
    [[documents URLByAppendingPathComponent:@"FakeGroupContainers" isDirectory:YES] URLByAppendingPathComponent:group isDirectory:YES],
  ];
  for (NSURL *legacy in legacyFolders) {
    if (![fm fileExistsAtPath:[legacy.path stringByAppendingPathComponent:@"telegram-data"]]) continue;
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:legacy.path error:nil] ?: @[];
    for (NSString *item in items) {
      NSString *from = [legacy.path stringByAppendingPathComponent:item];
      NSString *to = [container.path stringByAppendingPathComponent:item];
      if ([fm fileExistsAtPath:to]) continue;
      NSError *error = nil;
      if (![fm moveItemAtPath:from toPath:to error:&error]) {
        NSLog(@"[SideloadFix] moving %@ failed: %@", item, error);
      }
    }
    NSLog(@"[SideloadFix] moved the old fixer's data from %@ into %@", legacy.path, container.path);
    return;
  }
}

static NSURL *SFResolveContainer(id self, SEL _cmd, NSString *group) {
  NSURL *url = sOrigContainerURL(self, _cmd, group);
  if (url) {
    SFMigratePrivateFolderIfNeeded(url, group);
    return url;
  }
  // The app and each extension resolve this on their own, and their entitlements
  // may list the groups in different orders. Pick the same one everywhere: the
  // group that already holds Telegram's data, else the first by name.
  NSMutableArray<NSString *> *candidates = [NSMutableArray array];
  NSMutableDictionary<NSString *, NSURL *> *urls = [NSMutableDictionary dictionary];
  for (NSString *entitled in [SFEntitledAppGroups() sortedArrayUsingSelector:@selector(compare:)]) {
    if ([entitled isEqualToString:group]) continue;
    NSURL *candidate = sOrigContainerURL(self, _cmd, entitled);
    if (!candidate) continue;
    [candidates addObject:entitled];
    urls[entitled] = candidate;
  }
  NSString *chosen = candidates.firstObject;
  for (NSString *entitled in candidates) {
    if ([[NSFileManager defaultManager] fileExistsAtPath:[urls[entitled].path stringByAppendingPathComponent:@"telegram-data"]]) {
      chosen = entitled;
      break;
    }
  }
  if (chosen) {
    url = urls[chosen];
    NSLog(@"[SideloadFix] %@ -> entitled group %@", group, chosen);
    SFMigratePrivateFolderIfNeeded(url, group);
    return url;
  }
  NSLog(@"[SideloadFix] %@ -> private folder (no app group in the signature)", group);
  return SFPrivateGroupFolder();
}

static NSURL *SFContainerURL(id self, SEL _cmd, NSString *group) {
  if (![group isKindOfClass:[NSString class]] || group.length == 0) {
    return sOrigContainerURL(self, _cmd, group);
  }
  os_unfair_lock_lock(&sResolvedLock);
  NSURL *cached = sResolvedGroups[group];
  os_unfair_lock_unlock(&sResolvedLock);
  if (cached) return cached;

  NSURL *url = SFResolveContainer(self, _cmd, group);
  if (url) {
    os_unfair_lock_lock(&sResolvedLock);
    sResolvedGroups[group] = url;
    os_unfair_lock_unlock(&sResolvedLock);
  }
  return url;
}

#pragma mark - CloudKit

// CKContainer's private setup throws without the iCloud entitlement; nil makes
// Telegram skip iCloud features instead of crashing.
static id SFCKSetup(__unsafe_unretained id self, SEL _cmd, __unsafe_unretained id containerID, __unsafe_unretained id options) {
  return nil;
}

static id SFCKInit(__unsafe_unretained id self, SEL _cmd, __unsafe_unretained id identifier) {
  return nil;
}

static BOOL sCloudKitHooked = NO;

static void SFHookCloudKitIfLoaded(void) {
  if (sCloudKitHooked) return;
  Class container = objc_getClass("CKContainer");
  if (!container) return;
  sCloudKitHooked = YES;
  if (SFHasICloudEntitlement()) return;
  SFSwizzle(container, NSSelectorFromString(@"_setupWithContainerID:options:"), (IMP)SFCKSetup, NULL);
  SFSwizzle(container, NSSelectorFromString(@"_initWithContainerIdentifier:"), (IMP)SFCKInit, NULL);
}

#pragma mark -

static BOOL SFImageLoaded(const char *needle) {
  uint32_t count = _dyld_image_count();
  for (uint32_t i = 0; i < count; i++) {
    const char *name = _dyld_get_image_name(i);
    if (name && strcasestr(name, needle)) return YES;
  }
  return NO;
}

__attribute__((constructor))
static void SFInit(void) {
  if (!FGCoreShouldRun()) return;
  @autoreleasepool {
    // Lead 2.0+ carries this same fix; let it handle things if it's injected too.
    if (dlsym(RTLD_DEFAULT, "LeadSideloadFixSummary")) {
      NSLog(@"[SideloadFix] Lead's built-in fix is loaded, leaving it in charge");
      return;
    }
    // Built into fuckgram.dylib; a standalone SideloadFix.dylib in the same IPA
    // already does the same job.
    if (SFImageLoaded("SideloadFix.dylib")) {
      NSLog(@"[SideloadFix] standalone SideloadFix.dylib is loaded, leaving it in charge");
      return;
    }
    if (SFImageLoaded("sideloadfixer")) {
      NSLog(@"[SideloadFix] the old sideload fixer is loaded, leaving it in charge (remove it from the IPA)");
      return;
    }
    sResolvedGroups = [NSMutableDictionary dictionary];
    SFSwizzle([NSFileManager class], @selector(containerURLForSecurityApplicationGroupIdentifier:),
              (IMP)SFContainerURL, (IMP *)&sOrigContainerURL);
    // Telegram links CloudKit, so it's normally loaded before this dylib; if not,
    // look again once the app is running (before anything gets to iCloud).
    SFHookCloudKitIfLoaded();
    for (NSNumber *delay in @[ @0, @0.5, @2 ]) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SFHookCloudKitIfLoaded();
      });
    }
    NSLog(@"[SideloadFix] initialized in %@ (groups=[%@] icloud=%d)", [NSBundle mainBundle].bundlePath.lastPathComponent,
          [SFEntitledAppGroups() componentsJoinedByString:@","], SFHasICloudEntitlement());
  }
}
