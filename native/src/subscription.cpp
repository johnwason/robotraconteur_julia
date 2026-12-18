// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Service subscriptions (by URL or by type), wire and pipe subscriptions, and discovery.
// Model: robotraconteur_lua rr_lua_core/src/subscription.cpp. Values stay packed; the host
// unpacks them with the member's type from a connected client. Notifications go to the host as
// RRJL_EV_STREAM events (D2); value notifications coalesce.
#include "streams.hpp"

#include <sstream>

using namespace RobotRaconteur;

struct rrjl_subscription
{
    RR_SHARED_PTR<ServiceSubscription> s;
    RR_WEAK_PTR<RobotRaconteurNode> node;
};
struct rrjl_wire_subscription
{
    RR_SHARED_PTR<WireSubscription<rrjl::Elem> > w;
};
struct rrjl_pipe_subscription
{
    RR_SHARED_PTR<PipeSubscription<rrjl::Elem> > p;
};

using namespace rrjl;

namespace
{
const int64_t SUB_CONNECTED = 10, SUB_DISCONNECTED = 11, SUB_CONNECT_FAILED = 12, SUB_WIRE_VALUE = 13,
              SUB_PIPE_PACKET = 14;

std::vector<std::string> strings(const char* const* p, const size_t* lens, int32_t n)
{
    std::vector<std::string> out;
    for (int32_t i = 0; i < n; i++)
        out.push_back(std::string(p[i], lens[i]));
    return out;
}

std::string client_text(const ServiceSubscriptionClientID& id) { return id.NodeID.ToString() + "\t" + id.ServiceName; }

void attach_listeners(const RR_SHARED_PTR<ServiceSubscription>& s, const QueueWeak& q, int64_t id)
{
    s->AddClientConnectListener(
        [q, id](const RR_SHARED_PTR<ServiceSubscription>&, const ServiceSubscriptionClientID& c,
                const RR_SHARED_PTR<RRObject>&) { post_stream(q, nullptr, id, client_text(c), SUB_CONNECTED); });
    s->AddClientDisconnectListener(
        [q, id](const RR_SHARED_PTR<ServiceSubscription>&, const ServiceSubscriptionClientID& c,
                const RR_SHARED_PTR<RRObject>&) { post_stream(q, nullptr, id, client_text(c), SUB_DISCONNECTED); });
    s->AddClientConnectFailedListener([q, id](const RR_SHARED_PTR<ServiceSubscription>&,
                                              const ServiceSubscriptionClientID& c, const std::vector<std::string>&,
                                              const RRErr& err) {
        post_stream(q, nullptr, id, client_text(c) + "\t" + (err ? err->Error + ": " + err->Message : ""),
                    SUB_CONNECT_FAILED);
    });
}

rrjl_subscription* wrap(const RR_SHARED_PTR<ServiceSubscription>& s, const RR_SHARED_PTR<RobotRaconteurNode>& n)
{
    rrjl_subscription* h = new rrjl_subscription();
    h->s = s;
    h->node = n;
    return h;
}

rrjl_client* client_handle(const RR_SHARED_PTR<RRObject>& o, const QueueWeak& q)
{
    RR_SHARED_PTR<DynamicStub> s = RR_DYNAMIC_POINTER_CAST<DynamicStub>(o);
    if (!s)
        throw InvalidOperationException("the subscription's client is not a dynamic stub");
    rrjl_client* c = new rrjl_client();
    c->stub = s;
    c->queue = q;
    return c;
}

void elem_out(const Elem& v, rrjl_elem** out)
{
    *out = nullptr;
    if (v)
    {
        *out = new rrjl_elem();
        (*out)->e = v;
    }
}

std::string join(const std::vector<std::string>& v, char sep)
{
    std::string out;
    for (size_t i = 0; i < v.size(); i++)
        out += (i ? std::string(1, sep) : std::string()) + v[i];
    return out;
}
} // namespace

extern "C" {

rrjl_subscription* rrjl_subscribe_service(rrjl_node* n, rrjl_queue* q, const char* const* urls, const size_t* url_lens,
                                          int32_t nurls, const char* username, size_t username_len,
                                          const rrjl_elem* credentials, int64_t id)
{
    RRJL_TRY
    {
        RR_INTRUSIVE_PTR<RRMap<std::string, RRValue> > cred;
        if (credentials && credentials->e)
            cred = n->node->UnpackMapType<std::string, RRValue>(credentials->e->CastDataToNestedList());
        RR_SHARED_PTR<ServiceSubscription> s =
            n->node->SubscribeService(strings(urls, url_lens, nurls), boost::string_ref(username, username_len), cred);
        attach_listeners(s, q->q, id);
        return wrap(s, n->node);
    }
    RRJL_CATCH(nullptr)
}

rrjl_subscription* rrjl_subscribe_service_by_type(rrjl_node* n, rrjl_queue* q, const char* const* types,
                                                  const size_t* type_lens, int32_t ntypes, int64_t id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<ServiceSubscription> s = n->node->SubscribeServiceByType(strings(types, type_lens, ntypes));
        attach_listeners(s, q->q, id);
        return wrap(s, n->node);
    }
    RRJL_CATCH(nullptr)
}

/* Fills out with up to cap new client handles (the caller frees them); returns the number connected. */
int32_t rrjl_subscription_clients(rrjl_subscription* s, rrjl_queue* q, rrjl_client** out, int32_t cap)
{
    RRJL_TRY
    {
        std::map<ServiceSubscriptionClientID, RR_SHARED_PTR<RRObject> > c = s->s->GetConnectedClients();
        int32_t i = 0;
        for (auto& e : c)
        {
            if (i < cap)
                out[i] = client_handle(e.second, q->q);
            i++;
        }
        return i;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_subscription_default_client_async(rrjl_subscription* s, rrjl_queue* qh, int32_t timeout_ms, int64_t op_id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        s->s->AsyncGetDefaultClient<RRObject>(
            [q, op_id](const RR_SHARED_PTR<RRObject>& o, const RRErr& err) {
                std::unique_ptr<Event> ev(new Event());
                ev->client_queue = q;
                RRErr e = err;
                if (!e)
                {
                    ev->client = RR_DYNAMIC_POINTER_CAST<DynamicStub>(o);
                    if (!ev->client)
                        e = RR_MAKE_SHARED<ConnectionException>("no client connected");
                }
                post_op(q, op_id, std::move(ev), e);
            },
            timeout_ms);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_subscription_close(rrjl_subscription* s)
{
    RRJL_TRY
    {
        s->s->Close();
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_subscription_free(rrjl_subscription* s) { delete s; }

/* A key that is the same for every handle of one connected client object. */
uint64_t rrjl_client_key(const rrjl_client* c) { return reinterpret_cast<uint64_t>(c->stub.get()); }

// ---- wire subscriptions

rrjl_wire_subscription* rrjl_subscription_wire(rrjl_subscription* s, const char* name, size_t name_len,
                                               const char* path, size_t path_len)
{
    RRJL_TRY
    {
        rrjl_wire_subscription* w = new rrjl_wire_subscription();
        w->w = s->s->SubscribeWire<Elem>(std::string(name, name_len), std::string(path, path_len));
        return w;
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_wiresub_in_value(rrjl_wire_subscription* w, rrjl_elem** out, int64_t* sec, int32_t* nsec)
{
    RRJL_TRY
    {
        RR_INTRUSIVE_PTR<RRValue> v;
        TimeSpec ts;
        *out = nullptr;
        if (w->w->TryGetInValueBase(v, &ts))
        {
            elem_out(RR_DYNAMIC_POINTER_CAST<MessageElement>(v), out);
            *sec = ts.seconds;
            *nsec = ts.nanoseconds;
        }
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wiresub_set_out_value_all(rrjl_wire_subscription* w, const rrjl_elem* value)
{
    RRJL_TRY
    {
        // Sending encodes an element in place (string table), so each connection needs its own copy.
        // The core's SetOutValueAllBase passes one element to every connection
        // (docs/upstream-proposals/wire-broadcaster-connect-copy.md).
        detail::WireSubscription_send_iterator it(w->w);
        while (it.Next())
            it.SetOutValue(ShallowCopyMessageElement(value->e));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wiresub_active_count(rrjl_wire_subscription* w) { return static_cast<int32_t>(w->w->GetActiveWireConnectionCount()); }

int32_t rrjl_wiresub_set_lifespan(rrjl_wire_subscription* w, int32_t ms)
{
    RRJL_TRY
    {
        w->w->SetInValueLifespan(ms);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wiresub_set_listener(rrjl_wire_subscription* w, rrjl_queue* qh, int64_t id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        std::shared_ptr<Coalescer> co = std::make_shared<Coalescer>();
        w->w->AddWireValueChangedListener(
            [q, co, id](const RR_SHARED_PTR<WireSubscription<Elem> >&, const Elem&, const TimeSpec&) {
                post_stream(q, co, id, "", SUB_WIRE_VALUE);
            });
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wiresub_close(rrjl_wire_subscription* w)
{
    RRJL_TRY
    {
        w->w->Close();
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_wiresub_free(rrjl_wire_subscription* w) { delete w; }

// ---- pipe subscriptions

rrjl_pipe_subscription* rrjl_subscription_pipe(rrjl_subscription* s, const char* name, size_t name_len,
                                               const char* path, size_t path_len)
{
    RRJL_TRY
    {
        rrjl_pipe_subscription* p = new rrjl_pipe_subscription();
        p->p = s->s->SubscribePipe<Elem>(std::string(name, name_len), std::string(path, path_len));
        return p;
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_pipesub_receive(rrjl_pipe_subscription* p, rrjl_elem** out)
{
    RRJL_TRY
    {
        RR_INTRUSIVE_PTR<RRValue> v;
        *out = nullptr;
        if (p->p->TryReceivePacketBaseWait(v, 0))
            elem_out(RR_DYNAMIC_POINTER_CAST<MessageElement>(v), out);
        return 0;
    }
    RRJL_CATCH(-1)
}

int64_t rrjl_pipesub_available(rrjl_pipe_subscription* p) { return static_cast<int64_t>(p->p->Available()); }
int32_t rrjl_pipesub_active_count(rrjl_pipe_subscription* p) { return static_cast<int32_t>(p->p->GetActivePipeEndpointCount()); }

int32_t rrjl_pipesub_send_all(rrjl_pipe_subscription* p, const rrjl_elem* value)
{
    RRJL_TRY
    {
        // One copy per endpoint, as for wires; Next() skips endpoints over the send backlog.
        detail::PipeSubscription_send_iterator it(p->p);
        while (it.Next())
            it.AsyncSendPacket(ShallowCopyMessageElement(value->e));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_pipesub_set_listener(rrjl_pipe_subscription* p, rrjl_queue* qh, int64_t id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        std::shared_ptr<Coalescer> co = std::make_shared<Coalescer>();
        p->p->AddPipePacketReceivedListener(
            [q, co, id](const RR_SHARED_PTR<PipeSubscription<Elem> >&) { post_stream(q, co, id, "", SUB_PIPE_PACKET); });
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_pipesub_close(rrjl_pipe_subscription* p)
{
    RRJL_TRY
    {
        p->p->Close();
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_pipesub_free(rrjl_pipe_subscription* p) { delete p; }

// ---- discovery

/* Completion: RRJL_EV_OP with member = one line per service:
 * name \t root object type \t implements (comma) \t node id \t node name \t urls (comma). */
int32_t rrjl_find_service_by_type_async(rrjl_node* n, rrjl_queue* qh, const char* type, size_t type_len,
                                        const char* const* schemes, const size_t* scheme_lens, int32_t nschemes,
                                        int32_t timeout_ms, int64_t op_id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        n->node->AsyncFindServiceByType(
            boost::string_ref(type, type_len), strings(schemes, scheme_lens, nschemes),
            [q, op_id](const RR_SHARED_PTR<std::vector<ServiceInfo2> >& r) {
                std::unique_ptr<Event> ev(new Event());
                std::ostringstream o;
                if (r)
                    for (const ServiceInfo2& s : *r)
                        o << s.Name << "\t" << s.RootObjectType << "\t" << join(s.RootObjectImplements, ',') << "\t"
                          << s.NodeID.ToString() << "\t" << s.NodeName << "\t" << join(s.ConnectionURL, ',') << "\n";
                ev->member = o.str();
                post_op(q, op_id, std::move(ev), RRErr());
            },
            timeout_ms);
        return 0;
    }
    RRJL_CATCH(-1)
}

/* Completion: RRJL_EV_OP with member = one line per node: node id \t node name \t urls (comma). */
int32_t rrjl_find_node_by_name_async(rrjl_node* n, rrjl_queue* qh, const char* name, size_t name_len,
                                     const char* const* schemes, const size_t* scheme_lens, int32_t nschemes,
                                     int32_t timeout_ms, int64_t op_id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        n->node->AsyncFindNodeByName(
            boost::string_ref(name, name_len), strings(schemes, scheme_lens, nschemes),
            [q, op_id](const RR_SHARED_PTR<std::vector<NodeInfo2> >& r) {
                std::unique_ptr<Event> ev(new Event());
                std::ostringstream o;
                if (r)
                    for (const NodeInfo2& x : *r)
                        o << x.NodeID.ToString() << "\t" << x.NodeName << "\t" << join(x.ConnectionURL, ',') << "\n";
                ev->member = o.str();
                post_op(q, op_id, std::move(ev), RRErr());
            },
            timeout_ms);
        return 0;
    }
    RRJL_CATCH(-1)
}

} // extern "C"
