// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Generators. Model: robotraconteur_lua rr_lua_core/src/generator.cpp.
// - client: a GeneratorClientBase; next, close and abort are async ops;
// - service: a GeneratorServerBase whose Next, Close and Abort requests are posted to the
//   host as RRJL_EV_REQUEST (kinds 5, 6, 7) and answered after the host runs them (D4).
#include "streams.hpp"

using namespace RobotRaconteur;

namespace rrjl
{
namespace
{
bool is_stop(const RRErr& e)
{
    return e && (e->ErrorCode == MessageErrorType_StopIteration || e->Error == "RobotRaconteur.StopIteration");
}

// A StopIteration from the core keeps one name for the host.
RRErr normalize(const RRErr& e)
{
    if (is_stop(e))
        return RR_MAKE_SHARED<StopIterationException>(e->Message);
    return e;
}

class HostGeneratorClient : public GeneratorClientBase
{
  public:
    HostGeneratorClient(const std::string& name, int32_t id, const RR_SHARED_PTR<ServiceStub>& stub)
        : GeneratorClientBase(name, id, stub)
    {}
    void next(const Elem& v, boost::function<void(const Elem&, const RRErr&)> handler, int32_t timeout)
    {
        AsyncNextBase(
            v, [handler](const Elem& r, const RRErr& e, const RR_SHARED_PTR<RobotRaconteurNode>&) { handler(r, e); },
            timeout);
    }
};

class HostGeneratorServer;

// A Next (5), Close (6) or Abort (7) request to the host.
class GeneratorRequest : public Request
{
  public:
    GeneratorRequest(int32_t k, const RR_SHARED_PTR<HostGeneratorServer>& g, const RR_INTRUSIVE_PTR<MessageEntry>& m,
                     const RR_SHARED_PTR<ServerEndpoint>& ep)
        : g_(g), m_(m), ep_(ep)
    {
        kind = k;
        endpoint = ep ? ep->GetLocalEndpoint() : 0;
    }
    ~GeneratorRequest() override
    {
        try
        {
            answer(Elem(), RR_MAKE_SHARED<OperationAbortedException>("the generator request was dropped"));
        }
        catch (...)
        {}
    }
    bool answer(const Elem& value, const RRErr& err) override;

  private:
    boost::mutex lock_;
    bool answered_ = false;
    RR_WEAK_PTR<HostGeneratorServer> g_;
    RR_INTRUSIVE_PTR<MessageEntry> m_;
    RR_SHARED_PTR<ServerEndpoint> ep_;
};

class HostGeneratorServer : public GeneratorServerBase, public boost::enable_shared_from_this<HostGeneratorServer>
{
  public:
    HostGeneratorServer(const std::string& name, int32_t index, const RR_SHARED_PTR<ServiceSkel>& skel,
                        const RR_SHARED_PTR<ServerEndpoint>& ep, const QueueWeak& q, int64_t id, bool has_param)
        : GeneratorServerBase(name, index, skel, ep), q_(q), id_(id), has_param_(has_param)
    {}

    ~HostGeneratorServer() override
    {
        // The core dropped the generator (finished, or idle too long): the host may forget it.
        post_stream(q_, nullptr, id_, name, 5);
    }

    void CallNext(const RR_INTRUSIVE_PTR<MessageEntry>& m) RR_OVERRIDE
    {
        RR_SHARED_PTR<ServerEndpoint> ep = ServerEndpoint::GetCurrentEndpoint();
        int32_t k = m->Error == MessageErrorType_None              ? 5
                    : m->Error == MessageErrorType_StopIteration ? 6
                                                                  : 7;
        QueuePtr q = q_.lock();
        if (!q)
        {
            reply(Elem(), RR_MAKE_SHARED<OperationAbortedException>("the service's queue is closed"), m, ep);
            return;
        }
        std::unique_ptr<Event> ev(new Event());
        ev->kind = RRJL_EV_REQUEST;
        ev->id = id_;
        ev->member = name;
        if (k == 5 && has_param_)
        {
            Elem p;
            m->TryFindElement("parameter", p);
            ev->elems.push_back(p);
        }
        ev->request = std::make_shared<GeneratorRequest>(k, shared_from_this(), m, ep);
        q->post(std::move(ev)); // refused: the request's destructor answers with an error
    }

    void reply(const Elem& v, const RRErr& err, const RR_INTRUSIVE_PTR<MessageEntry>& m,
               const RR_SHARED_PTR<ServerEndpoint>& ep)
    {
        if (m->Error != MessageErrorType_None)
            CallNext1<int32_t>(0, err, index, skel, m, ep); // close and abort return nothing
        else
            EndAsyncCallNext(skel, v ? named_copy("return", v) : v, err, index, m, ep);
    }

  private:
    QueueWeak q_;
    int64_t id_;
    bool has_param_;
};

bool GeneratorRequest::answer(const Elem& value, const RRErr& err)
{
    {
        boost::mutex::scoped_lock lock(lock_);
        if (answered_)
            return false;
        answered_ = true;
    }
    if (RR_SHARED_PTR<HostGeneratorServer> g = g_.lock())
        g->reply(value, err, m_, ep_);
    m_.reset();
    ep_.reset();
    return true;
}

} // namespace
} // namespace rrjl

struct rrjl_generator
{
    RR_SHARED_PTR<rrjl::HostGeneratorClient> g;
    RR_WEAK_PTR<RobotRaconteur::RobotRaconteurNode> node;
};

using namespace rrjl;

namespace
{
int32_t timeout_of(const RR_WEAK_PTR<RobotRaconteurNode>& n)
{
    RR_SHARED_PTR<RobotRaconteurNode> node = n.lock();
    if (!node)
        throw InvalidOperationException("the node is shut down");
    return static_cast<int32_t>(node->GetRequestTimeout());
}
} // namespace

extern "C" {

int32_t rrjl_client_call_generator_async(rrjl_client* c, const char* name, size_t name_len,
                                         const rrjl_elem* const* args, int32_t nargs, int64_t op_id)
{
    RRJL_TRY
    {
        if (!c->stub)
            throw InvalidOperationException("client is closed");
        RR_SHARED_PTR<DynamicStub> s = c->stub;
        std::string n(name, name_len);
        RR_SHARED_PTR<FunctionDefinition> f = RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(find_member(s->objtype, n));
        if (!f)
            throw MemberNotFoundException("'" + n + "' is not a function");
        if (!f->IsGenerator())
            throw InvalidOperationException("function '" + n + "' is not a generator");
        std::vector<RR_SHARED_PTR<TypeDefinition> > params = f->Parameters;
        if (!params.empty() && params.back()->ContainerType == DataTypes_ContainerTypes_generator)
            params.pop_back();
        if (nargs != static_cast<int32_t>(params.size()))
            throw InvalidArgumentException("generator '" + n + "' takes " + std::to_string(params.size()) +
                                           " arguments, got " + std::to_string(nargs));
        RR_INTRUSIVE_PTR<MessageEntry> req = CreateMessageEntry(MessageEntryType_FunctionCallReq, n);
        for (int32_t i = 0; i < nargs; i++)
            req->AddElement(named_copy(params[i]->Name, args[i]->e));
        QueueWeak q = c->queue;
        RR_WEAK_PTR<DynamicStub> ws = s;
        s->AsyncProcessRequest(
            req,
            [q, op_id, n, ws](const RR_INTRUSIVE_PTR<MessageEntry>& res, const RRErr& err) {
                std::unique_ptr<Event> ev(new Event());
                RRErr e = err;
                if (!e)
                {
                    try
                    {
                        RR_SHARED_PTR<DynamicStub> s1 = ws.lock();
                        if (!s1)
                            throw OperationAbortedException("the client was released");
                        int32_t index =
                            RRArrayToScalar(res->FindElement("index")->CastData<RRArray<int32_t> >());
                        rrjl_generator* h = new rrjl_generator();
                        h->g = RR_MAKE_SHARED<HostGeneratorClient>(n, index, s1);
                        h->node = s1->RRGetNode();
                        ev->set_handle(h);
                    }
                    catch (const RobotRaconteurException& x)
                    {
                        e = RR_MAKE_SHARED<RobotRaconteurException>(x);
                    }
                    catch (const std::exception& x)
                    {
                        e = RR_MAKE_SHARED<ServiceException>(x.what());
                    }
                }
                post_op(q, op_id, std::move(ev), e);
            },
            static_cast<int32_t>(s->RRGetNode()->GetRequestTimeout()));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_generator_next_async(rrjl_generator* g, rrjl_queue* qh, const rrjl_elem* param, int64_t op_id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        Elem p = param ? named_copy("parameter", param->e) : Elem();
        g->g->next(
            p,
            [q, op_id](const Elem& r, const RRErr& err) {
                std::unique_ptr<Event> ev(new Event());
                if (!err && r)
                    ev->elems.push_back(r);
                post_op(q, op_id, std::move(ev), normalize(err));
            },
            timeout_of(g->node));
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_generator_close_async(rrjl_generator* g, rrjl_queue* qh, int32_t abort, int64_t op_id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        auto h = [q, op_id](const RRErr& err) { post_op(q, op_id, nullptr, normalize(err)); };
        if (abort)
            g->g->AsyncAbort(h, timeout_of(g->node));
        else
            g->g->AsyncClose(h, timeout_of(g->node));
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_generator_free(rrjl_generator* g) { delete g; }

int32_t rrjl_request_reply_generator(rrjl_request* r, rrjl_queue* qh, int64_t id)
{
    RRJL_TRY
    {
        QueueWeak q = qh->q;
        int32_t index = request_add_generator(
            r->r, [&](int32_t ix, const RR_SHARED_PTR<ServiceSkel>& skel, const RR_SHARED_PTR<FunctionDefinition>& f,
                      const RR_SHARED_PTR<ServerEndpoint>& ep) -> RR_SHARED_PTR<GeneratorServerBase> {
                bool has_param =
                    !f->Parameters.empty() && f->Parameters.back()->ContainerType == DataTypes_ContainerTypes_generator;
                return RR_MAKE_SHARED<HostGeneratorServer>(f->Name, ix, skel, ep, q, id, has_param);
            });
        Elem e = CreateMessageElement("index", ScalarToRRArray<int32_t>(index));
        if (!r->r->answer(e, RRErr()))
            throw InvalidOperationException("the request was already answered");
        return 0;
    }
    RRJL_CATCH(-1)
}

} // extern "C"
