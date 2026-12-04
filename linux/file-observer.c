// SPDX-License-Identifier: Apache-2.0
// Generic bounded file observations. No shell, test answers or grading rules.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/openat2.h>
#include <json-c/json.h>
#include <ctype.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>
#include "runtime-inventory.h"

#define MAX_BYTES 1048576UL

static struct json_object *bundle;

static void fail(const char *operation) {
    fprintf(stderr, "file-observer: %s: %s\n", operation, strerror(errno));
    exit(1);
}

static void invalid_bundle(void) {
    errno = EINVAL;
    fail("owned container bundle required");
}

static int hex_string(const char *s, size_t length) {
    if (strlen(s) != length) return 0;
    for (size_t i = 0; i < length; i++)
        if (!((s[i] >= '0' && s[i] <= '9') || (s[i] >= 'a' && s[i] <= 'f'))) return 0;
    return 1;
}

static void equal_field(struct json_object *o, const char *key, const char *expected) {
    struct json_object *v;
    if (!json_object_object_get_ex(o, key, &v) || !json_object_is_type(v, json_type_string) ||
        (size_t)json_object_get_string_len(v) != strlen(expected) ||
        strcmp(json_object_get_string(v), expected)) invalid_bundle();
}

static void identity(const char *ns, const char *pod, const char *uid) {
    if (strlen(ns) != 22 || strncmp(ns, "vlab-host-", 10) || !hex_string(ns + 10, 12) ||
        strlen(pod) != 20 || strncmp(pod, "machine-", 8) || strcmp(ns + 10, pod + 8) ||
        strlen(uid) != 36) invalid_bundle();
    for (size_t i = 0; i < 36; i++) {
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (uid[i] != '-') invalid_bundle();
        } else if (!((uid[i] >= '0' && uid[i] <= '9') || (uid[i] >= 'a' && uid[i] <= 'f')))
            invalid_bundle();
    }
}

static void mounted_process(long expected_pid) {
    // A matching CRI response does not establish which /proc/PID directory
    // was mounted. Check that mount itself before traversing its root link.
    int path = open("/machine/stat", O_PATH | O_NOFOLLOW | O_CLOEXEC);
    struct stat metadata;
    if (path < 0 || fstat(path, &metadata) < 0 || !S_ISREG(metadata.st_mode))
        invalid_bundle();
    char descriptor[64];
    int count = snprintf(descriptor, sizeof(descriptor), "/proc/self/fd/%d", path);
    if (count < 0 || (size_t)count >= sizeof(descriptor)) invalid_bundle();
    int file = open(descriptor, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (file < 0) invalid_bundle();
    char text[32];
    ssize_t used;
    do { used = read(file, text, sizeof(text) - 1); } while (used < 0 && errno == EINTR);
    close(file);
    close(path);
    if (used <= 0) invalid_bundle();
    text[used] = '\0';
    // Parse only the first numeric field: comm can contain spaces and ')'.
    char *separator = strchr(text, ' ');
    if (!separator || separator == text || text[0] == '0') invalid_bundle();
    for (char *p = text; p < separator; p++)
        if (*p < '0' || *p > '9') invalid_bundle();
    char *end;
    errno = 0;
    long actual_pid = strtol(text, &end, 10);
    if (errno || end != separator || actual_pid != expected_pid) invalid_bundle();
}

static int bundle_root(const char *cid, const char *ns, const char *pod, const char *uid) {
    identity(ns, pod, uid);
    // The only filesystem mount accepted by the worker policy is the exact existing
    // container bundle. Its config is outside the guest's exported rootfs.
    char prefix[PATH_MAX], config_path[PATH_MAX], root_path[PATH_MAX];
    int count = snprintf(prefix, sizeof(prefix), "/machine/root/run/k3s/containerd/io.containerd.runtime.v2.task/k8s.io/%s", cid);
    if (count < 0 || (size_t)count >= sizeof(prefix)) invalid_bundle();
    count = snprintf(config_path, sizeof(config_path), "%s/config.json", prefix);
    if (count < 0 || (size_t)count >= sizeof(config_path)) invalid_bundle();
    count = snprintf(root_path, sizeof(root_path), "%s/rootfs", prefix);
    if (count < 0 || (size_t)count >= sizeof(root_path)) invalid_bundle();
    int config = open(config_path, O_PATH | O_NOFOLLOW | O_CLOEXEC);
    struct stat st;
    if (config < 0 || fstat(config, &st) < 0 || !S_ISREG(st.st_mode) ||
        st.st_size < 2 || st.st_size > (off_t)MAX_BYTES) invalid_bundle();
    char fd_path[64];
    if (snprintf(fd_path, sizeof(fd_path), "/proc/self/fd/%d", config) < 0) invalid_bundle();
    int file = open(fd_path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (file < 0) invalid_bundle();
    char *text = malloc((size_t)MAX_BYTES + 1);
    if (!text) fail("allocate");
    size_t used = 0;
    while (used <= MAX_BYTES) {
        ssize_t n = read(file, text + used, (size_t)MAX_BYTES + 1 - used);
        if (n < 0) { if (errno == EINTR) continue; invalid_bundle(); }
        if (!n) break;
        used += (size_t)n;
    }
    close(file);
    close(config);
    if (used > MAX_BYTES || memchr(text, '\0', used)) invalid_bundle();
    struct json_tokener *parser = json_tokener_new_ex(32);
    if (!parser) fail("allocate");
    json_tokener_set_flags(parser, JSON_TOKENER_STRICT | JSON_TOKENER_VALIDATE_UTF8);
    bundle = json_tokener_parse_ex(parser, text, (int)used);
    if (json_tokener_get_error(parser) != json_tokener_success ||
        !json_object_is_type(bundle, json_type_object)) invalid_bundle();
    for (size_t i = json_tokener_get_parse_end(parser); i < used; i++)
        if (!isspace((unsigned char)text[i])) invalid_bundle();
    json_tokener_free(parser);
    free(text);
    struct json_object *annotations, *root, *mounts;
    if (!json_object_object_get_ex(bundle, "annotations", &annotations) ||
        !json_object_is_type(annotations, json_type_object) ||
        !json_object_object_get_ex(bundle, "root", &root) ||
        !json_object_is_type(root, json_type_object) ||
        !json_object_object_get_ex(bundle, "mounts", &mounts) ||
        !json_object_is_type(mounts, json_type_array)) invalid_bundle();
    equal_field(root, "path", "rootfs");
    equal_field(annotations, "io.kubernetes.cri.container-type", "container");
    equal_field(annotations, "io.kubernetes.cri.container-name", "machine");
    equal_field(annotations, "io.kubernetes.cri.sandbox-namespace", ns);
    equal_field(annotations, "io.kubernetes.cri.sandbox-name", pod);
    equal_field(annotations, "io.kubernetes.cri.sandbox-uid", uid);
    int result = open(root_path, O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (result < 0) fail("owned rootfs unavailable");
    return result;
}

static void descriptor_path(int fd, char text[PATH_MAX]) {
    char source[64];
    if (snprintf(source, sizeof(source), "/proc/self/fd/%d", fd) < 0) invalid_bundle();
    ssize_t size = readlink(source, text, PATH_MAX - 1);
    if (size < 0 || size >= PATH_MAX - 1) invalid_bundle();
    text[size] = '\0';
}

static int beneath(const char *path, const char *mount) {
    size_t length = strlen(mount);
    return !strcmp(mount, "/") || (!strncmp(path, mount, length) &&
        (path[length] == '\0' || path[length] == '/'));
}

static void normal_path(const char *input, char result[PATH_MAX]) {
    if (*input != '/') invalid_bundle();
    size_t used = 0;
    for (const char *p = input; *p;) {
        while (*p == '/') p++;
        const char *start = p;
        while (*p && *p != '/') p++;
        size_t length = (size_t)(p - start);
        if (!length) break;
        if ((length == 1 && start[0] == '.') || (length == 2 && !strncmp(start, "..", 2)) ||
            used + length + 1 >= PATH_MAX) invalid_bundle();
        result[used++] = '/'; memcpy(result + used, start, length); used += length;
    }
    if (!used) result[used++] = '/';
    result[used] = '\0';
}

static void relative_path(int root, int path, char result[PATH_MAX]) {
    char base[PATH_MAX], resolved[PATH_MAX];
    descriptor_path(root, base); descriptor_path(path, resolved);
    size_t n = strlen(base);
    if (strncmp(resolved, base, n) || (resolved[n] && resolved[n] != '/')) invalid_bundle();
    const char *relative = resolved[n] ? resolved + n : "/";
    if (strlen(relative) >= PATH_MAX) invalid_bundle();
    strcpy(result, relative);
}

static void mount_alias(int root, const char *destination, char result[PATH_MAX]) {
    char candidate[PATH_MAX], suffix[PATH_MAX] = "";
    normal_path(destination, candidate);
    for (;;) {
        struct open_how how = {.flags = O_PATH | O_CLOEXEC, .resolve = RESOLVE_IN_ROOT | RESOLVE_NO_MAGICLINKS};
        int fd = (int)syscall(SYS_openat2, root, candidate, &how, sizeof(how));
        if (fd >= 0) {
            char relative[PATH_MAX]; relative_path(root, fd, relative); close(fd);
            int count = snprintf(result, PATH_MAX, "%s%s", !strcmp(relative, "/") ? "" : relative, suffix);
            if (count < 0 || count >= PATH_MAX) invalid_bundle();
            if (!*result) strcpy(result, "/");
            return;
        }
        if (errno != ENOENT && errno != ENOTDIR) invalid_bundle();
        how.flags |= O_NOFOLLOW;
        fd = (int)syscall(SYS_openat2, root, candidate, &how, sizeof(how));
        if (fd >= 0) { close(fd); invalid_bundle(); } // dangling link, not a missing leaf
        char *last = strrchr(candidate, '/');
        if (!last || !strcmp(candidate, "/")) invalid_bundle();
        char next[PATH_MAX];
        int count = snprintf(next, sizeof(next), "%s%s", last, suffix);
        if (count < 0 || count >= PATH_MAX) invalid_bundle();
        strcpy(suffix, next);
        if (last == candidate) candidate[1] = '\0'; else *last = '\0';
    }
}

static void check_disk_path(int root, int path, const char *requested) {
    // Disk observations deliberately exclude guest/kernel/declared mounts.
    // They must never silently return the image's covered baseline file.
    if (requested[0] != '/') invalid_bundle();
    char logical[PATH_MAX], relative[PATH_MAX];
    normal_path(requested, logical); relative_path(root, path, relative);
    const char *volatile_paths[] = {"/proc", "/sys", "/dev", "/run", "/var/run", "/etc/hosts", "/etc/hostname", "/etc/resolv.conf"};
    for (size_t i = 0; i < sizeof(volatile_paths)/sizeof(volatile_paths[0]); i++)
        if (beneath(logical, volatile_paths[i]) || beneath(relative, volatile_paths[i])) {
            errno = ENOTSUP; fail("volatile path is not a disk observation");
        }
    struct json_object *mounts;
    if (!json_object_object_get_ex(bundle, "mounts", &mounts)) invalid_bundle();
    for (size_t i = 0; i < json_object_array_length(mounts); i++) {
        struct json_object *m = json_object_array_get_idx(mounts, i), *destination;
        if (!json_object_is_type(m, json_type_object) ||
            !json_object_object_get_ex(m, "destination", &destination) ||
            !json_object_is_type(destination, json_type_string)) invalid_bundle();
        const char *target = json_object_get_string(destination);
        if (!*target || *target != '/' || (size_t)json_object_get_string_len(destination) != strlen(target))
            invalid_bundle();
        char canonical[PATH_MAX], alias[PATH_MAX];
        normal_path(target, canonical); mount_alias(root, target, alias);
        if (beneath(logical, canonical) || beneath(relative, canonical) ||
            beneath(logical, alias) || beneath(relative, alias)) {
            errno = ENOTSUP; fail("mounted path is not a disk observation");
        }
    }
}

static int rooted_path(int root, const char *path, int nofollow) {
    struct open_how how = {
        .flags = (unsigned long long)(O_PATH | O_CLOEXEC | (nofollow ? O_NOFOLLOW : 0)),
        .resolve = RESOLVE_IN_ROOT | RESOLVE_NO_MAGICLINKS,
    };
    int fd = (int)syscall(SYS_openat2, root, path, &how, sizeof(how));
    // Unsupported kernels fail closed; never fall back to path concatenation.
    if (fd < 0) {
        if (errno == ENOENT || errno == ENOTDIR || errno == EACCES || errno == ELOOP) {
            fputs("file-observer: path unavailable\n", stderr);
            exit(2);
        }
        fail("resolve");
    }
    return fd;
}

static const char *kind(mode_t mode) {
    if (S_ISREG(mode)) return "file";
    if (S_ISDIR(mode)) return "directory";
    if (S_ISLNK(mode)) return "symlink";
    if (S_ISCHR(mode)) return "character";
    if (S_ISBLK(mode)) return "block";
    if (S_ISFIFO(mode)) return "fifo";
    if (S_ISSOCK(mode)) return "socket";
    return "unknown";
}

static int same_file(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino &&
        a->st_size == b->st_size && a->st_mode == b->st_mode &&
        a->st_uid == b->st_uid && a->st_gid == b->st_gid &&
        a->st_mtim.tv_sec == b->st_mtim.tv_sec &&
        a->st_mtim.tv_nsec == b->st_mtim.tv_nsec &&
        a->st_ctim.tv_sec == b->st_ctim.tv_sec &&
        a->st_ctim.tv_nsec == b->st_ctim.tv_nsec;
}

int main(int argc, char **argv) {
    // The caller must still require exit status zero and enforce its own exec
    // deadline. Never leave a stale observer running after an abandoned read.
    if (signal(SIGALRM, SIG_DFL) == SIG_ERR) fail("deadline");
    alarm(5);
    if (argc > 1 && !strcmp(argv[1], "--inventory")) {
        if (argc != 5) return 64;
        identity(argv[2], argv[3], argv[4]);
        return runtime_present(argv[2], argv[3], argv[4]) ? 2 : 0;
    }
    if (argc > 1 && !strcmp(argv[1], "--inspect")) {
        if (argc != 6) return 64;
        identity(argv[3], argv[4], argv[5]);
        struct json_object *value = runtime_inspect(argv[2], argv[3], argv[4], argv[5]), *info, *pid, *sandbox;
        if (!json_object_object_get_ex(value, "info", &info) ||
            !json_object_object_get_ex(info, "pid", &pid) ||
            !json_object_object_get_ex(info, "sandboxID", &sandbox)) invalid_bundle();
        printf("{\"pid\":%jd,\"sandbox_id\":\"%s\"}\n", (intmax_t)json_object_get_int64(pid), json_object_get_string(sandbox));
        json_object_put(value);
        return fflush(stdout) ? 1 : 0;
    }
    int from_machine = argc > 1 && !strcmp(argv[1], "--machine");
    int op_index = from_machine ? 7 : 2;
    if (argc <= op_index + 1) return 64;
    const char *op = argv[op_index], *target = argv[op_index + 1];
    int metadata = !strcmp(op, "stat") || !strcmp(op, "stat-follow");
    if (metadata ? argc != op_index + 2 : strcmp(op, "read") || argc != op_index + 3) {
        fputs("usage: mls-file-observer ROOT read PATH MAX_BYTES | ROOT stat|stat-follow PATH\n"
              "       mls-file-observer --inspect CID NAMESPACE POD UID\n"
              "       mls-file-observer --machine CID PID NAMESPACE POD UID read PATH MAX_BYTES\n"
              "       mls-file-observer --machine CID PID NAMESPACE POD UID stat|stat-follow PATH\n"
              "       mls-file-observer --inventory NAMESPACE POD UID\n", stderr);
        return 64;
    }
    // ROOT is a platform-owned mount in the observer, never an author input.
    struct json_object *running = NULL;
    if (from_machine) {
        identity(argv[4], argv[5], argv[6]);
        running = runtime_inspect(argv[2], argv[4], argv[5], argv[6]);
        struct json_object *info, *pid;
        char *end; errno = 0;
        long expected_pid = strtol(argv[3], &end, 10);
        if (errno || !*argv[3] || argv[3][0] == '0' || !strspn(argv[3], "0123456789") ||
            strspn(argv[3], "0123456789") != strlen(argv[3]) || *end || expected_pid < 1 || expected_pid > 4194304 ||
            !json_object_object_get_ex(running, "info", &info) ||
            !json_object_object_get_ex(info, "pid", &pid) ||
            json_object_get_int64(pid) != expected_pid) invalid_bundle();
        mounted_process(expected_pid);
    }
    int root = from_machine ? bundle_root(argv[2], argv[4], argv[5], argv[6]) :
        open(argv[1], O_PATH | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (root < 0) fail("root");
    if (from_machine) {
        struct json_object *info, *sandbox, *annotations;
        if (!json_object_object_get_ex(running, "info", &info) ||
            !json_object_object_get_ex(info, "sandboxID", &sandbox) ||
            !json_object_object_get_ex(bundle, "annotations", &annotations)) invalid_bundle();
        equal_field(annotations, "io.kubernetes.cri.sandbox-id", json_object_get_string(sandbox));
        json_object_put(running);
    }
    int path = rooted_path(root, target, !strcmp(op, "stat"));
    struct stat before;
    if (fstat(path, &before) < 0) fail("metadata");
    if (from_machine) check_disk_path(root, path, target);
    close(root);
    if (metadata) {
        printf("{\"type\":\"%s\",\"mode\":\"%04jo\",\"uid\":%ju,\"gid\":%ju}\n",
            kind(before.st_mode), (uintmax_t)(before.st_mode & 07777),
            (uintmax_t)before.st_uid, (uintmax_t)before.st_gid);
        return fflush(stdout) == 0 ? 0 : 1;
    }
    if (!S_ISREG(before.st_mode)) { errno = EINVAL; fail("regular file required"); }
    char *end;
    errno = 0;
    const char *limit_text = argv[op_index + 2];
    unsigned long limit = strtoul(limit_text, &end, 10);
    if (errno || !*limit_text || *end || limit == 0 || limit > MAX_BYTES) {
        fputs("file-observer: invalid byte limit\n", stderr);
        return 64;
    }
    // The O_PATH descriptor pins the checked inode. Reopening this *observer's*
    // proc fd avoids a second lookup in the learner-controlled directory and
    // refuses devices/FIFOs before any I/O-capable open. No guest proc is used.
    char descriptor[64];
    int length = snprintf(descriptor, sizeof(descriptor), "/proc/self/fd/%d", path);
    if (length < 0 || (size_t)length >= sizeof(descriptor)) return 1;
    int file = open(descriptor, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY);
    if (file < 0) fail("open pinned file");
    struct stat opened;
    if (fstat(file, &opened) < 0 || !same_file(&before, &opened)) {
        errno = EAGAIN; fail("file changed");
    }
    size_t capacity = (size_t)limit + 1, used = 0;
    unsigned char *buffer = malloc(capacity);
    if (!buffer) fail("allocate");
    while (used < capacity) {
        ssize_t count = read(file, buffer + used, capacity - used);
        if (count < 0) { if (errno == EINTR) continue; fail("read"); }
        if (!count) break;
        used += (size_t)count;
    }
    struct stat after;
    if (fstat(file, &after) < 0 || !same_file(&before, &after)) {
        errno = EAGAIN; fail("file changed");
    }
    if (used > (size_t)limit) {
        fputs("file-observer: byte limit exceeded\n", stderr);
        return 3;
    }
    // Buffer until every validation passes: errors never emit partial contents.
    int failed = fwrite(buffer, 1, used, stdout) != used || fflush(stdout) != 0;
    free(buffer);
    close(file);
    close(path);
    return failed ? 1 : 0;
}
