# WireBroadcaster: copy the out value sent to a new connection

**Status: merged** upstream in PR #540 (merge `0c9dce87`), with the subscription fix below. This binding
pins a core with both (`1e909a3e`) and no longer carries workarounds.

**Core:** `ef48663f` (before the fix), `RobotRaconteurCore/src/WireMember.cpp`, `WireBroadcasterBase::ConnectionConnectedBase`.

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

## The same bug in subscriptions

`WireSubscriptionBase::SetOutValueAllBase` and `PipeSubscriptionBase::AsyncSendPacketAllBase` pass the
caller's value to every connection. A wrapped connection (`rawelements`) puts a `MessageElement` straight into
the message (`WireBase::PackPacket`), so with two or more connections over TCP or local, every one after the
first gets an encoded element. The flag `PipeSubscription_connection::send_copy_element` would copy, but
nothing sets it. The SWIG wrappers (Python, .NET, MATLAB) escape: they loop over the send iterators and pack a
new element for each connection.

Fix: in both `...AllBase` functions, when the value is a `MessageElement`, send a
`ShallowCopyMessageElement` to each connection. The copy is made there and not in
`PipeSubscription_connection::AsyncSendPacket`, so the wrappers' iterator path is not copied twice.

## Status upstream

Both fixes were made on the branch `wire-broadcaster-connect-copy` of the core, on master `a225ead4`:
`3db11ed7` (broadcaster) and `2cd564fd` (subscriptions). They change function bodies only. The exported
symbols of `libRobotRaconteurCore.so` built from master and from the branch are identical (16158 each).
Merged as PR #540.

## Former workarounds in this binding (removed with the pin move to `1e909a3e`)

`native/src/streams.hpp`, `CopyingWireBroadcaster`: its wire connect callback put a throwaway
copy into `out_value` around the call to `ConnectionConnectedBase`, and restored the original.
`native/src/subscription.cpp`: `rrjl_wiresub_set_out_value_all` and `rrjl_pipesub_send_all` looped over
`WireSubscription_send_iterator` and `PipeSubscription_send_iterator`, with one copy for each connection.
The tests that found the bugs (`test/examples/test_reynard.jl`, a struct wire over TCP, and
`test/unit/test_subscription_local.jl`) now check the core's fixes.
