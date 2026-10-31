#pragma once

#if __has_include(<roothide.h>)
#import <roothide.h>
#else
#import <rootless.h>
#define jbroot(path) ROOT_PATH_NS_VAR(path)
#endif
