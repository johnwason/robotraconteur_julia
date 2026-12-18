// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Nodes, the dynamic stub factory, and the client API. Model: robotraconteur_lua
// rr_lua_core/src/client.cpp and context.cpp. Every client operation is async; its
// completion is posted to a queue (CLAUDE.md D2, D3).
#include "internal.hpp"

#include <boost/thread/condition_variable.hpp>

using namespace RobotRaconteur;

namespace rrjl
{
namespace
{
[[noreturn]] void not_used() { throw ServiceException("not used by the Julia binding (dynamic types)"); }

int32_t member_kind(const RR_SHARED_PTR<MemberDefinition>& m)
{
    if (RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(m))
        return 1;
    if (RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(m))
        return 2;
    if (RR_DYNAMIC_POINTER_CAST<EventDefinition>(m))
        return 3;
    if (RR_DYNAMIC_POINTER_CAST<ObjRefDefinition>(m))
        return 4;
    if (RR_DYNAMIC_POINTER_CAST<PipeDefinition>(m))
        return 5;
    if (RR_DYNAMIC_POINTER_CAST<CallbackDefinition>(m))
        return 6;
    if (RR_DYNAMIC_POINTER_CAST<WireDefinition>(m))
        return 7;
    if (RR_DYNAMIC_POINTER_CAST<MemoryDefinition>(m))
        return 8;
    return 0;
}

const std::vector<RR_SHARED_PTR<TypeDefinition> >* member_params(const RR_SHARED_PTR<MemberDefinition>& m)
{
    if (RR_SHARED_PTR<FunctionDefinition> f = RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(m))
        return &f->Parameters;
    if (RR_SHARED_PTR<EventDefinition> e = RR_DYNAMIC_POINTER_CAST<EventDefinition>(m))
        return &e->Parameters;
    if (RR_SHARED_PTR<CallbackDefinition> c = RR_DYNAMIC_POINTER_CAST<CallbackDefinition>(m))
        return &c->Parameters;
    return nullptr;
}

RR_SHARED_PTR<TypeDefinition> member_type(const RR_SHARED_PTR<MemberDefinition>& m, int32_t which)
{
    if (which < 0)
    {
        if (RR_SHARED_PTR<PropertyDefinition> p = RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(m))
            return p->Type;
        if (RR_SHARED_PTR<FunctionDefinition> f = RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(m))
            return f->ReturnType;
        if (RR_SHARED_PTR<CallbackDefinition> c = RR_DYNAMIC_POINTER_CAST<CallbackDefinition>(m))
            return c->ReturnType;
        throw InvalidArgumentException("member '" + m->Name + "' has no value type");
    }
    const std::vector<RR_SHARED_PTR<TypeDefinition> >* ps = member_params(m);
    if (!ps || static_cast<size_t>(which) >= ps->size())
        throw InvalidArgumentException("member '" + m->Name + "' has no parameter " + std::to_string(which));
    return (*ps)[which];
}

std::string str(const char* p, size_t n) { return std::string(p, n); }

RR_SHARED_PTR<DynamicStub> live_stub(rrjl_client* c)
{
    if (!c->stub)
        throw InvalidOperationException("client is closed");
    return c->stub;
}

int32_t timeout_of(const RR_SHARED_PTR<DynamicStub>& s)
{
    return static_cast<int32_t>(s->RRGetNode()->GetRequestTimeout());
}

// Send req; post the completion with the response element named result (or none) to q.
void request_async(const RR_SHARED_PTR<DynamicStub>& s, const QueueWeak& q, const RR_INTRUSIVE_PTR<MessageEntry>& req,
                   const char* result, int64_t op_id)
{
    std::string result_name = result ? result : "";
    s->AsyncProcessRequest(
        req,
        [q, op_id, result_name](const RR_INTRUSIVE_PTR<MessageEntry>& res, const RRErr& err) {
            std::unique_ptr<Event> ev(new Event());
            if (!err && res && !result_name.empty())
            {
                try
                {
                    Elem e;
                    if (res->TryFindElement(result_name, e))
                        ev->elems.push_back(e);
                }
                catch (...)
                {}
            }
            post_op(q, op_id, std::move(ev), err);
        },
        timeout_of(s));
}
} // namespace

// ---- StubFactory

StubFactory::StubFactory(const std::string& defstring) : defstring_(defstring)
{
    def_ = RR_MAKE_SHARED<ServiceDefinition>();
    def_->FromString(defstring);
}

std::string StubFactory::GetServiceName() { return def_->Name; }
std::string StubFactory::DefString() { return defstring_; }
RR_SHARED_PTR<ServiceDefinition> StubFactory::ServiceDef() { return def_; }
RR_SHARED_PTR<StructureStub> StubFactory::FindStructureStub(boost::string_ref) { not_used(); }
RR_INTRUSIVE_PTR<MessageElementNestedElementList> StubFactory::PackStructure(const RR_INTRUSIVE_PTR<RRStructure>&)
{
    not_used();
}
RR_INTRUSIVE_PTR<RRValue> StubFactory::UnpackStructure(const RR_INTRUSIVE_PTR<MessageElementNestedElementList>&)
{
    not_used();
}
RR_INTRUSIVE_PTR<MessageElementNestedElementList> StubFactory::PackPodArray(const RR_INTRUSIVE_PTR<RRPodBaseArray>&)
{
    not_used();
}
RR_INTRUSIVE_PTR<RRPodBaseArray> StubFactory::UnpackPodArray(const RR_INTRUSIVE_PTR<MessageElementNestedElementList>&)
{
    not_used();
}
RR_INTRUSIVE_PTR<MessageElementNestedElementList> StubFactory::PackPodMultiDimArray(
    const RR_INTRUSIVE_PTR<RRPodBaseMultiDimArray>&)
{
    not_used();
}
RR_INTRUSIVE_PTR<RRPodBaseMultiDimArray> StubFactory::UnpackPodMultiDimArray(
    const RR_INTRUSIVE_PTR<MessageElementNestedElementList>&)
{
    not_used();
}
RR_INTRUSIVE_PTR<MessageElementNestedElementList> StubFactory::PackNamedArray(const RR_INTRUSIVE_PTR<RRNamedBaseArray>&)
{
    not_used();
}
RR_INTRUSIVE_PTR<RRNamedBaseArray> StubFactory::UnpackNamedArray(
    const RR_INTRUSIVE_PTR<MessageElementNestedElementList>&)
{
    not_used();
}
RR_INTRUSIVE_PTR<MessageElementNestedElementList> StubFactory::PackNamedMultiDimArray(
    const RR_INTRUSIVE_PTR<RRNamedBaseMultiDimArray>&)
{
    not_used();
}
RR_INTRUSIVE_PTR<RRNamedBaseMultiDimArray> StubFactory::UnpackNamedMultiDimArray(
    const RR_INTRUSIVE_PTR<MessageElementNestedElementList>&)
{
    not_used();
}

RR_SHARED_PTR<ServiceStub> StubFactory::CreateStub(boost::string_ref type, boost::string_ref path,
                                                   const RR_SHARED_PTR<ClientContext>& context)
{
    boost::tuple<boost::string_ref, boost::string_ref> res = SplitQualifiedName(type);
    std::string servicetype = res.get<0>().to_string();
    std::string objecttype = res.get<1>().to_string();
    if (servicetype != GetServiceName())
        return context->GetNode()->GetServiceType(servicetype)->CreateStub(type, path, context);
    for (const RR_SHARED_PTR<ServiceEntryDefinition>& e : def_->Objects)
        if (e->Name == objecttype)
        {
            RR_SHARED_PTR<DynamicStub> o = RR_MAKE_SHARED<DynamicStub>(path, e, context);
            o->RRInitStub();
            return o;
        }
    throw ServiceException("unknown object type " + type.to_string());
}

RR_SHARED_PTR<ServiceSkel> StubFactory::CreateSkel(boost::string_ref, boost::string_ref path,
                                                   const RR_SHARED_PTR<RRObject>& obj,
                                                   const RR_SHARED_PTR<ServerContext>& context)
{
    return create_host_skel(path, obj, context);
}

RR_SHARED_PTR<ServiceFactory> DynamicStubFactory::CreateServiceFactory(boost::string_ref def)
{
    return RR_MAKE_SHARED<StubFactory>(def.to_string());
}

std::vector<RR_SHARED_PTR<ServiceFactory> > DynamicStubFactory::CreateServiceFactories(
    const std::vector<std::string>& defs)
{
    std::vector<RR_SHARED_PTR<ServiceFactory> > out;
    for (const std::string& d : defs)
        out.push_back(RR_MAKE_SHARED<StubFactory>(d));
    return out;
}

// ---- DynamicStub

void DynamicStub::enable_events(const QueuePtr& q, int64_t listener_id)
{
    boost::mutex::scoped_lock lock(m_);
    events_queue_ = q;
    listener_id_ = listener_id;
}

void DynamicStub::DispatchEvent(const RR_INTRUSIVE_PTR<MessageEntry>& m)
{
    QueuePtr q;
    int64_t id;
    {
        boost::mutex::scoped_lock lock(m_);
        q = events_queue_.lock();
        id = listener_id_;
    }
    if (!q)
        return; // nobody listens
    std::unique_ptr<Event> ev(new Event());
    ev->kind = RRJL_EV_EVENT;
    ev->id = id;
    ev->member = m->MemberName.str().to_string();
    RR_SHARED_PTR<EventDefinition> def = RR_DYNAMIC_POINTER_CAST<EventDefinition>(find_member(objtype, ev->member));
    if (!def)
        return;
    for (const RR_SHARED_PTR<TypeDefinition>& p : def->Parameters)
    {
        Elem e;
        m->TryFindElement(p->Name, e);
        ev->elems.push_back(e);
    }
    q->post(std::move(ev));
}

// A callback the service calls on this client. The core wants the reply from CallbackCall
// on its pool thread, so that thread waits, bounded by the request timeout (CLAUDE.md D5).
class CallbackRequest : public Request
{
  public:
    CallbackRequest() { kind = 4; }
    ~CallbackRequest() override
    {
        answer(Elem(), RR_MAKE_SHARED<OperationAbortedException>("the callback was dropped before the host answered"));
    }

    bool answer(const Elem& value, const RRErr& err) override
    {
        boost::mutex::scoped_lock lock(m_);
        if (done_)
            return false;
        done_ = true;
        value_ = value;
        err_ = err;
        cv_.notify_all();
        return true;
    }

    // False on timeout.
    bool wait(uint32_t ms, Elem& value, RRErr& err)
    {
        boost::mutex::scoped_lock lock(m_);
        boost::posix_time::ptime deadline =
            boost::posix_time::microsec_clock::universal_time() + boost::posix_time::milliseconds(ms);
        while (!done_)
            if (!cv_.timed_wait(lock, deadline))
                break;
        if (!done_)
        {
            done_ = true; // a late answer is refused
            return false;
        }
        value = value_;
        err = err_;
        return true;
    }

  private:
    boost::mutex m_;
    boost::condition_variable cv_;
    bool done_ = false;
    Elem value_;
    RRErr err_;
};

RR_INTRUSIVE_PTR<MessageEntry> DynamicStub::CallbackCall(const RR_INTRUSIVE_PTR<MessageEntry>& m)
{
    std::string name = m->MemberName.str().to_string();
    RR_SHARED_PTR<CallbackDefinition> def = RR_DYNAMIC_POINTER_CAST<CallbackDefinition>(find_member(objtype, name));
    if (!def)
        throw MemberNotFoundException("'" + name + "' is not a callback");
    QueuePtr q;
    int64_t id;
    {
        boost::mutex::scoped_lock lock(m_);
        q = events_queue_.lock();
        id = listener_id_;
    }
    if (!q)
        throw InvalidOperationException("callback '" + name + "' is not set");
    std::shared_ptr<CallbackRequest> req = std::make_shared<CallbackRequest>();
    {
        std::unique_ptr<Event> ev(new Event());
        ev->kind = RRJL_EV_REQUEST;
        ev->id = id;
        ev->member = name;
        for (const RR_SHARED_PTR<TypeDefinition>& p : def->Parameters)
        {
            Elem e;
            m->TryFindElement(p->Name, e);
            ev->elems.push_back(e);
        }
        ev->request = req;
        if (!q->post(std::move(ev)))
            throw InvalidOperationException("the client's queue is closed");
    }
    Elem value;
    RRErr err;
    if (!req->wait(RRGetNode()->GetRequestTimeout(), value, err))
        throw RequestTimeoutException("callback '" + name + "' timed out in the host");
    if (err)
        throw *err;
    RR_INTRUSIVE_PTR<MessageEntry> ret = CreateMessageEntry(MessageEntryType_CallbackCallRet, name);
    ret->ServicePath = m->ServicePath;
    ret->RequestID = m->RequestID;
    if (def->ReturnType->Type != DataTypes_void_t)
    {
        if (!value)
            throw InvalidOperationException("callback '" + name + "' returned no value");
        ret->AddElement(named_copy("return", value));
    }
    else
        ret->AddElement("return", ScalarToRRArray<int32_t>(0));
    return ret;
}

} // namespace rrjl

using namespace rrjl;

extern "C" {

// ---- nodes

rrjl_node* rrjl_node_new(const char* name, size_t name_len)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<RobotRaconteurNode> node = RR_MAKE_SHARED<RobotRaconteurNode>();
        if (name_len > 0)
            node->SetNodeName(boost::string_ref(name, name_len));
        node->SetDynamicServiceFactory(RR_MAKE_SHARED<DynamicStubFactory>());
        node->Init();
        // Transports; discovery stays off (no EnableNodeDiscoveryListening, no announce).
        RR_SHARED_PTR<TcpTransport> tcp = RR_MAKE_SHARED<TcpTransport>(node);
        node->RegisterTransport(tcp);
        RR_SHARED_PTR<LocalTransport> local = RR_MAKE_SHARED<LocalTransport>(node);
        node->RegisterTransport(local);
        RR_SHARED_PTR<IntraTransport> intra = RR_MAKE_SHARED<IntraTransport>(node);
        intra->StartClient();
        node->RegisterTransport(intra);
        rrjl_node* n = new rrjl_node();
        n->node = node;
        n->tcp = tcp;
        n->intra = intra;
        n->local = local;
        return n;
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_node_set_request_timeout(rrjl_node* n, uint32_t ms)
{
    RRJL_TRY
    {
        n->node->SetRequestTimeout(ms);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_node_set_log_level(rrjl_node* n, const char* level, size_t level_len)
{
    RRJL_TRY
    {
        n->node->SetLogLevelFromString(boost::string_ref(level, level_len));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_node_start_tcp_server(rrjl_node* n, int32_t port, int32_t localhost_only)
{
    RRJL_TRY
    {
        n->tcp->StartServer(port, localhost_only != 0);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_node_start_intra_server(rrjl_node* n)
{
    RRJL_TRY
    {
        n->intra->StartServer();
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_node_start_local_server(rrjl_node* n)
{
    RRJL_TRY
    {
        std::string name = n->node->NodeName();
        if (name.empty())
            throw InvalidOperationException("a local server needs a node with a name");
        n->local->StartServerAsNodeName(name);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_node_enable_local_discovery(rrjl_node* n)
{
    RRJL_TRY
    {
        n->local->EnableNodeDiscoveryListening();
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_node_register_service_type(rrjl_node* n, const char* def, size_t def_len)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<StubFactory> f = RR_MAKE_SHARED<StubFactory>(str(def, def_len));
        // Verify against the types the node already has (imports resolve there), as the
        // client does for pulled types.
        std::vector<RR_SHARED_PTR<ServiceDefinition> > defs;
        for (const std::string& name : n->node->GetRegisteredServiceTypes())
            if (name != f->GetServiceName())
                defs.push_back(n->node->GetServiceType(name)->ServiceDef());
        defs.push_back(f->ServiceDef());
        VerifyServiceDefinitions(defs);
        n->node->RegisterServiceType(f);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_node_shutdown(rrjl_node* n)
{
    RRJL_TRY
    {
        n->node->Shutdown();
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_node_free(rrjl_node* n) { delete n; }

// ---- clients

int32_t rrjl_connect_async(rrjl_node* n, rrjl_queue* qh, const char* url, size_t url_len, const char* username,
                           size_t username_len, const rrjl_elem* credentials, int64_t op_id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        RR_INTRUSIVE_PTR<RRMap<std::string, RRValue> > cred;
        if (credentials && credentials->e)
            cred = n->node->UnpackMapType<std::string, RRValue>(credentials->e->CastDataToNestedList());
        n->node->AsyncConnectService(
            boost::string_ref(url, url_len), boost::string_ref(username, username_len), cred, NULL, "",
            [q, op_id](const RR_SHARED_PTR<RRObject>& obj, const RRErr& err) {
                std::unique_ptr<Event> ev(new Event());
                ev->client_queue = q;
                RRErr e = err;
                if (!e)
                {
                    ev->client = RR_DYNAMIC_POINTER_CAST<DynamicStub>(obj);
                    if (!ev->client)
                        e = RR_MAKE_SHARED<ServiceException>("the connected object is not a dynamic stub");
                }
                post_op(q, op_id, std::move(ev), e);
            },
            static_cast<int32_t>(n->node->GetRequestTimeout()));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_disconnect_async(rrjl_client* c, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        QueueWeak q = c->queue;
        s->RRGetNode()->AsyncDisconnectService(s, [q, op_id]() { post_op(q, op_id, nullptr, RRErr()); });
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_client_free(rrjl_client* c) { delete c; }


rrjl_client::~rrjl_client()
{
    if (std::shared_ptr<rrjl::MonitorHold> hold = monitor)
    {
        boost::mutex::scoped_lock lock(hold->m);
        hold->exit = true; // the monitor thread exits the lock; nobody waits for it
        hold->cv.notify_all();
    }
}

int32_t rrjl_client_type(rrjl_client* c, const char** name, size_t* name_len)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        *name = s->type_name.data();
        *name_len = s->type_name.size();
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_member_kind(rrjl_client* c, const char* name, size_t name_len, int32_t* kind)
{
    RRJL_TRY
    {
        *kind = member_kind(find_member(live_stub(c)->objtype, str(name, name_len)));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_member_nparams(rrjl_client* c, const char* name, size_t name_len, int32_t* n)
{
    RRJL_TRY
    {
        const std::vector<RR_SHARED_PTR<TypeDefinition> >* ps =
            member_params(find_member(live_stub(c)->objtype, str(name, name_len)));
        if (!ps)
            throw InvalidArgumentException("member '" + str(name, name_len) + "' has no parameters");
        *n = static_cast<int32_t>(ps->size());
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_member_type(rrjl_client* c, const char* name, size_t name_len, int32_t which,
                                rrjl_typeinfo* out)
{
    RRJL_TRY
    {
        fill_typeinfo(member_type(find_member(live_stub(c)->objtype, str(name, name_len)), which), out);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_get_property_async(rrjl_client* c, const char* name, size_t name_len, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        std::string n = str(name, name_len);
        if (!RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(find_member(s->objtype, n)))
            throw MemberNotFoundException("'" + n + "' is not a property");
        request_async(s, c->queue, CreateMessageEntry(MessageEntryType_PropertyGetReq, n), "value", op_id);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_set_property_async(rrjl_client* c, const char* name, size_t name_len, const rrjl_elem* value,
                                       int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        std::string n = str(name, name_len);
        if (!RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(find_member(s->objtype, n)))
            throw MemberNotFoundException("'" + n + "' is not a property");
        RR_INTRUSIVE_PTR<MessageEntry> req = CreateMessageEntry(MessageEntryType_PropertySetReq, n);
        req->AddElement(named_copy("value", value->e));
        request_async(s, c->queue, req, nullptr, op_id);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_call_function_async(rrjl_client* c, const char* name, size_t name_len,
                                        const rrjl_elem* const* args, int32_t nargs, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        std::string n = str(name, name_len);
        RR_SHARED_PTR<FunctionDefinition> f = RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(find_member(s->objtype, n));
        if (!f)
            throw MemberNotFoundException("'" + n + "' is not a function");
        if (f->IsGenerator())
            throw InvalidOperationException("generator functions are not supported yet");
        if (nargs != static_cast<int32_t>(f->Parameters.size()))
            throw InvalidArgumentException("function '" + n + "' takes " + std::to_string(f->Parameters.size()) +
                                           " arguments, got " + std::to_string(nargs));
        RR_INTRUSIVE_PTR<MessageEntry> req = CreateMessageEntry(MessageEntryType_FunctionCallReq, n);
        for (int32_t i = 0; i < nargs; i++)
            req->AddElement(named_copy(f->Parameters[i]->Name, args[i]->e));
        bool is_void = f->ReturnType->Type == DataTypes_void_t;
        request_async(s, c->queue, req, is_void ? nullptr : "return", op_id);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_get_objref_async(rrjl_client* c, const char* name, size_t name_len, const char* index,
                                     size_t index_len, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        std::string n = str(name, name_len);
        if (!RR_DYNAMIC_POINTER_CAST<ObjRefDefinition>(find_member(s->objtype, n)))
            throw MemberNotFoundException("'" + n + "' is not an objref");
        QueueWeak q = c->queue;
        auto h = [q, op_id](const RR_SHARED_PTR<RRObject>& obj, const RRErr& err) {
            std::unique_ptr<Event> ev(new Event());
            ev->client_queue = q;
            RRErr e = err;
            if (!e)
            {
                ev->client = RR_DYNAMIC_POINTER_CAST<DynamicStub>(obj);
                if (!ev->client)
                    e = RR_MAKE_SHARED<ServiceException>("the objref is not a dynamic stub");
            }
            post_op(q, op_id, std::move(ev), e);
        };
        if (index_len == 0)
            s->AsyncFindObjRef(n, h, timeout_of(s));
        else
            s->AsyncFindObjRef(n, str(index, index_len), h, timeout_of(s));
        return 0;
    }
    RRJL_CATCH(-1)
}

namespace
{
// Runs a synchronous core call on a pool thread and completes op_id (D3: Julia never waits in ccall).
int32_t pool_op(rrjl_client* c, int64_t op_id, std::function<void(std::unique_ptr<Event>&)> f)
{
    RR_SHARED_PTR<DynamicStub> s = live_stub(c);
    QueueWeak q = c->queue;
    bool posted = RobotRaconteurNode::TryPostToThreadPool(s->RRGetNode(), [q, op_id, f]() {
        std::unique_ptr<Event> ev(new Event());
        RRErr err;
        try
        {
            f(ev);
        }
        catch (RobotRaconteurException& e)
        {
            err = RobotRaconteurExceptionUtil::DownCastException(e);
        }
        catch (std::exception& e)
        {
            err = RR_MAKE_SHARED<UnknownException>("std::exception", e.what());
        }
        post_op(q, op_id, std::move(ev), err);
    });
    if (!posted)
        throw InvalidOperationException("node is shut down");
    return 0;
}

void post_lock_result(const QueueWeak& q, int64_t op_id, const RR_SHARED_PTR<std::string>& res, const RRErr& err)
{
    std::unique_ptr<Event> ev(new Event());
    if (res)
        ev->member = *res;
    post_op(q, op_id, std::move(ev), err);
}
} // namespace

int32_t rrjl_client_request_lock_async(rrjl_client* c, int32_t client_lock, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        QueueWeak q = c->queue;
        s->RRGetNode()->AsyncRequestObjectLock(
            s, client_lock ? RobotRaconteurObjectLockFlags_CLIENT_LOCK : RobotRaconteurObjectLockFlags_USER_LOCK,
            [q, op_id](const RR_SHARED_PTR<std::string>& r, const RRErr& e) { post_lock_result(q, op_id, r, e); },
            timeout_of(s));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_release_lock_async(rrjl_client* c, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        QueueWeak q = c->queue;
        s->RRGetNode()->AsyncReleaseObjectLock(
            s, [q, op_id](const RR_SHARED_PTR<std::string>& r, const RRErr& e) { post_lock_result(q, op_id, r, e); },
            timeout_of(s));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_monitor_enter_async(rrjl_client* c, int32_t timeout_ms, int64_t op_id)
{
    RRJL_TRY
    {
        RR_WEAK_PTR<DynamicStub> ws = live_stub(c);
        if (c->monitor)
            throw InvalidOperationException("this client already holds its monitor lock");
        std::shared_ptr<MonitorHold> hold = std::make_shared<MonitorHold>();
        QueueWeak q = c->queue;
        boost::thread th([ws, q, op_id, timeout_ms, hold]() {
            RR_SHARED_PTR<DynamicStub> s1 = ws.lock();
            RRErr err;
            try
            {
                if (!s1)
                    throw InvalidOperationException("the client is closed");
                s1->RRGetNode()->MonitorEnter(s1, timeout_ms < 0 ? RR_TIMEOUT_INFINITE : timeout_ms);
            }
            catch (RobotRaconteurException& e)
            {
                err = RobotRaconteurExceptionUtil::DownCastException(e);
            }
            catch (std::exception& e)
            {
                err = RR_MAKE_SHARED<UnknownException>("std::exception", e.what());
            }
            post_op(q, op_id, std::unique_ptr<Event>(new Event()), err);
            if (err)
                return;
            int64_t exit_op = 0;
            {
                boost::mutex::scoped_lock lock(hold->m);
                while (!hold->exit)
                    hold->cv.wait(lock);
                exit_op = hold->exit_op;
            }
            RRErr err2;
            try
            {
                s1->RRGetNode()->MonitorExit(s1);
            }
            catch (RobotRaconteurException& e)
            {
                err2 = RobotRaconteurExceptionUtil::DownCastException(e);
            }
            catch (std::exception& e)
            {
                err2 = RR_MAKE_SHARED<UnknownException>("std::exception", e.what());
            }
            if (exit_op != 0)
                post_op(q, exit_op, std::unique_ptr<Event>(new Event()), err2);
        });
        th.detach();
        c->monitor = hold;
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_monitor_exit_async(rrjl_client* c, int64_t op_id)
{
    RRJL_TRY
    {
        std::shared_ptr<MonitorHold> hold = c->monitor;
        if (!hold)
            throw InvalidOperationException("this client does not hold its monitor lock");
        c->monitor.reset();
        boost::mutex::scoped_lock lock(hold->m);
        hold->exit = true;
        hold->exit_op = op_id;
        hold->cv.notify_all();
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_attributes_async(rrjl_client* c, int64_t op_id)
{
    RRJL_TRY
    {
        RR_WEAK_PTR<DynamicStub> ws = live_stub(c);
        return pool_op(c, op_id, [ws](std::unique_ptr<Event>& ev) {
            RR_SHARED_PTR<DynamicStub> s1 = ws.lock();
            if (!s1)
                throw InvalidOperationException("the client is closed");
            RR_SHARED_PTR<RobotRaconteurNode> n = s1->RRGetNode();
            std::map<std::string, RR_INTRUSIVE_PTR<RRValue> > a = n->GetServiceAttributes(s1);
            RR_INTRUSIVE_PTR<RRMap<std::string, RRValue> > m = AllocateEmptyRRMap<std::string, RRValue>();
            m->GetStorageContainer() = a;
            ev->elems.push_back(CreateMessageElement("value", RobotRaconteur::detail::packing::PackMapType<std::string, RRValue>(m, n.get())));
        });
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_enable_events(rrjl_client* c, rrjl_queue* q, int64_t listener_id)
{
    RRJL_TRY
    {
        live_stub(c)->enable_events(q->q, listener_id);
        return 0;
    }
    RRJL_CATCH(-1)
}

} // extern "C"
