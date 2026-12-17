# WireBroadcaster: copy the out value sent to a new connection

**Core:** `ef48663f`, `RobotRaconteurCore/src/WireMember.cpp`, `WireBroadcasterBase::ConnectionConnectedBase`.

## Problem

With `copy_element` set (a broadcaster whose value is a raw `MessageElement`, as in the SWIG
wrappers and this binding), `SetOutValueBase` and `ClientPeekInValueBase` send a
`ShallowCopyMessageElement` of the value. `ConnectionConnectedBase` does not: it sends the stored
`out_value` itself:

```cpp
if (out_value_valid && !detail::WireConnectionBase_IsValueExpired(...))
{
    ep->SetOutValueBase(out_value);
}
```

On a transport with the message-4 string table (TCP), sending encodes the message's elements in
place: names become per-message local codes and the strings are cleared
(`StringTable::DoReplaceString`). The stored `out_value` is then encoded. Every later peek, and
the initial value of every later connection, copies the encoded element, and the receiver throws
`ProtocolError: Invalid local string table code` and closes the transport connection.

A value whose elements have no names of their own (a numeric array) escapes. A struct does not.
The intra transport does not encode, so it hides the problem.

## Reproduction

A service with `wire S state [readonly]` (S a struct) served through a `WireBroadcaster<RR_INTRUSIVE_PTR<MessageElement>>`
with `copy_element = true`, a value set, and a client connecting the wire over `rr+tcp`: the
client logs "Received packet for unconnected wire" (the initial value comes before the connect
reply, see `robotraconteur_lua/docs/upstream-proposals/wire-initial-value-before-connect-reply.md`),
then the next message carrying the value fails with the protocol error.

## Proposed fix

Copy there too:

```cpp
if (!copy_element)
    ep->SetOutValueBase(out_value);
else
    ep->SetOutValueBase(ShallowCopyMessageElement(rr_cast<MessageElement>(out_value)));
```

## Workaround in this binding

`native/src/streams.hpp`, `CopyingWireBroadcaster`: its wire connect callback puts a throwaway
copy into `out_value` around the call to `ConnectionConnectedBase`, and restores the original.
