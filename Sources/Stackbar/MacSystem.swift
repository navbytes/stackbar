#if os(macOS)
import AppKit
import EventKit
import IOKit.ps
import IOKit.pwr_mgt
import StackbarHostCore
import StackbarProtocol
import UniformTypeIdentifiers

/// The macOS implementation of `SystemServices`, split per capability port
/// across `MacClipboard`, `MacCalendar`, `MacReminders`, `MacContext`,
/// `MacWindows`, `MacMenus`, `MacKeyLayer`, `MacTextExpansion`, `MacFinding`,
/// `MacSensors`, `MacSystemActions`, `MacSystemTools`, and `MacColorAndDictionary`.
/// `HostServices` checks each plugin's capabilities before anything here runs.
final class MacSystem: SystemServices, @unchecked Sendable {
    private let lock = NSLock()
    private var assertions: [String: [IOPMAssertionID]] = [:]
    let images: ClipboardImageStore
    let installedApps = InstalledApps()
    let keyLayer: MacKeyLayer
    let textExpansion: MacTextExpansion
    let store = EKEventStore()
    /// The last app the user was in that wasn't Stackbar: where a paste goes,
    /// and whose menus and context are read when Stackbar itself is
    /// frontmost. (A copy made then came from Stackbar, and says so.)
    @MainActor private(set) var previousApp: NSRunningApplication?
    @MainActor private var observer: NSObjectProtocol?

    init(images: ClipboardImageStore, keyLayer: MacKeyLayer, textExpansion: MacTextExpansion) {
        self.images = images
        self.keyLayer = keyLayer
        self.textExpansion = textExpansion
        Task { @MainActor in self.watchActivations() }
    }

    @MainActor private func watchActivations() {
        previousApp = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != getpid() else { return }
            MainActor.assumeIsolated { self?.previousApp = app }
        }
    }

    // MARK: Power

    func keepAwake(_ request: KeepAwakeRequest?, pluginID: String) throws {
        try lock.withLock {
            for id in assertions.removeValue(forKey: pluginID) ?? [] { IOPMAssertionRelease(id) }
            guard let request else { return }
            var held: [IOPMAssertionID] = []
            let kinds = request.display ? ["PreventUserIdleDisplaySleep", "PreventUserIdleSystemSleep"] : ["PreventUserIdleSystemSleep"]
            for kind in kinds {
                var id = IOPMAssertionID(0)
                let result = IOPMAssertionCreateWithName(kind as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), request.reason as CFString, &id)
                guard result == kIOReturnSuccess else {
                    for id in held { IOPMAssertionRelease(id) }
                    throw SystemServiceError("macOS refused the power assertion (\(result))")
                }
                held.append(id)
            }
            assertions[pluginID] = held
        }
    }

    func systemStatus() -> SystemStatus {
        var status = SystemStatus()
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            if let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
                status.onACPower = (providing as String) == "AC Power"
            }
            let sources = (IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]) ?? []
            for source in sources {
                guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      description["Type"] as? String == "InternalBattery" else { continue }
                if let current = description["Current Capacity"] as? Int, let maximum = description["Max Capacity"] as? Int, maximum > 0 {
                    status.batteryLevel = min(1, Double(current) / Double(maximum))
                }
                status.charging = description["Is Charging"] as? Bool ?? false
            }
        }
        status.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        status.runningApps = onMain {
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
                .compactMap { app in app.bundleIdentifier.map { SystemStatus.App(id: $0, name: app.localizedName ?? $0) } }
        }
        status.keptAwakeBy = lock.withLock { assertions.keys.sorted() }
        status.externalDisplays = Self.externalDisplayCount()
        let network = Self.networkCounters()
        status.networkBytesReceived = network.received
        status.vpnActive = network.vpn
        return status
    }

    /// Active displays that aren't the built-in panel.
    static func externalDisplayCount() -> Int {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return 0 }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return 0 }
        return displays.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }.count
    }

    /// Bytes received across physical interfaces since boot, and whether a
    /// tunnel interface carries an IPv4 address (macOS's own utuns, used by
    /// iCloud and Handoff, only have IPv6 link-local addresses).
    static func networkCounters() -> (received: UInt64, vpn: Bool) {
        var received: UInt64 = 0
        var vpn = false
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return (0, false) }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let name = String(cString: entry.ifa_name)
            let tunnel = name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")
            if tunnel, address.pointee.sa_family == UInt8(AF_INET) { vpn = true }
            if address.pointee.sa_family == UInt8(AF_LINK), !tunnel, !name.hasPrefix("lo"), let data = entry.ifa_data {
                received &+= UInt64(data.assumingMemoryBound(to: if_data.self).pointee.ifi_ibytes)
            }
        }
        return (received, vpn)
    }

    // MARK: Files and apps

    func chooseFile(types: [String], for pluginName: String) async throws -> ChosenFile? {
        let url: URL? = await MainActor.run {
            let panel = NSOpenPanel()
            panel.message = "\(pluginName) asks for a file"
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            let kinds = types.compactMap { UTType(filenameExtension: $0) }
            if !kinds.isEmpty { panel.allowedContentTypes = kinds }
            NSApp.activate()
            return panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= ChosenFile.maxBytes else { throw SystemServiceError("\(url.lastPathComponent) is larger than 5 MB") }
        return ChosenFile(name: url.lastPathComponent, data: try Data(contentsOf: url))
    }

    func chooseFolder(prompt: String?, startingAt: String?, for pluginName: String) async throws -> String? {
        await MainActor.run {
            let panel = NSOpenPanel()
            panel.message = prompt.map { "\(pluginName): \($0)" } ?? "\(pluginName) asks for a folder. Its commands can run in the folder you choose."
            panel.prompt = "Choose"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = false
            panel.allowsMultipleSelection = false
            if let startingAt { panel.directoryURL = URL(fileURLWithPath: startingAt, isDirectory: true) }
            NSApp.activate()
            return panel.runModal() == .OK ? panel.url?.path : nil
        }
    }

    func saveFile(name: String, data: Data, for pluginName: String) async throws -> String? {
        let url: URL? = await MainActor.run {
            let panel = NSSavePanel()
            panel.message = "\(pluginName) saves a file"
            panel.nameFieldStringValue = name
            NSApp.activate()
            return panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return nil }
        try data.write(to: url, options: .atomic)
        return url.path
    }

    func resolveApplication(_ nameOrPath: String) async -> String? {
        if nameOrPath.hasPrefix("/") || nameOrPath.hasPrefix("~") {
            return Bundle(path: NSString(string: nameOrPath).expandingTildeInPath)?.bundleIdentifier
        }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: nameOrPath) != nil { return nameOrPath }
        let name = nameOrPath.hasSuffix(".app") ? String(nameOrPath.dropLast(4)) : nameOrPath
        // The finding calls' list, rescanned every few minutes, so an app
        // installed since launch is found too.
        let apps = await installedApps.list().filter { $0.kind == .app }
        return apps.first { app in
            app.name.caseInsensitiveCompare(name) == .orderedSame
                || URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame
        }?.id
    }

    func onMain<T: Sendable>(_ body: @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(body) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }
}
#endif
