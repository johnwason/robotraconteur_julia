// Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
//
// Memories of host objects. Placeholder until the memory step of milestone 2.
#include "streams.hpp"

using namespace RobotRaconteur;

namespace rrjl
{
RR_INTRUSIVE_PTR<MessageEntry> serve_memory(const RR_SHARED_PTR<HostServiceObject>&, const RR_SHARED_PTR<ServiceSkel>&,
                                            const RR_INTRUSIVE_PTR<MessageEntry>& m, const RR_SHARED_PTR<Endpoint>&)
{
    throw MemberNotFoundException("memory '" + m->MemberName.str().to_string() + "' is not supported yet");
}
} // namespace rrjl
