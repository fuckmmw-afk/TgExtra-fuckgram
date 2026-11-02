// fuckgram.dylib: the only binary injected into the IPA. It carries no
// features; it picks a FuckgramCore.dylib and dlopens it, so the core can be
// replaced from the server without re-signing or re-injecting the IPA.
//
// Candidates, first that loads wins:
//   1. $HOME/Library/Application Support/Fuckgram/core/<build>/FuckgramCore.dylib
//      named by core/current, when <build> is newer than the bundled core and
//      has not failed before;
//   2. FuckgramCore.dylib next to this loader (IPA Frameworks folder);
//   3. the jailbreak install location.
//
// A downloaded core that crashes before reporting a healthy start twice in a
// row, or that iOS refuses to map (wrong team signature), is marked bad and
// the bundled core is used. Plain C: no ObjC classes that could clash with
// the core's.
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef FG_BUNDLED_BUILD
#define FG_BUNDLED_BUILD 0
#endif
#define FG_LOADER_ABI 1
#define FG_STR2(x) #x
#define FG_STR(x) FG_STR2(x)

static char gCoreDir[PATH_MAX];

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

static void FGCorePath(char *out, size_t size, const char *name) {
    snprintf(out, size, "%s/%s", gCoreDir, name);
}

static void FGSetError(const char *format, const char *a, const char *b) {
    char message[1024], file[PATH_MAX];
    snprintf(message, sizeof message, format, a ? a : "", b ? b : "");
    setenv("FUCKGRAM_LOADER_ERROR", message, 1);
    FGCorePath(file, sizeof file, "last_error");
    FGWriteText(file, message);
}

static void FGMarkBad(const char *build, const char *reason) {
    char file[PATH_MAX];
    snprintf(file, sizeof file, "%s/%s/bad", gCoreDir, build);
    FGWriteText(file, reason);
    FGSetError("Downloaded core %s disabled: %s", build, reason);
}

static void *FGOpen(const char *file, const char *source, const char *build) {
    void *handle = dlopen(file, RTLD_NOW | RTLD_GLOBAL);
    if (handle) {
        setenv("FUCKGRAM_CORE_SOURCE", source, 1);
        setenv("FUCKGRAM_CORE_PATH", file, 1);
        setenv("FUCKGRAM_CORE_BUILD", build, 1);
    }
    return handle;
}

// Returns 1 when the downloaded core was loaded.
static int FGTryDownloaded(void) {
    char currentFile[PATH_MAX], build[64];
    FGCorePath(currentFile, sizeof currentFile, "current");
    if (!FGReadText(currentFile, build, sizeof build)) return 0;
    char *end = NULL;
    long long number = strtoll(build, &end, 10);
    if (!end || *end || number <= (long long)FG_BUNDLED_BUILD) return 0;

    char dylib[PATH_MAX], badFile[PATH_MAX], bootFile[PATH_MAX], boot[64];
    snprintf(dylib, sizeof dylib, "%s/%s/FuckgramCore.dylib", gCoreDir, build);
    snprintf(badFile, sizeof badFile, "%s/%s/bad", gCoreDir, build);
    FGCorePath(bootFile, sizeof bootFile, "booting");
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

    if (FGOpen(dylib, "downloaded", build)) return 1;
    const char *error = dlerror();
    unlink(bootFile);
    FGMarkBad(build, error ? error : "dlopen failed");
    return 0;
}

static void FGOpenBundled(void) {
    Dl_info info;
    char candidates[3][PATH_MAX];
    int count = 0;
    if (dladdr((const void *)&FGOpenBundled, &info) && info.dli_fname) {
        char self[PATH_MAX];
        strlcpy(self, info.dli_fname, sizeof self);
        char *slash = strrchr(self, '/');
        if (slash) {
            *slash = 0;
            snprintf(candidates[count++], PATH_MAX, "%s/FuckgramCore.dylib", self);
        }
    }
    strlcpy(candidates[count++], "/var/jb/Library/Fuckgram/FuckgramCore.dylib", PATH_MAX);
    strlcpy(candidates[count++], "/Library/Fuckgram/FuckgramCore.dylib", PATH_MAX);
    const char *firstError = NULL;
    for (int i = 0; i < count; ++i) {
        struct stat st;
        if (stat(candidates[i], &st) != 0) continue;
        if (FGOpen(candidates[i], "bundled", FG_STR(FG_BUNDLED_BUILD))) return;
        if (!firstError) firstError = dlerror();
    }
    FGSetError("No usable FuckgramCore.dylib%s%s", firstError ? ": " : "", firstError);
}

__attribute__((constructor)) static void FGLoaderStart(void) {
    const char *home = getenv("HOME");
    if (!home) return;
    snprintf(gCoreDir, sizeof gCoreDir, "%s/Library/Application Support/Fuckgram/core", home);
    setenv("FUCKGRAM_LOADER_ABI", FG_STR(FG_LOADER_ABI), 1);
    setenv("FUCKGRAM_BUNDLED_BUILD", FG_STR(FG_BUNDLED_BUILD), 1);
    unsetenv("FUCKGRAM_LOADER_ERROR");
    if (!FGTryDownloaded()) FGOpenBundled();
}
