#include "melt_engine.h"
// The engine itself is the Rust library. This gives the package something to compile, again
// whenever the library changes (Package.swift passes its stamp).
#define TEXT_(x) #x
#define TEXT(x) TEXT_(x)
const char *melt_engine_stamp(void);
const char *melt_engine_stamp(void) { return TEXT(MELT_ENGINE_STAMP); }
