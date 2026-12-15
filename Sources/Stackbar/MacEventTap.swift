#if os(macOS)
import ApplicationServices
import Foundation
import StackbarHostCore

/// Routes tap events back to the owning `MacEventTap` on the main run loop.
private let macEventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    nonisolated(unsafe) let event = event
    let tap = Unmanaged<MacEventTap>.fromOpaque(userInfo).takeUnretainedValue()
    let swallow = MainActor.assumeIsolated { tap.dispatch(type, event) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// Shared `CGEventTap` lifecycle for keyboard listeners (`MacKeyLayer`,
/// `MacTextExpansion`, `MacHyperKey`): Accessibility check/prompt/poll,
/// tap creation on the main run loop, timeout re-enable, and teardown.
@MainActor
final class MacEventTap {
    private let name: String
    private let place: CGEventTapPlacement
    private let options: CGEventTapOptions
    private let mask: CGEventMask
    private let logTimeoutReenable: Bool
    private let isWanted: () -> Bool
    private let onStart: () -> Void
    private let onStop: () -> Void
    private let onReset: () -> Void
    private let onEvent: (CGEventType, CGEvent) -> Bool

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var trustPoll: Timer?
    private var promptedForAccess = false
    /// The listener couldn't be made: said once in the log, not on every retry.
    private var reportedTapFailure = false

    init(
        name: String,
        place: CGEventTapPlacement,
        options: CGEventTapOptions,
        events: [CGEventType],
        logTimeoutReenable: Bool = false,
        isWanted: @escaping () -> Bool,
        onStart: @escaping () -> Void = {},
        onStop: @escaping () -> Void = {},
        onReset: @escaping () -> Void = {},
        onEvent: @escaping (CGEventType, CGEvent) -> Bool
    ) {
        self.name = name
        self.place = place
        self.options = options
        self.mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        self.logTimeoutReenable = logTimeoutReenable
        self.isWanted = isWanted
        self.onStart = onStart
        self.onStop = onStop
        self.onReset = onReset
        self.onEvent = onEvent
    }

    var isListening: Bool {
        port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    func sync(prompting: Bool = false) {
        guard isWanted() else {
            stop()
            return
        }
        guard port == nil else { return }
        guard AXIsProcessTrusted() else {
            if prompting, !promptedForAccess {
                promptedForAccess = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
            pollForAccess()
            return
        }
        create()
    }

    func stop() {
        trustPoll?.invalidate()
        trustPoll = nil
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        port = nil
        source = nil
        onStop()
    }

    private func pollForAccess() {
        guard trustPoll == nil else { return }
        trustPoll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted() || !self.isWanted() else { return }
                self.trustPoll?.invalidate()
                self.trustPoll = nil
                self.sync(prompting: false)
            }
        }
    }

    private func create() {
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: place,
            options: options,
            eventsOfInterest: mask,
            callback: macEventTapCallback,
            userInfo: userInfo
        ) else {
            if !reportedTapFailure {
                reportedTapFailure = true
                HostLog.shared.write(.warning, "\(name): could not create the keyboard listener; check Accessibility access")
            }
            pollForAccess()
            return
        }
        reportedTapFailure = false
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
        onStart()
    }

    fileprivate func dispatch(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if logTimeoutReenable {
                HostLog.shared.write(.warning, "\(name): macOS paused the keyboard listener; turning it back on")
            }
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            onReset()
            return false
        }
        return onEvent(type, event)
    }
}
#endif
