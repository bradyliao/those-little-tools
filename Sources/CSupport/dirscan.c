// Fast directory listing with getattrlistbulk(2): one system call returns the
// name, type and allocated size of many entries at once (what DaisyDisk-style
// scanners use instead of per-file stat calls).
#include "CSupport.h"
#include <sys/attr.h>
#include <sys/vnode.h>
#include <sys/mount.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>

int lt_read_dir(const char *path, void *ctx, lt_dirent_cb cb, void *buf, size_t bufsize) {
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return errno;

    struct attrlist al;
    memset(&al, 0, sizeof(al));
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_ERROR | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID;
    al.dirattr = ATTR_DIR_MOUNTSTATUS;
    al.fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE;

    int result = 0;
    for (;;) {
        int n = getattrlistbulk(fd, &al, buf, bufsize, 0);
        if (n < 0) { result = errno; break; }
        if (n == 0) break;
        char *entry = (char *)buf;
        for (int i = 0; i < n; i++) {
            char *p = entry;
            uint32_t len;
            memcpy(&len, p, 4); p += 4;
            attribute_set_t ret;
            memcpy(&ret, p, sizeof(ret)); p += sizeof(ret);

            // ATTR_CMN_ERROR comes right after the returned-attributes set.
            uint32_t err = 0;
            if (ret.commonattr & ATTR_CMN_ERROR) { memcpy(&err, p, 4); p += 4; }
            const char *name = NULL;
            if (ret.commonattr & ATTR_CMN_NAME) {
                attrreference_t ref;
                memcpy(&ref, p, sizeof(ref));
                name = p + ref.attr_dataoffset;
                p += sizeof(ref);
            }
            uint32_t type = VNON;
            if (ret.commonattr & ATTR_CMN_OBJTYPE) { fsobj_type_t t; memcpy(&t, p, sizeof(t)); type = (uint32_t)t; p += sizeof(t); }
            uint64_t fileid = 0;
            if (ret.commonattr & ATTR_CMN_FILEID) { memcpy(&fileid, p, 8); p += 8; }
            uint32_t mount = 0;
            if (ret.dirattr & ATTR_DIR_MOUNTSTATUS) { memcpy(&mount, p, 4); p += 4; }
            uint32_t nlink = 1;
            if (ret.fileattr & ATTR_FILE_LINKCOUNT) { memcpy(&nlink, p, 4); p += 4; }
            int64_t alloc = 0;
            if (ret.fileattr & ATTR_FILE_ALLOCSIZE) { off_t a; memcpy(&a, p, sizeof(a)); alloc = (int64_t)a; p += sizeof(a); }

            if (err == 0 && name != NULL) {
                int kind = type == VDIR ? LT_KIND_DIR : (type == VLNK ? LT_KIND_LINK : LT_KIND_FILE);
                cb(ctx, name, kind, (mount & DIR_MNTSTATUS_MNTPOINT) ? 1 : 0, alloc, fileid, nlink);
            }
            entry += len;
        }
    }
    close(fd);
    return result;
}
