import Darwin
import Synchronization

/// Counts work and observes time, memory and cancellation for one execution.
public final class ExecutionBudget: Sendable {
    /// The limits that the caller supplies.
    public struct Limits: Sendable, Hashable, Codable {
        public var seconds: Int64
        public var work: Int64
        public var memoryBytes: Int64

        public init(seconds: Int64, work: Int64, memoryBytes: Int64) {
            self.seconds = seconds
            self.work = work
            self.memoryBytes = memoryBytes
        }
    }

    /// A limit that ended the execution.
    public struct Exhausted: Error, Sendable, Hashable {
        public let limit: String
        public let value: Int64
        public let used: Int64
    }

    private static let samplingInterval: Int64 = 4096
    public let limits: Limits
    private let start = ContinuousClock.now
    private let state = Mutex((work: Int64(0), nextSample: Int64(0)))

    public init(_ limits: Limits) { self.limits = limits }

    /// The work counted so far.
    public var usedWork: Int64 { state.withLock { $0.work } }

    /// Reports `amount` units of completed work.
    ///
    /// - Throws: `Exhausted` at a limit and `CancellationError` after cancellation.
    public func spend(_ amount: Int = 1) throws {
        let (work, sample) = state.withLock { state in
            state.work += Int64(amount)
            let sample = state.work >= state.nextSample
            if sample { state.nextSample = state.work + Self.samplingInterval }
            return (state.work, sample)
        }
        guard work <= limits.work else { throw Exhausted(limit: "work", value: limits.work, used: work) }
        if sample { try observe() }
    }

    /// Returns a counter for one of several computations that run at the same time.
    ///
    /// The owner reports the counted work with `spend` afterwards, so the total does not depend on their order.
    public func meter() -> Meter { Meter(budget: self, earlier: usedWork) }

    /// Counts the work of one computation against what the limit left at its start.
    public struct Meter: Sendable {
        private let budget: ExecutionBudget
        private let earlier: Int64
        public private(set) var used: Int64 = 0
        private var nextSample = 16 * ExecutionBudget.samplingInterval

        fileprivate init(budget: ExecutionBudget, earlier: Int64) {
            self.budget = budget
            self.earlier = earlier
        }

        /// Reports `amount` units of completed work.
        ///
        /// - Throws: `Exhausted` at a limit and `CancellationError` after cancellation.
        public mutating func spend(_ amount: Int = 1) throws {
            used += Int64(amount)
            guard earlier + used <= budget.limits.work else { throw Exhausted(limit: "work", value: budget.limits.work, used: earlier + used) }
            guard used >= nextSample else { return }
            nextSample = used + 16 * ExecutionBudget.samplingInterval
            try budget.observe()
        }
    }

    /// Observes cancellation, time and memory now.
    public func observe() throws {
        try Task.checkCancellation()
        let elapsed = ContinuousClock.now - start
        guard elapsed < .seconds(limits.seconds) else {
            throw Exhausted(limit: "seconds", value: limits.seconds, used: elapsed.components.seconds)
        }
        let memory = try Self.memoryFootprint()
        guard memory <= limits.memoryBytes else {
            throw Exhausted(limit: "memoryBytes", value: limits.memoryBytes, used: memory)
        }
    }

    /// Returns whether an error ended an execution at a limit or by cancellation.
    ///
    /// Such an error says nothing about the input that was processed.
    public static func isEnd(_ error: any Error) -> Bool { error is Exhausted || error is CancellationError }

    /// The memory of the process as the kernel accounts it.
    public static func memoryFootprint() throws -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { throw MemoryObservationFailure(status: status) }
        return Int64(info.phys_footprint)
    }

    /// The kernel did not report the memory of the process.
    public struct MemoryObservationFailure: Error, Sendable {
        public let status: Int32
    }
}
