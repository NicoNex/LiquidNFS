#pragma once
#include "../libnfs/include/nfsc/libnfs.h"

/// Calls `visit` once per path the server's MOUNT service exports. Returns -1 when it can't be reached.
int cnfs_exports(const char *host, int port, int timeout_ms, void (*visit)(void *, const char *), void *info);
