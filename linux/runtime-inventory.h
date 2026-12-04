// SPDX-License-Identifier: Apache-2.0
#ifndef MLS_RUNTIME_INVENTORY_H
#define MLS_RUNTIME_INVENTORY_H

#include <json-c/json.h>

// Only the caller's already-validated namespace/Pod/UID are accepted. The
// returned object belongs to the caller, which must json_object_put it.
// Runtime, command, response or identity failures terminate with exit status 1.
struct json_object *runtime_inspect(const char *cid, const char *ns,
                                  const char *pod, const char *uid);

// All sandbox/container states count, including NOTREADY/EXITED/init records.
// 1 means present; 0 means both complete inventories prove absence. Failure
// never returns 0. No raw runtime metadata is printed by either operation.
int runtime_present(const char *ns, const char *pod, const char *uid);

#endif
