import Foundation
enum RoutingTrace {
    static func value(_ name: String, _ usual: Int64) -> Int64 { ProcessInfo.processInfo.environment["RT_" + name].flatMap(Int64.init) ?? usual }
    static func write(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) } }
