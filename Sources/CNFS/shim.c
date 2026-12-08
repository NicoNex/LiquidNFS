// struct exportnode lives in a libnfs header Swift can't import, so the list is walked here.
#include "cnfs.h"
#include <nfsc/libnfs-raw.h>
#include <libnfs-raw-mount.h>

int cnfs_exports(const char *host, int port, int timeout_ms, void (*visit)(void *, const char *), void *info) {
    struct exportnode *list = port > 0 ? mount_getexports_mountport(host, port) : mount_getexports_timeout(host, timeout_ms);
    if (!list) return -1;
    for (struct exportnode *e = list; e; e = e->ex_next) visit(info, e->ex_dir);
    mount_free_export_list(list);
    return 0;
}
