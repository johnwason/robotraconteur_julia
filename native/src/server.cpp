// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Host services. Property and function requests arrive on RR threads, are posted to the
// object's queue, and are answered after the host handler runs (CLAUDE.md D4), through
// ServiceSkel::EndAsyncCall*. Objrefs come from a native registry (D5); events and callbacks
// to clients are sent from the host. Model: robotraconteur_lua rr_lua_core/src/server.cpp.
#include "internal.hpp"
#include "streams.hpp"

using namespace RobotRaconteur;

namespace rrjl
{

class ServerRequest : public Request
{
  public:
    ServerRequest(int32_t k, const RR_SHARED_PTR<HostSkel>& skel, const RR_INTRUSIVE_PTR<MessageEntry>& m,
                  const RR_SHARED_PTR<ServerEndpoint>& ep)
        : skel_(skel), m_(m), ep_(ep)
    {
        kind = k;
        endpoint = ep ? ep->GetLocalEndpoint() : 0;
    }

    ~ServerRequest() override
    {
        try
        {
            answer(Elem(), RR_MAKE_SHARED<OperationAbortedException>("the request was dropped before the host answered"));
        }
        catch (...)
        {}
    }

    bool answer(const Elem& value, const RRErr& err) override;

    int32_t add_generator(const MakeGenerator& make);

  private:
    boost::mutex m_lock_;
    bool answered_ = false;
    RR_WEAK_PTR<HostSkel> skel_;
    RR_INTRUSIVE_PTR<MessageEntry> m_;
    RR_SHARED_PTR<ServerEndpoint> ep_;
};

class HostSkel : public ServiceSkel
{
  public:
    void Init(boost::string_ref s, const RR_SHARED_PTR<RRObject>& o, const RR_SHARED_PTR<ServerContext>& c) RR_OVERRIDE
    {
        RR_SHARED_PTR<HostServiceObject> obj = RR_DYNAMIC_POINTER_CAST<HostServiceObject>(o);
        if (!obj)
            throw ServiceException("not a host service object");
        obj_ = obj;
        ServiceSkel::Init(s, o, c);
        // The base Init does not create the wire and pipe servers (generated skels do it
        // themselves), so a broadcaster could never attach.
        InitWireServers(o);
        InitPipeServers(o);
        // Members marked [nolock] (every request) or [nolockread] (property reads and memory
        // reads) skip the object lock, as the SWIG WrappedServiceSkel does.
        BOOST_FOREACH (const RR_SHARED_PTR<MemberDefinition>& e, obj->type->Members)
        {
            MemberDefinition_NoLock nl = e->NoLock();
            if (nl == MemberDefinition_NoLock_all)
                nolocks_[e->Name] = std::set<MessageEntryType>();
            else if (nl == MemberDefinition_NoLock_read && RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(e))
                nolocks_[e->Name] = std::set<MessageEntryType>{MessageEntryType_PropertyGetReq};
            else if (nl == MemberDefinition_NoLock_read && RR_DYNAMIC_POINTER_CAST<MemoryDefinition>(e))
                nolocks_[e->Name] =
                    std::set<MessageEntryType>{MessageEntryType_MemoryGetParam, MessageEntryType_MemoryRead};
        }
        obj->add_skel(RR_DYNAMIC_POINTER_CAST<HostSkel>(shared_from_this()));
    }

    bool IsRequestNoLock(const RR_INTRUSIVE_PTR<MessageEntry>& m) RR_OVERRIDE
    {
        std::map<std::string, std::set<MessageEntryType> >::const_iterator e =
            nolocks_.find(m->MemberName.str().to_string());
        return e != nolocks_.end() && (e->second.empty() || e->second.count(m->EntryType) != 0);
    }

    RR_INTRUSIVE_PTR<MessageEntry> CallGetProperty(const RR_INTRUSIVE_PTR<MessageEntry>& m) RR_OVERRIDE
    {
        return queue_request(1, m);
    }
    RR_INTRUSIVE_PTR<MessageEntry> CallSetProperty(const RR_INTRUSIVE_PTR<MessageEntry>& m) RR_OVERRIDE
    {
        return queue_request(2, m);
    }
    RR_INTRUSIVE_PTR<MessageEntry> CallFunction(const RR_INTRUSIVE_PTR<MessageEntry>& m) RR_OVERRIDE
    {
        return queue_request(3, m);
    }

    RR_SHARED_PTR<RRObject> GetSubObj(boost::string_ref name, boost::string_ref ind) RR_OVERRIDE
    {
        RR_SHARED_PTR<HostServiceObject> c = object()->child(name.to_string(), ind.to_string());
        if (!c)
            throw ObjectNotFoundException("object '" + name.to_string() +
                                          (ind.empty() ? std::string() : "[" + ind.to_string() + "]") + "' not found");
        return c;
    }

    void ReleaseCastObject() RR_OVERRIDE
    {
        for (auto& w : wire_servers_)
            w.second->Shutdown();
        for (auto& p : pipe_servers_)
            p.second->Shutdown();
    }

    std::string GetObjectType() RR_OVERRIDE { return object()->type_name; }

    void InitWireServers(const RR_SHARED_PTR<RRObject>& o) RR_OVERRIDE
    {
        RR_SHARED_PTR<HostServiceObject> obj = RR_DYNAMIC_POINTER_CAST<HostServiceObject>(o);
        if (!obj || !wire_servers_.empty())
            return;
        for (const RR_SHARED_PTR<MemberDefinition>& m : obj->type->Members)
            if (RR_SHARED_PTR<WireDefinition> w = RR_DYNAMIC_POINTER_CAST<WireDefinition>(m))
            {
                RR_SHARED_PTR<WireServer<Elem> > ws =
                    RR_MAKE_SHARED<WireServer<Elem> >(w->Name, shared_from_this(), w->Direction());
                wire_servers_[w->Name] = ws;
                obj->wire(w->Name)->attach(ws);
            }
    }

    void InitPipeServers(const RR_SHARED_PTR<RRObject>& o) RR_OVERRIDE
    {
        RR_SHARED_PTR<HostServiceObject> obj = RR_DYNAMIC_POINTER_CAST<HostServiceObject>(o);
        if (!obj || !pipe_servers_.empty())
            return;
        for (const RR_SHARED_PTR<MemberDefinition>& m : obj->type->Members)
            if (RR_SHARED_PTR<PipeDefinition> p = RR_DYNAMIC_POINTER_CAST<PipeDefinition>(m))
            {
                RR_SHARED_PTR<PipeServer<Elem> > ps =
                    RR_MAKE_SHARED<PipeServer<Elem> >(p->Name, shared_from_this(), p->IsUnreliable(), p->Direction());
                pipe_servers_[p->Name] = ps;
                obj->pipe(p->Name)->attach(ps);
            }
    }

    void DispatchWireMessage(const RR_INTRUSIVE_PTR<MessageEntry>& m, uint32_t e) RR_OVERRIDE
    {
        find(wire_servers_, m, "wire")->WirePacketReceived(m, e);
    }
    void DispatchPipeMessage(const RR_INTRUSIVE_PTR<MessageEntry>& m, uint32_t e) RR_OVERRIDE
    {
        find(pipe_servers_, m, "pipe")->PipePacketReceived(m, e);
    }
    RR_INTRUSIVE_PTR<MessageEntry> CallWireFunction(const RR_INTRUSIVE_PTR<MessageEntry>& m, uint32_t e) RR_OVERRIDE
    {
        return find(wire_servers_, m, "wire")->WireCommand(m, e);
    }
    RR_INTRUSIVE_PTR<MessageEntry> CallPipeFunction(const RR_INTRUSIVE_PTR<MessageEntry>& m, uint32_t e) RR_OVERRIDE
    {
        return find(pipe_servers_, m, "pipe")->PipeCommand(m, e);
    }
    RR_INTRUSIVE_PTR<MessageEntry> CallMemoryFunction(const RR_INTRUSIVE_PTR<MessageEntry>& m,
                                                      const RR_SHARED_PTR<Endpoint>& e) RR_OVERRIDE
    {
        return serve_memory(object(), RR_DYNAMIC_POINTER_CAST<ServiceSkel>(shared_from_this()), m, e);
    }

    void send_event(const RR_INTRUSIVE_PTR<MessageEntry>& m) { SendEvent(m); }

    // Generators started by function calls (generators.cpp).
    int32_t add_generator(const std::function<RR_SHARED_PTR<GeneratorServerBase>(int32_t)>& make)
    {
        boost::mutex::scoped_lock lock(generators_lock);
        int32_t index = get_new_generator_index();
        generators.insert(std::make_pair(index, make(index)));
        return index;
    }

    static void answer(int32_t kind, const RR_WEAK_PTR<ServiceSkel>& skel, const Elem& value, const RRErr& err,
                       const RR_INTRUSIVE_PTR<MessageEntry>& m, const RR_SHARED_PTR<ServerEndpoint>& ep)
    {
        switch (kind)
        {
        case 1:
            EndAsyncCallGetProperty(skel, value, err, m, ep);
            break;
        case 2:
            EndAsyncCallSetProperty(skel, err, m, ep);
            break;
        default:
            EndAsyncCallFunction(skel, value, err, m, ep);
            break;
        }
    }

    RR_SHARED_PTR<HostServiceObject> object()
    {
        RR_SHARED_PTR<HostServiceObject> o = obj_.lock();
        if (!o)
            throw OperationAbortedException("the service object was released");
        return o;
    }

  private:
    std::map<std::string, std::set<MessageEntryType> > nolocks_;
    template <typename M>
    typename M::mapped_type find(M& map, const RR_INTRUSIVE_PTR<MessageEntry>& m, const char* what)
    {
        auto it = map.find(m->MemberName.str().to_string());
        if (it == map.end())
            throw MemberNotFoundException(std::string(what) + " member not found");
        return it->second;
    }

    RR_INTRUSIVE_PTR<MessageEntry> queue_request(int32_t kind, const RR_INTRUSIVE_PTR<MessageEntry>& m)
    {
        RR_SHARED_PTR<HostServiceObject> obj = object();
        std::string name = m->MemberName.str().to_string();
        RR_SHARED_PTR<MemberDefinition> member = find_member(obj->type, name);
        RR_SHARED_PTR<FunctionDefinition> f;
        if (kind == 3)
        {
            f = RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(member);
            if (!f)
                throw MemberNotFoundException("'" + name + "' is not a function");
        }
        else
        {
            RR_SHARED_PTR<PropertyDefinition> p = RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(member);
            if (!p)
                throw MemberNotFoundException("'" + name + "' is not a property");
            if (kind == 2 && p->Direction() == MemberDefinition_Direction_readonly)
                throw ReadOnlyMemberException("property '" + name + "' is read only");
            if (kind == 1 && p->Direction() == MemberDefinition_Direction_writeonly)
                throw WriteOnlyMemberException("property '" + name + "' is write only");
        }
        QueuePtr q = obj->queue.lock();
        if (!q)
            throw OperationAbortedException("the host service's queue is closed");

        std::unique_ptr<Event> ev(new Event());
        ev->kind = RRJL_EV_REQUEST;
        ev->id = obj->service_id;
        ev->member = name;
        if (kind == 2)
            ev->elems.push_back(m->FindElement("value"));
        else if (kind == 3)
            for (const RR_SHARED_PTR<TypeDefinition>& p : f->Parameters)
            {
                // A generator function's generator parameter is not sent with the call.
                if (p->ContainerType == DataTypes_ContainerTypes_generator)
                    continue;
                ev->elems.push_back(m->FindElement(p->Name));
            }
        RR_SHARED_PTR<HostSkel> self = RR_DYNAMIC_POINTER_CAST<HostSkel>(shared_from_this());
        std::shared_ptr<ServerRequest> req =
            std::make_shared<ServerRequest>(kind, self, m, ServerEndpoint::GetCurrentEndpoint());
        try
        {
            if (RR_SHARED_PTR<AuthenticatedUser> u = ServerEndpoint::GetCurrentAuthenticatedUser())
                req->username = u->GetUsername();
        }
        catch (std::exception&)
        {
            // not authenticated
        }
        ev->request = req;
        // If the queue refuses the event, destroying it answers the request with an error.
        q->post(std::move(ev));
        return RR_INTRUSIVE_PTR<MessageEntry>(); // null: answered later (async)
    }

    RR_WEAK_PTR<HostServiceObject> obj_;
    std::map<std::string, RR_SHARED_PTR<WireServer<Elem> > > wire_servers_;
    std::map<std::string, RR_SHARED_PTR<PipeServer<Elem> > > pipe_servers_;
};

bool ServerRequest::answer(const Elem& value, const RRErr& err)
{
    {
        boost::mutex::scoped_lock lock(m_lock_);
        if (answered_)
            return false;
        answered_ = true;
    }
    Elem v = value;
    if (v && !err)
    {
        // The core names the reply; a generator function's reply keeps the name "index".
        std::string name = v->ElementName.str().to_string();
        if (name != "index")
            v = named_copy(kind == 1 ? "value" : "return", v);
    }
    HostSkel::answer(kind, skel_, v, err, m_, ep_);
    m_.reset();
    ep_.reset();
    return true;
}

// ---- HostServiceObject

namespace
{
std::string child_key(const std::string& name, const std::string& index) { return name + '\0' + index; }
} // namespace

void HostMonitorObject::RobotRaconteurMonitorEnter(int32_t timeout)
{
    boost::mutex::scoped_lock lock(monitor_m_);
    if (timeout < 0)
    {
        while (monitor_held_)
            monitor_cv_.wait(lock);
    }
    else
    {
        boost::system_time deadline = boost::get_system_time() + boost::posix_time::milliseconds(timeout);
        while (monitor_held_)
            if (!monitor_cv_.timed_wait(lock, deadline))
                if (monitor_held_)
                    throw RequestTimeoutException("Monitor lock timed out");
    }
    monitor_held_ = true;
}

void HostMonitorObject::RobotRaconteurMonitorExit()
{
    {
        boost::mutex::scoped_lock lock(monitor_m_);
        monitor_held_ = false;
    }
    monitor_cv_.notify_one();
}

void HostServiceObject::set_child(const std::string& name, const std::string& index,
                                  const RR_SHARED_PTR<HostServiceObject>& c)
{
    boost::mutex::scoped_lock lock(m_);
    if (c)
        children_[child_key(name, index)] = c;
    else
        children_.erase(child_key(name, index));
}

RR_SHARED_PTR<HostServiceObject> HostServiceObject::child(const std::string& name, const std::string& index)
{
    boost::mutex::scoped_lock lock(m_);
    auto it = children_.find(child_key(name, index));
    return it == children_.end() ? RR_SHARED_PTR<HostServiceObject>() : it->second;
}

void HostServiceObject::add_skel(const RR_SHARED_PTR<HostSkel>& s)
{
    boost::mutex::scoped_lock lock(m_);
    std::vector<RR_WEAK_PTR<HostSkel> > keep;
    for (auto& w : skels_)
        if (!w.expired())
            keep.push_back(w);
    keep.push_back(s);
    skels_.swap(keep);
}

std::vector<RR_SHARED_PTR<HostSkel> > HostServiceObject::skels()
{
    boost::mutex::scoped_lock lock(m_);
    std::vector<RR_SHARED_PTR<HostSkel> > out;
    for (auto& w : skels_)
        if (RR_SHARED_PTR<HostSkel> s = w.lock())
            out.push_back(s);
    return out;
}

RR_SHARED_PTR<ServiceSkel> create_host_skel(boost::string_ref path, const RR_SHARED_PTR<RRObject>& obj,
                                            const RR_SHARED_PTR<ServerContext>& context)
{
    if (!RR_DYNAMIC_POINTER_CAST<HostServiceObject>(obj))
        throw ServiceException("the Julia binding serves only host service objects");
    RR_SHARED_PTR<HostSkel> s = RR_MAKE_SHARED<HostSkel>();
    s->Init(path, obj, context);
    return s;
}

int32_t request_add_generator(const std::shared_ptr<Request>& r, const MakeGenerator& make)
{
    ServerRequest* sr = dynamic_cast<ServerRequest*>(r.get());
    if (!sr || sr->kind != 3)
        throw InvalidOperationException("only a function call can return a generator");
    return sr->add_generator(make);
}

int32_t ServerRequest::add_generator(const MakeGenerator& make)
{
    RR_SHARED_PTR<HostSkel> skel = skel_.lock();
    if (!skel || !m_)
        throw InvalidOperationException("the request's service object was released");
    std::string member = m_->MemberName.str().to_string();
    RR_SHARED_PTR<FunctionDefinition> f =
        RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(find_member(skel->object()->type, member));
    if (!f || !f->IsGenerator())
        throw InvalidOperationException("'" + member + "' is not a generator function");
    RR_SHARED_PTR<ServiceSkel> base = skel;
    RR_SHARED_PTR<ServerEndpoint> ep = ep_;
    return skel->add_generator([&](int32_t index) { return make(index, base, f, ep); });
}

} // namespace rrjl

using namespace rrjl;

namespace
{
RR_SHARED_PTR<ServiceEntryDefinition> find_object_type(const RR_SHARED_PTR<RobotRaconteurNode>& node,
                                                       const std::string& type)
{
    boost::tuple<boost::string_ref, boost::string_ref> parts = SplitQualifiedName(type);
    RR_SHARED_PTR<ServiceDefinition> def = node->GetServiceType(parts.get<0>())->ServiceDef();
    for (const RR_SHARED_PTR<ServiceEntryDefinition>& e : def->Objects)
        if (e->Name == parts.get<1>())
            return e;
    throw ServiceException("object type " + type + " not found");
}

RR_INTRUSIVE_PTR<MessageEntry> host_entry(MessageEntryType t, const std::string& name,
                                          const RR_SHARED_PTR<HostSkel>& skel, rrjl_elem* const* args, int32_t nargs,
                                          const std::vector<RR_SHARED_PTR<TypeDefinition> >& params)
{
    if (nargs != static_cast<int32_t>(params.size()))
        throw InvalidArgumentException("'" + name + "' takes " + std::to_string(params.size()) + " arguments, got " +
                                       std::to_string(nargs));
    RR_INTRUSIVE_PTR<MessageEntry> m = CreateMessageEntry(t, name);
    m->ServicePath = skel->GetServicePath();
    for (int32_t i = 0; i < nargs; i++)
        m->AddElement(named_copy(params[i]->Name, args[i]->e));
    return m;
}
} // namespace

namespace
{
#define RRJL_ERR_BY_NAME_M1(exp_cpp_type, exp_code, exp_type_str)                                                      \
    if (name == exp_type_str)                                                                                          \
        return RR_MAKE_SHARED<exp_cpp_type>(msg, sub, param);
#define RRJL_ERR_BY_NAME_M2(exp_cpp_type, exp_code)

// An error from the host: names the core knows (RobotRaconteur.InvalidOperation, ...) become their
// typed exceptions, so a client sees the right error code; others are remote errors.
RRErr make_error(const std::string& name, const std::string& msg, const std::string& sub, const Elem& param_elem)
{
    RR_INTRUSIVE_PTR<RRValue> param;
    if (param_elem)
        param = RobotRaconteur::detail::packing::UnpackVarType(param_elem, NULL);
    RR_EXCEPTION_TYPES_INIT(RRJL_ERR_BY_NAME_M1, RRJL_ERR_BY_NAME_M2)
    return RR_MAKE_SHARED<RobotRaconteurException>(MessageErrorType_RemoteError, name, msg, sub, param);
}
} // namespace

extern "C" {

rrjl_object* rrjl_object_new(rrjl_node* n, rrjl_queue* q, const char* objtype, size_t objtype_len, int64_t id,
                             int32_t flags)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<ServiceEntryDefinition> t = find_object_type(n->node, std::string(objtype, objtype_len));
        std::unique_ptr<rrjl_object> o(new rrjl_object());
        if (flags & RRJL_OBJECT_MONITOR_LOCKABLE)
            o->obj = RR_MAKE_SHARED<HostMonitorObject>(t, q->q, id);
        else
            o->obj = RR_MAKE_SHARED<HostServiceObject>(t, q->q, id);
        return o.release();
    }
    RRJL_CATCH(nullptr)
}

void rrjl_object_free(rrjl_object* o) { delete o; }

int32_t rrjl_object_set_child(rrjl_object* parent, const char* name, size_t name_len, const char* index,
                              size_t index_len, rrjl_object* child)
{
    RRJL_TRY
    {
        std::string n(name, name_len);
        if (!RR_DYNAMIC_POINTER_CAST<ObjRefDefinition>(find_member(parent->obj->type, n)))
            throw MemberNotFoundException("'" + n + "' is not an objref");
        std::string ix(index, index_len);
        RR_SHARED_PTR<HostServiceObject> old = parent->obj->child(n, ix);
        parent->obj->set_child(n, ix, child ? child->obj : RR_SHARED_PTR<HostServiceObject>());
        if (old && (!child || old != child->obj))
        {
            // Clients that already hold the old object must ask again: release its skels.
            // Not under the registry lock (ReleaseServicePath takes the context's lock).
            std::string suffix = "." + n + (ix.empty() ? std::string() : "[" + EncodeServicePathIndex(ix) + "]");
            for (const RR_SHARED_PTR<HostSkel>& skel : parent->obj->skels())
            {
                try
                {
                    if (RR_SHARED_PTR<ServerContext> ctx = skel->GetContext())
                        ctx->ReleaseServicePath(skel->GetServicePath() + suffix);
                }
                catch (std::exception&)
                {
                    // the path was never served
                }
            }
        }
        return 0;
    }
    RRJL_CATCH(-1)
}

rrjl_service* rrjl_node_register_service_object(rrjl_node* n, const char* name, size_t name_len, rrjl_object* o)
{
    RRJL_TRY
    {
        std::string sname(name, name_len);
        std::string servicetype = SplitQualifiedName(o->obj->type_name).get<0>().to_string();
        n->node->RegisterService(sname, servicetype, o->obj);
        rrjl_service* s = new rrjl_service();
        s->node = n->node;
        s->name = sname;
        return s;
    }
    RRJL_CATCH(nullptr)
}

rrjl_service* rrjl_node_register_service(rrjl_node* n, rrjl_queue* q, const char* name, size_t name_len,
                                         const char* objtype, size_t objtype_len, int64_t service_id)
{
    rrjl_object* o = rrjl_object_new(n, q, objtype, objtype_len, service_id, 0);
    if (!o)
        return nullptr;
    rrjl_service* s = rrjl_node_register_service_object(n, name, name_len, o);
    rrjl_object_free(o);
    return s;
}

int32_t rrjl_service_close(rrjl_service* s)
{
    RRJL_TRY
    {
        if (RR_SHARED_PTR<RobotRaconteurNode> node = s->node.lock())
            node->CloseService(s->name);
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_service_free(rrjl_service* s) { delete s; }

namespace
{
RR_SHARED_PTR<ServerContext> service_context(rrjl_service* s)
{
    RR_SHARED_PTR<RobotRaconteurNode> node = s->node.lock();
    if (!node)
        throw InvalidOperationException("the node is shut down");
    return node->GetService(s->name);
}
} // namespace

int32_t rrjl_service_set_attributes(rrjl_service* s, const rrjl_elem* attrs)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<ServerContext> ctx = service_context(s);
        std::map<std::string, RR_INTRUSIVE_PTR<RRValue> > m;
        if (attrs)
        {
            RR_INTRUSIVE_PTR<RRMap<std::string, RRValue> > v =
                RobotRaconteur::detail::packing::UnpackMapType<std::string, RRValue>(attrs->e->CastDataToNestedList(), NULL);
            if (v)
                m = v->GetStorageContainer();
        }
        ctx->SetAttributes(m);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_service_request_object_lock(rrjl_service* s, const char* path, size_t path_len, const char* user,
                                         size_t user_len)
{
    RRJL_TRY
    {
        service_context(s)->RequestObjectLock(std::string(path, path_len), std::string(user, user_len));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_service_release_object_lock(rrjl_service* s, const char* path, size_t path_len, const char* user,
                                         size_t user_len, int32_t override_)
{
    RRJL_TRY
    {
        service_context(s)->ReleaseObjectLock(std::string(path, path_len), std::string(user, user_len), override_ != 0);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_object_send_event(rrjl_object* o, const char* name, size_t name_len, rrjl_elem* const* args,
                               int32_t nargs)
{
    RRJL_TRY
    {
        std::string n(name, name_len);
        RR_SHARED_PTR<EventDefinition> d = RR_DYNAMIC_POINTER_CAST<EventDefinition>(find_member(o->obj->type, n));
        if (!d)
            throw MemberNotFoundException("'" + n + "' is not an event");
        for (const RR_SHARED_PTR<HostSkel>& skel : o->obj->skels())
            skel->send_event(host_entry(MessageEntryType_EventReq, n, skel, args, nargs, d->Parameters));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_object_callback_call_async(rrjl_object* o, rrjl_queue* qh, uint32_t endpoint, const char* name,
                                        size_t name_len, rrjl_elem* const* args, int32_t nargs, int64_t op_id)
{
    RRJL_TRY
    {
        std::string n(name, name_len);
        RR_SHARED_PTR<CallbackDefinition> d =
            RR_DYNAMIC_POINTER_CAST<CallbackDefinition>(find_member(o->obj->type, n));
        if (!d)
            throw MemberNotFoundException("'" + n + "' is not a callback");
        std::vector<RR_SHARED_PTR<HostSkel> > skels = o->obj->skels();
        if (skels.empty())
            throw InvalidOperationException("the object is not served to any client");
        RR_SHARED_PTR<HostSkel> skel = skels.front();
        RR_INTRUSIVE_PTR<MessageEntry> m = host_entry(MessageEntryType_CallbackCallReq, n, skel, args, nargs, d->Parameters);
        bool is_void = d->ReturnType->Type == DataTypes_void_t;
        QueueWeak q = qh->q;
        RR_SHARED_PTR<ServerContext> ctx = skel->GetContext();
        ctx->AsyncProcessCallbackRequest(
            m, endpoint,
            [q, op_id, is_void](const RR_INTRUSIVE_PTR<MessageEntry>& res, const RRErr& err) {
                std::unique_ptr<Event> ev(new Event());
                if (!err && res && !is_void)
                {
                    Elem e;
                    if (res->TryFindElement("return", e))
                        ev->elems.push_back(e);
                }
                post_op(q, op_id, std::move(ev), err);
            },
            static_cast<int32_t>(ctx->GetNode()->GetRequestTimeout()));
        return 0;
    }
    RRJL_CATCH(-1)
}

rrjl_request* rrjl_event_take_request(rrjl_event* ev)
{
    RRJL_TRY
    {
        if (!ev->ev->request)
            return nullptr;
        rrjl_request* r = new rrjl_request();
        r->r.swap(ev->ev->request);
        return r;
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_request_kind(const rrjl_request* r) { return r->r->kind; }
uint32_t rrjl_request_endpoint(const rrjl_request* r) { return r->r->endpoint; }

void rrjl_request_username(const rrjl_request* r, const char** name, size_t* name_len)
{
    *name = r->r->username.data();
    *name_len = r->r->username.size();
}

int32_t rrjl_request_reply(rrjl_request* r, const rrjl_elem* value)
{
    RRJL_TRY
    {
        if (!r->r->answer(value ? value->e : Elem(), RRErr()))
            throw InvalidOperationException("the request was already answered");
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_request_reply_error(rrjl_request* r, const char* name, size_t name_len, const char* msg, size_t msg_len)
{
    return rrjl_request_reply_error_detail(r, name, name_len, msg, msg_len, nullptr, 0, nullptr);
}

int32_t rrjl_request_reply_error_detail(rrjl_request* r, const char* name, size_t name_len, const char* msg,
                                        size_t msg_len, const char* sub, size_t sub_len, const rrjl_elem* param)
{
    RRJL_TRY
    {
        RRErr err = make_error(std::string(name, name_len), std::string(msg, msg_len),
                               sub ? std::string(sub, sub_len) : std::string(), param ? param->e : Elem());
        if (!r->r->answer(Elem(), err))
            throw InvalidOperationException("the request was already answered");
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_request_free(rrjl_request* r) { delete r; }

} // extern "C"
