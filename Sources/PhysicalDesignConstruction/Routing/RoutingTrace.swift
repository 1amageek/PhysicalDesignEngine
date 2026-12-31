import Foundation
enum RoutingTrace {
    static let step = Int64(ProcessInfo.processInfo.environment["RT_S"] ?? "10") ?? 10
    static let reach = Int64(ProcessInfo.processInfo.environment["RT_H"] ?? "1") ?? 1
    static let isVerbose = ProcessInfo.processInfo.environment["RT_D"] != nil
    static let crowdStart = Int64(ProcessInfo.processInfo.environment["RT_A"] ?? "75") ?? 75
    static let crowdSlope = Int64(ProcessInfo.processInfo.environment["RT_K"] ?? "100") ?? 100
    static let overSlope = Int64(ProcessInfo.processInfo.environment["RT_O"] ?? "64") ?? 64
    static let isWide = ProcessInfo.processInfo.environment["RT_W"] != "0"
    static let period = Int(ProcessInfo.processInfo.environment["RT_U"] ?? "2") ?? 2
    static let growth = Int64(ProcessInfo.processInfo.environment["RT_G"] ?? "110") ?? 110
    static let initial = Int64(ProcessInfo.processInfo.environment["RT_I"] ?? "4") ?? 4
    nonisolated(unsafe) static var discarded = 0, batches = 0, kept = 0
    static let cap = Int(ProcessInfo.processInfo.environment["RT_M"] ?? "6") ?? 6
    nonisolated(unsafe) static var after: [String: [Int]] = [:]
    nonisolated(unsafe) static var levels: [Int: [Int]] = [:], before: [Int: Int64] = [:], last: Set<Int> = []
    static let capPrice = Int(ProcessInfo.processInfo.environment["RT_MP"] ?? "6") ?? 6
    static let capKeep = Int(ProcessInfo.processInfo.environment["RT_MK"] ?? "6") ?? 6
    static let isOpenShown = ProcessInfo.processInfo.environment["RT_OPEN"] != nil
    static let pricePeriod = Int(ProcessInfo.processInfo.environment["RT_PP"] ?? "2") ?? 2
    static let fade = Int64(ProcessInfo.processInfo.environment["RT_F"] ?? "100") ?? 100
    static let base = Int64(ProcessInfo.processInfo.environment["RT_HB"] ?? "50") ?? 50
    static let progress = Int(ProcessInfo.processInfo.environment["RT_P"] ?? "95") ?? 95
    static let batch = Int64(ProcessInfo.processInfo.environment["RT_B"] ?? "8") ?? 8
    static let weight = Int64(ProcessInfo.processInfo.environment["RT_E"] ?? "105") ?? 105
    static let start = Date()
    static func mark(_ text: String) { write("TIME \(Int(Date().timeIntervalSince(start) * 1000)) \(text)") }
    static func write(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) } }
