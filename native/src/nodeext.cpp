// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Node services: timers, log records, security policies, node time. Timer ticks and log
// records are posted to the host as RRJL_EV_STREAM events (D2); timer ticks coalesce.
#include "streams.hpp"

#include <sstream>

using namespace RobotRaconteur;

struct rrjl_timer
{
    RR_SHARED_PTR<Timer> t;
};

struct rrjl_security
{
    RR_SHARED_PTR<ServiceSecurityPolicy> p;
};

namespace rrjl
{
namespace
{
class QueueLogHandler : public LogRecordHandler
{
  public:
    QueueLogHandler(const QueueWeak& q, int64_t id) : q_(q), id_(id) {}
    void HandleLogRecord(const RRLogRecord& record) RR_OVERRIDE
    {
        try
        {
            std::ostringstream s;
            s << record;
            post_stream(q_, nullptr, id_, s.str(), 100 + static_cast<int64_t>(record.Level));
        }
        catch (...)
        {}
    }

  private:
    QueueWeak q_;
    int64_t id_;
};
} // namespace
} // namespace rrjl

using namespace rrjl;

extern "C" {

rrjl_timer* rrjl_timer_new(rrjl_node* n, rrjl_queue* qh, int64_t period_ns, int32_t oneshot, int64_t id)
{
    RRJL_TRY
    {
        if (period_ns <= 0)
            throw InvalidArgumentException("the timer period must be positive");
        QueueWeak q = qh->q;
        std::shared_ptr<Coalescer> co = std::make_shared<Coalescer>();
        rrjl_timer* t = new rrjl_timer();
        t->t = n->node->CreateTimer(
            boost::posix_time::microseconds(period_ns / 1000),
            [q, co, id](const TimerEvent& ev) {
                // A stopped event (timer stopped or node shut down) is not a tick.
                if (!ev.stopped)
                    post_stream(q, co, id, "", 6);
            },
            oneshot != 0);
        return t;
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_timer_start(rrjl_timer* t)
{
    RRJL_TRY
    {
        t->t->Start();
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_timer_stop(rrjl_timer* t)
{
    RRJL_TRY
    {
        t->t->TryStop();
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_timer_running(rrjl_timer* t) { return t->t->IsRunning() ? 1 : 0; }

void rrjl_timer_free(rrjl_timer* t)
{
    try
    {
        t->t->TryStop();
    }
    catch (...)
    {}
    delete t;
}

int32_t rrjl_node_set_log_handler(rrjl_node* n, rrjl_queue* q, int64_t id)
{
    RRJL_TRY
    {
        n->node->SetLogRecordHandler(q ? RR_MAKE_SHARED<QueueLogHandler>(q->q, id)
                                       : RR_SHARED_PTR<LogRecordHandler>());
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_node_time(rrjl_node* n, int64_t* sec, int32_t* nsec)
{
    RRJL_TRY
    {
        TimeSpec ts = n->node->NowTimeSpec();
        *sec = ts.seconds;
        *nsec = ts.nanoseconds;
        return 0;
    }
    RRJL_CATCH(-1)
}

rrjl_security* rrjl_security_new(const char* passwords, size_t passwords_len, const char* const* keys,
                                 const size_t* key_lens, const char* const* values, const size_t* value_lens,
                                 int32_t n)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<UserAuthenticator> auth =
            RR_MAKE_SHARED<PasswordFileUserAuthenticator>(boost::string_ref(passwords, passwords_len));
        std::map<std::string, std::string> policies;
        for (int32_t i = 0; i < n; i++)
            policies[std::string(keys[i], key_lens[i])] = std::string(values[i], value_lens[i]);
        rrjl_security* s = new rrjl_security();
        s->p = RR_MAKE_SHARED<ServiceSecurityPolicy>(auth, policies);
        return s;
    }
    RRJL_CATCH(nullptr)
}

void rrjl_security_free(rrjl_security* s) { delete s; }

rrjl_service* rrjl_node_register_service_secure(rrjl_node* n, const char* name, size_t name_len, rrjl_object* o,
                                                rrjl_security* s)
{
    RRJL_TRY
    {
        std::string sname(name, name_len);
        std::string servicetype = SplitQualifiedName(o->obj->type_name).get<0>().to_string();
        n->node->RegisterService(sname, servicetype, o->obj, s ? s->p : RR_SHARED_PTR<ServiceSecurityPolicy>());
        rrjl_service* svc = new rrjl_service();
        svc->node = n->node;
        svc->name = sname;
        return svc;
    }
    RRJL_CATCH(nullptr)
}

} // extern "C"
