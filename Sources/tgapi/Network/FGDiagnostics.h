#pragma once
#import <Foundation/Foundation.h>

// Code signature checks for "Diagnose update loading" in the Network menu.

// Per slice: whether the kernel accepts the signature and what library
// validation says. includeBlobs adds each slice's signature, base64.
FOUNDATION_EXPORT NSDictionary *FGSignatureReport(NSString *path, BOOL includeBlobs);
// Path of the fuckgram.dylib running this code.
FOUNDATION_EXPORT NSString *FGInjectedImagePath(void);
FOUNDATION_EXPORT NSDictionary *FGProcessInfo(void);
