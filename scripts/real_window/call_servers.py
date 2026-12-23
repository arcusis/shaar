# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A STUN and TURN server for calls between two pages on this machine (RFC 8489, RFC 8656).

It listens only on the loopback address and relays only to it. It knows as much of the
protocols as a browser needs for a call, over UDP and over TCP.
"""

from __future__ import annotations

import hashlib
import hmac
import secrets
import selectors
import socket
import struct
import threading
from dataclasses import dataclass, field
from typing import Callable

LOOPBACK = "127.0.0.1"
COOKIE = 0x2112A442
REALM, NONCE, USER, PASSWORD = b"call.test", b"one-nonce", "caller", "loopback"
LIFETIME = 600

BINDING, ALLOCATE, REFRESH, SEND, DATA, PERMIT, CHANNEL = 1, 3, 4, 6, 7, 8, 9
SUCCESS, ERROR, INDICATION = 0x100, 0x110, 0x010
CLASS_BITS = 0x110

USERNAME, INTEGRITY, ERROR_CODE = 0x0006, 0x0008, 0x0009
CHANNEL_NUMBER, LIFETIME_LEFT, PEER, PAYLOAD = 0x000C, 0x000D, 0x0012, 0x0013
REALM_NAME, NONCE_VALUE, RELAYED = 0x0014, 0x0015, 0x0016
TRANSPORT, MAPPED = 0x0019, 0x0020

Address = tuple[str, int]


def pad(length: int) -> int:
    return -length % 4


def attribute(kind: int, value: bytes) -> bytes:
    return struct.pack("!HH", kind, len(value)) + value + bytes(pad(len(value)))


def address_value(address: Address) -> bytes:
    host = struct.unpack("!I", socket.inet_aton(address[0]))[0]
    return struct.pack("!BBHI", 0, 1, address[1] ^ (COOKIE >> 16), host ^ COOKIE)


def read_address(value: bytes) -> Address:
    _, family, port, host = struct.unpack("!BBHI", value[:8])
    if family != 1:
        raise ValueError("Only IPv4 addresses are relayed")
    return socket.inet_ntoa(struct.pack("!I", host ^ COOKIE)), port ^ (COOKIE >> 16)


@dataclass
class Message:
    kind: int
    transaction: bytes
    attributes: list[tuple[int, bytes]] = field(default_factory=list)
    raw: bytes = b""

    @property
    def method(self) -> int:
        return self.kind & ~CLASS_BITS

    def get(self, kind: int) -> bytes | None:
        return next((value for found, value in self.attributes if found == kind), None)

    @classmethod
    def read(cls, raw: bytes) -> Message | None:
        if len(raw) < 20 or raw[0] >> 6:
            return None
        kind, length, cookie = struct.unpack("!HHI", raw[:8])
        if cookie != COOKIE or len(raw) < 20 + length:
            return None
        attributes, place, end = [], 20, 20 + length
        while place + 4 <= end:
            found, size = struct.unpack("!HH", raw[place:place + 4])
            attributes.append((found, raw[place + 4:place + 4 + size]))
            place += 4 + size + pad(size)
        return cls(kind, raw[8:20], attributes, raw[:end])

    def write(self, key: bytes | None = None) -> bytes:
        body = b"".join(attribute(kind, value) for kind, value in self.attributes)
        if key is None:
            return self.header(len(body)) + body
        signed = self.header(len(body) + 24) + body
        return signed + attribute(INTEGRITY, hmac.new(key, signed, hashlib.sha1).digest())

    def header(self, length: int) -> bytes:
        return struct.pack("!HHI", self.kind, length, COOKIE) + self.transaction

    def is_signed_with(self, key: bytes) -> bool:
        """The signature covers everything before it, with the length up to its own end."""
        place = 20
        for kind, value in self.attributes:
            if kind == INTEGRITY:
                head = struct.pack("!HH", self.kind, place + 24 - 20) + self.raw[4:place]
                return hmac.compare_digest(value, hmac.new(key, head, hashlib.sha1).digest())
            place += 4 + len(value) + pad(len(value))
        return False


def signing_key() -> bytes:
    """TURN (RFC 8489, 9.2.2) prescribes MD5 here. It protects nothing: the password stands in this file."""
    return hashlib.md5(f"{USER}:{REALM.decode()}:{PASSWORD}".encode(), usedforsecurity=False).digest()


@dataclass
class Client:
    """One browser socket, and the address that it got for its calls."""

    address: Address
    send: Callable[[bytes], object]
    is_stream: bool = False
    received: bytes = b""
    relay: socket.socket | None = None
    channels: dict[int, Address] = field(default_factory=dict)

    def channel_to(self, peer: Address) -> int | None:
        return next((number for number, known in self.channels.items() if known == peer), None)


def open_both(attempts: int = 20) -> tuple[socket.socket, socket.socket]:
    """One port for UDP and TCP. A port that is free for one can be taken for the other."""
    for attempt in range(attempts):
        datagrams = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        datagrams.bind((LOOPBACK, 0))
        try:
            return datagrams, socket.create_server(datagrams.getsockname())
        except OSError:
            datagrams.close()
            if attempt == attempts - 1:
                raise
    raise ValueError("At least one attempt is needed")


class CallServers:
    """Use it in a `with` block. `relayed` counts the packets that went through TURN."""

    def __init__(self) -> None:
        self.relayed = 0
        self._ready = selectors.DefaultSelector()
        self._datagrams, self._listener = open_both()
        self.port = self._listener.getsockname()[1]
        self._clients: dict[Address, Client] = {}
        self._wake, self._sleep = socket.socketpair()
        for source, action in ((self._datagrams, self._on_datagram), (self._listener, self._on_connection)):
            self._ready.register(source, selectors.EVENT_READ, action)
        self._ready.register(self._sleep, selectors.EVENT_READ, None)
        self._thread = threading.Thread(target=self._run, name="call servers", daemon=True)

    def __enter__(self) -> CallServers:
        self._thread.start()
        return self

    def __exit__(self, *_: object) -> None:
        self._wake.send(b"x")
        self._thread.join(timeout=5)
        for key in list(self._ready.get_map().values()):
            key.fileobj.close()
        self._wake.close()
        self._ready.close()

    def _run(self) -> None:
        while True:
            for key, _ in self._ready.select():
                if key.data is None:
                    return
                try:
                    key.data()
                except (OSError, ValueError, struct.error) as error:
                    print(f"      note  call servers: {error}", flush=True)

    # Sockets

    def _on_datagram(self) -> None:
        data, address = self._datagrams.recvfrom(65535)
        client = self._clients.get(address)
        if client is None:
            client = Client(address, lambda reply: self._datagrams.sendto(reply, address))
            self._clients[address] = client
        self._on_packet(client, data)

    def _on_connection(self) -> None:
        connection, address = self._listener.accept()
        client = Client(address, connection.sendall, is_stream=True)
        self._ready.register(connection, selectors.EVENT_READ,
                             lambda: self._on_stream(client, connection))

    def _on_stream(self, client: Client, connection: socket.socket) -> None:
        data = connection.recv(65535)
        if not data:
            self._ready.unregister(connection)
            connection.close()
            self._release(client)
            return
        client.received += data
        while len(client.received) >= 4:
            kind, length = struct.unpack("!HH", client.received[:4])
            size = 4 + length + pad(length) if kind >> 14 else 20 + length
            if len(client.received) < size:
                return
            packet, client.received = client.received[:size], client.received[size:]
            self._on_packet(client, packet)

    def _on_relay(self, client: Client) -> None:
        """A packet of the other side for this browser."""
        data, peer = client.relay.recvfrom(65535)
        self.relayed += 1
        channel = client.channel_to(peer)
        if channel is None:
            told = Message(DATA | INDICATION, secrets.token_bytes(12),
                           [(PEER, address_value(peer)), (PAYLOAD, data)])
            client.send(told.write())
            return
        packet = struct.pack("!HH", channel, len(data)) + data
        client.send(packet + bytes(pad(len(data))) if client.is_stream else packet)

    # Messages

    def _on_packet(self, client: Client, data: bytes) -> None:
        if data and data[0] >> 6 == 1:
            channel, length = struct.unpack("!HH", data[:4])
            self._send_to_peer(client, client.channels.get(channel), data[4:4 + length])
            return
        message = Message.read(data)
        if message is None:
            return
        if message.kind == BINDING:
            self._answer(client, message, [(MAPPED, address_value(client.address))])
        elif message.kind == SEND | INDICATION:
            peer, payload = message.get(PEER), message.get(PAYLOAD)
            if peer and payload is not None:
                self._send_to_peer(client, read_address(peer), payload)
        elif not message.kind & CLASS_BITS:
            self._on_request(client, message)

    def _on_request(self, client: Client, message: Message) -> None:
        key = signing_key()
        if message.get(USERNAME) != USER.encode() or not message.is_signed_with(key):
            self._refuse(client, message, 401, [(REALM_NAME, REALM), (NONCE_VALUE, NONCE)])
            return
        actions = {ALLOCATE: self._allocate, REFRESH: self._refresh, PERMIT: self._permit, CHANNEL: self._bind}
        action = actions.get(message.method)
        if action is None:
            self._refuse(client, message, 400)
            return
        action(client, message)

    def _allocate(self, client: Client, message: Message) -> None:
        if (message.get(TRANSPORT) or b"\0")[0] != socket.IPPROTO_UDP:
            self._refuse(client, message, 442)
            return
        if client.relay is None:
            client.relay = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            client.relay.bind((LOOPBACK, 0))
            self._ready.register(client.relay, selectors.EVENT_READ, lambda: self._on_relay(client))
        self._answer(client, message, [
            (RELAYED, address_value(client.relay.getsockname())),
            (MAPPED, address_value(client.address)),
            (LIFETIME_LEFT, struct.pack("!I", LIFETIME)),
        ], signing_key())

    def _refresh(self, client: Client, message: Message) -> None:
        wanted = struct.unpack("!I", message.get(LIFETIME_LEFT) or struct.pack("!I", LIFETIME))[0]
        if not wanted:
            self._release(client)
        self._answer(client, message, [(LIFETIME_LEFT, struct.pack("!I", min(wanted, LIFETIME)))], signing_key())

    def _permit(self, client: Client, message: Message) -> None:
        self._answer(client, message, [], signing_key())

    def _bind(self, client: Client, message: Message) -> None:
        number, peer = message.get(CHANNEL_NUMBER), message.get(PEER)
        if not number or not peer:
            self._refuse(client, message, 400)
            return
        client.channels[struct.unpack("!H", number[:2])[0]] = read_address(peer)
        self._answer(client, message, [], signing_key())

    def _send_to_peer(self, client: Client, peer: Address | None, data: bytes) -> None:
        if client.relay is None or peer is None or peer[0] != LOOPBACK:
            return
        self.relayed += 1
        client.relay.sendto(data, peer)

    def _release(self, client: Client) -> None:
        if client.relay is not None:
            self._ready.unregister(client.relay)
            client.relay.close()
            client.relay = None
        client.channels.clear()

    @staticmethod
    def _answer(client: Client, message: Message, attributes: list[tuple[int, bytes]],
                key: bytes | None = None) -> None:
        client.send(Message(message.method | SUCCESS, message.transaction, attributes).write(key))

    @staticmethod
    def _refuse(client: Client, message: Message, code: int,
                attributes: list[tuple[int, bytes]] | None = None) -> None:
        reason = struct.pack("!HBB", 0, code // 100, code % 100)
        client.send(Message(message.method | ERROR, message.transaction,
                            [(ERROR_CODE, reason), *(attributes or [])]).write())
