// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Memories, numeric element types (with complex and bool). Model: robotraconteur_lua
// rr_lua_core/src/memory.cpp.
// - client: RR's ArrayMemoryClient<T> / MultiDimArrayMemoryClient<T>; each access is one
//   synchronous RR request, so it runs on a pool thread and posts an op completion (D3);
// - service: a native ArrayMemory<T> / MultiDimArrayMemory<T> the core serves without Julia.
// Locking rule: every access goes through RR's memory classes, which take the memory's own
// mutex for each read and write. Julia never holds a pointer into the memory; reads and
// writes copy. Positions here are 0-based. Pod and namedarray memories are not supported.
#include "streams.hpp"

#include <cstring>

using namespace RobotRaconteur;

namespace rrjl
{

struct MemoryAccess
{
    virtual ~MemoryAccess() = default;
    virtual bool multidim() const = 0;
    virtual DataTypes type() const = 0;
    virtual std::vector<uint64_t> dims() = 0; // {length} for an array memory
    // The values in [pos, pos + count), column-major.
    virtual Elem read(const std::vector<uint64_t>& pos, const std::vector<uint64_t>& count) = 0;
    virtual void write(const std::vector<uint64_t>& pos, const Elem& data, const std::vector<uint64_t>& count) = 0;
    virtual RR_INTRUSIVE_PTR<MessageEntry> serve(const RR_INTRUSIVE_PTR<MessageEntry>& m,
                                                 const RR_SHARED_PTR<Endpoint>& e,
                                                 const RR_SHARED_PTR<ServiceSkel>& skel, const std::string& name,
                                                 MemberDefinition_Direction direction) = 0;
};

namespace
{
RR_INTRUSIVE_PTR<RRArray<uint32_t> > dims32(const std::vector<uint64_t>& d)
{
    RR_INTRUSIVE_PTR<RRArray<uint32_t> > a = AllocateRRArray<uint32_t>(d.size());
    for (size_t i = 0; i < d.size(); ++i)
    {
        if (d[i] > 0xFFFFFFFFull)
            throw InvalidArgumentException("dimension too large");
        (*a)[i] = static_cast<uint32_t>(d[i]);
    }
    return a;
}

uint64_t product(const std::vector<uint64_t>& d)
{
    uint64_t n = 1;
    for (uint64_t x : d)
        n *= x;
    return n;
}

template <typename T>
RR_INTRUSIVE_PTR<RRArray<T> > data_of(const Elem& e, uint64_t n)
{
    if (!e)
        throw InvalidArgumentException("no data");
    RR_INTRUSIVE_PTR<RRArray<T> > a = RR_DYNAMIC_POINTER_CAST<RRArray<T> >(e->GetData());
    if (!a)
        throw InvalidArgumentException("memory data must be a numeric array of the memory's element type");
    if (a->size() != n)
        throw InvalidArgumentException("memory data has " + std::to_string(a->size()) + " elements, expected " +
                                       std::to_string(n));
    return a;
}

void check_rank(const std::vector<uint64_t>& pos, const std::vector<uint64_t>& count, size_t rank)
{
    if (pos.size() != rank || count.size() != rank)
        throw InvalidArgumentException("expected positions and counts of " + std::to_string(rank) + " dimensions");
}

template <typename T>
class ArrayAccess : public MemoryAccess
{
  public:
    explicit ArrayAccess(RR_SHARED_PTR<ArrayMemory<T> > m) : m_(std::move(m)) {}
    bool multidim() const override { return false; }
    DataTypes type() const override { return RRPrimUtil<T>::GetTypeID(); }
    std::vector<uint64_t> dims() override { return std::vector<uint64_t>(1, m_->Length()); }
    Elem read(const std::vector<uint64_t>& pos, const std::vector<uint64_t>& count) override
    {
        check_rank(pos, count, 1);
        RR_INTRUSIVE_PTR<RRArray<T> > buf = AllocateRRArray<T>(count[0]);
        m_->Read(pos[0], buf, 0, count[0]);
        return CreateMessageElement("", buf);
    }
    void write(const std::vector<uint64_t>& pos, const Elem& data, const std::vector<uint64_t>& count) override
    {
        check_rank(pos, count, 1);
        m_->Write(pos[0], data_of<T>(data, count[0]), 0, count[0]);
    }
    RR_INTRUSIVE_PTR<MessageEntry> serve(const RR_INTRUSIVE_PTR<MessageEntry>& m, const RR_SHARED_PTR<Endpoint>& e,
                                         const RR_SHARED_PTR<ServiceSkel>& skel, const std::string& name,
                                         MemberDefinition_Direction direction) override
    {
        RR_SHARED_PTR<ArrayMemoryServiceSkel<T> > h;
        {
            boost::mutex::scoped_lock lock(lock_);
            if (!helper_ || helper_skel_.lock() != skel)
            {
                helper_ = RR_MAKE_SHARED<ArrayMemoryServiceSkel<T> >(name, skel, direction);
                helper_skel_ = skel;
            }
            h = helper_;
        }
        return h->CallMemoryFunction(m, e, m_);
    }

  private:
    RR_SHARED_PTR<ArrayMemory<T> > m_;
    boost::mutex lock_;
    RR_SHARED_PTR<ArrayMemoryServiceSkel<T> > helper_;
    RR_WEAK_PTR<ServiceSkel> helper_skel_;
};

template <typename T>
class MultiDimAccess : public MemoryAccess
{
  public:
    explicit MultiDimAccess(RR_SHARED_PTR<MultiDimArrayMemory<T> > m) : m_(std::move(m)) {}
    bool multidim() const override { return true; }
    DataTypes type() const override { return RRPrimUtil<T>::GetTypeID(); }
    std::vector<uint64_t> dims() override { return m_->Dimensions(); }
    Elem read(const std::vector<uint64_t>& pos, const std::vector<uint64_t>& count) override
    {
        check_rank(pos, count, m_->DimCount());
        RR_INTRUSIVE_PTR<RRArray<T> > data = AllocateRRArray<T>(product(count));
        RR_INTRUSIVE_PTR<RRMultiDimArray<T> > buf = AllocateRRMultiDimArray<T>(dims32(count), data);
        m_->Read(pos, buf, std::vector<uint64_t>(count.size(), 0), count);
        return CreateMessageElement("", data);
    }
    void write(const std::vector<uint64_t>& pos, const Elem& data, const std::vector<uint64_t>& count) override
    {
        check_rank(pos, count, m_->DimCount());
        RR_INTRUSIVE_PTR<RRMultiDimArray<T> > buf =
            AllocateRRMultiDimArray<T>(dims32(count), data_of<T>(data, product(count)));
        m_->Write(pos, buf, std::vector<uint64_t>(count.size(), 0), count);
    }
    RR_INTRUSIVE_PTR<MessageEntry> serve(const RR_INTRUSIVE_PTR<MessageEntry>& m, const RR_SHARED_PTR<Endpoint>& e,
                                         const RR_SHARED_PTR<ServiceSkel>& skel, const std::string& name,
                                         MemberDefinition_Direction direction) override
    {
        RR_SHARED_PTR<MultiDimArrayMemoryServiceSkel<T> > h;
        {
            boost::mutex::scoped_lock lock(lock_);
            if (!helper_ || helper_skel_.lock() != skel)
            {
                helper_ = RR_MAKE_SHARED<MultiDimArrayMemoryServiceSkel<T> >(name, skel, direction);
                helper_skel_ = skel;
            }
            h = helper_;
        }
        return h->CallMemoryFunction(m, e, m_);
    }

  private:
    RR_SHARED_PTR<MultiDimArrayMemory<T> > m_;
    boost::mutex lock_;
    RR_SHARED_PTR<MultiDimArrayMemoryServiceSkel<T> > helper_;
    RR_WEAK_PTR<ServiceSkel> helper_skel_;
};

// Call f.template run<T>() for the C++ type of t.
template <typename F>
std::shared_ptr<MemoryAccess> dispatch(DataTypes t, F&& f)
{
    switch (t)
    {
    case DataTypes_double_t:
        return f.template run<double>();
    case DataTypes_single_t:
        return f.template run<float>();
    case DataTypes_int8_t:
        return f.template run<int8_t>();
    case DataTypes_uint8_t:
        return f.template run<uint8_t>();
    case DataTypes_int16_t:
        return f.template run<int16_t>();
    case DataTypes_uint16_t:
        return f.template run<uint16_t>();
    case DataTypes_int32_t:
        return f.template run<int32_t>();
    case DataTypes_uint32_t:
        return f.template run<uint32_t>();
    case DataTypes_int64_t:
        return f.template run<int64_t>();
    case DataTypes_uint64_t:
        return f.template run<uint64_t>();
    case DataTypes_cdouble_t:
        return f.template run<cdouble>();
    case DataTypes_csingle_t:
        return f.template run<cfloat>();
    case DataTypes_bool_t:
        return f.template run<rr_bool>();
    default:
        throw InvalidOperationException("memories of this element type are not supported yet (numeric only)");
    }
}

struct MakeClient
{
    std::string name;
    RR_SHARED_PTR<ServiceStub> stub;
    MemberDefinition_Direction dir;
    bool md;
    template <typename T>
    std::shared_ptr<MemoryAccess> run()
    {
        if (md)
            return std::make_shared<MultiDimAccess<T> >(RR_MAKE_SHARED<MultiDimArrayMemoryClient<T> >(name, stub, dir));
        return std::make_shared<ArrayAccess<T> >(RR_MAKE_SHARED<ArrayMemoryClient<T> >(name, stub, dir));
    }
};

struct MakeLocal
{
    Elem data;
    std::vector<uint64_t> dims;
    bool md;
    template <typename T>
    std::shared_ptr<MemoryAccess> run()
    {
        // A copy: the host's element may be shared.
        RR_INTRUSIVE_PTR<RRArray<T> > src = data_of<T>(data, product(dims));
        RR_INTRUSIVE_PTR<RRArray<T> > copy = AllocateRRArray<T>(src->size());
        if (src->size())
            std::memcpy(copy->data(), src->data(), sizeof(T) * src->size());
        if (md)
            return std::make_shared<MultiDimAccess<T> >(
                RR_MAKE_SHARED<MultiDimArrayMemory<T> >(AllocateRRMultiDimArray<T>(dims32(dims), copy)));
        return std::make_shared<ArrayAccess<T> >(RR_MAKE_SHARED<ArrayMemory<T> >(copy));
    }
};

RR_SHARED_PTR<MemoryDefinition> memory_def(const RR_SHARED_PTR<ServiceEntryDefinition>& type, const std::string& name)
{
    RR_SHARED_PTR<MemoryDefinition> d = RR_DYNAMIC_POINTER_CAST<MemoryDefinition>(find_member(type, name));
    if (!d)
        throw MemberNotFoundException("'" + name + "' is not a memory");
    DataTypes t = d->Type->Type;
    if (!IsTypeNumeric(t) && t != DataTypes_bool_t && t != DataTypes_cdouble_t && t != DataTypes_csingle_t)
        throw InvalidOperationException("memory '" + name + "': pod and namedarray memories are not supported yet");
    return d;
}

bool is_md(const RR_SHARED_PTR<MemoryDefinition>& d)
{
    return d->Type->ArrayType == DataTypes_ArrayTypes_multidimarray;
}
} // namespace

void HostServiceObject::set_memory(const std::string& name, const std::shared_ptr<MemoryAccess>& m)
{
    boost::mutex::scoped_lock lock(m_);
    memories_[name] = m;
}

std::shared_ptr<MemoryAccess> HostServiceObject::memory(const std::string& name)
{
    boost::mutex::scoped_lock lock(m_);
    auto it = memories_.find(name);
    return it == memories_.end() ? std::shared_ptr<MemoryAccess>() : it->second;
}

RR_INTRUSIVE_PTR<MessageEntry> serve_memory(const RR_SHARED_PTR<HostServiceObject>& obj,
                                            const RR_SHARED_PTR<ServiceSkel>& skel,
                                            const RR_INTRUSIVE_PTR<MessageEntry>& m, const RR_SHARED_PTR<Endpoint>& e)
{
    std::string name = m->MemberName.str().to_string();
    RR_SHARED_PTR<MemoryDefinition> d = RR_DYNAMIC_POINTER_CAST<MemoryDefinition>(find_member(obj->type, name));
    if (!d)
        throw MemberNotFoundException("'" + name + "' is not a memory");
    std::shared_ptr<MemoryAccess> mem = obj->memory(name);
    if (!mem)
        throw InvalidOperationException("memory '" + name + "' is not set by the service");
    return mem->serve(m, e, skel, name, d->Direction());
}

} // namespace rrjl

struct rrjl_memory
{
    std::shared_ptr<rrjl::MemoryAccess> m;
    RR_WEAK_PTR<RobotRaconteur::RobotRaconteurNode> node;
};

using namespace rrjl;

namespace
{
std::vector<uint64_t> vec(const uint64_t* p, int32_t n) { return std::vector<uint64_t>(p, p + (n > 0 ? n : 0)); }

// Run f on a pool thread of the memory's node; post its result (an Elem or none) as op op_id.
void run_async(rrjl_memory* m, rrjl_queue* qh, int64_t op_id, std::function<Elem()> f)
{
    QueueWeak q = qh->q;
    std::shared_ptr<MemoryAccess> keep = m->m;
    bool posted = RobotRaconteurNode::TryPostToThreadPool(m->node, [q, op_id, f, keep]() {
        std::unique_ptr<Event> ev(new Event());
        RRErr err;
        try
        {
            Elem e = f();
            if (e)
                ev->elems.push_back(e);
        }
        catch (const RobotRaconteurException& x)
        {
            err = RR_MAKE_SHARED<RobotRaconteurException>(x);
        }
        catch (const std::exception& x)
        {
            err = RR_MAKE_SHARED<OperationFailedException>(x.what());
        }
        post_op(q, op_id, std::move(ev), err);
    });
    if (!posted)
        throw InvalidOperationException("the node is shut down");
}
} // namespace

extern "C" {

rrjl_memory* rrjl_client_memory(rrjl_client* c, const char* name, size_t name_len)
{
    RRJL_TRY
    {
        if (!c->stub)
            throw InvalidOperationException("client is closed");
        std::string n(name, name_len);
        RR_SHARED_PTR<MemoryDefinition> d = memory_def(c->stub->objtype, n);
        rrjl_memory* m = new rrjl_memory();
        m->m = dispatch(d->Type->Type, MakeClient{n, c->stub, d->Direction(), is_md(d)});
        m->node = c->stub->RRGetNode();
        return m;
    }
    RRJL_CATCH(nullptr)
}

rrjl_memory* rrjl_object_memory(rrjl_node* n, rrjl_object* o, const char* name, size_t name_len,
                                const rrjl_elem* data, const uint64_t* dims, int32_t ndims)
{
    RRJL_TRY
    {
        std::string nm(name, name_len);
        RR_SHARED_PTR<MemoryDefinition> d = memory_def(o->obj->type, nm);
        bool md = is_md(d);
        std::vector<uint64_t> dv = vec(dims, ndims);
        if (!md && dv.size() != 1)
            throw InvalidArgumentException("an array memory has one dimension");
        if (md && dv.empty())
            throw InvalidArgumentException("a multidimensional memory needs its dimensions");
        rrjl_memory* m = new rrjl_memory();
        m->m = dispatch(d->Type->Type, MakeLocal{data ? data->e : Elem(), dv, md});
        m->node = n->node;
        o->obj->set_memory(nm, m->m);
        return m;
    }
    RRJL_CATCH(nullptr)
}

void rrjl_memory_free(rrjl_memory* m) { delete m; }

void rrjl_memory_info(const rrjl_memory* m, int32_t* datatype, int32_t* multidim)
{
    *datatype = m->m->type();
    *multidim = m->m->multidim() ? 1 : 0;
}

int32_t rrjl_memory_dims_async(rrjl_memory* m, rrjl_queue* q, int64_t op_id)
{
    RRJL_TRY
    {
        std::shared_ptr<MemoryAccess> a = m->m;
        run_async(m, q, op_id, [a]() {
            std::vector<uint64_t> d = a->dims();
            RR_INTRUSIVE_PTR<RRArray<uint64_t> > arr = AllocateRRArray<uint64_t>(d.size());
            for (size_t i = 0; i < d.size(); ++i)
                (*arr)[i] = d[i];
            return CreateMessageElement("", arr);
        });
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_memory_read_async(rrjl_memory* m, rrjl_queue* q, const uint64_t* pos, const uint64_t* count, int32_t n,
                               int64_t op_id)
{
    RRJL_TRY
    {
        std::shared_ptr<MemoryAccess> a = m->m;
        std::vector<uint64_t> p = vec(pos, n), c = vec(count, n);
        run_async(m, q, op_id, [a, p, c]() { return a->read(p, c); });
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_memory_write_async(rrjl_memory* m, rrjl_queue* q, const uint64_t* pos, const rrjl_elem* data,
                                const uint64_t* count, int32_t n, int64_t op_id)
{
    RRJL_TRY
    {
        std::shared_ptr<MemoryAccess> a = m->m;
        std::vector<uint64_t> p = vec(pos, n), c = vec(count, n);
        Elem e = data->e;
        run_async(m, q, op_id, [a, p, c, e]() {
            a->write(p, e, c);
            return Elem();
        });
        return 0;
    }
    RRJL_CATCH(-1)
}

} // extern "C"
