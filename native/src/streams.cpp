// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Wires and pipes, client and service. Model: robotraconteur_lua rr_lua_core/src/streaming.cpp
// and server.cpp. The core keeps a wire's latest value and a pipe's received packets; the host
// reads them when it likes, and optional notifications are coalesced so a fast stream cannot
// grow the queue (CLAUDE.md D2).
#include "streams.hpp"

using namespace RobotRaconteur;

namespace rrjl
{

void post_stream(const QueueWeak& qw, const std::shared_ptr<Coalescer>& c, int64_t id, const std::string& member,
                 int64_t code)
{
    try
    {
        if (c && c->pending.exchange(true))
            return; // one is already queued
        QueuePtr q = qw.lock();
        if (!q)
        {
            if (c)
                c->pending = false;
            return;
        }
        std::unique_ptr<Event> ev(new Event());
        ev->kind = RRJL_EV_STREAM;
        ev->id = id;
        ev->member = member;
        ev->value = code;
        if (c)
        {
            std::weak_ptr<Coalescer> w = c;
            ev->on_pop = [w]() {
                if (std::shared_ptr<Coalescer> x = w.lock())
                    x->pending = false;
            };
        }
        if (!q->post(std::move(ev)) && c)
            c->pending = false;
    }
    catch (...)
    {}
}

template <typename H>
void post_connected(const QueueWeak& qw, int64_t id, const std::string& member, int64_t code, H* h)
{
    std::unique_ptr<H> owned(h);
    try
    {
        QueuePtr q = qw.lock();
        if (!q)
            return;
        std::unique_ptr<Event> ev(new Event());
        ev->kind = RRJL_EV_STREAM;
        ev->id = id;
        ev->member = member;
        ev->value = code;
        ev->set_handle(owned.release());
        q->post(std::move(ev));
    }
    catch (...)
    {}
}

namespace
{
void time_out(const TimeSpec& ts, int64_t* sec, int32_t* nsec)
{
    if (sec)
        *sec = ts.seconds;
    if (nsec)
        *nsec = ts.nanoseconds;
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

int32_t timeout_of(const RR_SHARED_PTR<RobotRaconteurNode>& n) { return static_cast<int32_t>(n->GetRequestTimeout()); }

// RR core sends a broadcaster's current value before the connect reply, and the client drops it
// (no connection yet; see robotraconteur_lua's upstream proposal
// wire-initial-value-before-connect-reply.md). The core makes each client connection here, after
// the connect reply, both for our own connects and for its subscriptions; so peek the value once
// and feed it in. A newer packet wins: the connection keeps only newer timestamps.
class PeekingWireClient : public WireClient<Elem>
{
  public:
    PeekingWireClient(const std::string& name, const RR_SHARED_PTR<ServiceStub>& stub,
                      MemberDefinition_Direction direction)
        // Wire and WireClientBase are virtual bases: the most derived class constructs them.
        : Wire<Elem>(RR_NULL_FN), WireClientBase(name, stub, direction), WireClient<Elem>(name, stub, direction)
    {}

  protected:
    RR_SHARED_PTR<WireConnectionBase> CreateNewWireConnection(MemberDefinition_Direction direction) RR_OVERRIDE
    {
        RR_SHARED_PTR<WireConnectionBase> conn = WireClient<Elem>::CreateNewWireConnection(direction);
        if (direction == MemberDefinition_Direction_writeonly)
            return conn;
        try
        {
            RR_WEAK_PTR<WireConnectionBase> wc = conn;
            AsyncPeekInValue(
                [wc](const Elem& v, const TimeSpec& ts, const RRErr& err) {
                    RR_SHARED_PTR<WireConnectionBase> c = wc.lock();
                    if (err || !v || !c)
                        return;
                    try
                    {
                        c->WirePacketReceived(ts, v);
                    }
                    catch (...)
                    {}
                },
                timeout_of(GetNode()));
        }
        catch (...)
        {}
        return conn;
    }
};
} // namespace

// ---- client stub streams

void DynamicStub::init_streams()
{
    boost::mutex::scoped_lock lock(m_);
    if (streams_ready_)
        return;
    streams_ready_ = true;
    RR_SHARED_PTR<ServiceStub> self = RR_DYNAMIC_POINTER_CAST<ServiceStub>(shared_from_this());
    for (const RR_SHARED_PTR<MemberDefinition>& m : objtype->Members)
    {
        if (RR_SHARED_PTR<WireDefinition> w = RR_DYNAMIC_POINTER_CAST<WireDefinition>(m))
            wires_[w->Name] = RR_MAKE_SHARED<PeekingWireClient>(w->Name, self, w->Direction());
        else if (RR_SHARED_PTR<PipeDefinition> p = RR_DYNAMIC_POINTER_CAST<PipeDefinition>(m))
            pipes_[p->Name] = RR_MAKE_SHARED<PipeClient<Elem> >(p->Name, self, p->IsUnreliable(), p->Direction());
    }
}

RR_SHARED_PTR<WireClient<Elem> > DynamicStub::wire(const std::string& name)
{
    init_streams();
    auto it = wires_.find(name);
    if (it == wires_.end())
        throw MemberNotFoundException("wire '" + name + "' not found in " + type_name);
    return it->second;
}

RR_SHARED_PTR<PipeClient<Elem> > DynamicStub::pipe(const std::string& name)
{
    init_streams();
    auto it = pipes_.find(name);
    if (it == pipes_.end())
        throw MemberNotFoundException("pipe '" + name + "' not found in " + type_name);
    return it->second;
}

RR_SHARED_PTR<PipeClientBase> DynamicStub::RRGetPipeClient(boost::string_ref membername)
{
    return pipe(membername.to_string());
}

RR_SHARED_PTR<WireClientBase> DynamicStub::RRGetWireClient(boost::string_ref membername)
{
    return wire(membername.to_string());
}

void DynamicStub::DispatchPipeMessage(const RR_INTRUSIVE_PTR<MessageEntry>& m)
{
    pipe(m->MemberName.str().to_string())->PipePacketReceived(m);
}

void DynamicStub::DispatchWireMessage(const RR_INTRUSIVE_PTR<MessageEntry>& m)
{
    wire(m->MemberName.str().to_string())->WirePacketReceived(m);
}

void DynamicStub::RRClose()
{
    {
        boost::mutex::scoped_lock lock(m_);
        events_queue_.reset();
    }
    for (auto& p : pipes_)
        p.second->Shutdown();
    for (auto& w : wires_)
        w.second->Shutdown();
    ServiceStub::RRClose();
}

// ---- WireMember

void WireMember::use(int32_t mode)
{
    boost::mutex::scoped_lock lock(m_);
    if (mode_ == mode)
        return;
    if (mode_ != 0)
        throw InvalidOperationException("wire '" + name + "' is already a " +
                                        std::string(mode_ == 1 ? "broadcaster" : "receiver"));
    if (mode != 1 && mode != 2 && mode != 3)
        throw InvalidArgumentException("invalid wire mode");
    mode_ = mode;
    if (mode == 1)
        bcast_ = RR_MAKE_SHARED<WireBroadcaster<Elem> >();
    else if (mode == 2)
        recv_ = RR_MAKE_SHARED<WireUnicastReceiver<Elem> >();
    if (server_)
    {
        lock.unlock();
        attach_now();
    }
}

void WireMember::attach(const RR_SHARED_PTR<WireServer<Elem> >& server)
{
    {
        boost::mutex::scoped_lock lock(m_);
        if (server_)
            return; // the object is served by one skel
        server_ = server;
    }
    attach_now();
}

void WireMember::attach_now()
{
    boost::mutex::scoped_lock lock(m_);
    if (!server_ || attached_)
        return;
    if (bcast_)
    {
        attached_ = true;
        bcast_->Init(server_);
        if (lifespan_ >= 0)
            bcast_->SetOutValueLifespan(lifespan_);
        if (pending_)
            bcast_->SetOutValue(pending_);
    }
    else if (mode_ == 3)
    {
        attached_ = true;
        QueueWeak q = queue;
        int64_t id = service_id;
        std::string n = name;
        server_->SetWireConnectCallback([q, id, n](const RR_SHARED_PTR<WireConnection<Elem> >& conn) {
            post_connected(q, id, n, STREAM_WIRE_CONNECTED, new rrjl_wire_connection{conn});
        });
    }
    else if (recv_)
    {
        attached_ = true;
        recv_->Init(server_);
        recv_->SetInValueLifespan(lifespan_);
        QueueWeak q = queue;
        std::shared_ptr<Coalescer> c = notify_;
        int64_t id = service_id;
        std::string n = name;
        recv_->InValueChanged.connect([q, c, id, n](const Elem&, const TimeSpec&, const uint32_t&) {
            post_stream(q, c, id, n, STREAM_WIRE_VALUE);
        });
    }
}

void WireMember::set_out_value(const Elem& v)
{
    boost::mutex::scoped_lock lock(m_);
    if (mode_ != 1)
        throw InvalidOperationException("wire '" + name + "' is not a broadcaster");
    pending_ = v;
    if (attached_)
        bcast_->SetOutValue(v);
}

bool WireMember::try_in_value(Elem& v, TimeSpec& ts)
{
    boost::mutex::scoped_lock lock(m_);
    if (mode_ != 2)
        throw InvalidOperationException("wire '" + name + "' is not a receiver");
    if (!attached_)
        return false;
    uint32_t ep = 0;
    return recv_->TryGetInValue(v, ts, ep);
}

void WireMember::set_lifespan(int32_t ms)
{
    boost::mutex::scoped_lock lock(m_);
    lifespan_ = ms;
    if (attached_ && recv_)
        recv_->SetInValueLifespan(ms);
    if (attached_ && bcast_)
        bcast_->SetOutValueLifespan(ms);
}

void WireMember::shutdown()
{
    boost::mutex::scoped_lock lock(m_);
    if (server_)
        server_->Shutdown();
}

// ---- PipeMember

void PipeMember::use(int32_t mode, int32_t backlog)
{
    if (mode < 1 || mode > 3)
        throw InvalidArgumentException("invalid pipe mode");
    boost::mutex::scoped_lock lock(m_);
    if (configured_ && mode != mode_)
    {
        // The default mode is set when the object is registered: it may change until an
        // endpoint connects.
        if (mode_ != 1 || !endpoints_.empty())
            throw InvalidOperationException("pipe '" + name + "' is already served in another mode");
        configured_ = false;
    }
    mode_ = mode;
    backlog_ = backlog;
    if (server_)
        configure();
}

void PipeMember::attach(const RR_SHARED_PTR<PipeServer<Elem> >& server)
{
    boost::mutex::scoped_lock lock(m_);
    if (server_)
        return;
    server_ = server;
    configure();
}

void PipeMember::configure()
{
    if (configured_)
    {
        if (bcast_)
            bcast_->SetMaxBacklog(backlog_);
        return;
    }
    configured_ = true;
    if (mode_ == 3)
    {
        bcast_ = RR_MAKE_SHARED<PipeBroadcaster<Elem> >();
        bcast_->Init(server_, backlog_);
        return;
    }
    if (mode_ == 2)
    {
        QueueWeak q = queue;
        int64_t id = service_id;
        std::string n = name;
        server_->SetPipeConnectCallback([q, id, n](const RR_SHARED_PTR<PipeEndpoint<Elem> >& ep) {
            post_connected(q, id, n, STREAM_PIPE_CONNECTED, new rrjl_pipe_endpoint{ep});
        });
        return;
    }
    std::weak_ptr<PipeMember> self = shared_from_this();
    server_->SetPipeConnectCallback([self](const RR_SHARED_PTR<PipeEndpoint<Elem> >& ep) {
        if (std::shared_ptr<PipeMember> p = self.lock())
            p->connected(ep);
    });
}

void PipeMember::connected(const RR_SHARED_PTR<PipeEndpoint<Elem> >& ep)
{
    QueueWeak q = queue;
    std::shared_ptr<Coalescer> c = notify_;
    int64_t id = service_id;
    std::string n = name;
    ep->PacketReceivedEvent.connect(
        [q, c, id, n](const RR_SHARED_PTR<PipeEndpoint<Elem> >&) { post_stream(q, c, id, n, STREAM_PIPE_PACKET); });
    boost::mutex::scoped_lock lock(m_);
    std::vector<RR_WEAK_PTR<PipeEndpoint<Elem> > > keep;
    for (auto& w : endpoints_)
        if (!w.expired())
            keep.push_back(w);
    keep.push_back(ep);
    endpoints_.swap(keep);
}

std::vector<RR_SHARED_PTR<PipeEndpoint<Elem> > > PipeMember::live()
{
    boost::mutex::scoped_lock lock(m_);
    std::vector<RR_SHARED_PTR<PipeEndpoint<Elem> > > out;
    for (auto& w : endpoints_)
        if (RR_SHARED_PTR<PipeEndpoint<Elem> > e = w.lock())
            out.push_back(e);
    return out;
}

int32_t PipeMember::send(const Elem& v)
{
    RR_SHARED_PTR<PipeBroadcaster<Elem> > b;
    {
        boost::mutex::scoped_lock lock(m_);
        if (mode_ == 2)
            throw InvalidOperationException("pipe '" + name + "' hands its endpoints to the service: send on them");
        b = bcast_;
    }
    if (b)
    {
        int32_t count = static_cast<int32_t>(b->GetActivePipeEndpointCount());
        b->AsyncSendPacket(v, []() {});
        return count;
    }
    int32_t n = 0;
    for (const RR_SHARED_PTR<PipeEndpoint<Elem> >& e : live())
    {
        try
        {
            // Each endpoint gets its own copy: the core names the element when it is sent.
            e->AsyncSendPacket(ShallowCopyMessageElement(v), [](uint32_t, const RRErr&) {});
            ++n;
        }
        catch (const std::exception&)
        {
            // the endpoint closed meanwhile
        }
    }
    return n;
}

Elem PipeMember::receive()
{
    for (const RR_SHARED_PTR<PipeEndpoint<Elem> >& e : live())
    {
        Elem v;
        if (e->TryReceivePacketWait(v, 0))
            return v;
    }
    return Elem();
}

int64_t PipeMember::available()
{
    int64_t n = 0;
    for (const RR_SHARED_PTR<PipeEndpoint<Elem> >& e : live())
        n += e->Available();
    return n;
}

void PipeMember::shutdown()
{
    boost::mutex::scoped_lock lock(m_);
    if (server_)
        server_->Shutdown();
}

// ---- HostServiceObject streams

std::shared_ptr<WireMember> HostServiceObject::wire(const std::string& name)
{
    RR_SHARED_PTR<WireDefinition> d = RR_DYNAMIC_POINTER_CAST<WireDefinition>(find_member(type, name));
    if (!d)
        throw MemberNotFoundException("'" + name + "' is not a wire");
    boost::mutex::scoped_lock lock(m_);
    std::shared_ptr<WireMember>& w = wires_[name];
    if (!w)
        w = std::make_shared<WireMember>(name, queue, service_id);
    return w;
}

std::shared_ptr<PipeMember> HostServiceObject::pipe(const std::string& name)
{
    RR_SHARED_PTR<PipeDefinition> d = RR_DYNAMIC_POINTER_CAST<PipeDefinition>(find_member(type, name));
    if (!d)
        throw MemberNotFoundException("'" + name + "' is not a pipe");
    boost::mutex::scoped_lock lock(m_);
    std::shared_ptr<PipeMember>& p = pipes_[name];
    if (!p)
        p = std::make_shared<PipeMember>(name, queue, service_id);
    return p;
}

void HostServiceObject::shutdown_streams()
{
    std::vector<std::shared_ptr<WireMember> > ws;
    std::vector<std::shared_ptr<PipeMember> > ps;
    {
        boost::mutex::scoped_lock lock(m_);
        for (auto& w : wires_)
            ws.push_back(w.second);
        for (auto& p : pipes_)
            ps.push_back(p.second);
    }
    for (auto& w : ws)
        w->shutdown();
    for (auto& p : ps)
        p->shutdown();
}

} // namespace rrjl

using namespace rrjl;

namespace
{
std::string str(const char* p, size_t n) { return std::string(p, n); }

RR_SHARED_PTR<DynamicStub> live_stub(rrjl_client* c)
{
    if (!c->stub)
        throw InvalidOperationException("client is closed");
    return c->stub;
}

RR_SHARED_PTR<WireConnection<Elem> > live(rrjl_wire_connection* c)
{
    if (!c->c)
        throw InvalidOperationException("wire connection is closed");
    return c->c;
}

RR_SHARED_PTR<PipeEndpoint<Elem> > live(rrjl_pipe_endpoint* p)
{
    if (!p->ep)
        throw InvalidOperationException("pipe endpoint is closed");
    return p->ep;
}
} // namespace

extern "C" {

// ---- client wires

int32_t rrjl_wire_connect_async(rrjl_client* c, const char* name, size_t name_len, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        QueueWeak q = c->queue;
        RR_SHARED_PTR<WireClient<Elem> > w = s->wire(str(name, name_len));
        int32_t timeout = timeout_of(s->RRGetNode());
        RR_WEAK_PTR<WireClient<Elem> > ww = w;
        auto done = [q, op_id](const RR_SHARED_PTR<WireConnection<Elem> >& conn, const RRErr& err) {
            std::unique_ptr<Event> ev(new Event());
            if (!err && conn)
            {
                rrjl_wire_connection* h = new rrjl_wire_connection();
                h->c = conn;
                ev->set_handle(h);
            }
            post_op(q, op_id, std::move(ev), err);
        };
        w->AsyncConnect(
            [done, ww, timeout](const RR_SHARED_PTR<WireConnection<Elem> >& conn, const RRErr& err) {
                RR_SHARED_PTR<WireClient<Elem> > w1 = ww.lock();
                if (err || !conn || !w1 || conn->Direction() == MemberDefinition_Direction_writeonly)
                {
                    done(conn, err);
                    return;
                }
                // RR core sends a broadcaster's current value before the connect reply, and the
                // client drops it (no connection yet; see robotraconteur_lua's upstream proposal
                // wire-initial-value-before-connect-reply.md). Peek it once and feed it in, then
                // complete; a newer packet wins, since the connection keeps only newer timestamps.
                try
                {
                    w1->AsyncPeekInValue(
                        [done, conn](const Elem& v, const TimeSpec& ts, const RRErr& perr) {
                            if (!perr && v)
                            {
                                try
                                {
                                    conn->WirePacketReceived(ts, v);
                                }
                                catch (...)
                                {}
                            }
                            done(conn, RRErr());
                        },
                        timeout);
                }
                catch (...)
                {
                    done(conn, RRErr());
                }
            },
            timeout);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wire_peek_async(rrjl_client* c, const char* name, size_t name_len, int32_t out_value, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        QueueWeak q = c->queue;
        auto h = [q, op_id](const Elem& v, const TimeSpec& ts, const RRErr& err) {
            std::unique_ptr<Event> ev(new Event());
            if (!err)
            {
                ev->elems.push_back(v);
                ev->ts_sec = ts.seconds;
                ev->ts_nsec = ts.nanoseconds;
            }
            post_op(q, op_id, std::move(ev), err);
        };
        RR_SHARED_PTR<WireClient<Elem> > w = s->wire(str(name, name_len));
        if (out_value)
            w->AsyncPeekOutValue(h, timeout_of(s->RRGetNode()));
        else
            w->AsyncPeekInValue(h, timeout_of(s->RRGetNode()));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wire_poke_async(rrjl_client* c, const char* name, size_t name_len, const rrjl_elem* value, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        QueueWeak q = c->queue;
        s->wire(str(name, name_len))
            ->AsyncPokeOutValue(
                ShallowCopyMessageElement(value->e),
                [q, op_id](const RRErr& err) { post_op(q, op_id, nullptr, err); }, timeout_of(s->RRGetNode()));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wireconn_in_value(rrjl_wire_connection* c, rrjl_elem** out, int64_t* sec, int32_t* nsec)
{
    RRJL_TRY
    {
        Elem v;
        TimeSpec ts;
        *out = nullptr;
        if (live(c)->TryGetInValue(v, ts))
        {
            elem_out(v, out);
            time_out(ts, sec, nsec);
        }
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wireconn_out_value(rrjl_wire_connection* c, rrjl_elem** out, int64_t* sec, int32_t* nsec)
{
    RRJL_TRY
    {
        Elem v;
        TimeSpec ts;
        *out = nullptr;
        if (live(c)->TryGetOutValue(v, ts))
        {
            elem_out(v, out);
            time_out(ts, sec, nsec);
        }
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wireconn_set_out_value(rrjl_wire_connection* c, const rrjl_elem* value)
{
    RRJL_TRY
    {
        live(c)->SetOutValue(ShallowCopyMessageElement(value->e));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wireconn_set_lifespan(rrjl_wire_connection* c, int32_t out_value, int32_t ms)
{
    RRJL_TRY
    {
        if (out_value)
            live(c)->SetOutValueLifespan(ms);
        else
            live(c)->SetInValueLifespan(ms);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wireconn_set_listener(rrjl_wire_connection* c, rrjl_queue* qh, int64_t id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<WireConnection<Elem> > conn = live(c);
        QueueWeak q = qh->q;
        std::shared_ptr<Coalescer> co = std::make_shared<Coalescer>();
        conn->WireValueChanged.connect(
            [q, co, id](const RR_SHARED_PTR<WireConnection<Elem> >&, const Elem&, const TimeSpec&) {
                post_stream(q, co, id, "", STREAM_WIRE_VALUE);
            });
        conn->SetWireConnectionClosedCallback(
            [q, id](const RR_SHARED_PTR<WireConnection<Elem> >&) { post_stream(q, nullptr, id, "", STREAM_WIRE_CLOSED); });
        // A value that arrived before the listener (a service connection's first value comes
        // before the host sees the connection) would otherwise never be notified.
        if (conn->GetInValueValid())
            post_stream(q, co, id, "", STREAM_WIRE_VALUE);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_wireconn_close_async(rrjl_wire_connection* c, rrjl_queue* qh, int64_t op_id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        live(c)->AsyncClose([q, op_id](const RRErr& err) { post_op(q, op_id, nullptr, err); },
                            RR_TIMEOUT_INFINITE);
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_wireconn_free(rrjl_wire_connection* c) { delete c; }

// ---- client pipes

int32_t rrjl_pipe_connect_async(rrjl_client* c, const char* name, size_t name_len, int32_t index, int64_t op_id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<DynamicStub> s = live_stub(c);
        QueueWeak q = c->queue;
        s->pipe(str(name, name_len))
            ->AsyncConnect(
                index,
                [q, op_id](const RR_SHARED_PTR<PipeEndpoint<Elem> >& ep, const RRErr& err) {
                    std::unique_ptr<Event> ev(new Event());
                    if (!err && ep)
                    {
                        rrjl_pipe_endpoint* h = new rrjl_pipe_endpoint();
                        h->ep = ep;
                        ev->set_handle(h);
                    }
                    post_op(q, op_id, std::move(ev), err);
                },
                timeout_of(s->RRGetNode()));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_pipeep_send_async(rrjl_pipe_endpoint* p, rrjl_queue* qh, const rrjl_elem* value, int64_t op_id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        live(p)->AsyncSendPacket(ShallowCopyMessageElement(value->e), [q, op_id](uint32_t n, const RRErr& err) {
            std::unique_ptr<Event> ev(new Event());
            ev->value = n;
            post_op(q, op_id, std::move(ev), err);
        });
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_pipeep_receive(rrjl_pipe_endpoint* p, rrjl_elem** out)
{
    RRJL_TRY
    {
        Elem v;
        *out = nullptr;
        if (live(p)->TryReceivePacketWait(v, 0))
            elem_out(v, out);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_pipeep_available(rrjl_pipe_endpoint* p, int64_t* n)
{
    RRJL_TRY
    {
        *n = static_cast<int64_t>(live(p)->Available());
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_pipeep_index(rrjl_pipe_endpoint* p) { return p->ep ? p->ep->GetIndex() : -1; }

int32_t rrjl_pipeep_set_listener(rrjl_pipe_endpoint* p, rrjl_queue* qh, int64_t id)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<PipeEndpoint<Elem> > ep = live(p);
        QueueWeak q = qh->q;
        std::shared_ptr<Coalescer> co = std::make_shared<Coalescer>();
        ep->PacketReceivedEvent.connect(
            [q, co, id](const RR_SHARED_PTR<PipeEndpoint<Elem> >&) { post_stream(q, co, id, "", STREAM_PIPE_PACKET); });
        ep->SetPipeEndpointClosedCallback(
            [q, id](const RR_SHARED_PTR<PipeEndpoint<Elem> >&) { post_stream(q, nullptr, id, "", STREAM_PIPE_CLOSED); });
        ep->PacketAckReceivedEvent.connect([q, id](const RR_SHARED_PTR<PipeEndpoint<Elem> >&, uint32_t packetnum) {
            post_stream(q, nullptr, id, std::to_string(packetnum), STREAM_PIPE_ACK);
        });
        // Packets that arrived before the listener (as for wires above).
        if (ep->Available() > 0)
            post_stream(q, co, id, "", STREAM_PIPE_PACKET);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_pipeep_set_request_ack(rrjl_pipe_endpoint* p, int32_t ack)
{
    RRJL_TRY
    {
        live(p)->SetRequestPacketAck(ack != 0);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_object_pipe_mode(rrjl_object* o, const char* name, size_t name_len, int32_t mode, int32_t backlog)
{
    RRJL_TRY
    {
        o->obj->pipe(str(name, name_len))->use(mode, backlog);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_pipeep_close_async(rrjl_pipe_endpoint* p, rrjl_queue* qh, int64_t op_id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        live(p)->AsyncClose([q, op_id](const RRErr& err) { post_op(q, op_id, nullptr, err); }, RR_TIMEOUT_INFINITE);
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_pipeep_free(rrjl_pipe_endpoint* p) { delete p; }

// ---- service wires and pipes

int32_t rrjl_object_wire_mode(rrjl_object* o, const char* name, size_t name_len, int32_t mode)
{
    RRJL_TRY
    {
        o->obj->wire(str(name, name_len))->use(mode);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_object_wire_set_out_value(rrjl_object* o, const char* name, size_t name_len, const rrjl_elem* value)
{
    RRJL_TRY
    {
        o->obj->wire(str(name, name_len))->set_out_value(value->e);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_object_wire_in_value(rrjl_object* o, const char* name, size_t name_len, rrjl_elem** out, int64_t* sec,
                                  int32_t* nsec)
{
    RRJL_TRY
    {
        Elem v;
        TimeSpec ts;
        *out = nullptr;
        if (o->obj->wire(str(name, name_len))->try_in_value(v, ts))
        {
            elem_out(v, out);
            time_out(ts, sec, nsec);
        }
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_object_wire_set_lifespan(rrjl_object* o, const char* name, size_t name_len, int32_t ms)
{
    RRJL_TRY
    {
        o->obj->wire(str(name, name_len))->set_lifespan(ms);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_object_pipe_send(rrjl_object* o, const char* name, size_t name_len, const rrjl_elem* value, int32_t* sent)
{
    RRJL_TRY
    {
        *sent = o->obj->pipe(str(name, name_len))->send(value->e);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_object_pipe_receive(rrjl_object* o, const char* name, size_t name_len, rrjl_elem** out)
{
    RRJL_TRY
    {
        elem_out(o->obj->pipe(str(name, name_len))->receive(), out);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_object_pipe_available(rrjl_object* o, const char* name, size_t name_len, int64_t* n)
{
    RRJL_TRY
    {
        *n = o->obj->pipe(str(name, name_len))->available();
        return 0;
    }
    RRJL_CATCH(-1)
}

} // extern "C"
