// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Errors, the dispatch queue, events, values and the threading test hook.
#include "internal.hpp"

#include <boost/thread/thread.hpp>

#include <cstring>

using namespace RobotRaconteur;

namespace rrjl
{
namespace
{
thread_local std::string err_name;
thread_local std::string err_msg;
} // namespace

void set_error(const std::string& name, const std::string& msg)
{
    err_name = name;
    err_msg = msg;
}

void set_error_from_current_exception()
{
    try
    {
        throw;
    }
    catch (const RobotRaconteurException& e)
    {
        set_error(e.Error, e.Message);
    }
    catch (const std::exception& e)
    {
        set_error("std::exception", e.what());
    }
    catch (...)
    {
        set_error("unknown", "unknown C++ exception");
    }
}

// ---- DispatchQueue

bool DispatchQueue::post(std::unique_ptr<Event> ev)
{
    {
        boost::mutex::scoped_lock lock(m_);
        if (!closed_)
        {
            events_.push_back(std::move(ev));
            ++posted_total_;
            // Under the lock, so close() cannot return while a wake is in flight; after close()
            // the host may free the wake handle.
            if (wake_)
                wake_(wake_arg_);
            return true;
        }
    }
    return false; // ev destroyed here, outside the lock
}

std::unique_ptr<Event> DispatchQueue::pop()
{
    boost::mutex::scoped_lock lock(m_);
    if (events_.empty())
        return nullptr;
    std::unique_ptr<Event> ev = std::move(events_.front());
    events_.pop_front();
    lock.unlock();
    if (ev->on_pop)
        ev->on_pop();
    return ev;
}

void DispatchQueue::close()
{
    std::deque<std::unique_ptr<Event> > dropped;
    {
        boost::mutex::scoped_lock lock(m_);
        closed_ = true;
        wake_ = nullptr;
        dropped.swap(events_);
    }
    // dropped events (and their unanswered requests) are destroyed here, outside the lock
}

uint64_t DispatchQueue::posted_total()
{
    boost::mutex::scoped_lock lock(m_);
    return posted_total_;
}

uint64_t DispatchQueue::size()
{
    boost::mutex::scoped_lock lock(m_);
    return events_.size();
}

void post_op(const QueueWeak& qw, int64_t op_id, std::unique_ptr<Event> ev, const RRErr& err)
{
    try
    {
        QueuePtr q = qw.lock();
        if (!q)
            return;
        if (!ev)
            ev.reset(new Event());
        ev->kind = RRJL_EV_OP;
        ev->id = op_id;
        if (err)
            ev->set_err(*err);
        q->post(std::move(ev));
    }
    catch (...)
    {
        // nothing to report to: the host never learns of this op (out of memory)
    }
}

void fill_typeinfo(const RR_SHARED_PTR<TypeDefinition>& t, rrjl_typeinfo* out)
{
    out->datatype = t->Type;
    out->arraytype = t->ArrayType;
    out->container = t->ContainerType;
    out->varlength = t->ArrayVarLength ? 1 : 0;
    int64_t n = t->ArrayLength.empty() ? 0 : 1;
    for (int32_t d : t->ArrayLength)
        n *= d;
    out->length = static_cast<int32_t>(n);
}

RR_SHARED_PTR<MemberDefinition> find_member(const RR_SHARED_PTR<ServiceEntryDefinition>& def,
                                            const std::string& name)
{
    for (const RR_SHARED_PTR<MemberDefinition>& m : def->Members)
        if (m->Name == name)
            return m;
    throw MemberNotFoundException("member '" + name + "' not found in " + def->ResolveQualifiedName());
}

} // namespace rrjl

using namespace rrjl;

extern "C" {

const char* rrjl_version(void) { return "0.0.1-spike"; }

void rrjl_last_error(const char** name, size_t* name_len, const char** msg, size_t* msg_len)
{
    *name = err_name.data();
    *name_len = err_name.size();
    *msg = err_msg.data();
    *msg_len = err_msg.size();
}

// ---- queue

rrjl_queue* rrjl_queue_new(rrjl_wake_fn wake, void* wake_arg)
{
    RRJL_TRY
    {
        rrjl_queue* q = new rrjl_queue();
        q->q = std::make_shared<DispatchQueue>(wake, wake_arg);
        return q;
    }
    RRJL_CATCH(nullptr)
}

void rrjl_queue_close(rrjl_queue* q)
{
    if (q)
        q->q->close();
}

void rrjl_queue_free(rrjl_queue* q)
{
    if (!q)
        return;
    q->q->close();
    delete q;
}

rrjl_event* rrjl_queue_pop(rrjl_queue* q)
{
    RRJL_TRY
    {
        std::unique_ptr<Event> ev = q->q->pop();
        if (!ev)
            return nullptr;
        rrjl_event* h = new rrjl_event();
        h->ev = std::move(ev);
        return h;
    }
    RRJL_CATCH(nullptr)
}

uint64_t rrjl_queue_posted_total(rrjl_queue* q) { return q->q->posted_total(); }
uint64_t rrjl_queue_size(rrjl_queue* q) { return q->q->size(); }

// ---- events

int32_t rrjl_event_kind(const rrjl_event* ev) { return ev->ev->kind; }
int64_t rrjl_event_id(const rrjl_event* ev) { return ev->ev->id; }
int32_t rrjl_event_status(const rrjl_event* ev) { return ev->ev->status; }

void rrjl_event_error(const rrjl_event* ev, const char** name, size_t* name_len, const char** msg, size_t* msg_len)
{
    *name = ev->ev->err_name.data();
    *name_len = ev->ev->err_name.size();
    *msg = ev->ev->err_msg.data();
    *msg_len = ev->ev->err_msg.size();
}

rrjl_elem* rrjl_event_error_detail(const rrjl_event* ev, const char** sub, size_t* sub_len)
{
    *sub = ev->ev->err_sub.data();
    *sub_len = ev->ev->err_sub.size();
    if (!ev->ev->err_param)
        return nullptr;
    rrjl_elem* e = new rrjl_elem();
    e->e = ev->ev->err_param;
    return e;
}

void rrjl_event_member(const rrjl_event* ev, const char** name, size_t* name_len)
{
    *name = ev->ev->member.data();
    *name_len = ev->ev->member.size();
}

int32_t rrjl_event_elem_count(const rrjl_event* ev) { return static_cast<int32_t>(ev->ev->elems.size()); }

rrjl_elem* rrjl_event_elem(const rrjl_event* ev, int32_t i)
{
    RRJL_TRY
    {
        if (i < 0 || static_cast<size_t>(i) >= ev->ev->elems.size() || !ev->ev->elems[i])
            return nullptr;
        rrjl_elem* e = new rrjl_elem();
        e->e = ev->ev->elems[i];
        return e;
    }
    RRJL_CATCH(nullptr)
}

rrjl_client* rrjl_event_take_client(rrjl_event* ev)
{
    RRJL_TRY
    {
        if (!ev->ev->client)
            return nullptr;
        rrjl_client* c = new rrjl_client();
        c->stub.swap(ev->ev->client);
        c->queue = ev->ev->client_queue;
        return c;
    }
    RRJL_CATCH(nullptr)
}

void rrjl_event_free(rrjl_event* ev) { delete ev; }

void* rrjl_event_take_handle(rrjl_event* ev)
{
    void* h = ev->ev->handle;
    ev->ev->handle = nullptr;
    return h;
}

int64_t rrjl_event_value(const rrjl_event* ev) { return ev->ev->value; }

void rrjl_event_timespec(const rrjl_event* ev, int64_t* sec, int32_t* nsec)
{
    *sec = ev->ev->ts_sec;
    *nsec = ev->ev->ts_nsec;
}

// ---- values

rrjl_elem* rrjl_elem_new_numeric(int32_t datatype, const void* data, size_t count)
{
    RRJL_TRY
    {
        if (datatype < DataTypes_double_t || datatype > DataTypes_bool_t || datatype == DataTypes_string_t)
            throw InvalidArgumentException("rrjl_elem_new_numeric: not a numeric data type");
        RR_INTRUSIVE_PTR<RRBaseArray> a = AllocateRRArrayByType(static_cast<DataTypes>(datatype), count);
        if (count > 0)
            std::memcpy(a->void_ptr(), data, count * a->ElementSize());
        rrjl_elem* e = new rrjl_elem();
        e->e = CreateMessageElement("", a);
        return e;
    }
    RRJL_CATCH(nullptr)
}

rrjl_elem* rrjl_elem_new_string(const char* s, size_t len)
{
    RRJL_TRY
    {
        rrjl_elem* e = new rrjl_elem();
        e->e = CreateMessageElement("", stringToRRArray(boost::string_ref(s, len)));
        return e;
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_elem_info(const rrjl_elem* e, int32_t* datatype, size_t* count)
{
    RRJL_TRY
    {
        *datatype = e->e->ElementType;
        *count = e->e->DataCount;
        if (RR_INTRUSIVE_PTR<RRBaseArray> a = RR_DYNAMIC_POINTER_CAST<RRBaseArray>(e->e->GetData()))
            *count = a->size();
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_elem_copy_data(const rrjl_elem* e, void* dst, size_t nbytes)
{
    RRJL_TRY
    {
        RR_INTRUSIVE_PTR<RRBaseArray> a = e->e->CastData<RRBaseArray>();
        if (!a)
            throw DataTypeException("element holds no array data");
        size_t n = a->size() * a->ElementSize();
        if (n != nbytes)
            throw InvalidArgumentException("rrjl_elem_copy_data: size mismatch");
        if (n > 0)
            std::memcpy(dst, a->void_ptr(), n);
        return 0;
    }
    RRJL_CATCH(-1)
}

void rrjl_elem_free(rrjl_elem* e) { delete e; }

} // extern "C"

// ---- test hook

struct rrjl_test_burst
{
    std::vector<std::unique_ptr<boost::thread> > threads;
    std::atomic<int32_t> running{0};
    std::atomic<int64_t> refused{0};
};

extern "C" {

rrjl_test_burst* rrjl_test_burst_start(rrjl_queue* qh, int32_t nthreads, int64_t per_thread)
{
    RRJL_TRY
    {
        std::unique_ptr<rrjl_test_burst> b(new rrjl_test_burst());
        QueuePtr q = qh->q;
        b->running = nthreads;
        rrjl_test_burst* bp = b.get();
        for (int32_t t = 0; t < nthreads; t++)
        {
            b->threads.emplace_back(new boost::thread([q, bp, t, per_thread]() {
                for (int64_t i = 0; i < per_thread; i++)
                {
                    std::unique_ptr<Event> ev(new Event());
                    ev->kind = RRJL_EV_TEST;
                    ev->id = (static_cast<int64_t>(t) << 40) | i;
                    if (!q->post(std::move(ev)))
                    {
                        bp->refused += per_thread - i; // the queue is closed: count the rest and stop
                        break;
                    }
                }
                bp->running--;
            }));
        }
        return b.release();
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_test_burst_done(rrjl_test_burst* b) { return b->running.load() == 0 ? 1 : 0; }
int64_t rrjl_test_burst_refused(rrjl_test_burst* b) { return b->refused.load(); }

void rrjl_test_burst_free(rrjl_test_burst* b)
{
    if (!b)
        return;
    for (auto& t : b->threads)
        t->join();
    delete b;
}

} // extern "C"
