// Hand-off to a core downloaded from the server.
//
// fuckgram.dylib is injected into the IPA with any signer, as one linked
// dylib. When it loads, the first load-time entry point calls
// FGCoreShouldRun(), which looks for
//     $HOME/Library/Application Support/Fuckgram/core/<build>/FuckgramCore.dylib
// named by core/current. When that build is newer than this one and has not
// failed before, it is dlopened with FUCKGRAM_HANDOFF set, and this copy
// keeps all of its own hooks off. The downloaded copy sees FUCKGRAM_HANDOFF
// in its own FGCoreShouldRun() and runs normally. Both copies are the same
// tweak, so updating needs neither re-signing nor re-injecting the IPA.
//
// A downloaded core that does not report a healthy start on two launches in
// a row, or that iOS refuses to map (wrong team signature), is marked bad and
// the injected copy runs instead. Extensions (notification service etc.)
// never hand off: they run the injected copy within their memory limit.
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "FGCoreGate.h"

#ifndef FG_CORE_BUILD
#define FG_CORE_BUILD 0
#endif
// Contract between an injected copy and the cores it hands off to: the
// environment variables and the core/ folder layout used here.
#define FG_LOADER_ABI 1
#define FG_STR2(x) #x
#define FG_STR(x) FG_STR2(x)

static char gCoreDir[PATH_MAX];
static pthread_once_t gOnce = PTHREAD_ONCE_INIT;
static int gShouldRun = 1;

static int FGReadText(const char *file, char *buffer, size_t size) {
    FILE *f = fopen(file, "r");
    if (!f) return 0;
    size_t n = fread(buffer, 1, size - 1, f);
    fclose(f);
    buffer[n] = 0;
    while (n && (buffer[n - 1] == '\n' || buffer[n - 1] == ' ')) buffer[--n] = 0;
    return n > 0;
}

static void FGWriteText(const char *file, const char *text) {
    char tmp[PATH_MAX];
    snprintf(tmp, sizeof tmp, "%s.tmp", file);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    fputs(text, f);
    fclose(f);
    rename(tmp, file);
}

static void FGSetError(const char *format, const char *a, const char *b) {
    char message[1024], file[PATH_MAX];
    snprintf(message, sizeof message, format, a ? a : "", b ? b : "");
    setenv("FUCKGRAM_LOADER_ERROR", message, 1);
    snprintf(file, sizeof file, "%s/last_error", gCoreDir);
    FGWriteText(file, message);
}

static void FGMarkBad(const char *build, const char *reason) {
    char file[PATH_MAX];
    snprintf(file, sizeof file, "%s/%s/bad", gCoreDir, build);
    FGWriteText(file, reason);
    FGSetError("Downloaded core %s disabled: %s", build, reason);
}

static int FGIsExtension(void) {
    char path[PATH_MAX];
    uint32_t size = sizeof path;
    return _NSGetExecutablePath(path, &size) == 0 && strstr(path, ".appex/") != NULL;
}

// Returns 1 when a downloaded core was loaded and runs instead of this copy.
static int FGHandOff(void) {
    char currentFile[PATH_MAX], build[64];
    snprintf(currentFile, sizeof currentFile, "%s/current", gCoreDir);
    if (!FGReadText(currentFile, build, sizeof build)) return 0;
    char *end = NULL;
    long long number = strtoll(build, &end, 10);
    if (!end || *end || number <= (long long)FG_CORE_BUILD) return 0;

    char dylib[PATH_MAX], badFile[PATH_MAX], bootFile[PATH_MAX], boot[64];
    snprintf(dylib, sizeof dylib, "%s/%s/FuckgramCore.dylib", gCoreDir, build);
    snprintf(badFile, sizeof badFile, "%s/%s/bad", gCoreDir, build);
    snprintf(bootFile, sizeof bootFile, "%s/booting", gCoreDir);
    struct stat st;
    if (stat(badFile, &st) == 0) return 0;
    if (stat(dylib, &st) != 0) {
        FGMarkBad(build, "file is missing");
        return 0;
    }

    // booting holds "<build> <attempts>"; the core deletes it once healthy.
    int attempts = 0;
    if (FGReadText(bootFile, boot, sizeof boot)) {
        char bootBuild[64] = {0};
        if (sscanf(boot, "%63s %d", bootBuild, &attempts) == 2 && strcmp(bootBuild, build) == 0 &&
            attempts >= 2) {
            unlink(bootFile);
            FGMarkBad(build, "it crashed on the last two launches");
            return 0;
        }
        if (strcmp(bootBuild, build) != 0) attempts = 0;
    }
    char text[96];
    snprintf(text, sizeof text, "%s %d", build, attempts + 1);
    FGWriteText(bootFile, text);

    setenv("FUCKGRAM_HANDOFF", "1", 1);
    setenv("FUCKGRAM_CORE_SOURCE", "downloaded", 1);
    void *handle = dlopen(dylib, RTLD_NOW | RTLD_GLOBAL);
    unsetenv("FUCKGRAM_HANDOFF");
    if (handle) return 1;

    const char *error = dlerror();
    setenv("FUCKGRAM_CORE_SOURCE", "bundled", 1);
    unlink(bootFile);
    FGMarkBad(build, error ? error : "dlopen failed");
    return 0;
}

static void FGDecide(void) {
    // This copy was dlopened by an older injected copy: it is the one to run.
    const char *handoff = getenv("FUCKGRAM_HANDOFF");
    if (handoff && strcmp(handoff, "1") == 0) return;

    setenv("FUCKGRAM_LOADER_ABI", FG_STR(FG_LOADER_ABI), 1);
    setenv("FUCKGRAM_BUNDLED_BUILD", FG_STR(FG_CORE_BUILD), 1);
    setenv("FUCKGRAM_CORE_SOURCE", "bundled", 1);
    unsetenv("FUCKGRAM_LOADER_ERROR");
    const char *home = getenv("HOME");
    if (!home || FGIsExtension()) return;
    snprintf(gCoreDir, sizeof gCoreDir, "%s/Library/Application Support/Fuckgram/core", home);
    if (FGHandOff()) gShouldRun = 0;
}

int FGCoreShouldRun(void) {
    pthread_once(&gOnce, FGDecide);
    return gShouldRun;
}
