// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Shared definitions of the rrjl implementation. Nothing here calls into the host.
#pragma once

#include "rrjl.h"

#include <RobotRaconteur.h>

#include <boost/thread/mutex.hpp>
#include <boost/thread/condition_variable.hpp>

#include <atomic>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <set>
#include <memory>
#include <string>
#include <vector>

namespace rrjl
{
namespace RR = RobotRaconteur;

typedef RR_INTRUSIVE_PTR<RR::MessageElement> Elem;
typedef RR_SHARED_PTR<RR::RobotRaconteurException> RRErr;

void set_error(const std::string& name, const std::string& msg);
void set_error_from_current_exception();

class DynamicStub;
class DispatchQueue;

// A request the host answers: a service request or a client callback (server.cpp,
// client.cpp). Answered at most once; one never answered is answered with an error by the
// destructor of the subclass.
class Request
{
  public:
    virtual ~Request() = default;
    // 1 get, 2 set, 3 function, 4 callback
    int32_t kind = 0;
    // The client endpoint that sent a service request (0 for a callback).
    uint32_t endpoint = 0;
    // The authenticated user of a service request, or empty.
    std::string username;
    // False if already answered.
    virtual bool answer(const RR_INTRUSIVE_PTR<RR::MessageElement>& value,
                        const RR_SHARED_PTR<RR::RobotRaconteurException>& err) = 0;
};

// One item of the queue: an op completion, an event, a service request or a test item.
struct Event
{
    int32_t kind = 0;
    int64_t id = 0;
    int32_t status = 0;
    std::string err_name, err_msg;
    std::string err_sub; // the error's sub name, if any
    Elem err_param;      // the error's parameter as a varvalue element, if any
    std::string member;
    std::vector<Elem> elems;
    RR_SHARED_PTR<DynamicStub> client; // a connect or objref result
    std::weak_ptr<DispatchQueue> client_queue; // where the client's op completions go
    std::shared_ptr<Request> request;  // a service request or callback; answered with an error if dropped
    // Another handle an op produced (wire connection, pipe endpoint, generator), owned until taken.
    void* handle = nullptr;
    void (*handle_free)(void*) = nullptr;
    int64_t value = 0;                 // an integer result (pipe packet number)
    int64_t ts_sec = 0;                // a timestamp (wire values)
    int32_t ts_nsec = 0;
    std::function<void()> on_pop;      // runs when the host pops the event (coalescing)

    Event() = default;
    Event(const Event&) = delete;
    Event& operator=(const Event&) = delete;
    ~Event()
    {
        if (handle && handle_free)
            handle_free(handle);
    }
    template <typename H>
    void set_handle(H* h)
    {
        handle = h;
        handle_free = [](void* p) { delete static_cast<H*>(p); };
    }

    void set_err(const RR::RobotRaconteurException& e)
    {
        status = -1;
        err_name = e.Error;
        err_msg = e.Message;
        err_sub = e.ErrorSubName;
        if (e.ErrorParam)
        {
            try
            {
                // a plain varvalue (numbers, strings, maps and lists of them) packs without a node
                err_param = RR::CreateMessageElement(
                    "errorparam", RR::detail::packing::PackVarType(e.ErrorParam, NULL));
            }
            catch (...)
            {}
        }
    }
};

// RR threads post; the host pops (CLAUDE.md D2). Model: robotraconteur_lua dispatch.hpp.
class DispatchQueue
{
  public:
    DispatchQueue(rrjl_wake_fn wake, void* wake_arg) : wake_(wake), wake_arg_(wake_arg) {}

    // Thread-safe. False (and the event destroyed) if the queue is closed.
    bool post(std::unique_ptr<Event> ev);
    // Host thread. The oldest event, or null.
    std::unique_ptr<Event> pop();
    // Thread-safe. Refuse later posts, stop waking, destroy queued events.
    void close();
    uint64_t posted_total();
    uint64_t size();

  private:
    boost::mutex m_;
    std::deque<std::unique_ptr<Event> > events_;
    bool closed_ = false;
    uint64_t posted_total_ = 0;
    rrjl_wake_fn wake_;
    void* wake_arg_;
};

typedef std::shared_ptr<DispatchQueue> QueuePtr;
typedef std::weak_ptr<DispatchQueue> QueueWeak;

// Post a completion of an async op. Never throws.
void post_op(const QueueWeak& q, int64_t op_id, std::unique_ptr<Event> ev, const RRErr& err);

// A copy of src named name, keeping its type name, metadata and number. Elements the host
// passes in may be shared, so they are never renamed in place.
inline Elem named_copy(const std::string& name, const Elem& src)
{
    Elem e = RR::CreateMessageElement(name, src->GetData());
    e->ElementTypeName = src->ElementTypeName;
    e->MetaData = src->MetaData;
    e->ElementNumber = src->ElementNumber;
    return e;
}

// The tab-separated dump of a service definition (defs.cpp), named types resolved through defs,
// then node and client.
std::string dump_service_def(const RR_SHARED_PTR<RR::ServiceDefinition>& def,
                             const RR_SHARED_PTR<RR::RobotRaconteurNode>& node, const RR_SHARED_PTR<RR::RRObject>& client,
                             const std::vector<RR_SHARED_PTR<RR::ServiceDefinition> >& defs);
// Return s through (out, out_len), valid until the next call on this thread. Returns 0.
int32_t emit(const std::string& s, const char** out, size_t* out_len);

// Type information of a TypeDefinition.
void fill_typeinfo(const RR_SHARED_PTR<RR::TypeDefinition>& t, rrjl_typeinfo* out);

// Find a member by name in an object definition; throws MemberNotFoundException.
RR_SHARED_PTR<RR::MemberDefinition> find_member(const RR_SHARED_PTR<RR::ServiceEntryDefinition>& def,
                                                const std::string& name);

// Factories that create the dynamic stubs and skels (client.cpp, server.cpp).
class StubFactory : public virtual RR::ServiceFactory
{
  public:
    explicit StubFactory(const std::string& defstring);
    std::string GetServiceName() RR_OVERRIDE;
    std::string DefString() RR_OVERRIDE;
    RR_SHARED_PTR<RR::ServiceDefinition> ServiceDef() RR_OVERRIDE;
    RR_SHARED_PTR<RR::StructureStub> FindStructureStub(boost::string_ref s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList> PackStructure(
        const RR_INTRUSIVE_PTR<RR::RRStructure>& s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::RRValue> UnpackStructure(
        const RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList>& s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList> PackPodArray(
        const RR_INTRUSIVE_PTR<RR::RRPodBaseArray>& s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::RRPodBaseArray> UnpackPodArray(
        const RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList>& s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList> PackPodMultiDimArray(
        const RR_INTRUSIVE_PTR<RR::RRPodBaseMultiDimArray>& s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::RRPodBaseMultiDimArray> UnpackPodMultiDimArray(
        const RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList>& s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList> PackNamedArray(
        const RR_INTRUSIVE_PTR<RR::RRNamedBaseArray>& s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::RRNamedBaseArray> UnpackNamedArray(
        const RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList>& s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList> PackNamedMultiDimArray(
        const RR_INTRUSIVE_PTR<RR::RRNamedBaseMultiDimArray>& s) RR_OVERRIDE;
    RR_INTRUSIVE_PTR<RR::RRNamedBaseMultiDimArray> UnpackNamedMultiDimArray(
        const RR_INTRUSIVE_PTR<RR::MessageElementNestedElementList>& s) RR_OVERRIDE;
    RR_SHARED_PTR<RR::ServiceStub> CreateStub(boost::string_ref objecttype, boost::string_ref path,
                                              const RR_SHARED_PTR<RR::ClientContext>& context) RR_OVERRIDE;
    RR_SHARED_PTR<RR::ServiceSkel> CreateSkel(boost::string_ref objecttype, boost::string_ref path,
                                              const RR_SHARED_PTR<RR::RRObject>& obj,
                                              const RR_SHARED_PTR<RR::ServerContext>& context) RR_OVERRIDE;
    void DownCastAndThrowException(RR::RobotRaconteurException& exp) RR_OVERRIDE { throw exp; }
    RR_SHARED_PTR<RR::RobotRaconteurException> DownCastException(
        const RR_SHARED_PTR<RR::RobotRaconteurException>& exp) RR_OVERRIDE
    {
        return exp;
    }

  private:
    std::string defstring_;
    RR_SHARED_PTR<RR::ServiceDefinition> def_;
};

class DynamicStubFactory : public virtual RR::DynamicServiceFactory
{
  public:
    RR_SHARED_PTR<RR::ServiceFactory> CreateServiceFactory(boost::string_ref def) RR_OVERRIDE;
    std::vector<RR_SHARED_PTR<RR::ServiceFactory> > CreateServiceFactories(
        const std::vector<std::string>& defs) RR_OVERRIDE;
};

// A ServiceStub for any object type, driven by its ServiceEntryDefinition.
class DynamicStub : public virtual RR::ServiceStub
{
  public:
    DynamicStub(boost::string_ref path, const RR_SHARED_PTR<RR::ServiceEntryDefinition>& type,
                const RR_SHARED_PTR<RR::ClientContext>& c)
        : ServiceStub(path, c), objtype(type), type_name(type->ResolveQualifiedName())
    {}

    RR_SHARED_PTR<RR::ServiceEntryDefinition> objtype;
    std::string type_name;

    void DispatchEvent(const RR_INTRUSIVE_PTR<RR::MessageEntry>& m) RR_OVERRIDE;
    std::string RRType() RR_OVERRIDE { return type_name; }
    void RRInitStub() RR_OVERRIDE {}

    RR_INTRUSIVE_PTR<RR::MessageEntry> CallbackCall(const RR_INTRUSIVE_PTR<RR::MessageEntry>& m) RR_OVERRIDE;
    RR_SHARED_PTR<RR::PipeClientBase> RRGetPipeClient(boost::string_ref membername) RR_OVERRIDE;
    RR_SHARED_PTR<RR::WireClientBase> RRGetWireClient(boost::string_ref membername) RR_OVERRIDE;
    void DispatchPipeMessage(const RR_INTRUSIVE_PTR<RR::MessageEntry>& m) RR_OVERRIDE;
    void DispatchWireMessage(const RR_INTRUSIVE_PTR<RR::MessageEntry>& m) RR_OVERRIDE;
    void RRClose() RR_OVERRIDE;

    // Events and callback requests of this stub go to q, with id listener_id.
    void enable_events(const QueuePtr& q, int64_t listener_id);

    RR_SHARED_PTR<RR::WireClient<Elem> > wire(const std::string& name);
    RR_SHARED_PTR<RR::PipeClient<Elem> > pipe(const std::string& name);

  private:
    void init_streams();
    boost::mutex m_;
    QueueWeak events_queue_;
    int64_t listener_id_ = 0;
    bool streams_ready_ = false;
    std::map<std::string, RR_SHARED_PTR<RR::WireClient<Elem> > > wires_;
    std::map<std::string, RR_SHARED_PTR<RR::PipeClient<Elem> > > pipes_;
};

class HostSkel;

// The host object a service serves (server.cpp). Requests go to queue with id service_id.
class HostServiceObject : public RR::RRObject
{
  public:
    HostServiceObject(const RR_SHARED_PTR<RR::ServiceEntryDefinition>& t, const QueuePtr& q, int64_t id)
        : type(t), type_name(t->ResolveQualifiedName()), queue(q), service_id(id)
    {}
    std::string RRType() RR_OVERRIDE { return type_name; }

    RR_SHARED_PTR<RR::ServiceEntryDefinition> type;
    std::string type_name;
    QueueWeak queue;
    int64_t service_id;

    // Objref registry (CLAUDE.md D5): GetSubObj answers on a pool thread from here.
    void set_child(const std::string& name, const std::string& index, const RR_SHARED_PTR<HostServiceObject>& c);
    RR_SHARED_PTR<HostServiceObject> child(const std::string& name, const std::string& index);

    // Skels serving this object (one per service context that reached it).
    void add_skel(const RR_SHARED_PTR<HostSkel>& s);
    std::vector<RR_SHARED_PTR<HostSkel> > skels();

    // Wires and pipes of this object (streams.cpp), created on first use.
    std::shared_ptr<struct WireMember> wire(const std::string& name);
    std::shared_ptr<struct PipeMember> pipe(const std::string& name);
    void shutdown_streams();

    // Memories of this object (memory.cpp), served by the core without the host.
    void set_memory(const std::string& name, const std::shared_ptr<struct MemoryAccess>& m);
    std::shared_ptr<struct MemoryAccess> memory(const std::string& name);

  private:
    boost::mutex m_;
    std::map<std::string, RR_SHARED_PTR<HostServiceObject> > children_;
    std::vector<RR_WEAK_PTR<HostSkel> > skels_;
    std::map<std::string, std::shared_ptr<struct WireMember> > wires_;
    std::map<std::string, std::shared_ptr<struct PipeMember> > pipes_;
    std::map<std::string, std::shared_ptr<struct MemoryAccess> > memories_;
};

// A host object clients may monitor-lock. The core finds the interface with a dynamic_cast, so
// lockability is a class. The lock is native, held between a client's MonitorEnter and
// MonitorExit (the core calls both from its own monitor thread).
class HostMonitorObject : public HostServiceObject, public RR::IRobotRaconteurMonitorObject
{
  public:
    using HostServiceObject::HostServiceObject;
    void RobotRaconteurMonitorEnter() RR_OVERRIDE { RobotRaconteurMonitorEnter(-1); }
    void RobotRaconteurMonitorEnter(int32_t timeout) RR_OVERRIDE;
    void RobotRaconteurMonitorExit() RR_OVERRIDE;

  private:
    boost::mutex monitor_m_;
    boost::condition_variable monitor_cv_;
    bool monitor_held_ = false;
};

RR_SHARED_PTR<RR::ServiceSkel> create_host_skel(boost::string_ref path, const RR_SHARED_PTR<RR::RRObject>& obj,
                                                const RR_SHARED_PTR<RR::ServerContext>& context);

} // namespace rrjl

// The opaque handles of rrjl.h.
struct rrjl_queue
{
    rrjl::QueuePtr q;
};
struct rrjl_event
{
    std::unique_ptr<rrjl::Event> ev;
};
struct rrjl_elem
{
    rrjl::Elem e;
};
struct rrjl_node
{
    RR_SHARED_PTR<RobotRaconteur::RobotRaconteurNode> node;
    RR_SHARED_PTR<RobotRaconteur::TcpTransport> tcp;
    RR_SHARED_PTR<RobotRaconteur::IntraTransport> intra;
    RR_SHARED_PTR<RobotRaconteur::LocalTransport> local;
};
namespace rrjl
{
// A held monitor lock. The core's monitor lock belongs to the thread that entered it
// (ClientContext::MonitorEnter locks the stub's mutex), so one thread enters, waits for the
// exit request, and exits.
struct MonitorHold
{
    boost::mutex m;
    boost::condition_variable cv;
    bool exit = false;
    int64_t exit_op = 0; // 0: nobody waits (the client was freed)
};
} // namespace rrjl

struct rrjl_client
{
    RR_SHARED_PTR<rrjl::DynamicStub> stub;
    rrjl::QueueWeak queue; // where completions of this client's ops go
    std::shared_ptr<rrjl::MonitorHold> monitor;
    ~rrjl_client();
};
struct rrjl_request
{
    std::shared_ptr<rrjl::Request> r;
};
struct rrjl_service
{
    RR_WEAK_PTR<RobotRaconteur::RobotRaconteurNode> node;
    std::string name;
};
struct rrjl_object
{
    RR_SHARED_PTR<rrjl::HostServiceObject> obj;
};

#define RRJL_TRY try
#define RRJL_CATCH(ret)                                                                                                \
    catch (...)                                                                                                        \
    {                                                                                                                  \
        rrjl::set_error_from_current_exception();                                                                      \
        return ret;                                                                                                    \
    }
