// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Wires, pipes, memories and generators. Values travel as raw MessageElements (the core's
// wire and pipe templates with T = MessageElement), and the host packs and unpacks them.
#pragma once

#include "internal.hpp"

#include <atomic>

namespace rrjl
{

// At most one queued notification per source: set when posted, cleared when the host pops it.
struct Coalescer
{
    std::atomic<bool> pending{false};
};

// Notification codes (rrjl_event_value of an RRJL_EV_STREAM event).
enum StreamCode
{
    STREAM_WIRE_VALUE = 1,
    STREAM_WIRE_CLOSED = 2,
    STREAM_PIPE_PACKET = 3,
    STREAM_PIPE_CLOSED = 4,
    // codes 5 and 6 are generators and timers
    STREAM_WIRE_CONNECTED = 7, // a client connected a service wire (connections mode): the event has its handle
    STREAM_PIPE_CONNECTED = 8, // a client connected a service pipe endpoint (connections mode): the event has its handle
    STREAM_PIPE_ACK = 9        // a packet ack: member = the packet number
};

// Post an RRJL_EV_STREAM event (coalesced if c is set). Never throws.
void post_stream(const QueueWeak& q, const std::shared_ptr<Coalescer>& c, int64_t id, const std::string& member,
                 int64_t code);

// A wire of a host object: a broadcaster (the latest value goes to every client) or a
// unicast receiver (the latest value a client sent). The wire server exists once a skel serves
// Broadcasters whose value is a MessageElement must copy it per send, as SWIG's wrapped
// broadcasters do (copy_element): a transport's string table encodes the elements of a message
// in place (names become per-message codes), so an element sent twice goes out corrupted.
//
// The core's WireBroadcasterBase::ConnectionConnectedBase still sends the stored out value to a
// new connection without copying it, which leaves the stored value encoded: every later peek
// and new connection then got codes the receiver rejects ("Invalid local string table code"),
// and the client dropped the TCP connection. Seen with a struct wire over rr+tcp (an array has no
// nested names). So the connect callback is replaced: it gives the core a throwaway copy to
// send, and restores the stored value after. A proposal for the core: copy there too.
class CopyingWireBroadcaster : public RR::WireBroadcaster<Elem>
{
  public:
    CopyingWireBroadcaster() { copy_element = true; }

    void set(const Elem& v)
    {
        boost::mutex::scoped_lock lock(swap_m_);
        SetOutValue(v);
    }

  protected:
    void AttachWireServerEvents(const RR_SHARED_PTR<RR::WireServerBase>& w) RR_OVERRIDE
    {
        RR::WireBroadcaster<Elem>::AttachWireServerEvents(w);
        RR_WEAK_PTR<CopyingWireBroadcaster> self =
            RR_STATIC_POINTER_CAST<CopyingWireBroadcaster>(this->shared_from_this());
        RR::rr_cast<RR::WireServer<Elem> >(w)->SetWireConnectCallback(
            [self](const RR_SHARED_PTR<RR::WireConnection<Elem> >& c) {
                if (RR_SHARED_PTR<CopyingWireBroadcaster> b = self.lock())
                    b->connected(c);
            });
    }

  private:
    void connected(const RR_SHARED_PTR<RR::WireConnectionBase>& c)
    {
        boost::mutex::scoped_lock lock(swap_m_);
        RR_INTRUSIVE_PTR<RR::RRValue> saved;
        {
            boost::mutex::scoped_lock l2(connected_wires_lock);
            saved = out_value;
            if (saved)
                out_value = RR::ShallowCopyMessageElement(RR::rr_cast<RR::MessageElement>(saved));
        }
        try
        {
            ConnectionConnectedBase(c);
        }
        catch (...)
        {
            boost::mutex::scoped_lock l2(connected_wires_lock);
            out_value = saved;
            throw;
        }
        boost::mutex::scoped_lock l2(connected_wires_lock);
        out_value = saved;
    }

    boost::mutex swap_m_; // set() and connected() one at a time
};
class CopyingPipeBroadcaster : public RR::PipeBroadcaster<Elem>
{
  public:
    CopyingPipeBroadcaster() { copy_element = true; }
};

// the object, so a value set before then is kept and sent on attach.
struct WireMember
{
    WireMember(const std::string& n, const QueueWeak& q, int64_t id) : name(n), queue(q), service_id(id) {}
    void use(int32_t mode); // 1 broadcaster, 2 receiver, 3 connections (each handed to the host)
    void attach(const RR_SHARED_PTR<RR::WireServer<Elem> >& server);
    void set_out_value(const Elem& v);
    bool try_in_value(Elem& v, RR::TimeSpec& ts);
    void set_lifespan(int32_t ms);
    void shutdown();

    std::string name;
    QueueWeak queue;
    int64_t service_id;

  private:
    void attach_now();
    boost::mutex m_;
    int32_t mode_ = 0;
    bool attached_ = false;
    RR_SHARED_PTR<RR::WireServer<Elem> > server_;
    RR_SHARED_PTR<CopyingWireBroadcaster> bcast_;
    RR_SHARED_PTR<RR::WireUnicastReceiver<Elem> > recv_;
    Elem pending_;
    int32_t lifespan_ = -1;
    std::shared_ptr<Coalescer> notify_ = std::make_shared<Coalescer>();
};

// A pipe of a host object. Modes: 1 (the default) the connected endpoints together: send()
// goes to all of them, and received packets stay in each endpoint until the host takes them;
// 2 connections: each endpoint is handed to the host; 3 a PipeBroadcaster (send() to all, with
// an optional backlog limit; received packets are dropped).
struct PipeMember : public std::enable_shared_from_this<PipeMember>
{
    PipeMember(const std::string& n, const QueueWeak& q, int64_t id) : name(n), queue(q), service_id(id) {}
    void use(int32_t mode, int32_t backlog);
    void attach(const RR_SHARED_PTR<RR::PipeServer<Elem> >& server);
    int32_t send(const Elem& v);
    Elem receive();
    int64_t available();
    void shutdown();

    std::string name;
    QueueWeak queue;
    int64_t service_id;

  private:
    void configure(); // with m_ held
    void connected(const RR_SHARED_PTR<RR::PipeEndpoint<Elem> >& ep);
    std::vector<RR_SHARED_PTR<RR::PipeEndpoint<Elem> > > live();
    boost::mutex m_;
    int32_t mode_ = 1;
    int32_t backlog_ = -1;
    bool configured_ = false;
    RR_SHARED_PTR<RR::PipeServer<Elem> > server_;
    RR_SHARED_PTR<RR::PipeBroadcaster<Elem> > bcast_;
    std::vector<RR_WEAK_PTR<RR::PipeEndpoint<Elem> > > endpoints_;
    std::shared_ptr<Coalescer> notify_ = std::make_shared<Coalescer>();
};

// Memories (memory.cpp): answer a client's memory request from the object's native buffer.
RR_INTRUSIVE_PTR<RR::MessageEntry> serve_memory(const RR_SHARED_PTR<HostServiceObject>& obj,
                                                const RR_SHARED_PTR<RR::ServiceSkel>& skel,
                                                const RR_INTRUSIVE_PTR<RR::MessageEntry>& m,
                                                const RR_SHARED_PTR<RR::Endpoint>& e);

// Generators (server.cpp): register a generator server for the skel that received function
// request r; make(index, skel, member, endpoint) creates it. Returns the index.
typedef std::function<RR_SHARED_PTR<RR::GeneratorServerBase>(int32_t, const RR_SHARED_PTR<RR::ServiceSkel>&,
                                                             const RR_SHARED_PTR<RR::FunctionDefinition>&,
                                                             const RR_SHARED_PTR<RR::ServerEndpoint>&)>
    MakeGenerator;
int32_t request_add_generator(const std::shared_ptr<Request>& r, const MakeGenerator& make);

} // namespace rrjl

struct rrjl_wire_connection
{
    RR_SHARED_PTR<RobotRaconteur::WireConnection<rrjl::Elem> > c;
};
struct rrjl_pipe_endpoint
{
    RR_SHARED_PTR<RobotRaconteur::PipeEndpoint<rrjl::Elem> > ep;
};
