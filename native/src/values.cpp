// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// MessageElement trees for the Julia packer (CLAUDE.md D9): null elements, nested lists,
// names and numbers, and reading them back.
#include "internal.hpp"

using namespace RobotRaconteur;

extern "C" {

rrjl_elem* rrjl_elem_new_null(void)
{
    RRJL_TRY
    {
        rrjl_elem* e = new rrjl_elem();
        e->e = CreateMessageElement("", RR_INTRUSIVE_PTR<MessageElementData>());
        return e;
    }
    RRJL_CATCH(nullptr)
}

rrjl_elem* rrjl_elem_new_nested(int32_t datatype, const char* type_name, size_t type_name_len,
                                rrjl_elem* const* children, size_t n)
{
    RRJL_TRY
    {
        std::vector<RR_INTRUSIVE_PTR<MessageElement> > els;
        els.reserve(n);
        for (size_t i = 0; i < n; i++)
            els.push_back(children[i]->e);
        RR_INTRUSIVE_PTR<MessageElementNestedElementList> l = CreateMessageElementNestedElementList(
            static_cast<DataTypes>(datatype), MessageStringRef(boost::string_ref(type_name, type_name_len)), els);
        rrjl_elem* e = new rrjl_elem();
        e->e = CreateMessageElement("", l);
        return e;
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_elem_set_name(rrjl_elem* e, const char* name, size_t name_len)
{
    RRJL_TRY
    {
        e->e->ElementName = MessageStringPtr(std::string(name, name_len));
        e->e->ElementFlags &= ~MessageElementFlags_ELEMENT_NUMBER;
        e->e->ElementFlags |= MessageElementFlags_ELEMENT_NAME_STR;
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_elem_set_number(rrjl_elem* e, int32_t number)
{
    RRJL_TRY
    {
        MessageElement_SetElementNumber(e->e, number);
        return 0;
    }
    RRJL_CATCH(-1)
}

int32_t rrjl_elem_header(const rrjl_elem* e, rrjl_elem_header_t* out)
{
    RRJL_TRY
    {
        const RR_INTRUSIVE_PTR<MessageElement>& m = e->e;
        out->datatype = m->ElementType;
        out->count = m->DataCount;
        // DataCount is only maintained by the serializer; local elements use the data's own size.
        if (RR_INTRUSIVE_PTR<RRBaseArray> a = RR_DYNAMIC_POINTER_CAST<RRBaseArray>(m->GetData()))
            out->count = a->size();
        int32_t num = 0;
        out->has_number = MessageElement_GetElementNumber(m, num) ? 1 : 0;
        out->number = num;
        boost::string_ref nm = m->ElementName.str();
        out->name = nm.data();
        out->name_len = nm.size();
        out->type_name = nullptr;
        out->type_name_len = 0;
        if (m->ElementType == DataTypes_structure_t || m->ElementType == DataTypes_vector_t ||
            m->ElementType == DataTypes_dictionary_t || m->ElementType == DataTypes_list_t ||
            m->ElementType >= DataTypes_pod_t)
        {
            RR_INTRUSIVE_PTR<MessageElementNestedElementList> l = m->CastDataToNestedList();
            if (l)
            {
                boost::string_ref tn = l->TypeName.str();
                out->type_name = tn.data();
                out->type_name_len = tn.size();
                out->count = l->Elements.size();
            }
        }
        return 0;
    }
    RRJL_CATCH(-1)
}

rrjl_elem* rrjl_elem_child(const rrjl_elem* e, size_t i)
{
    RRJL_TRY
    {
        RR_INTRUSIVE_PTR<MessageElementNestedElementList> l = e->e->CastDataToNestedList();
        if (!l)
            throw DataTypeException("element is not a nested list");
        if (i >= l->Elements.size())
            throw OutOfRangeException("nested element index out of range");
        rrjl_elem* c = new rrjl_elem();
        c->e = l->Elements[i];
        return c;
    }
    RRJL_CATCH(nullptr)
}

int32_t rrjl_elem_children(const rrjl_elem* e, rrjl_elem** out, size_t n)
{
    RRJL_TRY
    {
        RR_INTRUSIVE_PTR<MessageElementNestedElementList> l = e->e->CastDataToNestedList();
        if (!l)
            throw DataTypeException("element is not a nested list");
        if (n != l->Elements.size())
            throw InvalidArgumentException("rrjl_elem_children: count mismatch");
        for (size_t i = 0; i < n; i++)
        {
            out[i] = new rrjl_elem();
            out[i]->e = l->Elements[i];
        }
        return 0;
    }
    RRJL_CATCH(-1)
}

} // extern "C"
