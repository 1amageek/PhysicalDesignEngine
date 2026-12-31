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
    static let batch = Int64(ProcessInfo.processInfo.environment["RT_B"] ?? "8") ?? 8
    static let weight = Int64(ProcessInfo.processInfo.environment["RT_E"] ?? "105") ?? 105
    static let start = Date()
    static func mark(_ text: String) { write("TIME \(Int(Date().timeIntervalSince(start) * 1000)) \(text)") }
    static func write(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) } }
