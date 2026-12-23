# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import socket
import struct
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))

import call_servers as servers  # noqa: E402
from call_servers import CallServers, Message  # noqa: E402


class Caller:
    """The browser's half of the protocol, as far as the server knows it."""

    def __init__(self, server: CallServers, stream: bool = False) -> None:
        kind = socket.SOCK_STREAM if stream else socket.SOCK_DGRAM
        self.socket = socket.socket(socket.AF_INET, kind)
        self.socket.settimeout(5)
        self.socket.connect((servers.LOOPBACK, server.port))
        self.address = self.socket.getsockname()

    def ask(self, kind: int, attributes=(), key: bytes | None = None) -> Message:
        message = Message(kind, b"abcdefghijkl", list(attributes))
        self.socket.send(message.write(key))
        answer = Message.read(self.socket.recv(65535))
        assert answer and answer.transaction == message.transaction
        return answer

    def ask_signed(self, kind: int, *attributes, key: bytes | None = None) -> Message:
        user = (servers.USERNAME, servers.USER.encode())
        return self.ask(kind, [*attributes, user], key or servers.signing_key())

    def allocate(self) -> servers.Address:
        udp = (servers.TRANSPORT, bytes([socket.IPPROTO_UDP, 0, 0, 0]))
        answer = self.ask_signed(servers.ALLOCATE, udp)
        assert answer.kind == servers.ALLOCATE | servers.SUCCESS
        assert answer.is_signed_with(servers.signing_key())
        return servers.read_address(answer.get(servers.RELAYED))


class CallServersTests(unittest.TestCase):
    def setUp(self) -> None:
        self.server = CallServers().__enter__()
        self.addCleanup(self.server.__exit__)

    def caller(self, stream: bool = False) -> Caller:
        caller = Caller(self.server, stream)
        self.addCleanup(caller.socket.close)
        return caller

    def test_tells_a_page_its_own_address(self):
        for stream in (False, True):
            caller = self.caller(stream)
            answer = caller.ask(servers.BINDING)
            self.assertEqual(servers.read_address(answer.get(servers.MAPPED)), caller.address)

    def test_example_of_the_standard(self):
        """The mapped address of RFC 5769, section 2.2."""
        value = bytes.fromhex("0001a147e112a643")
        self.assertEqual(servers.read_address(value), ("192.0.2.1", 32853))
        self.assertEqual(servers.address_value(("192.0.2.1", 32853)), value)

    def test_relays_only_with_the_password(self):
        caller = self.caller()
        first = caller.ask(servers.ALLOCATE)
        self.assertEqual(first.kind, servers.ALLOCATE | servers.ERROR)
        self.assertEqual(first.get(servers.ERROR_CODE)[2:], bytes([4, 1]))
        self.assertEqual(first.get(servers.REALM_NAME), servers.REALM)
        self.assertEqual(caller.ask_signed(servers.ALLOCATE, key=b"wrong").kind,
                         servers.ALLOCATE | servers.ERROR)
        self.assertEqual(caller.allocate()[0], servers.LOOPBACK)

    def test_two_callers_reach_each_other_through_the_relay(self):
        for stream in (False, True):
            left, right = self.caller(stream), self.caller()
            left_relay, right_relay = left.allocate(), right.allocate()
            number = (servers.CHANNEL_NUMBER, struct.pack("!HH", 0x4001, 0))
            peer = (servers.PEER, servers.address_value(right_relay))
            self.assertEqual(left.ask_signed(servers.CHANNEL, number, peer).kind,
                             servers.CHANNEL | servers.SUCCESS)
            left.socket.send(struct.pack("!HH", 0x4001, 5) + b"hello" + bytes(3 if stream else 0))
            heard = Message.read(right.socket.recv(65535))
            self.assertEqual(heard.get(servers.PAYLOAD), b"hello")
            self.assertEqual(servers.read_address(heard.get(servers.PEER)), left_relay)

            back = Message(servers.SEND | servers.INDICATION, b"abcdefghijkl", [
                (servers.PEER, servers.address_value(left_relay)), (servers.PAYLOAD, b"hi")])
            right.socket.send(back.write())
            packet = left.socket.recv(65535)
            self.assertEqual(packet[:6], struct.pack("!HH", 0x4001, 2) + b"hi")
        self.assertEqual(self.server.relayed, 8)

    def test_relays_to_no_other_machine(self):
        caller = self.caller()
        caller.allocate()
        away = Message(servers.SEND | servers.INDICATION, b"abcdefghijkl", [
            (servers.PEER, servers.address_value(("192.0.2.1", 9))), (servers.PAYLOAD, b"x")])
        caller.socket.send(away.write())
        caller.ask(servers.BINDING)
        self.assertEqual(self.server.relayed, 0)

    def test_ends_an_address_that_is_given_back(self):
        caller = self.caller()
        first = caller.allocate()
        none = (servers.LIFETIME_LEFT, struct.pack("!I", 0))
        self.assertEqual(caller.ask_signed(servers.REFRESH, none).kind, servers.REFRESH | servers.SUCCESS)
        self.assertNotEqual(caller.allocate(), first)


if __name__ == "__main__":
    unittest.main()
