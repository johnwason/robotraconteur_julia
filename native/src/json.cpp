// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// The core's JsonCodec (Robot Raconteur JSON Encoding Standard) over packed MessageElements.
// Julia packs and unpacks (D9); a codec finds named types in the definitions added to it,
// then the node's registered types, then the types a client pulled.
#include "internal.hpp"

#include <RobotRaconteur/Json.h>

using namespace RobotRaconteur;

struct rrjl_json
{
    RR_SHARED_PTR<JsonCodec> codec;
    RR_SHARED_PTR<RobotRaconteurNode> node;
    RR_SHARED_PTR<RRObject> client;
    std::vector<RR_SHARED_PTR<ServiceDefinition> > added; // added to the codec (not the node)
    std::vector<RR_SHARED_PTR<ServiceDefinition> > pulled; // of the client
};

using namespace rrjl;

namespace
{
std::string str(const char* p, size_t n) { return std::string(p, n); }

RR_SHARED_PTR<ServiceDefinition> find_def(rrjl_json* j, const std::string& name)
{
    for (const RR_SHARED_PTR<ServiceDefinition>& d : j->added)
        if (d->Name == name)
            return d;
    if (j->node->IsServiceTypeRegistered(name))
        return j->node->GetServiceType(name)->ServiceDef();
    for (const RR_SHARED_PTR<ServiceDefinition>& d : j->pulled)
        if (d->Name == name)
            return d;
    throw ServiceNotFoundException("service type '" + name + "' is not known to the codec");
}

// The definitions named types resolve through: added, then pulled.
std::vector<RR_SHARED_PTR<ServiceDefinition> > extra_defs(rrjl_json* j)
{
    std::vector<RR_SHARED_PTR<ServiceDefinition> > out = j->added;
    out.insert(out.end(), j->pulled.begin(), j->pulled.end());
    return out;
}

rrjl_elem* new_elem(const Elem& e)
{
    rrjl_elem* h = new rrjl_elem();
    h->e = e;
    return h;
}
} // namespace

extern "C" {

rrjl_json* rrjl_json_new(rrjl_node* n, rrjl_client* c)
{
    RRJL_TRY
    {
        rrjl_json* j = new rrjl_json();
        j->node = n->node;
        j->codec = RR_MAKE_SHARED<JsonCodec>(n->node);
        if (c)
        {
            if (!c->stub)
            {
                delete j;
                throw InvalidOperationException("client is closed");
            }
            j->client = c->stub;
            for (const std::string& name : n->node->GetPulledServiceTypes(c->stub))
            {
                if (n->node->IsServiceTypeRegistered(name))
                    continue;
                RR_SHARED_PTR<ServiceDefinition> d = n->node->GetPulledServiceType(c->stub, name)->ServiceDef();
                j->pulled.push_back(d);
                j->codec->AddServiceDefinition(d);
            }
        }
        return j;
    }
    RRJL_CATCH(nullptr)
}

void rrjl_json_free(rrjl_json* j) { delete j; }

int32_t rrjl_json_add_service_def(rrjl_json* j, const char* def, size_t def_len)
{
    RRJL_TRY
    {
        RR_SHARED_PTR<ServiceDefinition> d = RR_MAKE_SHARED<ServiceDefinition>();
        d->FromString(str(def, def_len));
        // Verify with everything its imports may name.
        std::vector<RR_SHARED_PTR<ServiceDefinition> > all;
        for (const std::string& name : j->node->GetRegisteredServiceTypes())
            if (name != d->Name)
                all.push_back(j->node->GetServiceType(name)->ServiceDef());
        for (const RR_SHARED_PTR<ServiceDefinition>& x : extra_defs(j))
            if (x->Name != d->Name)
                all.push_back(x);
        all.push_back(d);
        VerifyServiceDefinitions(all);
        j->codec->AddServiceDefinition(d);
        j->added.push_back(d);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_json_service_def(rrjl_json* j, const char* name, size_t name_len, const char** out, size_t* out_len)
{
    RRJL_TRY
    {
        return emit(dump_service_def(find_def(j, str(name, name_len)), j->node, j->client, extra_defs(j)), out,
                    out_len);
    }
    RRJL_CATCH(-1)
}

/* option: 1 use_base64, 2 base64 array length threshold, 3 indent, 4 embed service definitions */
int32_t rrjl_json_set_option(rrjl_json* j, int32_t option, int32_t value)
{
    RRJL_TRY
    {
        switch (option)
        {
        case 1:
            j->codec->SetUseBase64(value != 0);
            break;
        case 2:
            j->codec->SetBase64ArrayLengthThreshold(value);
            break;
        case 3:
            j->codec->SetIndent(value);
            break;
        case 4:
            j->codec->SetEmbedServiceDefinitions(value != 0);
            break;
        default:
            throw InvalidArgumentException("unknown JSON codec option");
        }
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_json_get_option(rrjl_json* j, int32_t option, int32_t* value)
{
    RRJL_TRY
    {
        switch (option)
        {
        case 1:
            *value = j->codec->GetUseBase64() ? 1 : 0;
            break;
        case 2:
            *value = j->codec->GetBase64ArrayLengthThreshold();
            break;
        case 3:
            *value = j->codec->GetIndent();
            break;
        case 4:
            *value = j->codec->GetEmbedServiceDefinitions() ? 1 : 0;
            break;
        default:
            throw InvalidArgumentException("unknown JSON codec option");
        }
        return 0;
    }
    RRJL_CATCH(-1)
}

/* document 0: EncodeValue; 1: EncodeDocument. */
int32_t rrjl_json_encode(rrjl_json* j, int32_t document, const rrjl_elem* e, const char* type, size_t type_len,
                         const char** out, size_t* out_len)
{
    RRJL_TRY
    {
        std::string t = str(type, type_len);
        return emit(document ? j->codec->EncodeDocument(e->e, t) : j->codec->EncodeValue(e->e, t), out, out_len);
    }
    RRJL_CATCH(-1)
}

rrjl_elem* rrjl_json_decode_value(rrjl_json* j, const char* json, size_t json_len, const char* type, size_t type_len,
                                  const char* name, size_t name_len)
{
    RRJL_TRY
    {
        return new_elem(j->codec->DecodeValue(boost::string_ref(json, json_len), boost::string_ref(type, type_len),
                                              boost::string_ref(name, name_len)));
    }
    RRJL_CATCH(nullptr)
}

/* The type is returned through (type_out, type_len), valid until the next call on this thread. */
rrjl_elem* rrjl_json_decode_document(rrjl_json* j, const char* json, size_t json_len, const char** type_out,
                                     size_t* type_len)
{
    RRJL_TRY
    {
        std::string t;
        Elem e = j->codec->DecodeDocument(boost::string_ref(json, json_len), t);
        emit(t, type_out, type_len);
        return new_elem(e);
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_json_encode_message_element(rrjl_json* j, const rrjl_elem* e, const char** out, size_t* out_len)
{
    RRJL_TRY
    {
        return emit(j->codec->EncodeMessageElement(e->e), out, out_len);
    }
    RRJL_CATCH(-1)
}

rrjl_elem* rrjl_json_decode_message_element(rrjl_json* j, const char* json, size_t json_len)
{
    RRJL_TRY
    {
        return new_elem(j->codec->DecodeMessageElement(boost::string_ref(json, json_len)));
    }
    RRJL_CATCH(nullptr)
}

} // extern "C"
