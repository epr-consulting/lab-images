// SPDX-License-Identifier: Apache-2.0
// Generic bounded file observations. No shell, test answers or grading rules.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/openat2.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#define MAX_BYTES 1048576UL

static void fail(const char *operation) {
    fprintf(stderr, "file-observer: %s: %s\n", operation, strerror(errno));
    exit(1);
}

static int rooted_path(int root, const char *path, int nofollow) {
    struct open_how how = {
        .flags = (unsigned long long)(O_PATH | O_CLOEXEC | (nofollow ? O_NOFOLLOW : 0)),
        .resolve = RESOLVE_IN_ROOT | RESOLVE_NO_MAGICLINKS,
    };
    int fd = (int)syscall(SYS_openat2, root, path, &how, sizeof(how));
    // Unsupported kernels fail closed; never fall back to path concatenation.
    if (fd < 0) fail("resolve");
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
    if (argc < 4 || (strcmp(argv[2], "stat") == 0 ? argc != 4 :
            strcmp(argv[2], "read") != 0 || argc != 5)) {
        fputs("usage: mls-file-observer ROOT stat PATH | ROOT read PATH MAX_BYTES\n", stderr);
        return 64;
    }
    // ROOT is a platform-owned mount in the observer, never an author input.
    int root = open(argv[1], O_PATH | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (root < 0) fail("root");
    int metadata = strcmp(argv[2], "stat") == 0;
    int path = rooted_path(root, argv[3], metadata);
    close(root);
    struct stat before;
    if (fstat(path, &before) < 0) fail("metadata");
    if (metadata) {
        printf("{\"type\":\"%s\",\"mode\":\"%04jo\",\"uid\":%ju,\"gid\":%ju}\n",
            kind(before.st_mode), (uintmax_t)(before.st_mode & 07777),
            (uintmax_t)before.st_uid, (uintmax_t)before.st_gid);
        return fflush(stdout) == 0 ? 0 : 1;
    }
    if (!S_ISREG(before.st_mode)) { errno = EINVAL; fail("regular file required"); }
    char *end;
    errno = 0;
    unsigned long limit = strtoul(argv[4], &end, 10);
    if (errno || !*argv[4] || *end || limit == 0 || limit > MAX_BYTES) {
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
