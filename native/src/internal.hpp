// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Shared definitions of the rrjl implementation. Nothing here calls into the host.
#pragma once

#include "rrjl.h"

#include <RobotRaconteur.h>

#include <boost/thread/mutex.hpp>

#include <atomic>
#include <cstdint>
#include <deque>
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
class Request;
class DispatchQueue;

// One item of the queue: an op completion, an event, a service request or a test item.
struct Event
{
    int32_t kind = 0;
    int64_t id = 0;
    int32_t status = 0;
    std::string err_name, err_msg;
    std::string member;
    std::vector<Elem> elems;
    RR_SHARED_PTR<DynamicStub> client; // a connect result
    std::weak_ptr<DispatchQueue> client_queue; // where the client's op completions go
    std::shared_ptr<Request> request;  // a service request; answered with an error if dropped

    void set_err(const RR::RobotRaconteurException& e)
    {
        status = -1;
        err_name = e.Error;
        err_msg = e.Message;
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

    void enable_events(const QueuePtr& q, int64_t listener_id);

  private:
    boost::mutex m_;
    QueueWeak events_queue_;
    int64_t listener_id_ = 0;
};

// The host object a service serves (server.cpp).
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
};
struct rrjl_client
{
    RR_SHARED_PTR<rrjl::DynamicStub> stub;
    rrjl::QueueWeak queue; // where completions of this client's ops go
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

#define RRJL_TRY try
#define RRJL_CATCH(ret)                                                                                                \
    catch (...)                                                                                                        \
    {                                                                                                                  \
        rrjl::set_error_from_current_exception();                                                                      \
        return ret;                                                                                                    \
    }
