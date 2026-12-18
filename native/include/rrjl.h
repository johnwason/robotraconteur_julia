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
typedef struct rrjl_object rrjl_object;
typedef struct rrjl_wire_connection rrjl_wire_connection;
typedef struct rrjl_pipe_endpoint rrjl_pipe_endpoint;
typedef struct rrjl_memory rrjl_memory;
typedef struct rrjl_generator rrjl_generator;
typedef struct rrjl_json rrjl_json;
typedef struct rrjl_timer rrjl_timer;
typedef struct rrjl_security rrjl_security;
typedef struct rrjl_subscription rrjl_subscription;
typedef struct rrjl_wire_subscription rrjl_wire_subscription;
typedef struct rrjl_pipe_subscription rrjl_pipe_subscription;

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
    RRJL_EV_REQUEST = 4, /* a request to a host service (id = the service id) or a callback to a client (id = the
                            listener id); member = member name */
    RRJL_EV_STREAM = 6   /* a wire or pipe notification: id = the listener id, value = an RRJL_STREAM_* code,
                            member = the member name for a service object's wire or pipe, else empty */
};

enum
{
    RRJL_STREAM_WIRE_VALUE = 1,  /* a new wire value (coalesced: read the latest) */
    RRJL_STREAM_WIRE_CLOSED = 2,
    RRJL_STREAM_PIPE_PACKET = 3, /* packets are waiting (coalesced: receive until none) */
    RRJL_STREAM_PIPE_CLOSED = 4,
    RRJL_STREAM_GENERATOR_RELEASED = 5,
    RRJL_STREAM_TIMER = 6,           /* a timer tick (coalesced) */
    RRJL_STREAM_WIRE_CONNECTED = 7,  /* a service wire in connections mode: an rrjl_wire_connection* handle */
    RRJL_STREAM_PIPE_CONNECTED = 8,  /* a service pipe in connections mode: an rrjl_pipe_endpoint* handle */
    RRJL_STREAM_PIPE_ACK = 9,        /* a pipe packet ack; member = the packet number */
    RRJL_STREAM_SUB_CONNECTED = 10,  /* member = node id \t service name */
    RRJL_STREAM_SUB_DISCONNECTED = 11,
    RRJL_STREAM_SUB_CONNECT_FAILED = 12, /* member = node id \t service name \t error */
    RRJL_STREAM_SUB_WIRE_VALUE = 13, /* coalesced */
    RRJL_STREAM_SUB_PIPE_PACKET = 14, /* coalesced */
    RRJL_STREAM_LOG = 100            /* 100 + level: a log record, member = the formatted record */
};

RRJL_API int32_t rrjl_event_kind(const rrjl_event* ev);
RRJL_API int64_t rrjl_event_id(const rrjl_event* ev);
/* 0 on success; -1 if the operation failed (see rrjl_event_error). */
RRJL_API int32_t rrjl_event_status(const rrjl_event* ev);
RRJL_API void rrjl_event_error(const rrjl_event* ev, const char** name, size_t* name_len, const char** msg,
                               size_t* msg_len);
/* The error's sub name (may be empty) and its parameter: a new varvalue element, or NULL. */
RRJL_API rrjl_elem* rrjl_event_error_detail(const rrjl_event* ev, const char** sub, size_t* sub_len);
RRJL_API void rrjl_event_member(const rrjl_event* ev, const char** name, size_t* name_len);
RRJL_API int32_t rrjl_event_elem_count(const rrjl_event* ev);
/* A new handle to value i (an op result, an event argument, a request argument), or NULL if it is absent. */
RRJL_API rrjl_elem* rrjl_event_elem(const rrjl_event* ev, int32_t i);
/* The client a connect op produced (ownership passes to the caller), or NULL. */
RRJL_API rrjl_client* rrjl_event_take_client(rrjl_event* ev);
/* The request of an RRJL_EV_REQUEST (ownership passes to the caller), or NULL. */
RRJL_API rrjl_request* rrjl_event_take_request(rrjl_event* ev);
/* Another handle an op produced (a wire connection or pipe endpoint, as the op documents); ownership passes
 * to the caller. NULL if none. */
RRJL_API void* rrjl_event_take_handle(rrjl_event* ev);
/* An integer result (a pipe packet number, a stream code). */
RRJL_API int64_t rrjl_event_value(const rrjl_event* ev);
/* The timestamp of a wire value. */
RRJL_API void rrjl_event_timespec(const rrjl_event* ev, int64_t* sec, int32_t* nsec);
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
/* level: DEBUG, TRACE, INFO, WARNING, ERROR, FATAL or DISABLE. Messages go to stderr. */
RRJL_API int32_t rrjl_node_set_log_level(rrjl_node* n, const char* level, size_t level_len);
RRJL_API int32_t rrjl_node_start_tcp_server(rrjl_node* n, int32_t port, int32_t localhost_only);
/* Accept intra-process connections (rr+intra) from other nodes in this process. */
RRJL_API int32_t rrjl_node_start_intra_server(rrjl_node* n);
/* Local transport (Unix socket under the user's run directory), served under the node's name. */
RRJL_API int32_t rrjl_node_start_local_server(rrjl_node* n);
/* Discover local-transport nodes of this user (filesystem watch only, no network). */
RRJL_API int32_t rrjl_node_enable_local_discovery(rrjl_node* n);
/* Register a service definition (robdef text) for serving and for clients. */
RRJL_API int32_t rrjl_node_register_service_type(rrjl_node* n, const char* def, size_t def_len);
RRJL_API int32_t rrjl_node_shutdown(rrjl_node* n);
RRJL_API void rrjl_node_free(rrjl_node* n);

/* ---- Clients ----------------------------------------------------------------- */

/* Connect to url. Completion: RRJL_EV_OP with id op_id, and the client from rrjl_event_take_client. */
RRJL_API int32_t rrjl_connect_async(rrjl_node* n, rrjl_queue* q, const char* url, size_t url_len,
                                    const char* username, size_t username_len, const rrjl_elem* credentials,
                                    int64_t op_id);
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
/* Post this client's events to q as RRJL_EV_EVENT with id listener_id; args in parameter order. Callbacks
 * the service calls are posted as RRJL_EV_REQUEST (kind 4) with the same id; the service waits for the
 * answer, bounded by the node's request timeout. */
RRJL_API int32_t rrjl_client_enable_events(rrjl_client* c, rrjl_queue* q, int64_t listener_id);
/* Get objref name (index empty for none). Completion: RRJL_EV_OP, with the client from rrjl_event_take_client. */
RRJL_API int32_t rrjl_client_get_objref_async(rrjl_client* c, const char* name, size_t name_len, const char* index,
                                              size_t index_len, int64_t op_id);

/* Object locks. Completion: RRJL_EV_OP with the core's result string ("OK") as the event member. */
RRJL_API int32_t rrjl_client_request_lock_async(rrjl_client* c, int32_t client_lock, int64_t op_id);
RRJL_API int32_t rrjl_client_release_lock_async(rrjl_client* c, int64_t op_id);
/* Monitor locks. The core's lock belongs to the thread that entered it, so each held lock has its own
 * thread, which enters, then waits for rrjl_client_monitor_exit_async (or the client's free) and exits.
 * One lock at a time per client handle. timeout_ms < 0: forever. */
RRJL_API int32_t rrjl_client_monitor_enter_async(rrjl_client* c, int32_t timeout_ms, int64_t op_id);
RRJL_API int32_t rrjl_client_monitor_exit_async(rrjl_client* c, int64_t op_id);
/* Service attributes. Completion: RRJL_EV_OP with elem 0 = a varvalue{string} map. */
RRJL_API int32_t rrjl_client_attributes_async(rrjl_client* c, int64_t op_id);

/* ---- Client wires and pipes ----------------------------------------------------- */

/* Completion: RRJL_EV_OP with an rrjl_wire_connection* from rrjl_event_take_handle. */
RRJL_API int32_t rrjl_wire_connect_async(rrjl_client* c, const char* name, size_t name_len, int64_t op_id);
/* out_value 0 peeks the in value, 1 the out value. Completion: RRJL_EV_OP with elem 0 and the timespec. */
RRJL_API int32_t rrjl_wire_peek_async(rrjl_client* c, const char* name, size_t name_len, int32_t out_value,
                                      int64_t op_id);
RRJL_API int32_t rrjl_wire_poke_async(rrjl_client* c, const char* name, size_t name_len, const rrjl_elem* value,
                                      int64_t op_id);
/* *out is NULL if no value is valid. */
RRJL_API int32_t rrjl_wireconn_in_value(rrjl_wire_connection* c, rrjl_elem** out, int64_t* sec, int32_t* nsec);
RRJL_API int32_t rrjl_wireconn_out_value(rrjl_wire_connection* c, rrjl_elem** out, int64_t* sec, int32_t* nsec);
RRJL_API int32_t rrjl_wireconn_set_out_value(rrjl_wire_connection* c, const rrjl_elem* value);
/* ms < 0: values never expire. */
RRJL_API int32_t rrjl_wireconn_set_lifespan(rrjl_wire_connection* c, int32_t out_value, int32_t ms);
/* Post RRJL_EV_STREAM events with id to q. */
RRJL_API int32_t rrjl_wireconn_set_listener(rrjl_wire_connection* c, rrjl_queue* q, int64_t id);
RRJL_API int32_t rrjl_wireconn_close_async(rrjl_wire_connection* c, rrjl_queue* q, int64_t op_id);
RRJL_API void rrjl_wireconn_free(rrjl_wire_connection* c);

/* index -1: any free index. Completion: RRJL_EV_OP with an rrjl_pipe_endpoint* from rrjl_event_take_handle. */
RRJL_API int32_t rrjl_pipe_connect_async(rrjl_client* c, const char* name, size_t name_len, int32_t index,
                                         int64_t op_id);
/* Completion: RRJL_EV_OP with the packet number as rrjl_event_value. */
RRJL_API int32_t rrjl_pipeep_send_async(rrjl_pipe_endpoint* p, rrjl_queue* q, const rrjl_elem* value, int64_t op_id);
/* *out is NULL if no packet is waiting. */
RRJL_API int32_t rrjl_pipeep_receive(rrjl_pipe_endpoint* p, rrjl_elem** out);
RRJL_API int32_t rrjl_pipeep_available(rrjl_pipe_endpoint* p, int64_t* n);
RRJL_API int32_t rrjl_pipeep_index(rrjl_pipe_endpoint* p);
RRJL_API int32_t rrjl_pipeep_set_listener(rrjl_pipe_endpoint* p, rrjl_queue* q, int64_t id);
/* Ask the peer to ack each packet sent (RRJL_STREAM_PIPE_ACK events to the listener). */
RRJL_API int32_t rrjl_pipeep_set_request_ack(rrjl_pipe_endpoint* p, int32_t ack);
RRJL_API int32_t rrjl_pipeep_close_async(rrjl_pipe_endpoint* p, rrjl_queue* q, int64_t op_id);
RRJL_API void rrjl_pipeep_free(rrjl_pipe_endpoint* p);

/* ---- Services ---------------------------------------------------------------- */

/* Serve a host object of type objtype (qualified) as service name. Requests are posted to q as
 * RRJL_EV_REQUEST with id service_id. */
RRJL_API rrjl_service* rrjl_node_register_service(rrjl_node* n, rrjl_queue* q, const char* name, size_t name_len,
                                                  const char* objtype, size_t objtype_len, int64_t service_id);
RRJL_API int32_t rrjl_service_close(rrjl_service* s);
RRJL_API void rrjl_service_free(rrjl_service* s);
/* The service's discovery attributes: a packed varvalue{string} (NULL: none). */
RRJL_API int32_t rrjl_service_set_attributes(rrjl_service* s, const rrjl_elem* attrs);
/* Lock the object at path (and its children) for user, as if that user had locked it. */
RRJL_API int32_t rrjl_service_request_object_lock(rrjl_service* s, const char* path, size_t path_len,
                                                  const char* user, size_t user_len);
RRJL_API int32_t rrjl_service_release_object_lock(rrjl_service* s, const char* path, size_t path_len,
                                                  const char* user, size_t user_len, int32_t override_);

/* A host object of type objtype (qualified). Its requests are posted to q with id.
 * flags: RRJL_OBJECT_MONITOR_LOCKABLE lets clients monitor-lock it (a native lock). */
#define RRJL_OBJECT_MONITOR_LOCKABLE 1
RRJL_API rrjl_object* rrjl_object_new(rrjl_node* n, rrjl_queue* q, const char* objtype, size_t objtype_len,
                                      int64_t id, int32_t flags);
/* The handle only; the object lives while a service or a parent holds it. */
RRJL_API void rrjl_object_free(rrjl_object* o);
/* Serve child as objref name[index] of parent (index empty for none); child NULL removes it. */
RRJL_API int32_t rrjl_object_set_child(rrjl_object* parent, const char* name, size_t name_len, const char* index,
                                       size_t index_len, rrjl_object* child);
RRJL_API rrjl_service* rrjl_node_register_service_object(rrjl_node* n, const char* name, size_t name_len,
                                                         rrjl_object* o);
/* Send event name to every client of the object; args in parameter order. */
RRJL_API int32_t rrjl_object_send_event(rrjl_object* o, const char* name, size_t name_len, rrjl_elem* const* args,
                                        int32_t nargs);
/* Call callback name on the client at endpoint. Completion on q: RRJL_EV_OP with elem 0 = the return value. */
RRJL_API int32_t rrjl_object_callback_call_async(rrjl_object* o, rrjl_queue* q, uint32_t endpoint, const char* name,
                                                 size_t name_len, rrjl_elem* const* args, int32_t nargs,
                                                 int64_t op_id);
/* Wire mode: 1 broadcaster (rrjl_object_wire_set_out_value), 2 unicast receiver (rrjl_object_wire_in_value,
 * with RRJL_EV_STREAM events). Set once, before or after the object is served. */
/* mode 1 broadcaster, 2 unicast receiver, 3 connections (each posted as RRJL_STREAM_WIRE_CONNECTED). */
RRJL_API int32_t rrjl_object_wire_mode(rrjl_object* o, const char* name, size_t name_len, int32_t mode);
/* mode 1 (default) all endpoints together, 2 connections (RRJL_STREAM_PIPE_CONNECTED), 3 broadcaster with
 * backlog (-1: none). Set it before clients connect. */
RRJL_API int32_t rrjl_object_pipe_mode(rrjl_object* o, const char* name, size_t name_len, int32_t mode,
                                       int32_t backlog);
RRJL_API int32_t rrjl_object_wire_set_out_value(rrjl_object* o, const char* name, size_t name_len,
                                                const rrjl_elem* value);
RRJL_API int32_t rrjl_object_wire_in_value(rrjl_object* o, const char* name, size_t name_len, rrjl_elem** out,
                                           int64_t* sec, int32_t* nsec);
RRJL_API int32_t rrjl_object_wire_set_lifespan(rrjl_object* o, const char* name, size_t name_len, int32_t ms);
/* Send value to every connected endpoint of pipe name; *sent = the number of endpoints. */
RRJL_API int32_t rrjl_object_pipe_send(rrjl_object* o, const char* name, size_t name_len, const rrjl_elem* value,
                                       int32_t* sent);
/* A packet from any endpoint, or *out NULL. Packets are announced by RRJL_EV_STREAM events. */
RRJL_API int32_t rrjl_object_pipe_receive(rrjl_object* o, const char* name, size_t name_len, rrjl_elem** out);
RRJL_API int32_t rrjl_object_pipe_available(rrjl_object* o, const char* name, size_t name_len, int64_t* n);

/* ---- Generators ------------------------------------------------------------------ */

/* Call generator function name; args are its parameters without the generator parameter.
 * Completion: RRJL_EV_OP with an rrjl_generator* from rrjl_event_take_handle. */
RRJL_API int32_t rrjl_client_call_generator_async(rrjl_client* c, const char* name, size_t name_len,
                                                  const rrjl_elem* const* args, int32_t nargs, int64_t op_id);
/* param is NULL for a generator without a parameter. Completion: RRJL_EV_OP with elem 0 = the value (absent
 * for void); the error RobotRaconteur.StopIteration at the end. */
RRJL_API int32_t rrjl_generator_next_async(rrjl_generator* g, rrjl_queue* q, const rrjl_elem* param, int64_t op_id);
/* Close (abort 0) or abort (abort 1). Completion: RRJL_EV_OP. */
RRJL_API int32_t rrjl_generator_close_async(rrjl_generator* g, rrjl_queue* q, int32_t abort, int64_t op_id);
RRJL_API void rrjl_generator_free(rrjl_generator* g);
/* Answer a generator function call (kind 3) with a new generator: its Next (kind 5, elem 0 = the parameter),
 * Close (6) and Abort (7) requests are posted to q as RRJL_EV_REQUEST with id. When the core drops the
 * generator, an RRJL_EV_STREAM with value 5 (RRJL_STREAM_GENERATOR_RELEASED) and the same id is posted. */
RRJL_API int32_t rrjl_request_reply_generator(rrjl_request* r, rrjl_queue* q, int64_t id);

/* ---- Memories (numeric element types) ------------------------------------------ */

/* A client of memory name. Each access is one RR request, run on a pool thread. */
RRJL_API rrjl_memory* rrjl_client_memory(rrjl_client* c, const char* name, size_t name_len);
/* Serve memory name of o, holding a copy of data (a numeric array of the element type, column-major) with
 * dims (one for an array memory). The core serves it without the host. */
RRJL_API rrjl_memory* rrjl_object_memory(rrjl_node* n, rrjl_object* o, const char* name, size_t name_len,
                                         const rrjl_elem* data, const uint64_t* dims, int32_t ndims);
RRJL_API void rrjl_memory_free(rrjl_memory* m);
RRJL_API void rrjl_memory_info(const rrjl_memory* m, int32_t* datatype, int32_t* multidim);
/* Completion: RRJL_EV_OP with elem 0 = the dimensions (uint64 array). */
RRJL_API int32_t rrjl_memory_dims_async(rrjl_memory* m, rrjl_queue* q, int64_t op_id);
/* 0-based pos and count of n dimensions. Completion: RRJL_EV_OP with elem 0 = the values, column-major. */
RRJL_API int32_t rrjl_memory_read_async(rrjl_memory* m, rrjl_queue* q, const uint64_t* pos, const uint64_t* count,
                                        int32_t n, int64_t op_id);
/* data holds prod(count) values, column-major. Completion: RRJL_EV_OP. */
RRJL_API int32_t rrjl_memory_write_async(rrjl_memory* m, rrjl_queue* q, const uint64_t* pos, const rrjl_elem* data,
                                         const uint64_t* count, int32_t n, int64_t op_id);

/* Request kinds: 1 property get, 2 property set, 3 function call, 4 client callback, 5 generator next,
 * 6 generator close, 7 generator abort. Arguments are the
 * event's elems: the value for a set, the parameters in order for a function or callback. */
RRJL_API int32_t rrjl_request_kind(const rrjl_request* r);
/* The client endpoint of a service request (for rrjl_object_callback_call_async); 0 for a callback. */
RRJL_API uint32_t rrjl_request_endpoint(const rrjl_request* r);
/* The authenticated user of a service request, or empty. */
RRJL_API void rrjl_request_username(const rrjl_request* r, const char** name, size_t* name_len);
/* Answer the request (once). value may be NULL for a set or a void function. */
RRJL_API int32_t rrjl_request_reply(rrjl_request* r, const rrjl_elem* value);
RRJL_API int32_t rrjl_request_reply_error(rrjl_request* r, const char* name, size_t name_len, const char* msg,
                                          size_t msg_len);
/* With a sub name (may be empty) and a parameter (a varvalue element, or NULL). Names the core knows
 * (e.g. RobotRaconteur.InvalidOperation) are sent as their error codes. */
RRJL_API int32_t rrjl_request_reply_error_detail(rrjl_request* r, const char* name, size_t name_len, const char* msg,
                                                 size_t msg_len, const char* sub, size_t sub_len,
                                                 const rrjl_elem* param);
/* An unanswered request is answered with an error when freed. */
RRJL_API void rrjl_request_free(rrjl_request* r);

/* ---- Node services ----------------------------------------------------------------- */

/* A timer posting RRJL_STREAM_TIMER events with id to q (coalesced). Call rrjl_timer_start. */
RRJL_API rrjl_timer* rrjl_timer_new(rrjl_node* n, rrjl_queue* q, int64_t period_ns, int32_t oneshot, int64_t id);
RRJL_API int32_t rrjl_timer_start(rrjl_timer* t);
RRJL_API int32_t rrjl_timer_stop(rrjl_timer* t);
RRJL_API int32_t rrjl_timer_running(rrjl_timer* t);
/* Stops the timer. */
RRJL_API void rrjl_timer_free(rrjl_timer* t);
/* Post the node's log records to q as RRJL_STREAM_LOG events with id (q NULL: the default, stderr). */
RRJL_API int32_t rrjl_node_set_log_handler(rrjl_node* n, rrjl_queue* q, int64_t id);
RRJL_API int32_t rrjl_node_time(rrjl_node* n, int64_t* sec, int32_t* nsec);
/* A security policy: a password file (the core's PasswordFileUserAuthenticator format) and policies. */
RRJL_API rrjl_security* rrjl_security_new(const char* passwords, size_t passwords_len, const char* const* keys,
                                          const size_t* key_lens, const char* const* values,
                                          const size_t* value_lens, int32_t n);
RRJL_API void rrjl_security_free(rrjl_security* s);
/* As rrjl_node_register_service_object, with a security policy (NULL: none). */
RRJL_API rrjl_service* rrjl_node_register_service_secure(rrjl_node* n, const char* name, size_t name_len,
                                                         rrjl_object* o, rrjl_security* s);

/* ---- Subscriptions and discovery ------------------------------------------------------- */

/* Client connect, disconnect and connect-failure events go to q as RRJL_EV_STREAM with id. */
RRJL_API rrjl_subscription* rrjl_subscribe_service(rrjl_node* n, rrjl_queue* q, const char* const* urls,
                                                   const size_t* url_lens, int32_t nurls, const char* username,
                                                   size_t username_len, const rrjl_elem* credentials, int64_t id);
RRJL_API rrjl_subscription* rrjl_subscribe_service_by_type(rrjl_node* n, rrjl_queue* q, const char* const* types,
                                                           const size_t* type_lens, int32_t ntypes, int64_t id);
/* Fills out with up to cap new client handles (completions of their ops go to q); returns the count. */
RRJL_API int32_t rrjl_subscription_clients(rrjl_subscription* s, rrjl_queue* q, rrjl_client** out, int32_t cap);
/* Completion: RRJL_EV_OP with the client from rrjl_event_take_client. timeout_ms -1: forever. */
RRJL_API int32_t rrjl_subscription_default_client_async(rrjl_subscription* s, rrjl_queue* q, int32_t timeout_ms,
                                                        int64_t op_id);
RRJL_API int32_t rrjl_subscription_close(rrjl_subscription* s);
RRJL_API void rrjl_subscription_free(rrjl_subscription* s);
/* The same for every handle of one client object. */
RRJL_API uint64_t rrjl_client_key(const rrjl_client* c);

RRJL_API rrjl_wire_subscription* rrjl_subscription_wire(rrjl_subscription* s, const char* name, size_t name_len,
                                                        const char* path, size_t path_len);
RRJL_API int32_t rrjl_wiresub_in_value(rrjl_wire_subscription* w, rrjl_elem** out, int64_t* sec, int32_t* nsec);
RRJL_API int32_t rrjl_wiresub_set_out_value_all(rrjl_wire_subscription* w, const rrjl_elem* value);
RRJL_API int32_t rrjl_wiresub_active_count(rrjl_wire_subscription* w);
RRJL_API int32_t rrjl_wiresub_set_lifespan(rrjl_wire_subscription* w, int32_t ms);
RRJL_API int32_t rrjl_wiresub_set_listener(rrjl_wire_subscription* w, rrjl_queue* q, int64_t id);
RRJL_API int32_t rrjl_wiresub_close(rrjl_wire_subscription* w);
RRJL_API void rrjl_wiresub_free(rrjl_wire_subscription* w);

RRJL_API rrjl_pipe_subscription* rrjl_subscription_pipe(rrjl_subscription* s, const char* name, size_t name_len,
                                                        const char* path, size_t path_len);
RRJL_API int32_t rrjl_pipesub_receive(rrjl_pipe_subscription* p, rrjl_elem** out);
RRJL_API int64_t rrjl_pipesub_available(rrjl_pipe_subscription* p);
RRJL_API int32_t rrjl_pipesub_active_count(rrjl_pipe_subscription* p);
RRJL_API int32_t rrjl_pipesub_send_all(rrjl_pipe_subscription* p, const rrjl_elem* value);
RRJL_API int32_t rrjl_pipesub_set_listener(rrjl_pipe_subscription* p, rrjl_queue* q, int64_t id);
RRJL_API int32_t rrjl_pipesub_close(rrjl_pipe_subscription* p);
RRJL_API void rrjl_pipesub_free(rrjl_pipe_subscription* p);

/* Completion: RRJL_EV_OP, member = one line per service: name, root object type, implements (comma), node id,
 * node name, URLs (comma), tab-separated. */
RRJL_API int32_t rrjl_find_service_by_type_async(rrjl_node* n, rrjl_queue* q, const char* type, size_t type_len,
                                                 const char* const* schemes, const size_t* scheme_lens,
                                                 int32_t nschemes, int32_t timeout_ms, int64_t op_id);
/* Completion: RRJL_EV_OP, member = one line per node: node id, node name, URLs (comma), tab-separated. */
RRJL_API int32_t rrjl_find_node_by_name_async(rrjl_node* n, rrjl_queue* q, const char* name, size_t name_len,
                                              const char* const* schemes, const size_t* scheme_lens,
                                              int32_t nschemes, int32_t timeout_ms, int64_t op_id);

/* ---- JSON codec (the core's JsonCodec over packed values) ------------------------------- */

/* A codec for node, also finding the types client pulled (client may be NULL). */
RRJL_API rrjl_json* rrjl_json_new(rrjl_node* n, rrjl_client* c);
RRJL_API void rrjl_json_free(rrjl_json* j);
/* Add a service definition (robdef text) to the codec only; it is verified first. */
RRJL_API int32_t rrjl_json_add_service_def(rrjl_json* j, const char* def, size_t def_len);
/* The dump of a service definition the codec knows (format as rrjl_node_service_def). */
RRJL_API int32_t rrjl_json_service_def(rrjl_json* j, const char* name, size_t name_len, const char** out,
                                       size_t* out_len);
/* Options: 1 use base64, 2 base64 array length threshold, 3 indent, 4 embed service definitions. */
RRJL_API int32_t rrjl_json_set_option(rrjl_json* j, int32_t option, int32_t value);
RRJL_API int32_t rrjl_json_get_option(rrjl_json* j, int32_t option, int32_t* value);
/* document 0: a value; 1: a document with $type. The text is valid until the next call on this thread. */
RRJL_API int32_t rrjl_json_encode(rrjl_json* j, int32_t document, const rrjl_elem* e, const char* type,
                                  size_t type_len, const char** out, size_t* out_len);
RRJL_API rrjl_elem* rrjl_json_decode_value(rrjl_json* j, const char* json, size_t json_len, const char* type,
                                           size_t type_len, const char* name, size_t name_len);
RRJL_API rrjl_elem* rrjl_json_decode_document(rrjl_json* j, const char* json, size_t json_len,
                                              const char** type_out, size_t* type_len);
RRJL_API int32_t rrjl_json_encode_message_element(rrjl_json* j, const rrjl_elem* e, const char** out,
                                                  size_t* out_len);
RRJL_API rrjl_elem* rrjl_json_decode_message_element(rrjl_json* j, const char* json, size_t json_len);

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
