// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Memories, numeric element types (with complex and bool). Model: robotraconteur_lua
// rr_lua_core/src/memory.cpp.
// - client: RR's ArrayMemoryClient<T> / MultiDimArrayMemoryClient<T>; each access is one
//   synchronous RR request, so it runs on a pool thread and posts an op completion (D3);
// - service: a native ArrayMemory<T> / MultiDimArrayMemory<T> the core serves without Julia.
// Locking rule: every access goes through RR's memory classes, which take the memory's own
// mutex for each read and write. Julia never holds a pointer into the memory; reads and
// writes copy. Positions here are 0-based. Pod and namedarray memories: see RawItems below.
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


// ---- pod and namedarray memories ("raw"): no generated C++ types, so the values stay packed.
// A RawItems buffer is a flat column-major list of items: a pod is its packed element data; a
// namedarray is `per` numbers of one numeric array. The core's memory client and skel bases do
// the protocol and the chunking; the raw classes slice and fill RawItems at chunk boundaries,
// in the core's formats (PodStub_PackPodArray, NamedArrayStub_PackNamedArray, and the
// multidimarray forms with "dims" and "array"). Julia packs and unpacks T[] and T[*] values.

struct RawType
{
    bool named = false;
    std::string type;                     // qualified type name
    DataTypes numtype = DataTypes_void_t; // namedarray: the numeric element type
    size_t per = 0;                       // namedarray: numbers per item
    size_t element_size = 0;              // the core's estimate, for chunking (as RobotRaconteurGen)
};

struct RawItems
{
    RawType t;
    size_t n = 0;
    std::vector<RR_INTRUSIVE_PTR<MessageElementData> > pods;
    RR_INTRUSIVE_PTR<RRBaseArray> data;

    RawItems() = default;
    RawItems(const RawType& t1, size_t count) : t(t1), n(count)
    {
        if (t.named)
            data = AllocateRRArrayByType(t.numtype, count * t.per);
        else
            pods.assign(count, RR_INTRUSIVE_PTR<MessageElementData>());
    }

    void set(size_t i, const RawItems& src, size_t j)
    {
        if (i >= n || j >= src.n)
            throw OutOfRangeException("memory position out of range");
        if (t.named)
        {
            size_t b = RRArrayElementSize(t.numtype) * t.per;
            std::memcpy(static_cast<uint8_t*>(data->void_ptr()) + i * b,
                        static_cast<const uint8_t*>(src.data->void_ptr()) + j * b, b);
        }
        else
            pods[i] = src.pods[j];
    }

    // The items at idx, as an array list (pod[] or namedarray[] format).
    RR_INTRUSIVE_PTR<MessageElementNestedElementList> pack(const std::vector<size_t>& idx) const
    {
        std::vector<RR_INTRUSIVE_PTR<MessageElement> > el;
        if (t.named)
        {
            RawItems o(t, idx.size());
            for (size_t k = 0; k < idx.size(); ++k)
                o.set(k, *this, idx[k]);
            el.push_back(CreateMessageElement("array", o.data));
            return CreateMessageElementNestedElementList(DataTypes_namedarray_array_t, t.type, RR_MOVE(el));
        }
        el.reserve(idx.size());
        for (size_t k = 0; k < idx.size(); ++k)
        {
            if (idx[k] >= n)
                throw OutOfRangeException("memory position out of range");
            if (!pods[idx[k]])
                throw NullValueException("pod memory element is not set");
            el.push_back(CreateMessageElement(static_cast<int32_t>(k), pods[idx[k]]));
        }
        return CreateMessageElementNestedElementList(DataTypes_pod_array_t, t.type, RR_MOVE(el));
    }

    // Items from an array list (pod[] or namedarray[] format).
    static RawItems unpack(const RawType& t, const RR_INTRUSIVE_PTR<MessageElementData>& d)
    {
        RR_INTRUSIVE_PTR<MessageElementNestedElementList> l = RR_DYNAMIC_POINTER_CAST<MessageElementNestedElementList>(d);
        if (!l)
            throw DataTypeMismatchException("expected a " + t.type + " array");
        if (t.named)
        {
            if (l->GetTypeID() != DataTypes_namedarray_array_t)
                throw DataTypeMismatchException("expected a namedarray array");
            RR_INTRUSIVE_PTR<RRBaseArray> a = MessageElement::FindElement(l->Elements, "array")->CastData<RRBaseArray>();
            if (!a || a->GetTypeID() != t.numtype || (t.per && a->size() % t.per))
                throw DataTypeMismatchException("namedarray data does not match " + t.type);
            RawItems o;
            o.t = t;
            o.n = a->size() / t.per;
            o.data = a;
            return o;
        }
        if (l->GetTypeID() != DataTypes_pod_array_t)
            throw DataTypeMismatchException("expected a pod array");
        RawItems o(t, l->Elements.size());
        for (size_t k = 0; k < l->Elements.size(); ++k)
            o.pods[k] = l->Elements[k]->GetData();
        return o;
    }

    // multidim form: dims and the array
    RR_INTRUSIVE_PTR<MessageElementNestedElementList> pack_md(const std::vector<uint64_t>& dims,
                                                              const std::vector<size_t>& idx) const
    {
        std::vector<RR_INTRUSIVE_PTR<MessageElement> > el;
        el.push_back(CreateMessageElement("dims", dims32(dims)));
        el.push_back(CreateMessageElement("array", pack(idx)));
        return CreateMessageElementNestedElementList(
            t.named ? DataTypes_namedarray_multidimarray_t : DataTypes_pod_multidimarray_t, t.type, RR_MOVE(el));
    }

    static RawItems unpack_md(const RawType& t, const RR_INTRUSIVE_PTR<MessageElementData>& d,
                              std::vector<uint64_t>& dims)
    {
        RR_INTRUSIVE_PTR<MessageElementNestedElementList> l = RR_DYNAMIC_POINTER_CAST<MessageElementNestedElementList>(d);
        if (!l || l->GetTypeID() != (t.named ? DataTypes_namedarray_multidimarray_t : DataTypes_pod_multidimarray_t))
            throw DataTypeMismatchException("expected a " + t.type + " multidimarray");
        RR_INTRUSIVE_PTR<RRArray<uint32_t> > dm =
            MessageElement::FindElement(l->Elements, "dims")->CastData<RRArray<uint32_t> >();
        if (!dm)
            throw DataTypeMismatchException("multidimarray dims missing");
        dims.assign(dm->begin(), dm->end());
        RawItems o = unpack(t, MessageElement::FindElement(l->Elements, "array")->GetData());
        if (o.n != product(dims))
            throw DataTypeMismatchException("multidimarray dims do not match its data");
        return o;
    }
};

std::vector<size_t> range_idx(uint64_t start, uint64_t count)
{
    std::vector<size_t> v(count);
    for (uint64_t i = 0; i < count; ++i)
        v[i] = static_cast<size_t>(start + i);
    return v;
}

// Column-major flat indices of the block [pos, pos + count) of an array of dims dims.
std::vector<size_t> block_idx(const std::vector<uint64_t>& dims, const std::vector<uint64_t>& pos,
                              const std::vector<uint64_t>& count)
{
    if (pos.size() != dims.size() || count.size() != dims.size())
        throw InvalidArgumentException("position rank does not match the memory");
    for (size_t d = 0; d < dims.size(); ++d)
        if (pos[d] + count[d] > dims[d])
            throw OutOfRangeException("memory position out of range");
    std::vector<size_t> out;
    uint64_t total = product(count);
    out.reserve(total);
    std::vector<uint64_t> k(dims.size(), 0);
    for (uint64_t i = 0; i < total; ++i)
    {
        size_t flat = 0, stride = 1;
        for (size_t d = 0; d < dims.size(); ++d)
        {
            flat += (pos[d] + k[d]) * stride;
            stride *= dims[d];
        }
        out.push_back(flat);
        for (size_t d = 0; d < dims.size(); ++d)
        {
            if (++k[d] < count[d])
                break;
            k[d] = 0;
        }
    }
    return out;
}

// A raw memory held natively, for a service: the core reads and writes it under its mutex.
class RawArrayMemory : public ArrayMemoryBase
{
  public:
    RawArrayMemory(RawItems items) : items_(std::move(items)) {}
    uint64_t Length() override { return items_.n; }
    DataTypes ElementTypeID() override { return items_.t.named ? DataTypes_namedarray_t : DataTypes_pod_t; }
    RR_INTRUSIVE_PTR<MessageElementNestedElementList> read(uint64_t pos, uint64_t count)
    {
        boost::mutex::scoped_lock lock(m_);
        return items_.pack(range_idx(pos, count));
    }
    void write(uint64_t pos, const RawItems& src, uint64_t srcpos, uint64_t count)
    {
        boost::mutex::scoped_lock lock(m_);
        for (uint64_t i = 0; i < count; ++i)
            items_.set(static_cast<size_t>(pos + i), src, static_cast<size_t>(srcpos + i));
    }
    const RawType& type() const { return items_.t; }

  private:
    boost::mutex m_;
    RawItems items_;
};

class RawMultiDimMemory : public MultiDimArrayMemoryBase
{
  public:
    RawMultiDimMemory(RawItems items, std::vector<uint64_t> dims) : items_(std::move(items)), dims_(std::move(dims)) {}
    std::vector<uint64_t> Dimensions() override { return dims_; }
    uint64_t DimCount() override { return dims_.size(); }
    DataTypes ElementTypeID() override { return items_.t.named ? DataTypes_namedarray_t : DataTypes_pod_t; }
    RR_INTRUSIVE_PTR<MessageElementNestedElementList> read(const std::vector<uint64_t>& pos,
                                                           const std::vector<uint64_t>& count)
    {
        boost::mutex::scoped_lock lock(m_);
        return items_.pack_md(count, block_idx(dims_, pos, count));
    }
    // src holds a block of srcdims; copy its [srcpos, srcpos + count) to [pos, pos + count)
    void write(const std::vector<uint64_t>& pos, const RawItems& src, const std::vector<uint64_t>& srcdims,
               const std::vector<uint64_t>& srcpos, const std::vector<uint64_t>& count)
    {
        std::vector<size_t> s = block_idx(srcdims, srcpos, count);
        boost::mutex::scoped_lock lock(m_);
        std::vector<size_t> d = block_idx(dims_, pos, count);
        for (size_t i = 0; i < d.size(); ++i)
            items_.set(d[i], src, s[i]);
    }
    const RawType& type() const { return items_.t; }

  private:
    boost::mutex m_;
    RawItems items_;
    std::vector<uint64_t> dims_;
};

class RawArraySkel : public ArrayMemoryServiceSkelBase
{
  public:
    RawArraySkel(const std::string& name, const RR_SHARED_PTR<ServiceSkel>& skel, const RawType& t,
                 MemberDefinition_Direction dir)
        : ArrayMemoryServiceSkelBase(name, skel, t.named ? DataTypes_namedarray_t : DataTypes_pod_t, t.element_size,
                                     dir)
    {}
    RR_INTRUSIVE_PTR<MessageElementData> DoRead(uint64_t memorypos, uint64_t bufferpos, uint64_t count,
                                                const RR_SHARED_PTR<ArrayMemoryBase>& mem) override
    {
        RR_UNUSED(bufferpos);
        return rr_cast<RawArrayMemory>(mem)->read(memorypos, count);
    }
    void DoWrite(uint64_t memorypos, const RR_INTRUSIVE_PTR<MessageElementData>& buffer, uint64_t bufferpos,
                 uint64_t count, const RR_SHARED_PTR<ArrayMemoryBase>& mem) override
    {
        RR_UNUSED(bufferpos);
        RR_SHARED_PTR<RawArrayMemory> m = rr_cast<RawArrayMemory>(mem);
        m->write(memorypos, RawItems::unpack(m->type(), buffer), 0, count);
    }
};

class RawMultiDimSkel : public MultiDimArrayMemoryServiceSkelBase
{
  public:
    RawMultiDimSkel(const std::string& name, const RR_SHARED_PTR<ServiceSkel>& skel, const RawType& t,
                    MemberDefinition_Direction dir)
        : MultiDimArrayMemoryServiceSkelBase(name, skel, t.named ? DataTypes_namedarray_t : DataTypes_pod_t,
                                             t.element_size, dir)
    {}
    RR_INTRUSIVE_PTR<MessageElementData> DoRead(const std::vector<uint64_t>& memorypos,
                                                const std::vector<uint64_t>& bufferpos,
                                                const std::vector<uint64_t>& count, uint32_t elem_count,
                                                const RR_SHARED_PTR<MultiDimArrayMemoryBase>& mem) override
    {
        RR_UNUSED(bufferpos);
        RR_UNUSED(elem_count);
        return rr_cast<RawMultiDimMemory>(mem)->read(memorypos, count);
    }
    void DoWrite(const std::vector<uint64_t>& memorypos, const RR_INTRUSIVE_PTR<MessageElementData>& buffer,
                 const std::vector<uint64_t>& bufferpos, const std::vector<uint64_t>& count, uint32_t elem_count,
                 const RR_SHARED_PTR<MultiDimArrayMemoryBase>& mem) override
    {
        RR_UNUSED(bufferpos);
        RR_UNUSED(elem_count);
        RR_SHARED_PTR<RawMultiDimMemory> m = rr_cast<RawMultiDimMemory>(mem);
        std::vector<uint64_t> d;
        RawItems src = RawItems::unpack_md(m->type(), buffer, d);
        m->write(memorypos, src, d, std::vector<uint64_t>(d.size(), 0), count);
    }
};

// Clients: the buffer the core passes around is a RawItems (and, multidim, its dims).
struct RawBuffer
{
    RawItems items;
    std::vector<uint64_t> dims;
};

class RawArrayClient : public ArrayMemoryClientBase
{
  public:
    RawArrayClient(const std::string& name, const RR_SHARED_PTR<ServiceStub>& stub, const RawType& t,
                   MemberDefinition_Direction dir)
        : ArrayMemoryClientBase(name, stub, t.named ? DataTypes_namedarray_t : DataTypes_pod_t, t.element_size, dir),
          t_(t)
    {}
    uint64_t length() { return Length(); }
    void read(uint64_t pos, RawBuffer& b, uint64_t count) { ReadBase(pos, &b, 0, count); }
    void write(uint64_t pos, const RawBuffer& b, uint64_t count) { WriteBase(pos, &b, 0, count); }

  protected:
    void UnpackReadResult(const RR_INTRUSIVE_PTR<MessageElementData>& res, void* buffer, uint64_t offset,
                          uint64_t count) override
    {
        RawBuffer& b = *static_cast<RawBuffer*>(buffer);
        RawItems src = RawItems::unpack(t_, res);
        if (src.n != count)
            throw DataTypeMismatchException("memory read returned the wrong count");
        for (uint64_t i = 0; i < count; ++i)
            b.items.set(static_cast<size_t>(offset + i), src, static_cast<size_t>(i));
    }
    RR_INTRUSIVE_PTR<MessageElementData> PackWriteRequest(const void* buffer, uint64_t offset,
                                                          uint64_t count) override
    {
        return static_cast<const RawBuffer*>(buffer)->items.pack(range_idx(offset, count));
    }
    size_t GetBufferLength(const void* buffer) override { return static_cast<const RawBuffer*>(buffer)->items.n; }

  private:
    RawType t_;
};

class RawMultiDimClient : public MultiDimArrayMemoryClientBase
{
  public:
    RawMultiDimClient(const std::string& name, const RR_SHARED_PTR<ServiceStub>& stub, const RawType& t,
                      MemberDefinition_Direction dir)
        : MultiDimArrayMemoryClientBase(name, stub, t.named ? DataTypes_namedarray_t : DataTypes_pod_t,
                                        t.element_size, dir),
          t_(t)
    {}
    std::vector<uint64_t> dims() { return Dimensions(); }
    void read(const std::vector<uint64_t>& pos, RawBuffer& b, const std::vector<uint64_t>& count)
    {
        ReadBase(pos, &b, std::vector<uint64_t>(count.size(), 0), count);
    }
    void write(const std::vector<uint64_t>& pos, const RawBuffer& b, const std::vector<uint64_t>& count)
    {
        WriteBase(pos, &b, std::vector<uint64_t>(count.size(), 0), count);
    }

  protected:
    void UnpackReadResult(const RR_INTRUSIVE_PTR<MessageElementData>& res, void* buffer,
                          const std::vector<uint64_t>& bufferpos, const std::vector<uint64_t>& count,
                          uint64_t elemcount) override
    {
        RR_UNUSED(elemcount);
        RawBuffer& b = *static_cast<RawBuffer*>(buffer);
        std::vector<uint64_t> d;
        RawItems src = RawItems::unpack_md(t_, res, d);
        std::vector<size_t> s = block_idx(d, std::vector<uint64_t>(d.size(), 0), count);
        std::vector<size_t> dst = block_idx(b.dims, bufferpos, count);
        for (size_t i = 0; i < dst.size(); ++i)
            b.items.set(dst[i], src, s[i]);
    }
    RR_INTRUSIVE_PTR<MessageElementData> PackWriteRequest(const void* buffer, const std::vector<uint64_t>& bufferpos,
                                                          const std::vector<uint64_t>& count,
                                                          uint64_t elemcount) override
    {
        RR_UNUSED(elemcount);
        const RawBuffer& b = *static_cast<const RawBuffer*>(buffer);
        return b.items.pack_md(count, block_idx(b.dims, bufferpos, count));
    }

  private:
    RawType t_;
};

// MemoryAccess over the raw classes. read returns, and write takes, an element with a packed
// T[] (array memory) or T[*] (multidim) value.
class RawAccess : public MemoryAccess
{
  public:
    RawAccess(const RawType& t, bool md) : t_(t), md_(md) {}
    bool multidim() const override { return md_; }
    DataTypes type() const override { return t_.named ? DataTypes_namedarray_t : DataTypes_pod_t; }

    std::vector<uint64_t> dims() override
    {
        if (ac_)
            return std::vector<uint64_t>(1, ac_->length());
        if (mc_)
            return mc_->dims();
        if (am_)
            return std::vector<uint64_t>(1, am_->Length());
        return mm_->Dimensions();
    }

    Elem read(const std::vector<uint64_t>& pos, const std::vector<uint64_t>& count) override
    {
        if (!md_)
        {
            check_rank(pos, count, 1);
            if (am_)
                return CreateMessageElement("value", am_->read(pos[0], count[0]));
            RawBuffer b;
            b.items = RawItems(t_, static_cast<size_t>(count[0]));
            ac_->read(pos[0], b, count[0]);
            return CreateMessageElement("value", b.items.pack(range_idx(0, count[0])));
        }
        if (mm_)
            return CreateMessageElement("value", mm_->read(pos, count));
        RawBuffer b;
        b.dims = count;
        b.items = RawItems(t_, static_cast<size_t>(product(count)));
        mc_->read(pos, b, count);
        return CreateMessageElement("value", b.items.pack_md(count, range_idx(0, product(count))));
    }

    void write(const std::vector<uint64_t>& pos, const Elem& data, const std::vector<uint64_t>& count) override
    {
        if (!data)
            throw InvalidArgumentException("no data");
        if (!md_)
        {
            check_rank(pos, count, 1);
            RawBuffer b;
            b.items = RawItems::unpack(t_, data->GetData());
            if (b.items.n != count[0])
                throw InvalidArgumentException("memory data count does not match");
            if (am_)
                am_->write(pos[0], b.items, 0, count[0]);
            else
                ac_->write(pos[0], b, count[0]);
            return;
        }
        RawBuffer b;
        b.items = RawItems::unpack_md(t_, data->GetData(), b.dims);
        if (b.dims != count)
            throw InvalidArgumentException("memory data dims do not match");
        if (mm_)
            mm_->write(pos, b.items, b.dims, std::vector<uint64_t>(count.size(), 0), count);
        else
            mc_->write(pos, b, count);
    }

    RR_INTRUSIVE_PTR<MessageEntry> serve(const RR_INTRUSIVE_PTR<MessageEntry>& m, const RR_SHARED_PTR<Endpoint>& e,
                                         const RR_SHARED_PTR<ServiceSkel>& skel, const std::string& name,
                                         MemberDefinition_Direction direction) override
    {
        boost::mutex::scoped_lock lock(lock_);
        if (am_)
        {
            if (!as_ || skel_.lock() != skel)
            {
                as_ = RR_MAKE_SHARED<RawArraySkel>(name, skel, t_, direction);
                skel_ = skel;
            }
            RR_SHARED_PTR<RawArraySkel> h = as_;
            lock.unlock();
            return h->CallMemoryFunction(m, e, am_);
        }
        if (mm_)
        {
            if (!ms_ || skel_.lock() != skel)
            {
                ms_ = RR_MAKE_SHARED<RawMultiDimSkel>(name, skel, t_, direction);
                skel_ = skel;
            }
            RR_SHARED_PTR<RawMultiDimSkel> h = ms_;
            lock.unlock();
            return h->CallMemoryFunction(m, e, mm_);
        }
        throw InvalidOperationException("not a service memory");
    }

    RawType t_;
    bool md_;
    RR_SHARED_PTR<RawArrayClient> ac_;
    RR_SHARED_PTR<RawMultiDimClient> mc_;
    RR_SHARED_PTR<RawArrayMemory> am_;
    RR_SHARED_PTR<RawMultiDimMemory> mm_;
    boost::mutex lock_;
    RR_SHARED_PTR<RawArraySkel> as_;
    RR_SHARED_PTR<RawMultiDimSkel> ms_;
    RR_WEAK_PTR<ServiceSkel> skel_;
};

// The raw type of a pod or namedarray memory, resolved with the node (and the client's pulled types).
RawType raw_type(const RR_SHARED_PTR<MemoryDefinition>& d, const RR_SHARED_PTR<RobotRaconteurNode>& node,
                 const RR_SHARED_PTR<RRObject>& client)
{
    RR_SHARED_PTR<NamedTypeDefinition> nt =
        d->Type->ResolveNamedType(std::vector<RR_SHARED_PTR<ServiceDefinition> >(), node, client);
    RR_SHARED_PTR<ServiceEntryDefinition> e = RR_DYNAMIC_POINTER_CAST<ServiceEntryDefinition>(nt);
    if (!e)
        throw InvalidOperationException("memory '" + d->Name + "': not a pod or namedarray");
    RawType t;
    t.type = e->ResolveQualifiedName();
    if (e->EntryType == DataTypes_namedarray_t)
    {
        boost::tuple<DataTypes, size_t> nc =
            GetNamedArrayElementTypeAndCount(e, std::vector<RR_SHARED_PTR<ServiceDefinition> >(), node, client);
        t.named = true;
        t.numtype = nc.get<0>();
        t.per = nc.get<1>();
        t.element_size = t.per; // as RobotRaconteurGen
    }
    else if (e->EntryType == DataTypes_pod_t)
        t.element_size =
            EstimatePodPackedElementSize(e, std::vector<RR_SHARED_PTR<ServiceDefinition> >(), node, client);
    else
        throw InvalidOperationException("memory '" + d->Name + "': not a pod or namedarray");
    return t;
}

RR_SHARED_PTR<MemoryDefinition> memory_def(const RR_SHARED_PTR<ServiceEntryDefinition>& type, const std::string& name)
{
    RR_SHARED_PTR<MemoryDefinition> d = RR_DYNAMIC_POINTER_CAST<MemoryDefinition>(find_member(type, name));
    if (!d)
        throw MemberNotFoundException("'" + name + "' is not a memory");
    return d;
}

bool is_raw(const RR_SHARED_PTR<MemoryDefinition>& d) { return d->Type->Type == DataTypes_namedtype_t; }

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
        if (is_raw(d))
        {
            std::shared_ptr<RawAccess> r = std::make_shared<RawAccess>(
                raw_type(d, c->stub->RRGetNode(), c->stub), is_md(d));
            if (r->md_)
                r->mc_ = RR_MAKE_SHARED<RawMultiDimClient>(n, c->stub, r->t_, d->Direction());
            else
                r->ac_ = RR_MAKE_SHARED<RawArrayClient>(n, c->stub, r->t_, d->Direction());
            m->m = r;
        }
        else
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
        if (is_raw(d))
        {
            // data: a packed T[] (array memory) or T[*] (multidim; dims must match)
            if (!data || !data->e)
                throw InvalidArgumentException("a pod or namedarray memory needs its initial data");
            std::shared_ptr<RawAccess> r = std::make_shared<RawAccess>(raw_type(d, n->node, nullptr), md);
            if (md)
            {
                std::vector<uint64_t> d2;
                RawItems items = RawItems::unpack_md(r->t_, data->e->GetData(), d2);
                if (d2 != dv)
                    throw InvalidArgumentException("memory data dims do not match");
                r->mm_ = RR_MAKE_SHARED<RawMultiDimMemory>(RR_MOVE(items), dv);
            }
            else
            {
                RawItems items = RawItems::unpack(r->t_, data->e->GetData());
                if (items.n != dv[0])
                    throw InvalidArgumentException("memory data length does not match");
                r->am_ = RR_MAKE_SHARED<RawArrayMemory>(RR_MOVE(items));
            }
            m->m = r;
        }
        else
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
