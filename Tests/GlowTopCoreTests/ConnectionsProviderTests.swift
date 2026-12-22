import Darwin
import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// 2.1's decode, fixture-driven -- no live sockets needed for `decode(_:pid:fd:processName:)`
    /// itself; `fetchSocketInfo` (the syscall) is exercised only by the live check recorded in
    /// `## What was built` and by 2.2's probe arm.
    final class ConnectionsProviderTests {
        @Test
        func testTcpStateNamesMatchLsofSpellingForAllTwelveValues() throws {
            let expected = [
                "CLOSED", "LISTEN", "SYN_SENT", "SYN_RCVD", "ESTABLISHED", "CLOSE_WAIT",
                "FIN_WAIT_1", "CLOSING", "LAST_ACK", "FIN_WAIT_2", "TIME_WAIT", "RESERVED",
            ]
            for (state, name) in expected.enumerated() {
                #expect(ConnectionsProvider.tcpStateName(state) == name)
            }
            #expect(ConnectionsProvider.tcpStateName(12) == "state 12")
        }

        @Test
        func testIPv4AddressRoundTripsThroughInetNtop() throws {
            var addr4 = in_addr()
            addr4.s_addr = inet_addr("127.0.0.1")
            let ina46 = in4in6_addr(i46a_pad32: (0, 0, 0), i46a_addr4: addr4)
            let (text, scope) = ConnectionsProvider.address(ina46: ina46, ina6: in6_addr(), isIPv6: false, ifindex: 0)
            #expect(text == "127.0.0.1")
            #expect(scope == "")
        }

        @Test
        func testIPv6LinkLocalCarriesItsScope() throws {
            // `lo0` always exists on macOS, so this is a real, deterministic interface index --
            // no mock of `if_indextoname` is needed.
            let index = if_nametoindex("lo0")
            #expect(index != 0, Comment(rawValue: "lo0 should exist on any Mac"))
            var addr6 = in6_addr()
            withUnsafeMutableBytes(of: &addr6) { raw in
                raw[0] = 0xfe
                raw[1] = 0x80
                raw[15] = 0x01
            }
            let (text, scope) = ConnectionsProvider.address(
                ina46: in4in6_addr(), ina6: addr6, isIPv6: true, ifindex: UInt16(index)
            )
            #expect(text.hasPrefix("fe80"), Comment(rawValue: "got \(text)"))
            #expect(scope == "lo0")
        }

        @Test
        func testUDPRowsCarryNoTcpState() throws {
            var info = socket_fdinfo()
            info.psi.soi_kind = Int32(SOCKINFO_IN)
            info.psi.soi_protocol = IPPROTO_UDP
            info.psi.soi_proto.pri_in.insi_lport = Int32(UInt16(53).bigEndian)
            let row = ConnectionsProvider.decode(info, pid: 1, fd: 4, processName: "mDNSResponder")
            #expect(row != nil)
            #expect(row?.transport == .udp)
            #expect(row?.tcpState == nil)
            #expect(row?.localPort == 53)
        }

        @Test
        func testNonSocketAndNonTcpUdpKindsAreSkipped() throws {
            var unInfo = socket_fdinfo()
            unInfo.psi.soi_kind = Int32(SOCKINFO_UN)
            #expect(ConnectionsProvider.decode(unInfo, pid: 1, fd: 1, processName: "x") == nil)

            var kernInfo = socket_fdinfo()
            kernInfo.psi.soi_kind = Int32(SOCKINFO_KERN_EVENT)
            #expect(ConnectionsProvider.decode(kernInfo, pid: 1, fd: 2, processName: "x") == nil)
        }

        @Test
        func testFirstSampleIsLiveNotWarming() throws {
            // Unlike every `MetricProvider`, this reader has no delta arithmetic, so its first
            // sample is `.value`, never `.warming` -- the one place this type's contract differs
            // from every provider before it.
            var provider = ConnectionsProvider()
            switch provider.sample() {
            case .value: break
            case .warming: Issue.record(Comment(rawValue: "first sample should not be .warming"))
            case .unavailable(let reason): Issue.record(Comment(rawValue: "first sample unavailable: \(reason)"))
            }
        }
    }
}
