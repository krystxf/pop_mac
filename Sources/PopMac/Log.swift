import Foundation
import os

/// Writes to the system log, and to stderr while `POP_MAC_DEBUG` is set.
///
/// The last messages are also kept in memory, debug messages included, for **Copy Diagnostics**.
/// A glitch can seldom be made to happen again, and these messages say what Pop Mac decided then.
///
/// `details` holds private data, such as window titles. The system log hides it,
/// unless private data logging is on. Stderr shows it, because only the person
/// who started Pop Mac sees stderr.
enum Log {
    private static let logger = Logger(subsystem: "dev.krystof.popmac", category: "pop")
    static var verbose = ProcessInfo.processInfo.environment["POP_MAC_DEBUG"] != nil

    /// The last messages, without their private details, oldest first. Any thread may log.
    private static let history = OSAllocatedUnfairLock(initialState: [String]())
    private static let historyLength = 500

    static func debug(_ message: @autoclosure () -> String, private details: @autoclosure () -> String? = nil) {
        guard verbose else {
            remember("debug", message())
            return
        }
        write(.debug, "debug", message(), details())
    }

    /// The last messages, one per line, each with the time it was written.
    static var recent: String {
        history.withLock { $0.joined(separator: "\n") }
    }

    private static func remember(_ label: String, _ message: String) {
        let time = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).secondFraction(.fractional(3)))
        history.withLock { lines in
            lines.append("\(time) [\(label)] \(message)")
            if lines.count > historyLength { lines.removeFirst(lines.count - historyLength) }
        }
    }

    static func info(_ message: String, private details: String? = nil) {
        write(.info, "info", message, details)
    }

    static func warn(_ message: String) {
        // Logger.warning writes at the error level.
        write(.error, "warn", message, nil)
    }

    private static func write(_ level: OSLogType, _ label: String, _ message: String, _ details: String?) {
        remember(label, message)
        if let details {
            logger.log(level: level, "\(message, privacy: .public) \(details, privacy: .private)")
        } else {
            logger.log(level: level, "\(message, privacy: .public)")
        }
        if verbose {
            let text = details.map { message + " " + $0 } ?? message
            FileHandle.standardError.write(Data(("[\(label)] " + text + "\n").utf8))
        }
    }
}
