import Foundation
enum RoutingTrace {
    static let step = Int64(ProcessInfo.processInfo.environment["RT_S"] ?? "10") ?? 10
    static let isFirstOnly = ProcessInfo.processInfo.environment["RT_F"] != nil
    static let reopens = ProcessInfo.processInfo.environment["RT_R"] != nil
    static let reach = Int64(ProcessInfo.processInfo.environment["RT_H"] ?? "1") ?? 1
    static let isVerbose = ProcessInfo.processInfo.environment["RT_D"] != nil
    static let weight = Int64(ProcessInfo.processInfo.environment["RT_E"] ?? "105") ?? 105
    static func write(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) } }
