#pragma once

#ifdef __cplusplus
extern "C" {
#endif

// Every load-time entry point of the tweak starts with
//     if (!FGCoreShouldRun()) return;
// The first call decides whether this copy of the tweak runs, or whether a
// newer core downloaded from the server takes over (see FGCoreGate.c).
int FGCoreShouldRun(void);

#ifdef __cplusplus
}
#endif
