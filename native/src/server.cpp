// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Host services. Property and function requests arrive on RR threads, are posted to the
// service's queue, and are answered after the host handler runs (CLAUDE.md D4), through
// ServiceSkel::EndAsyncCall*. Model: robotraconteur_lua rr_lua_core/src/server.cpp.
#include "internal.hpp"

using namespace RobotRaconteur;

namespace rrjl
{

class HostSkel;

class Request
{
  public:
    enum Kind
    {
        get = 1,
        set = 2,
        function = 3
    };

    Request(Kind k, const RR_SHARED_PTR<HostSkel>& skel, const RR_INTRUSIVE_PTR<MessageEntry>& m,
            const RR_SHARED_PTR<ServerEndpoint>& ep, const RR_SHARED_PTR<MemberDefinition>& member)
        : kind(k), skel_(skel), m_(m), ep_(ep), member(member)
    {}

    // Never answered (dropped with the queue, or freed by the host without a reply).
    ~Request()
    {
        try
        {
            answer(Elem(), RR_MAKE_SHARED<OperationAbortedException>("the request was dropped before the host answered"));
        }
        catch (...)
        {}
    }

    // Answer once; later answers are ignored and return false.
    bool answer(const Elem& value, const RRErr& err);

    Kind kind;
    RR_SHARED_PTR<MemberDefinition> member;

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
    RR_INTRUSIVE_PTR<MessageEntry> CallGetProperty(const RR_INTRUSIVE_PTR<MessageEntry>& m) RR_OVERRIDE
    {
        return queue_request(Request::get, m);
    }
    RR_INTRUSIVE_PTR<MessageEntry> CallSetProperty(const RR_INTRUSIVE_PTR<MessageEntry>& m) RR_OVERRIDE
    {
        return queue_request(Request::set, m);
    }
    RR_INTRUSIVE_PTR<MessageEntry> CallFunction(const RR_INTRUSIVE_PTR<MessageEntry>& m) RR_OVERRIDE
    {
        return queue_request(Request::function, m);
    }
    RR_SHARED_PTR<RRObject> GetSubObj(boost::string_ref name, boost::string_ref) RR_OVERRIDE
    {
        throw ObjectNotFoundException("objrefs are not supported yet ('" + name.to_string() + "')");
    }
    void ReleaseCastObject() RR_OVERRIDE {}
    std::string GetObjectType() RR_OVERRIDE { return object()->type_name; }

    static void answer(Request::Kind kind, const RR_WEAK_PTR<ServiceSkel>& skel, const Elem& value, const RRErr& err,
                       const RR_INTRUSIVE_PTR<MessageEntry>& m, const RR_SHARED_PTR<ServerEndpoint>& ep)
    {
        switch (kind)
        {
        case Request::get:
            EndAsyncCallGetProperty(skel, value, err, m, ep);
            break;
        case Request::set:
            EndAsyncCallSetProperty(skel, err, m, ep);
            break;
        case Request::function:
            EndAsyncCallFunction(skel, value, err, m, ep);
            break;
        }
    }

  private:
    RR_SHARED_PTR<HostServiceObject> object()
    {
        RR_SHARED_PTR<HostServiceObject> o = RR_DYNAMIC_POINTER_CAST<HostServiceObject>(GetUncastObject());
        if (!o)
            throw OperationAbortedException("the service object was released");
        return o;
    }

    RR_INTRUSIVE_PTR<MessageEntry> queue_request(Request::Kind kind, const RR_INTRUSIVE_PTR<MessageEntry>& m)
    {
        RR_SHARED_PTR<HostServiceObject> obj = object();
        std::string name = m->MemberName.str().to_string();
        RR_SHARED_PTR<MemberDefinition> member = find_member(obj->type, name);
        if (kind == Request::function)
        {
            RR_SHARED_PTR<FunctionDefinition> f = RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(member);
            if (!f)
                throw MemberNotFoundException("'" + name + "' is not a function");
            if (f->IsGenerator())
                throw InvalidOperationException("generator functions are not supported yet");
        }
        else
        {
            RR_SHARED_PTR<PropertyDefinition> p = RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(member);
            if (!p)
                throw MemberNotFoundException("'" + name + "' is not a property");
            if (kind == Request::set && p->Direction() == MemberDefinition_Direction_readonly)
                throw ReadOnlyMemberException("property '" + name + "' is read only");
            if (kind == Request::get && p->Direction() == MemberDefinition_Direction_writeonly)
                throw WriteOnlyMemberException("property '" + name + "' is write only");
        }
        QueuePtr q = obj->queue.lock();
        if (!q)
            throw OperationAbortedException("the host service's queue is closed");

        std::unique_ptr<Event> ev(new Event());
        ev->kind = RRJL_EV_REQUEST;
        ev->id = obj->service_id;
        ev->member = name;
        if (kind == Request::set)
            ev->elems.push_back(m->FindElement("value"));
        else if (kind == Request::function)
            for (const RR_SHARED_PTR<TypeDefinition>& p :
                 RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(member)->Parameters)
                ev->elems.push_back(m->FindElement(p->Name));
        RR_SHARED_PTR<HostSkel> self = RR_DYNAMIC_POINTER_CAST<HostSkel>(shared_from_this());
        ev->request = std::make_shared<Request>(kind, self, m, ServerEndpoint::GetCurrentEndpoint(), member);
        // If the queue refuses the event, destroying it answers the request with an error.
        q->post(std::move(ev));
        return RR_INTRUSIVE_PTR<MessageEntry>(); // null: answered later (async)
    }
};

bool Request::answer(const Elem& value, const RRErr& err)
{
    {
        boost::mutex::scoped_lock lock(m_lock_);
        if (answered_)
            return false;
        answered_ = true;
    }
    HostSkel::answer(kind, skel_, value, err, m_, ep_);
    m_.reset();
    ep_.reset();
    return true;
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

} // namespace rrjl

using namespace rrjl;

extern "C" {

rrjl_service* rrjl_node_register_service(rrjl_node* n, rrjl_queue* q, const char* name, size_t name_len,
                                         const char* objtype, size_t objtype_len, int64_t service_id)
{
    RRJL_TRY
    {
        std::string type(objtype, objtype_len);
        boost::tuple<boost::string_ref, boost::string_ref> parts = SplitQualifiedName(type);
        std::string servicetype = parts.get<0>().to_string();
        std::string objname = parts.get<1>().to_string();
        RR_SHARED_PTR<ServiceDefinition> def = n->node->GetServiceType(servicetype)->ServiceDef();
        RR_SHARED_PTR<ServiceEntryDefinition> entry;
        for (const RR_SHARED_PTR<ServiceEntryDefinition>& e : def->Objects)
            if (e->Name == objname)
                entry = e;
        if (!entry)
            throw ServiceException("object type " + type + " not found");
        RR_SHARED_PTR<HostServiceObject> obj = RR_MAKE_SHARED<HostServiceObject>(entry, q->q, service_id);
        std::string sname(name, name_len);
        n->node->RegisterService(sname, servicetype, obj);
        rrjl_service* s = new rrjl_service();
        s->node = n->node;
        s->name = sname;
        return s;
    }
    RRJL_CATCH(nullptr)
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

int32_t rrjl_request_nparams(const rrjl_request* r, int32_t* n)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<FunctionDefinition> f = RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(r->r->member);
        *n = f ? static_cast<int32_t>(f->Parameters.size()) : 0;
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_request_type(const rrjl_request* r, int32_t which, rrjl_typeinfo* out)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<TypeDefinition> t;
        if (RR_SHARED_PTR<PropertyDefinition> p = RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(r->r->member))
        {
            if (which >= 0)
                throw InvalidArgumentException("a property has no parameters");
            t = p->Type;
        }
        else
        {
            RR_SHARED_PTR<FunctionDefinition> f = RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(r->r->member);
            if (which < 0)
                t = f->ReturnType;
            else if (static_cast<size_t>(which) < f->Parameters.size())
                t = f->Parameters[which];
            else
                throw InvalidArgumentException("no parameter " + std::to_string(which));
        }
        fill_typeinfo(t, out);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_request_reply(rrjl_request* r, const rrjl_elem* value)
{
    RRJL_TRY
    {
        Elem v;
        if (value)
        {
            v = CreateMessageElement(std::string(r->r->kind == Request::get ? "value" : "return"), value->e->GetData());
            v->ElementTypeName = value->e->ElementTypeName;
        }
        if (!r->r->answer(v, RRErr()))
            throw InvalidOperationException("the request was already answered");
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_request_reply_error(rrjl_request* r, const char* name, size_t name_len, const char* msg, size_t msg_len)
{
    RRJL_TRY
    {
        RRErr err(new RobotRaconteurException(MessageErrorType_RemoteError, std::string(name, name_len),
                                              std::string(msg, msg_len), std::string(), RR_INTRUSIVE_PTR<RRValue>()));
        if (!r->r->answer(Elem(), err))
            throw InvalidOperationException("the request was already answered");
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_request_free(rrjl_request* r) { delete r; }

} // extern "C"
