#import "Headers.h"
#import "Core/FGCoreGate.h"

bool shouldFixFilePicker() {
	return [[NSUserDefaults standardUserDefaults] boolForKey:FILE_PICKER_FIX_KEY];
}

static NSURL *TGExtraMaterializePickedURL(NSURL *url, NSString *directory) {
    if (![url isKindOfClass:[NSURL class]]) return nil;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSFileManager *manager = [NSFileManager defaultManager];
    NSError *directoryError = nil;
    if (![manager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&directoryError] &&
        ![manager fileExistsAtPath:directory]) {
        if (scoped) [url stopAccessingSecurityScopedResource];
        customLog2(@"File picker cache directory failed: %@", directoryError);
        return nil;
    }
    NSString *name = url.lastPathComponent.length ? url.lastPathComponent : [[NSUUID UUID].UUIDString stringByAppendingPathExtension:@"dat"];
    NSString *destinationPath = [directory stringByAppendingPathComponent:name];
    // A provider may return the same filename more than once.
    if ([manager fileExistsAtPath:destinationPath]) {
        NSString *stem = [name stringByDeletingPathExtension];
        NSString *ext = [name pathExtension];
        NSString *suffix = [[NSUUID UUID] UUIDString];
        name = ext.length ? [NSString stringWithFormat:@"%@-%@.%@", stem, suffix, ext] : [NSString stringWithFormat:@"%@-%@", stem, suffix];
        destinationPath = [directory stringByAppendingPathComponent:name];
    }
    NSURL *destinationURL = [NSURL fileURLWithPath:destinationPath];
    NSError *copyError = nil;
    BOOL copied = [manager copyItemAtURL:url toURL:destinationURL error:&copyError];
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (!copied) {
        customLog2(@"File picker materialize failed source=%@ error=%@", url, copyError);
        return nil;
    }
    return destinationURL;
}

%hook LegacyMediaPickerDocumentViewController 

- (id)initForOpeningContentTypes:(id)types  asCopy:(BOOL)copy {
	if (!shouldFixFilePicker()) {
		return %orig;
	}
	
	return %orig(types, YES);
}

- (id)initWithDocumentTypes:(id)types  inMode:(NSUInteger)mode {
	if (!shouldFixFilePicker()) {
		return %orig;
	}
	
	return %orig(types, 0); // Copy Mode
}

%end

%hook LegacyMediaPickerUIICloudFileController

- (void)documentPicker:(id)picker didPickDocumentAtURL:(NSURL *)docUrl {
    if (!shouldFixFilePicker()) {
        %orig;
        return;
    }
    if (!docUrl) {
        %orig;
        return;
    }
    NSString *directory = [[NSTemporaryDirectory() stringByAppendingPathComponent:FILE_PICKER_PATH]
        stringByAppendingPathComponent:[NSString stringWithFormat:@"choco-%@", NSUUID.UUID.UUIDString]];
    NSURL *materialized = TGExtraMaterializePickedURL(docUrl, directory);
    docUrl = materialized ?: docUrl;
    %orig;
}

- (void)documentPicker:(id)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (!shouldFixFilePicker()) {
        %orig;
        return;
    }
    if (!urls.count) {
        %orig;
        return;
    }
    NSString *directory = [[NSTemporaryDirectory() stringByAppendingPathComponent:FILE_PICKER_PATH]
        stringByAppendingPathComponent:[NSString stringWithFormat:@"choco-%@", NSUUID.UUID.UUIDString]];
    NSMutableArray<NSURL *> *materialized = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *url in urls) {
        NSURL *copy = TGExtraMaterializePickedURL(url, directory);
        [materialized addObject:copy ?: url];
    }
    urls = materialized;
    %orig;
}

%end


%hook NSURL

- (BOOL)startAccessingSecurityScopedResource {
	if (!shouldFixFilePicker()) {
		return %orig;
	}
		
    if ([self.path containsString:FILE_PICKER_PATH]) {
        NSFileManager *fm = [NSFileManager defaultManager];
        if ([fm fileExistsAtPath:self.path]) {
            return YES;
        } else {
            return NO;
        }
    }
    return %orig;
}

%end

__attribute__((constructor))
static void initFileHooks() {
	if (!FGCoreShouldRun()) return;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),	^{
		
		int numClasses = objc_getClassList(NULL, 0);
		Class *classes = (__unsafe_unretained Class *)malloc(sizeof(Class) * numClasses);
		numClasses = objc_getClassList(classes, numClasses);
		
		Class DocumentPickerViewController = Nil;
		Class LegacyICloudFileController = Nil;
		
		for (int i = 0; i < numClasses; i++) {
			Class cls = classes[i];
			NSString *className = NSStringFromClass(cls);
			
			if ([className containsString:@"LegacyMediaPickerUI"]) {
				if ([className containsString:@"DocumentPickerViewController"]) {
					DocumentPickerViewController = cls;
				} else if ([className containsString:@"LegacyICloudFileController"]) {
					LegacyICloudFileController = cls;
				}
			}
		}
		
		free(classes);
		
		if (DocumentPickerViewController && LegacyICloudFileController) {
			%init(
				LegacyMediaPickerDocumentViewController = DocumentPickerViewController,
				LegacyMediaPickerUIICloudFileController = LegacyICloudFileController
			);
		} else {
			customLog2(@"Failed to find required classes.");
		}
	});
}