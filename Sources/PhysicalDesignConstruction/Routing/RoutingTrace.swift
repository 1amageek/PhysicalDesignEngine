import Foundation
enum RoutingTrace {
    static func write(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) } }
