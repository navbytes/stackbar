import Foundation
import Synchronization

/// The host messages waiting for the runtime, which handles them one at a
/// time.
///
/// Messages that only ask for the plugin's current state collapse while they
/// wait: a refresh trigger already queued for the same reason absorbs the
/// next one, and a queued visibility change for a surface takes the newest
/// value, moving to the back of the line so it still follows what queued
/// in between. Everything else (clicks, commands, tool calls) queues in order.
/// Without this, a host that triggers faster than `refresh()` finishes (a
/// soak at a 5-second tick, a burst of `.apps` triggers) grew the queue
/// without bound and pushed the user's clicks further behind each time.
///
/// The host counts one `settled` per message it sent, so each entry carries
/// how many messages it absorbed and the runtime settles for those too.
final class Mailbox: Sendable {
    struct Entry: Sendable {
        var message: HostMessage
        /// Messages folded into this one, each still owed a `settled`.
        var absorbed = 0
    }

    private struct State: Sendable {
        var entries: [Entry] = []
        var waiter: CheckedContinuation<Entry?, Never>?
        var finished = false
    }

    private let state = Mutex(State())

    /// Queues `message`, or folds it into a waiting one that covers it.
    func push(_ message: HostMessage) {
        let waiter: CheckedContinuation<Entry?, Never>? = state.withLock { state in
            guard !state.finished else { return nil }
            if let waiter = state.waiter {
                state.waiter = nil
                return waiter
            }
            if let index = state.entries.firstIndex(where: { Self.covers($0.message, message) }) {
                // The folded entry takes the newer one's place in line, so it
                // still runs after the clicks queued since the older one.
                var entry = state.entries.remove(at: index)
                entry.message = message
                entry.absorbed += 1
                state.entries.append(entry)
            } else {
                state.entries.append(Entry(message: message))
            }
            return nil
        }
        waiter?.resume(returning: Entry(message: message))
    }

    /// No more messages: the runtime finishes what is queued, then `next`
    /// answers `nil`.
    func finish() {
        let waiter: CheckedContinuation<Entry?, Never>? = state.withLock { state in
            state.finished = true
            let waiter = state.waiter
            state.waiter = nil
            return waiter
        }
        waiter?.resume(returning: nil)
    }

    /// The next message, waiting for one if none is queued. One consumer.
    func next() async -> Entry? {
        await withCheckedContinuation { continuation in
            enum Action {
                case deliver(Entry)
                case finish
                case wait
            }
            let action: Action = state.withLock { state in
                if !state.entries.isEmpty {
                    let entry = state.entries.removeFirst()
                    if state.entries.isEmpty { state.entries = [] }
                    return .deliver(entry)
                } else if state.finished {
                    return .finish
                } else {
                    state.waiter = continuation
                    return .wait
                }
            }
            switch action {
            case .deliver(let entry): continuation.resume(returning: entry)
            case .finish: continuation.resume(returning: nil)
            case .wait: break
            }
        }
    }

    /// Messages waiting, for tests.
    var count: Int { state.withLock { $0.entries.count } }

    /// Whether `queued`, still waiting, makes `new` redundant once it takes
    /// `new`'s values.
    static func covers(_ queued: HostMessage, _ new: HostMessage) -> Bool {
        switch (queued, new) {
        case (.trigger(let a), .trigger(let b)): a == b
        case (.visibility(let a, _), .visibility(let b, _)): a == b
        default: false
        }
    }
}
