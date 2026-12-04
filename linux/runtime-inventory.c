// SPDX-License-Identifier: Apache-2.0
#define _GNU_SOURCE
#include "runtime-inventory.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <unistd.h>

#define RESPONSE_LIMIT 1048576U

enum command { INSPECT, PODS, CONTAINERS };

static _Noreturn void unavailable(void) {
    fputs("runtime-inventory: unavailable\n", stderr);
    exit(1);
}

static int hex_id(const char *value) {
    if (!value || strlen(value) != 64) return 0;
    for (size_t i = 0; i < 64; i++)
        if (!((value[i] >= '0' && value[i] <= '9') ||
              (value[i] >= 'a' && value[i] <= 'f'))) return 0;
    return 1;
}

static struct json_object *member(struct json_object *object, const char *name,
                                 enum json_type type) {
    struct json_object *value;
    if (!json_object_is_type(object, json_type_object) ||
        !json_object_object_get_ex(object, name, &value) ||
        !json_object_is_type(value, type)) unavailable();
    return value;
}

static const char *string_member(struct json_object *object, const char *name) {
    struct json_object *value = member(object, name, json_type_string);
    const char *text = json_object_get_string(value);
    // Embedded NULs must not turn an unequal identity into an equal prefix.
    if (!text || !*text || strlen(text) != (size_t)json_object_get_string_len(value))
        unavailable();
    return text;
}

static void equal_member(struct json_object *object, const char *name,
                         const char *expected) {
    if (strcmp(string_member(object, name), expected)) unavailable();
}

static void optional_equal(struct json_object *object, const char *name,
                           const char *expected) {
    struct json_object *value;
    if (json_object_object_get_ex(object, name, &value))
        equal_member(object, name, expected);
}

static void reap(pid_t pid, int terminate) {
    if (terminate && kill(pid, SIGKILL) < 0 && errno != ESRCH) unavailable();
    int status;
    pid_t result;
    do { result = waitpid(pid, &status, 0); } while (result < 0 && errno == EINTR);
    if (result != pid || (!terminate &&
        (!WIFEXITED(status) || WEXITSTATUS(status) != 0))) unavailable();
}

static struct json_object *parse_response(char *buffer, size_t used) {
    if (!used || memchr(buffer, '\0', used)) unavailable();
    for (size_t i = 0; i < used; i++) {
        unsigned char byte = (unsigned char)buffer[i];
        if (byte < 0x20 && byte != '\t' && byte != '\n' && byte != '\r')
            unavailable();
    }
    buffer[used] = '\0';
    struct json_tokener *tokener = json_tokener_new_ex(32);
    if (!tokener) unavailable();
    json_tokener_set_flags(tokener, JSON_TOKENER_STRICT | JSON_TOKENER_VALIDATE_UTF8);
    struct json_object *object = json_tokener_parse_ex(tokener, buffer, (int)used);
    enum json_tokener_error error = json_tokener_get_error(tokener);
    size_t end = json_tokener_get_parse_end(tokener);
    json_tokener_free(tokener);
    if (error != json_tokener_success || !object ||
        !json_object_is_type(object, json_type_object) || end > used) unavailable();
    for (; end < used; end++)
        if (buffer[end] != ' ' && buffer[end] != '\t' &&
            buffer[end] != '\n' && buffer[end] != '\r') unavailable();
    return object;
}

static _Noreturn void execute_child(pid_t parent, const int output[2],
                                   char *const arguments[], char *const environment[]) {
    int empty = -1, input = -1, errors = -1, result = -1;
    if (prctl(PR_SET_PDEATHSIG, SIGKILL) < 0 || getppid() != parent) goto failed;
    empty = open("/dev/null", O_RDWR);
    if (empty < 0) goto failed;
    input = dup2(empty, STDIN_FILENO);
    if (input < 0) goto failed;
    errors = dup2(empty, STDERR_FILENO);
    if (errors < 0) goto failed;
    result = dup2(output[1], STDOUT_FILENO);
    if (result < 0 || fcntl(STDOUT_FILENO, F_SETFD, 0) < 0) goto failed;
    // No inherited runtime or bundle descriptors may reach crictl. Qualified
    // nodes run Linux 6.8+, including close_range support; failures stay closed.
    if (close_range(3, ~0U, 0) < 0) goto failed;
    execve(arguments[0], arguments, environment);
failed:
    if (input >= 0) close(input);
    if (errors >= 0) close(errors);
    if (result >= 0) close(result);
    if (empty >= 0) close(empty);
    close(output[0]);
    close(output[1]);
    _exit(125);
}

static struct json_object *query(enum command command, const char *cid) {
    // No shell, caller-selected command, configuration, environment or endpoint.
    char *const inspect[] = {"/usr/local/bin/crictl", "--runtime-endpoint",
        "unix:///runtime.sock", "--timeout", "2s", "inspect", "-o", "json",
        (char *)cid, NULL};
    char *const pods[] = {"/usr/local/bin/crictl", "--runtime-endpoint",
        "unix:///runtime.sock", "--timeout", "2s", "pods", "-o", "json", NULL};
    char *const containers[] = {"/usr/local/bin/crictl", "--runtime-endpoint",
        "unix:///runtime.sock", "--timeout", "2s", "ps", "-a", "-o", "json", NULL};
    char *const environment[] = {"PATH=/usr/local/bin:/usr/bin:/bin",
        "HOME=/nonexistent", "LANG=C", "LC_ALL=C", NULL};
    char *const *arguments;
    switch (command) {
        case INSPECT: arguments = inspect; break;
        case PODS: arguments = pods; break;
        case CONTAINERS: arguments = containers; break;
        default: unavailable();
    }
    char *buffer = malloc((size_t)RESPONSE_LIMIT + 1);
    if (!buffer) unavailable();
    int output[2];
    if (pipe2(output, O_CLOEXEC) < 0) unavailable();
    pid_t parent = getpid();
    pid_t child = fork();
    if (child < 0) unavailable();
    if (!child) execute_child(parent, output, arguments, environment);
    close(output[1]);
    size_t used = 0;
    while (used <= RESPONSE_LIMIT) {
        ssize_t count = read(output[0], buffer + used,
                             (size_t)RESPONSE_LIMIT + 1 - used);
        if (count < 0) {
            if (errno == EINTR) continue;
            close(output[0]); reap(child, 1); unavailable();
        }
        if (!count) break;
        used += (size_t)count;
        if (used > RESPONSE_LIMIT) {
            close(output[0]); reap(child, 1); unavailable();
        }
    }
    close(output[0]);
    reap(child, 0);
    struct json_object *object = parse_response(buffer, used);
    free(buffer);
    return object;
}

struct json_object *runtime_inspect(const char *cid, const char *ns,
                                  const char *pod, const char *uid) {
    if (!hex_id(cid) || !ns || !pod || !uid) unavailable();
    struct json_object *object = query(INSPECT, cid);
    struct json_object *status = member(object, "status", json_type_object);
    equal_member(status, "id", cid);
    equal_member(status, "state", "CONTAINER_RUNNING");
    equal_member(member(status, "metadata", json_type_object), "name", "machine");
    struct json_object *labels = member(status, "labels", json_type_object);
    equal_member(labels, "io.kubernetes.pod.namespace", ns);
    equal_member(labels, "io.kubernetes.pod.name", pod);
    equal_member(labels, "io.kubernetes.pod.uid", uid);
    struct json_object *info = member(object, "info", json_type_object);
    equal_member(info, "runtimeType", "io.containerd.kata-qemu-runtime-rs.v2");
    int64_t pid = json_object_get_int64(member(info, "pid", json_type_int));
    if (pid <= 0 || pid > 4194304) unavailable();
    const char *sandbox = string_member(info, "sandboxID");
    if (!hex_id(sandbox)) unavailable();
    struct json_object *spec;
    if (json_object_object_get_ex(info, "runtimeSpec", &spec)) {
        if (!json_object_is_type(spec, json_type_object)) unavailable();
        struct json_object *annotations;
        if (json_object_object_get_ex(spec, "annotations", &annotations)) {
            if (!json_object_is_type(annotations, json_type_object)) unavailable();
            optional_equal(annotations, "io.kubernetes.cri.container-name", "machine");
            optional_equal(annotations, "io.kubernetes.cri.container-type", "container");
            optional_equal(annotations, "io.kubernetes.cri.sandbox-namespace", ns);
            optional_equal(annotations, "io.kubernetes.cri.sandbox-name", pod);
            optional_equal(annotations, "io.kubernetes.cri.sandbox-uid", uid);
            optional_equal(annotations, "io.kubernetes.cri.sandbox-id", sandbox);
        }
    }
    return object;
}

static int scope_matches(const char *actual_ns, const char *actual_pod,
                         const char *actual_uid, const char *ns,
                         const char *pod, const char *uid) {
    if (strcmp(actual_uid, uid)) return 0;
    if (strcmp(actual_ns, ns) || strcmp(actual_pod, pod)) unavailable();
    return 1;
}

int runtime_present(const char *ns, const char *pod, const char *uid) {
    if (!ns || !pod || !uid) unavailable();
    int present = 0;
    struct json_object *sandboxes = query(PODS, NULL);
    struct json_object *items = member(sandboxes, "items", json_type_array);
    for (size_t i = 0; i < json_object_array_length(items); i++) {
        struct json_object *item = json_object_array_get_idx(items, i);
        (void)string_member(item, "id");
        (void)string_member(item, "state");
        struct json_object *metadata = member(item, "metadata", json_type_object);
        present |= scope_matches(string_member(metadata, "namespace"),
            string_member(metadata, "name"), string_member(metadata, "uid"), ns, pod, uid);
    }
    json_object_put(sandboxes);
    struct json_object *containers = query(CONTAINERS, NULL);
    items = member(containers, "containers", json_type_array);
    for (size_t i = 0; i < json_object_array_length(items); i++) {
        struct json_object *item = json_object_array_get_idx(items, i);
        (void)string_member(item, "id");
        (void)string_member(item, "state");
        (void)string_member(item, "podSandboxId");
        (void)string_member(member(item, "metadata", json_type_object), "name");
        struct json_object *labels = member(item, "labels", json_type_object);
        present |= scope_matches(string_member(labels, "io.kubernetes.pod.namespace"),
            string_member(labels, "io.kubernetes.pod.name"),
            string_member(labels, "io.kubernetes.pod.uid"), ns, pod, uid);
    }
    json_object_put(containers);
    return present;
}
