import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §13.5 items 5, 6, 9.
    final class RingBufferTests {
        @Test
        func testNeverExceedsCapacityAndKeepsNewest() throws {
            var buffer = RingBuffer<Int>(capacity: 10)
            for value in 1...20 { buffer.append(value) }

            #expect(buffer.count == 10)
            #expect(buffer.capacity == 10)
            #expect(buffer.elements == Array(11...20))
            #expect(buffer.newest == 20)
        }

        @Test
        func testPartiallyFilledPreservesOrder() throws {
            var buffer = RingBuffer<Int>(capacity: 5)
            buffer.append(1)
            buffer.append(2)

            #expect(buffer.count == 2)
            #expect(buffer.elements == [1, 2])
            #expect(buffer.newest == 2)
        }

        @Test
        func testEmptyBufferHasNoElements() throws {
            let buffer = RingBuffer<Double>(capacity: 600)

            #expect(buffer.count == 0)
            #expect(buffer.elements.isEmpty)
            #expect(buffer.newest == nil)
        }
    }

    final class InterpolationTests {
        @Test
        func testEndpointsAndMidpoint() throws {
            #expect(abs((Interpolation.value(from: 0.2, to: 0.8, fraction: 0)) - (0.2)) <= (0.0001))
            #expect(abs((Interpolation.value(from: 0.2, to: 0.8, fraction: 1)) - (0.8)) <= (0.0001))
            #expect(abs((Interpolation.value(from: 0.2, to: 0.8, fraction: 0.5)) - (0.5)) <= (0.0001))
        }

        /// SPEC.md §6.6: a late sample holds at the current value. Extrapolation invents data.
        @Test
        func testFractionClampsRatherThanExtrapolating() throws {
            #expect(abs((Interpolation.value(from: 0.2, to: 0.8, fraction: 2)) - (0.8)) <= (0.0001))
            #expect(abs((Interpolation.value(from: 0.2, to: 0.8, fraction: -1)) - (0.2)) <= (0.0001))
        }

        @Test
        func testFractionFromClock() throws {
            let start = ContinuousClock().now
            let halfway = start.advanced(by: .milliseconds(50))
            let late = start.advanced(by: .milliseconds(250))

            #expect(abs((Interpolation.fraction(now: halfway, sampledAt: start, interval: .milliseconds(100))) - (0.5)) <= (0.01))
            #expect(abs((Interpolation.fraction(now: late, sampledAt: start, interval: .milliseconds(100))) - (1.0)) <= (0.0001))
        }
    }

    final class SampleIntervalTests {
        @Test
        func testClassifiesTooSoonUsableAndStale() throws {
            let start = ContinuousClock().now

            #expect(SampleInterval.classify(from: start, to: start.advanced(by: .milliseconds(10))) == .toosoon)
            #expect(SampleInterval.classify(from: start, to: start.advanced(by: .seconds(6))) == .stale)
            guard case .usable(let seconds) = SampleInterval.classify(
                from: start, to: start.advanced(by: .milliseconds(100))
            ) else {
                Issue.record(Comment(rawValue: "100 ms should be a usable interval")); return
            }
            #expect(abs((seconds) - (0.1)) <= (0.001))
        }
    }

    /// SPEC.md §5.2.3: memory is defined from named vm_statistics64 fields, and the parts
    /// must account for the whole.
    final class MemoryProviderTests {
        @Test
        func testTotalMatchesSysctl() throws {
            let expected = try #require(Sysctl.uint64("hw.memsize"))
            var provider = MemoryProvider()

            let sample = try #require(provider.sample().payload)

            #expect(sample.total == expected)
        }

        @Test
        func testCompositionDoesNotExceedTotal() throws {
            var provider = MemoryProvider()

            let sample = try #require(provider.sample().payload)

            #expect(sample.resident + sample.reclaimable + sample.free <= sample.total + sample.pageSize * 8)
            #expect(sample.resident > 0)
            #expect(sample.pageSize > 0)
        }

        @Test
        func testLivePressurePreservesTheKernelValueOrUnavailableReason() throws {
            var provider = MemoryProvider()
            let sample = try #require(provider.sample().payload)
            if let raw = sample.pressureLevel {
                #expect(raw == Sysctl.integer("kern.memorystatus_vm_pressure_level"))
            } else {
                #expect(sample.pressureUnavailableReason != nil)
            }
        }

        /// SPEC.md §5.2.1: page size is read, never hardcoded.
        @Test
        func testPageSizeMatchesSysctl() throws {
            let expected = try #require(Sysctl.integer("hw.pagesize"))
            var provider = MemoryProvider()

            let sample = try #require(provider.sample().payload)

            #expect(Int(sample.pageSize) == expected)
        }
    }
}
