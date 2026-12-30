import Foundation
import PhysicalDesignPublication
import Synchronization
import Testing

@Suite struct RevisionStoreTests {
    private struct Injected: Error {}

    private func withRoot<Result>(_ body: (URL) async throws -> Result) async throws -> Result {
        let root = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)")
        do {
            let result = try await body(root)
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
            return result
        } catch {
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
            throw error
        }
    }

    /// Stages one object and records an outcome that names it.
    private static func attempt(_ store: RevisionStore, _ text: String) throws -> Data {
        if let recorded = try store.outcome(ofRun: "r1") { return recorded }
        let object = try store.stage(Data(text.utf8))
        return try store.decide(run: "r1", Data(object.hexadecimal.utf8))
    }

    /// Every recorded outcome names an object whose bytes are complete.
    private func expectConsistent(_ root: URL) throws -> Data? {
        let store = RevisionStore(root: root)
        guard let recorded = try store.outcome(ofRun: "r1") else { return nil }
        let object = try #require(ObjectID(String(decoding: recorded, as: UTF8.self)))
        _ = try store.object(object)
        return recorded
    }

    @Test func faultAtEveryStepLeavesARepeatableRun() async throws {
        let steps = Mutex(0)
        try await withRoot { root in
            _ = try Self.attempt(RevisionStore(root: root) { _, _ in steps.withLock { $0 += 1 } }, "a")
        }
        let total = steps.withLock { $0 }
        #expect(total > 10)
        for fault in 0..<total {
            try await withRoot { root in
                let position = Mutex(0)
                let store = RevisionStore(root: root) { _, _ in
                    if position.withLock({ value in defer { value += 1 }; return value == fault }) { throw Injected() }
                }
                #expect(throws: Injected.self) { try Self.attempt(store, "a") }
                let before = try expectConsistent(root)
                // A repetition with other bytes must keep an outcome that was already recorded.
                let reply = try Self.attempt(RevisionStore(root: root), "b")
                #expect(before == nil || reply == before)
                #expect(try expectConsistent(root) == reply)
            }
        }
    }

    @Test func concurrentAttemptsShareOneOutcome() async throws {
        try await withRoot { root in
            let replies = try await withThrowingTaskGroup(of: Data.self) { group in
                for index in 0..<16 { group.addTask { try Self.attempt(RevisionStore(root: root), "candidate \(index)") } }
                return try await group.reduce(into: Set<Data>()) { $0.insert($1) }
            }
            #expect(replies.count == 1)
            #expect(try expectConsistent(root) == replies.first)
        }
    }

    @Test func changedBytesAreDetected() async throws {
        try await withRoot { root in
            let store = RevisionStore(root: root)
            let object = try store.stage(Data("original".utf8))
            let file = root.appending(path: "objects/\(object.hexadecimal.prefix(2))/\(object.hexadecimal)")
            try Data("changed!".utf8).write(to: file)
            #expect(throws: PublicationError.corruptObject(object.hexadecimal)) { try store.object(object) }
            #expect(throws: PublicationError.corruptObject(object.hexadecimal)) { try store.stage(Data("original".utf8)) }
        }
    }

    @Test(arguments: ["", "../x", ".hidden", "a/b", String(repeating: "a", count: 129)])
    func unsafeRunNamesAreRefused(_ name: String) async throws {
        _ = try await withRoot { root in
            #expect(throws: PublicationError.invalidRunName(name)) { try RevisionStore(root: root).outcome(ofRun: name) }
        }
    }
}
