// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Service definitions for the Julia packer (CLAUDE.md D9). A definition is dumped as
// tab-separated lines with every named type resolved to its qualified name, so Julia never
// needs to resolve names or call back per value:
//
//   service <name>
//   import <name>
//   entry <struct|pod|namedarray|object> <qualified name> <namedarray element type code> <namedarray count>
//   field <name> <type>                              (struct, pod and namedarray fields)
//   member <kind> <name> <type> <direction> <params> <modifiers>   (object members)
//   enum <qualified name>
//   enumvalue <name> <value>
//   constant <entry name or empty> <name> <type> <value>
//
// <type> is a robdef type string: base[array]{container}, e.g. "double[3,3]",
// "com.example.S{list}", "uint8[*]", "varvalue{string}". <params> is "name:type;name:type".
// <kind> is property, function, event, objref, pipe, callback, wire or memory.
// <direction> is 0 both, 1 readonly, 2 writeonly.
#include "internal.hpp"

#include <sstream>

using namespace RobotRaconteur;

namespace rrjl
{
namespace
{
thread_local std::string dump_buf;

struct Resolver
{
    RR_SHARED_PTR<RobotRaconteurNode> node;
    RR_SHARED_PTR<RRObject> client;
    std::vector<RR_SHARED_PTR<ServiceDefinition> > defs; // searched before the node and client

    std::string named(const RR_SHARED_PTR<TypeDefinition>& t)
    {
        return t->ResolveNamedType(defs, node, client)->ResolveQualifiedName();
    }

    std::string base(const RR_SHARED_PTR<TypeDefinition>& t)
    {
        switch (t->Type)
        {
        case DataTypes_namedtype_t:
            return named(t);
        case DataTypes_varvalue_t:
            return "varvalue";
        case DataTypes_varobject_t:
            return "varobject";
        default:
            return GetRRDataTypeString(t->Type);
        }
    }

    std::string type(const RR_SHARED_PTR<TypeDefinition>& t)
    {
        std::ostringstream s;
        s << base(t);
        if (t->ArrayType == DataTypes_ArrayTypes_array)
        {
            s << "[";
            if (!t->ArrayLength.empty() && t->ArrayLength[0] != 0)
                s << t->ArrayLength[0] << (t->ArrayVarLength ? "-" : "");
            s << "]";
        }
        else if (t->ArrayType == DataTypes_ArrayTypes_multidimarray)
        {
            s << "[";
            if (t->ArrayVarLength || t->ArrayLength.empty())
                s << "*";
            else
                for (size_t i = 0; i < t->ArrayLength.size(); i++)
                    s << (i ? "," : "") << t->ArrayLength[i];
            s << "]";
        }
        switch (t->ContainerType)
        {
        case DataTypes_ContainerTypes_list:
            s << "{list}";
            break;
        case DataTypes_ContainerTypes_map_int32:
            s << "{int32}";
            break;
        case DataTypes_ContainerTypes_map_string:
            s << "{string}";
            break;
        case DataTypes_ContainerTypes_generator:
            s << "{generator}";
            break;
        default:
            break;
        }
        return s.str();
    }

    std::string params(const std::vector<RR_SHARED_PTR<TypeDefinition> >& ps)
    {
        std::string out;
        for (size_t i = 0; i < ps.size(); i++)
            out += (i ? ";" : "") + ps[i]->Name + ":" + type(ps[i]);
        return out;
    }
};

std::string join(const std::vector<std::string>& v, const char* sep)
{
    std::string out;
    for (size_t i = 0; i < v.size(); i++)
        out += (i ? sep : "") + v[i];
    return out;
}

void member_line(std::ostringstream& o, Resolver& r, const RR_SHARED_PTR<MemberDefinition>& m)
{
    std::string kind, type, params;
    int dir = 0;
    if (RR_SHARED_PTR<PropertyDefinition> p = RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(m))
    {
        kind = "property";
        type = r.type(p->Type);
        dir = p->Direction();
    }
    else if (RR_SHARED_PTR<FunctionDefinition> f = RR_DYNAMIC_POINTER_CAST<FunctionDefinition>(m))
    {
        kind = "function";
        type = r.type(f->ReturnType);
        params = r.params(f->Parameters);
    }
    else if (RR_SHARED_PTR<EventDefinition> e = RR_DYNAMIC_POINTER_CAST<EventDefinition>(m))
    {
        kind = "event";
        params = r.params(e->Parameters);
    }
    else if (RR_SHARED_PTR<CallbackDefinition> c = RR_DYNAMIC_POINTER_CAST<CallbackDefinition>(m))
    {
        kind = "callback";
        type = r.type(c->ReturnType);
        params = r.params(c->Parameters);
    }
    else if (RR_SHARED_PTR<ObjRefDefinition> o2 = RR_DYNAMIC_POINTER_CAST<ObjRefDefinition>(m))
    {
        kind = "objref";
        // The object type, qualified; "varobject" stays as written.
        std::string ot = o2->ObjectType;
        if (ot != "varobject" && ot.find('.') == std::string::npos)
            ot = m->ServiceEntry.lock()->ServiceDefinition_.lock()->Name + "." + ot;
        type = ot;
        if (o2->ArrayType == DataTypes_ArrayTypes_array)
            type += "[]";
        else if (o2->ContainerType == DataTypes_ContainerTypes_map_int32)
            type += "{int32}";
        else if (o2->ContainerType == DataTypes_ContainerTypes_map_string)
            type += "{string}";
    }
    else if (RR_SHARED_PTR<PipeDefinition> p2 = RR_DYNAMIC_POINTER_CAST<PipeDefinition>(m))
    {
        kind = "pipe";
        type = r.type(p2->Type);
        dir = p2->Direction();
    }
    else if (RR_SHARED_PTR<WireDefinition> w = RR_DYNAMIC_POINTER_CAST<WireDefinition>(m))
    {
        kind = "wire";
        type = r.type(w->Type);
        dir = w->Direction();
    }
    else if (RR_SHARED_PTR<MemoryDefinition> mm = RR_DYNAMIC_POINTER_CAST<MemoryDefinition>(m))
    {
        kind = "memory";
        type = r.type(mm->Type);
        dir = mm->Direction();
    }
    else
        return;
    o << "member\t" << kind << "\t" << m->Name << "\t" << type << "\t" << dir << "\t" << params << "\t"
      << join(m->Modifiers, ",") << "\n";
}

void constant_lines(std::ostringstream& o, Resolver& r, const std::string& entry,
                    const std::vector<RR_SHARED_PTR<ConstantDefinition> >& cs)
{
    for (const RR_SHARED_PTR<ConstantDefinition>& c : cs)
    {
        std::string v = c->Value;
        for (char& ch : v)
            if (ch == '\t' || ch == '\n')
                ch = ' ';
        // a struct constant ({field: constant, ...}) has the type "struct", which names no type
        bool st = c->Type->Type == DataTypes_namedtype_t && c->Type->TypeString == "struct";
        o << "constant\t" << entry << "\t" << c->Name << "\t" << (st ? std::string("struct") : r.type(c->Type)) << "\t"
          << v << "\n";
    }
}

void entry_lines(std::ostringstream& o, Resolver& r, const RR_SHARED_PTR<ServiceEntryDefinition>& e)
{
    const char* kind = "object";
    switch (e->EntryType)
    {
    case DataTypes_structure_t:
        kind = "struct";
        break;
    case DataTypes_pod_t:
        kind = "pod";
        break;
    case DataTypes_namedarray_t:
        kind = "namedarray";
        break;
    default:
        break;
    }
    int na_type = 0;
    size_t na_count = 0;
    if (e->EntryType == DataTypes_namedarray_t)
    {
        boost::tuple<DataTypes, size_t> tc = GetNamedArrayElementTypeAndCount(
            e, std::vector<RR_SHARED_PTR<ServiceDefinition> >(), r.node, r.client);
        na_type = tc.get<0>();
        na_count = tc.get<1>();
    }
    o << "entry\t" << kind << "\t" << e->ResolveQualifiedName() << "\t" << na_type << "\t" << na_count << "\n";
    for (const RR_SHARED_PTR<MemberDefinition>& m : e->Members)
    {
        if (e->EntryType == DataTypes_object_t)
            member_line(o, r, m);
        else if (RR_SHARED_PTR<PropertyDefinition> p = RR_DYNAMIC_POINTER_CAST<PropertyDefinition>(m))
            o << "field\t" << p->Name << "\t" << r.type(p->Type) << "\n";
    }
    constant_lines(o, r, e->Name, e->Constants);
}

std::string dump(const RR_SHARED_PTR<ServiceDefinition>& def, Resolver& r)
{
    std::ostringstream o;
    o << "service\t" << def->Name << "\n";
    for (const std::string& i : def->Imports)
        o << "import\t" << i << "\n";
    for (const RR_SHARED_PTR<ServiceEntryDefinition>& e : def->Structures)
        entry_lines(o, r, e);
    for (const RR_SHARED_PTR<ServiceEntryDefinition>& e : def->Pods)
        entry_lines(o, r, e);
    for (const RR_SHARED_PTR<ServiceEntryDefinition>& e : def->NamedArrays)
        entry_lines(o, r, e);
    for (const RR_SHARED_PTR<ServiceEntryDefinition>& e : def->Objects)
        entry_lines(o, r, e);
    for (const RR_SHARED_PTR<EnumDefinition>& en : def->Enums)
    {
        o << "enum\t" << def->Name << "." << en->Name << "\n";
        for (const EnumDefinitionValue& v : en->Values)
            o << "enumvalue\t" << v.Name << "\t" << v.Value << "\n";
    }
    constant_lines(o, r, "", def->Constants);
    return o.str();
}

} // namespace

int32_t emit(const std::string& s, const char** out, size_t* out_len)
{
    dump_buf = s;
    *out = dump_buf.data();
    *out_len = dump_buf.size();
    return 0;
}

std::string dump_service_def(const RR_SHARED_PTR<ServiceDefinition>& def, const RR_SHARED_PTR<RobotRaconteurNode>& node,
                             const RR_SHARED_PTR<RRObject>& client,
                             const std::vector<RR_SHARED_PTR<ServiceDefinition> >& defs)
{
    Resolver r;
    r.node = node;
    r.client = client;
    r.defs = defs;
    return dump(def, r);
}
} // namespace rrjl

using namespace rrjl;

extern "C" {

int32_t rrjl_node_service_def(rrjl_node* n, const char* name, size_t name_len, const char** out, size_t* out_len)
{
    RRJL_TRY
    {
        Resolver r;
        r.node = n->node;
        RR_SHARED_PTR<ServiceFactory> f = n->node->GetServiceType(boost::string_ref(name, name_len));
        return emit(dump(f->ServiceDef(), r), out, out_len);
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_client_service_def(rrjl_client* c, const char* name, size_t name_len, const char** out,
                                size_t* out_len)
{
    RRJL_TRY
    {
        if (!c->stub)
            throw InvalidOperationException("client is closed");
        Resolver r;
        r.node = c->stub->RRGetNode();
        r.client = c->stub;
        RR_SHARED_PTR<ServiceFactory> f =
            r.node->GetPulledServiceType(c->stub, boost::string_ref(name, name_len));
        return emit(dump(f->ServiceDef(), r), out, out_len);
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_node_service_def_text(rrjl_node* n, const char* name, size_t name_len, const char** out,
                                   size_t* out_len)
{
    RRJL_TRY
    {
        return emit(n->node->GetServiceType(boost::string_ref(name, name_len))->DefString(), out, out_len);
    }
    RRJL_CATCH(-1)
}

} // extern "C"
