import Darwin
import Foundation

/// Turns the first `SIGINT` or `SIGTERM` into a call.
///
/// A second signal terminates the process, as it does without this type.
enum TerminationSignals {
    private static func signals() -> sigset_t {
        var signals = sigset_t()
        sigemptyset(&signals)
        sigaddset(&signals, SIGINT)
        sigaddset(&signals, SIGTERM)
        return signals
    }

    /// Keeps the signals pending until `forward(to:)` receives them.
    ///
    /// Threads inherit the mask, so this has to run before the process starts another thread.
    static func hold() {
        var signals = signals()
        pthread_sigmask(SIG_BLOCK, &signals, nil)
    }

    /// Calls `action` on its own thread when a held signal arrives.
    static func forward(to action: @escaping @Sendable () -> Void) {
        Thread.detachNewThread {
            var signals = signals()
            var received: Int32 = 0
            guard sigwait(&signals, &received) == 0 else { return }
            pthread_sigmask(SIG_UNBLOCK, &signals, nil)
            action()
            // This thread stays the receiver of a second signal.
            while true { sleep(.max) }
        }
    }
}
