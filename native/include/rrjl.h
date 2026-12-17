/* Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
 *
 * rrjl: a small C API over the Robot Raconteur C++ core, for hosts that cannot
 * call C++ (Julia via @ccall). See CLAUDE.md, D1-D10.
 *
 * Conventions
 * - Handles are opaque and owned by the caller. Each one has a matching
 *   rrjl_*_free.
 * - Functions that can fail return int32_t: 0 on success, -1 on error. On -1,
 *   rrjl_last_error() describes the error. The description is per thread and
 *   valid until the next rrjl call on the same thread.
 *   Functions that return a handle return NULL on error.
 * - Strings are UTF-8, given as (pointer, byte length) in both directions,
 *   never NUL-terminated.
 * - Core threads never call into the host. Completions, events and service
 *   requests are posted to an rrjl_queue. The queue wakes the host through
 *   the wake function given at creation (Julia: uv_async_send on a
 *   Base.AsyncCondition), and the host pops events with rrjl_queue_pop.
 */
#ifndef RRJL_H
#define RRJL_H

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#define RRJL_API __declspec(dllexport)
#else
#define RRJL_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct rrjl_queue rrjl_queue;
typedef struct rrjl_event rrjl_event;
typedef struct rrjl_node rrjl_node;
typedef struct rrjl_client rrjl_client;
typedef struct rrjl_elem rrjl_elem;
typedef struct rrjl_request rrjl_request;
typedef struct rrjl_service rrjl_service;
typedef struct rrjl_test_burst rrjl_test_burst;

/* The type of a value, from the service definition (TypeDefinition). The
 * numeric codes are the core's DataTypes, DataTypes_ArrayTypes and
 * DataTypes_ContainerTypes. */
typedef struct rrjl_typeinfo
{
    int32_t datatype;  /* DataTypes: 0 void, 1 double ... 10 uint64, 11 string, ... */
    int32_t arraytype; /* 0 none, 1 array, 2 multidimarray */
    int32_t container; /* 0 none, 1 list, 2 map_int32, 3 map_string, 4 generator */
    int32_t varlength; /* 1 if the array length is variable */
    int32_t length;    /* the fixed or maximum element count (product of the dimensions), 0 if unknown */
} rrjl_typeinfo;

RRJL_API const char* rrjl_version(void);

/* ---- Errors ---------------------------------------------------------------- */

/* The last error on this thread: its RR error name (e.g. "RobotRaconteur.ServiceError") and message. */
RRJL_API void rrjl_last_error(const char** name, size_t* name_len, const char** msg, size_t* msg_len);

/* ---- Dispatch queue ---------------------------------------------------------- */

/* wake(wake_arg) is called from any thread after each post, under the queue
 * lock, until rrjl_queue_close. It must not block or call into the queue. */
typedef int (*rrjl_wake_fn)(void* arg);
RRJL_API rrjl_queue* rrjl_queue_new(rrjl_wake_fn wake, void* wake_arg);
/* Stop waking the host, refuse later posts, and drop the queued events
 * (unanswered requests are answered with an error). Call before freeing the wake handle. */
RRJL_API void rrjl_queue_close(rrjl_queue* q);
RRJL_API void rrjl_queue_free(rrjl_queue* q);
/* The oldest event, or NULL if the queue is empty. */
RRJL_API rrjl_event* rrjl_queue_pop(rrjl_queue* q);
RRJL_API uint64_t rrjl_queue_posted_total(rrjl_queue* q);
RRJL_API uint64_t rrjl_queue_size(rrjl_queue* q);

/* ---- Events (popped from a queue) ------------------------------------------- */

enum
{
    RRJL_EV_TEST = 1,    /* test hook: id = (thread << 40) | sequence */
    RRJL_EV_OP = 2,      /* an async operation finished: id = the op id given when it started */
    RRJL_EV_EVENT = 3,   /* a service event on a client: id = the listener id, member = event name */
    RRJL_EV_REQUEST = 4  /* a request to a host service: id = the service id, member = member name */
};

RRJL_API int32_t rrjl_event_kind(const rrjl_event* ev);
RRJL_API int64_t rrjl_event_id(const rrjl_event* ev);
/* 0 on success; -1 if the operation failed (see rrjl_event_error). */
RRJL_API int32_t rrjl_event_status(const rrjl_event* ev);
RRJL_API void rrjl_event_error(const rrjl_event* ev, const char** name, size_t* name_len, const char** msg,
                               size_t* msg_len);
RRJL_API void rrjl_event_member(const rrjl_event* ev, const char** name, size_t* name_len);
RRJL_API int32_t rrjl_event_elem_count(const rrjl_event* ev);
/* A new handle to value i (an op result, an event argument, a request argument), or NULL if it is absent. */
RRJL_API rrjl_elem* rrjl_event_elem(const rrjl_event* ev, int32_t i);
/* The client a connect op produced (ownership passes to the caller), or NULL. */
RRJL_API rrjl_client* rrjl_event_take_client(rrjl_event* ev);
/* The request of an RRJL_EV_REQUEST (ownership passes to the caller), or NULL. */
RRJL_API rrjl_request* rrjl_event_take_request(rrjl_event* ev);
RRJL_API void rrjl_event_free(rrjl_event* ev);

/* ---- Values (MessageElement) -------------------------------------------------- */

/* A numeric array of count elements of datatype (1..10 numeric, 12 cdouble, 13 csingle, 14 bool as one byte
 * each), copied from data. A scalar is an array of 1. */
RRJL_API rrjl_elem* rrjl_elem_new_numeric(int32_t datatype, const void* data, size_t count);
RRJL_API rrjl_elem* rrjl_elem_new_string(const char* s, size_t len);
/* The element's data type and element count (for a string, its byte length). */
RRJL_API int32_t rrjl_elem_info(const rrjl_elem* e, int32_t* datatype, size_t* count);
/* Copy the data (numeric arrays and strings) into dst, which holds nbytes; nbytes must equal count * element size. */
RRJL_API int32_t rrjl_elem_copy_data(const rrjl_elem* e, void* dst, size_t nbytes);
RRJL_API void rrjl_elem_free(rrjl_elem* e);

/* A null (void) element. */
RRJL_API rrjl_elem* rrjl_elem_new_null(void);
/* A nested element (structure 101, map_int32 102, map_string 103, list 108, pod 109, pod_array 110,
 * pod_multidimarray 111, namedarray_array 115, namedarray_multidimarray 116, multidimarray 117) of the
 * children, which are shared, not copied. */
RRJL_API rrjl_elem* rrjl_elem_new_nested(int32_t datatype, const char* type_name, size_t type_name_len,
                                         rrjl_elem* const* children, size_t n);
RRJL_API int32_t rrjl_elem_set_name(rrjl_elem* e, const char* name, size_t name_len);
RRJL_API int32_t rrjl_elem_set_number(rrjl_elem* e, int32_t number);

typedef struct rrjl_elem_header_t
{
    int32_t datatype;   /* the element's DataTypes code (0 for null) */
    int32_t has_number; /* 1 if the element is numbered (or its name is a number) */
    int32_t number;
    int32_t reserved;
    uint64_t count;     /* array element count, string byte count, or number of children */
    const char* name;   /* valid while the element lives */
    size_t name_len;
    const char* type_name; /* type name of a nested list, else NULL */
    size_t type_name_len;
} rrjl_elem_header_t;
RRJL_API int32_t rrjl_elem_header(const rrjl_elem* e, rrjl_elem_header_t* out);
/* A new handle to child i of a nested element. */
RRJL_API rrjl_elem* rrjl_elem_child(const rrjl_elem* e, size_t i);
/* New handles to all n children (n must equal the count). */
RRJL_API int32_t rrjl_elem_children(const rrjl_elem* e, rrjl_elem** out, size_t n);

/* ---- Service definitions ----------------------------------------------------- */

/* The definition of a service type as tab-separated lines (see native/src/defs.cpp), with named
 * types resolved. The string is valid until the next rrjl call on this thread. */
RRJL_API int32_t rrjl_node_service_def(rrjl_node* n, const char* name, size_t name_len, const char** out,
                                       size_t* out_len);
/* The same for a service type a client pulled from its service. */
RRJL_API int32_t rrjl_client_service_def(rrjl_client* c, const char* name, size_t name_len, const char** out,
                                         size_t* out_len);
/* The robdef text of a service type registered with a node. */
RRJL_API int32_t rrjl_node_service_def_text(rrjl_node* n, const char* name, size_t name_len, const char** out,
                                            size_t* out_len);

/* ---- Nodes ------------------------------------------------------------------- */

/* A new node with the TCP, local and intra transports; discovery is off. Not the singleton. */
RRJL_API rrjl_node* rrjl_node_new(const char* name, size_t name_len);
RRJL_API int32_t rrjl_node_set_request_timeout(rrjl_node* n, uint32_t ms);
/* Listen on TCP port (on localhost only if localhost_only). */
RRJL_API int32_t rrjl_node_start_tcp_server(rrjl_node* n, int32_t port, int32_t localhost_only);
/* Accept intra-process connections (rr+intra) from other nodes in this process. */
RRJL_API int32_t rrjl_node_start_intra_server(rrjl_node* n);
/* Register a service definition (robdef text) for serving and for clients. */
RRJL_API int32_t rrjl_node_register_service_type(rrjl_node* n, const char* def, size_t def_len);
RRJL_API int32_t rrjl_node_shutdown(rrjl_node* n);
RRJL_API void rrjl_node_free(rrjl_node* n);

/* ---- Clients ----------------------------------------------------------------- */

/* Connect to url. Completion: RRJL_EV_OP with id op_id, and the client from rrjl_event_take_client. */
RRJL_API int32_t rrjl_connect_async(rrjl_node* n, rrjl_queue* q, const char* url, size_t url_len, int64_t op_id);
/* Disconnect a service root. Completion: RRJL_EV_OP with id op_id. */
RRJL_API int32_t rrjl_client_disconnect_async(rrjl_client* c, int64_t op_id);
RRJL_API void rrjl_client_free(rrjl_client* c);
/* The qualified object type. Valid until the client is freed. */
RRJL_API int32_t rrjl_client_type(rrjl_client* c, const char** name, size_t* name_len);

/* Member kinds: 1 property, 2 function, 3 event, 4 objref, 5 pipe, 6 callback, 7 wire, 8 memory. */
RRJL_API int32_t rrjl_client_member_kind(rrjl_client* c, const char* name, size_t name_len, int32_t* kind);
/* Parameter count of a function, event or callback. */
RRJL_API int32_t rrjl_client_member_nparams(rrjl_client* c, const char* name, size_t name_len, int32_t* n);
/* which = -1: a property's type or a function's return type; which = i >= 0: parameter i. */
RRJL_API int32_t rrjl_client_member_type(rrjl_client* c, const char* name, size_t name_len, int32_t which,
                                         rrjl_typeinfo* out);

/* Completion: RRJL_EV_OP with elem 0 = the value. */
RRJL_API int32_t rrjl_client_get_property_async(rrjl_client* c, const char* name, size_t name_len, int64_t op_id);
/* value is copied by reference (the caller still frees it). Completion: RRJL_EV_OP. */
RRJL_API int32_t rrjl_client_set_property_async(rrjl_client* c, const char* name, size_t name_len,
                                                const rrjl_elem* value, int64_t op_id);
/* args are in parameter order. Completion: RRJL_EV_OP with elem 0 = the return value (absent for void). */
RRJL_API int32_t rrjl_client_call_function_async(rrjl_client* c, const char* name, size_t name_len,
                                                 const rrjl_elem* const* args, int32_t nargs, int64_t op_id);
/* Post this client's events to q as RRJL_EV_EVENT with id listener_id; args in parameter order. */
RRJL_API int32_t rrjl_client_enable_events(rrjl_client* c, rrjl_queue* q, int64_t listener_id);

/* ---- Services ---------------------------------------------------------------- */

/* Serve a host object of type objtype (qualified) as service name. Requests are posted to q as
 * RRJL_EV_REQUEST with id service_id. */
RRJL_API rrjl_service* rrjl_node_register_service(rrjl_node* n, rrjl_queue* q, const char* name, size_t name_len,
                                                  const char* objtype, size_t objtype_len, int64_t service_id);
RRJL_API int32_t rrjl_service_close(rrjl_service* s);
RRJL_API void rrjl_service_free(rrjl_service* s);

/* Request kinds: 1 property get, 2 property set, 3 function call. Arguments are the event's elems:
 * the value for a set, the parameters in order for a function. */
RRJL_API int32_t rrjl_request_kind(const rrjl_request* r);
RRJL_API int32_t rrjl_request_nparams(const rrjl_request* r, int32_t* n);
/* which = -1: the property type or the function's return type; which = i >= 0: parameter i. */
RRJL_API int32_t rrjl_request_type(const rrjl_request* r, int32_t which, rrjl_typeinfo* out);
/* Answer the request (once). value may be NULL for a set or a void function. */
RRJL_API int32_t rrjl_request_reply(rrjl_request* r, const rrjl_elem* value);
RRJL_API int32_t rrjl_request_reply_error(rrjl_request* r, const char* name, size_t name_len, const char* msg,
                                          size_t msg_len);
/* An unanswered request is answered with an error when freed. */
RRJL_API void rrjl_request_free(rrjl_request* r);

/* ---- Test hooks ---------------------------------------------------------------- */

/* Start nthreads native threads that each post per_thread RRJL_EV_TEST events to q. */
RRJL_API rrjl_test_burst* rrjl_test_burst_start(rrjl_queue* q, int32_t nthreads, int64_t per_thread);
/* 1 once every thread has finished posting. Never blocks. */
RRJL_API int32_t rrjl_test_burst_done(rrjl_test_burst* b);
/* Posts that were refused: a thread stops at its first refused post and counts the rest as refused. */
RRJL_API int64_t rrjl_test_burst_refused(rrjl_test_burst* b);
/* Joins the threads (blocks only if they are not done). */
RRJL_API void rrjl_test_burst_free(rrjl_test_burst* b);

#ifdef __cplusplus
}
#endif

#endif
