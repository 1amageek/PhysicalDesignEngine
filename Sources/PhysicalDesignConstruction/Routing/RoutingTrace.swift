import Foundation
enum RoutingTrace {
    static let environment = ProcessInfo.processInfo.environment
    static let growth = value("K", 110), step = value("H", 2)
    static func value(_ name: String, _ usual: Int64) -> Int64 { environment["RT_" + name].flatMap(Int64.init) ?? usual }
    static func write(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) } }
