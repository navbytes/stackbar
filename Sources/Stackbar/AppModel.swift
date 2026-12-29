#if os(macOS)
import AppKit
import Observation
import StackbarHostCore
import StackbarProtocol
import StackbarUI

/// Outbound UI and navigation callbacks injected by the app shell (`AppDelegate`),
/// keeping models, coordinators, and views free of `AppDelegate.shared`.
@MainActor
struct AppRouter {
    var routeURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var showPanel: (String) -> Void = { _ in }
    var showSettings: (SettingsTab?) -> Void = { _ in }
    var showSettingsForPlugin: (PluginController) -> Void = { _ in }
    var showCommandSettings: (CommandKey) -> Void = { _ in }
    var showStore: () -> Void = {}
    var togglePalette: () -> Void = {}
    var applyPaletteHotKey: () -> Void = {}
    var updateWindowPresence: () -> Void = {}
    var syncHyperKey: () -> Void = {}
    var showHUD: (String, Bool) -> Void = { _, _ in }
    var showAlert: (HostNotification) -> Void = { _ in }
    var notify: (HostNotification) -> Void = { _ in }
    var handleWindow: (PluginController, WindowRequest) -> Void = { _, _ in }
    var isPaletteShowing: (CommandKey) -> Bool = { _ in false }
    var hidePalette: () -> Void = {}
    var openInPalette: (CommandRegistry.Entry, CommandStart.Plan, InvocationSource, InvocationContext?) -> Void = { _, _, _, _ in }
}

/// The app's state: the plugins, the services they share, and the things
/// that span plugins (palette, agent gateway, widgets, store).
@MainActor
@Observable
final class AppModel {
    private(set) var controllers: [PluginController] = []
    private(set) var palette = PaletteIndex(includesAppEntries: true)
    private(set) var agentGatewayError: String?
    /// Which Settings page is showing: an app section or a plugin's page.
    var settingsTab = SettingsTab.general
    /// The command Settings → Commands shows.
    var settingsCommand: CommandKey?
    /// The plugin a `stackbar://store/<id>` link asked the Store window to show.
    var storeFocus: String?
    var indexURLs: [String] {
        didSet { UserDefaults.standard.set(indexURLs, forKey: "indexURLs") }
    }
    /// Install newer versions of store plugins without asking. New
    /// capabilities in an update still wait for approval.
    var autoUpdatePlugins: Bool {
        didSet { UserDefaults.standard.set(autoUpdatePlugins, forKey: "autoUpdatePlugins") }
    }
    /// Updates the last store check found and didn't install.
    private(set) var pendingUpdates: [PluginStore.Update] = []
    /// The coding agent "Edit with …" opens on a plugin (Settings › Agents).
    var pluginEditor: PluginEditor {
        didSet { UserDefaults.standard.set(pluginEditor.rawValue, forKey: PluginEditor.defaultsKey) }
    }
    /// The command line `PluginEditor.custom` runs.
    var pluginEditorCommand: String {
        didSet { UserDefaults.standard.set(pluginEditorCommand, forKey: PluginEditor.customCommandKey) }
    }
    var agentGatewayEnabled: Bool {
        didSet {
            UserDefaults.standard.set(agentGatewayEnabled, forKey: "agentGateway")
            updateAgentGateway()
        }
    }

    @ObservationIgnored let log: any HostLogger
    @ObservationIgnored var router: AppRouter
    @ObservationIgnored let services: HostServices
    /// Persistent PTY sessions for plugins that render `ViewNode.terminal`.
    @ObservationIgnored let terminals: TerminalSessionManager
    @ObservationIgnored let keyLayer: MacKeyLayer
    @ObservationIgnored let textExpansion: MacTextExpansion
    /// Stackbar's own updates (Sparkle, in the release build).
    @ObservationIgnored let updater = Updater()
    /// Commands: the registry, preferences, hotkeys and the runner.
    @ObservationIgnored private(set) var commands: CommandCenter!
    /// The Store's indexes, installs and toasts, shared by the Store window
    /// and Settings.
    @ObservationIgnored private(set) var store: StoreModel!
    @ObservationIgnored let ledger: CapabilityLedger
    /// Which plugins are turned off, by id.
    @ObservationIgnored let switches = PluginSwitches()
    /// Plugins taken over by one that `replaces` them.
    @ObservationIgnored let handover: PluginHandover
    @ObservationIgnored let installer = PluginInstaller(pluginsDirectory: StackbarPaths.pluginsDirectory, publishers: PublisherStore(file: StackbarPaths.publishersFile), recordFile: StackbarPaths.dataDirectory.appendingPathComponent("installed.json"))
    @ObservationIgnored let builder = PluginBuilder(stackbarPackage: StackbarPaths.stackbarPackage(), cacheRoot: StackbarPaths.buildCache)
    /// Installing, updating and removing plugins, the same way from the
    /// Store, Settings and the update check.
    @ObservationIgnored private(set) var installation: PluginInstallation!
    @ObservationIgnored let widgets = WidgetSnapshotStore.shared()
    /// Widget renders waiting to be written, and when the next write may go.
    @ObservationIgnored private var widgetQueue = WidgetPublishQueue()
    @ObservationIgnored private var widgetFlush: Task<Void, Never>?
    /// Presses on widget buttons, left by the widget extension.
    @ObservationIgnored private let widgetActions = WidgetActionInbox.shared()
    /// The widget sizes placed on the desktop, which plugins on protocol 31
    /// draw a tree for.
    @ObservationIgnored private(set) var placedWidgetSizes: [WidgetSize] = []
    /// Which plugin tools agents may use (Settings → Agents).
    @ObservationIgnored let agentConsent = AgentConsent(file: StackbarPaths.dataDirectory.appendingPathComponent("agent-tools.json"))
    /// Plugins run in the App Sandbox unless `STACKBAR_SANDBOX=0` (for
    /// debugging a plugin that needs more than its manifest declares).
    @ObservationIgnored let sandbox = ProcessInfo.processInfo.environment["STACKBAR_SANDBOX"] != "0"
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var agentServer: UnixSocketServer?
    @ObservationIgnored var onPluginsChanged: (() -> Void)?
    @ObservationIgnored private var storeTimer: Timer?

    /// Clipboard images and formatted copies the host keeps for plugins.
    /// The folders users chose for plugins (`Stackbar.chooseFolder`).
    nonisolated static let folderGrantsChanged = Notification.Name("io.navbytes.stackbar.folderGrantsChanged")
    nonisolated static let folderGrants = FolderGrants(file: StackbarPaths.dataDirectory.appendingPathComponent("folder-grants.json"))
    nonisolated static let clipboardImages = ClipboardImageStore(directory: StackbarPaths.dataDirectory.appendingPathComponent("ClipboardImages", isDirectory: true))

    /// Loads kept clipboard images for a plugin's row previews; only for
    /// plugins allowed to read the clipboard.
    static func previewImages(for controller: PluginController) -> (any StackbarImageLoader)? {
        guard controller.manifest?.capabilities.contains(.clipboard) == true else { return nil }
        return ClipboardImageLoader(store: clipboardImages)
    }

    init(router: AppRouter = AppRouter(), log: any HostLogger = HostLog.shared) {
        self.router = router
        self.log = log
        let terminals = TerminalSessionManager()
        self.terminals = terminals
        let keyLayer = MacKeyLayer()
        let textExpansion = MacTextExpansion()
        self.keyLayer = keyLayer
        self.textExpansion = textExpansion
        self.handover = PluginHandover(file: StackbarPaths.dataDirectory.appendingPathComponent("handovers.json"), log: log)
        indexURLs = UserDefaults.standard.stringArray(forKey: "indexURLs") ?? []
        autoUpdatePlugins = UserDefaults.standard.object(forKey: "autoUpdatePlugins") as? Bool ?? true
        pluginEditor = UserDefaults.standard.string(forKey: PluginEditor.defaultsKey).flatMap(PluginEditor.init(rawValue:)) ?? .claudeCode
        pluginEditorCommand = UserDefaults.standard.string(forKey: PluginEditor.customCommandKey) ?? ""
        // Off for a new Mac until the user turns it on in Settings › Agents;
        // a Mac that already ran Stackbar keeps the gateway it had (it was on
        // by default before 0.32.0).
        if UserDefaults.standard.object(forKey: "agentGateway") == nil {
            UserDefaults.standard.set(UserDefaults.standard.bool(forKey: WelcomeView.seenKey), forKey: "agentGateway")
        }
        agentGatewayEnabled = UserDefaults.standard.bool(forKey: "agentGateway")
        let bridge = AppModelBridge()
        let ledger = CapabilityLedger(file: StackbarPaths.ledgerFile)
        self.ledger = ledger
        services = HostServices(
            // Saves are written a second after a plugin's last one; quitting
            // and stopping a plugin write what is waiting.
            storage: StorageStore(directory: StackbarPaths.storageDirectory, writeDelay: 1, log: log),
            secrets: StackbarPaths.defaultSecrets(includeEnvironment: false),
            platform: HostServices.Platform(
                notify: { note in Task { @MainActor in bridge.notify(note) } },
                alert: { note in Task { @MainActor in bridge.alert(note) } },
                playSound: { sound in Task { @MainActor in NSSound(named: NSSound.Name(sound.rawValue))?.play() } },
                hud: { message, isError in Task { @MainActor in bridge.showHUD(message, isError: isError) } },
                open: { url in Task { @MainActor in bridge.open(url) } },
                openWith: { url, bundleID in try await Platform.open(url, with: bundleID) },
                // Every plugin's Copy says so, so none has to: a plugin's own
                // HUD after it replaces this one.
                copy: { text in
                    Task { @MainActor in
                        Platform.copy(text)
                        bridge.showHUD("Copied to Clipboard", isError: false)
                    }
                },
                secretMissing: { pluginID, name in bridge.routeSecretMissing(pluginID, name) },
                system: MacSystem(images: Self.clipboardImages, keyLayer: keyLayer, textExpansion: textExpansion),
                approvalNeeded: { pluginID in bridge.reviewAgain(pluginID) },
                window: { pluginID, request in Task { @MainActor in bridge.handleWindow(pluginID, request) } },
                terminalSend: { pluginID, session, text in
                    try await MainActor.run {
                        try terminals.send(pluginID: pluginID, session: session, text: text)
                    }
                },
                terminalClose: { pluginID, session in
                    Task { @MainActor in
                        terminals.close(pluginID: pluginID, session: session)
                    }
                }
            ),
            runs: CommandRunGate(root: StackbarPaths.runDirectory) { pluginID, line in log.write(.info, line, plugin: pluginID) },
            approvedCommands: { ledger.approvedCommandPaths(for: $0) },
            folderGrants: Self.folderGrants
        )
        bridge.model = self
        // A folder removed in Settings (or added): the plugin looks again.
        Self.folderGrants.observe { [weak self] pluginID in
            Task { @MainActor in
                NotificationCenter.default.post(name: AppModel.folderGrantsChanged, object: nil)
                self?.controller(for: pluginID)?.refresh()
            }
        }
        installation = PluginInstallation(installer: installer, ledger: ledger, switches: switches, storage: services.storage, secrets: services.secrets,
                                          helpers: .init(directory: builder.downloadedHelpers, stackbarKit: builder.stackbarKit),
                                          log: log,
                                          trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
        commands = CommandCenter(model: self, services: services)
        // A key layer's assign chord (Right ⌘ ⌥ + a letter) runs the
        // plugin's assign command, as a hotkey would.
        keyLayer.onAssign = { [weak self] key, arguments in
            Task { @MainActor in await self?.commands.run(key, arguments: arguments, source: .hotkey) }
        }
        // A typed keyword runs its plugin's command, which pastes.
        textExpansion.onExpand = { [weak self] key in
            Task { @MainActor in self?.commands.runFromExpansion(key) }
        }
        store = StoreModel(model: self)
    }

    // MARK: - Plugins

    /// Opens the chosen coding agent on a plugin's source.
    func editPlugin(_ file: URL) {
        Platform.editPlugin(file, with: pluginEditor, customCommand: pluginEditorCommand)
    }

    func start() {
        try? FileManager.default.createDirectory(at: StackbarPaths.pluginsDirectory, withIntermediateDirectories: true)
        // Any coding agent started in the plugins folder reads these.
        AgentNotes.write(in: StackbarPaths.pluginsDirectory, stackbarctl: Platform.stackbarctlPath)
        // Refresh the examples already installed; installing new ones stays
        // the user's choice (the welcome prompt or the menu item).
        refreshInstalled()
        bundledStore.syncExamples()
        // Apps, sums and files in the palette come from plugins.
        if !bundledStore.installCore(offered: StackbarPaths.dataDirectory.appendingPathComponent("core-plugins.json"), approvingIn: ledger).isEmpty {
            refreshInstalled()
        }
        commands.start()
        // Right after a Stackbar update no store plugin has a helper for the
        // new StackbarKit. Those wait for the store's prebuilt helpers rather
        // than each being compiled here, which takes minutes.
        let waiting = PrebuiltHelpers.missing(installed: installer.installed, builder: builder)
        let held = Set(waiting.map { Self.normalized(URL(fileURLWithPath: $0.file)) })
        for source in Self.discover() where !held.contains(Self.normalized(source)) { add(source) }
        let watcher = DirectoryWatcher(directory: StackbarPaths.pluginsDirectory)
        watcher.start { [weak self] change in
            Task { @MainActor in self?.apply(change) }
        }
        self.watcher = watcher
        updateAgentGateway()
        listenForWidgetActions()
        listenForWidgetSizes()
        Task {
            await loadAfterFetchingHelpers(waiting)
            await checkStore()
        }
        storeTimer = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkStore() }
        }
    }

    // MARK: - Store

    /// The configured store sources (pure; reads no Keychain secrets).
    var storeSources: [PluginStore.Source] {
        PluginStore.sources(userURLs: indexURLs)
    }

    /// The configured store sources paired with their resolved `StoreAuth` tokens.
    var storeConfiguration: (sources: [PluginStore.Source], auth: StoreAuth) {
        let secrets = services.secrets
        return PluginStore.resolveSources(userURLs: indexURLs) { name in try? secrets.secret(name) }
    }

    /// Compares plugins installed from a store with the indexes: installs
    /// updates (or lists them when automatic updates are off) and moves
    /// withdrawn plugins to the Trash.
    func checkStore() async {
        refreshInstalled()
        let installed = installer.installed
        guard !installed.isEmpty else { return }
        let config = storeConfiguration
        let (catalogs, _) = await PluginStore.load(config.sources, auth: config.auth)
        await refreshHelpers(installed: installed, catalogs: catalogs, auth: config.auth)
        let publishers = installer.publishers
        let review = PluginStore.review(catalogs, installed: installed, isPinned: { publishers.publisher(for: $0) != nil })
        for withdrawn in review.withdrawn {
            let running = controllers.filter { $0.pluginID == withdrawn.installed.id }
            for controller in running { await remove(controller) }
            let stuck = await installation.withdraw(withdrawn.installed, loaded: running.map(\.source))
            let outcome = stuck.isEmpty ? "is in the Trash" : "could not be moved to the Trash and is still in the plugins folder"
            router.notify(HostNotification(pluginID: withdrawn.installed.id, pluginName: "Stackbar", title: "Removed a withdrawn plugin", body: "\(withdrawn.installed.id) \(withdrawn.installed.version) was withdrawn by its publisher and \(outcome): \(withdrawn.reason)"))
        }
        guard autoUpdatePlugins else {
            pendingUpdates = review.updates
            return
        }
        var remaining: [PluginStore.Update] = []
        for update in review.updates {
            if (try? await installUpdate(update, auth: config.auth)) == nil { remaining.append(update) }
        }
        pendingUpdates = remaining
    }

    /// Downloads, verifies and writes a newer version; the folder watcher
    /// then reloads the plugin.
    func installUpdate(_ update: PluginStore.Update, auth: StoreAuth? = nil) async throws {
        let auth = auth ?? storeConfiguration.auth
        let bundle = try await PluginIndex.bundle(for: update.entry, indexURL: update.indexURL, auth: auth)
        guard bundle.manifest.id == update.entry.id else { throw PluginBundle.BundleError.manifestMismatch }
        // Verified before the helper, which can be up to 64 MB, is fetched.
        try bundle.verify()
        let helper = try await prebuiltHelper(for: bundle, indexURL: update.indexURL, auth: auth)
        let file = try installation.install(bundle, helper: helper)
        await reloadOrReplace(pluginID: update.entry.id, at: file)
        pendingUpdates.removeAll { $0.entry.id == update.entry.id }
        refreshInstalled()
    }

    /// Reloads an installed plugin in place, or swaps its controller cleanly
    /// when an update changes its on-disk path (e.g. `.swift` ↔ folder).
    func reloadOrReplace(pluginID: String, at file: URL) async {
        if let controller = controller(for: pluginID) {
            if controller.source.standardizedFileURL == file.standardizedFileURL {
                controller.reload()
            } else {
                await remove(controller)
                add(file)
            }
        } else {
            add(file)
        }
    }

    // MARK: - Prebuilt helpers

    /// The prebuilt helper to install with a store bundle. Throws when this
    /// Mac can't build the plugin and the store has no helper for it yet, so
    /// an update waits rather than breaking a plugin that runs.
    func prebuiltHelper(for bundle: PluginBundle, indexURL: URL, auth: StoreAuth? = nil) async throws -> PrebuiltHelpers.Download? {
        let auth = auth ?? storeConfiguration.auth
        let builder = builder
        let toolchain = await Task.detached { PluginBuilder.hasToolchain }.value
        return try await PrebuiltHelpers.prepare(bundle, indexURL: indexURL, builder: builder, toolchain: toolchain, auth: auth)
    }

    /// Fetches helpers that installed store plugins are missing (after a
    /// Stackbar update, or one installed before helpers existed) and restarts
    /// a plugin that failed for want of one.
    private func refreshHelpers(installed: [PluginInstaller.Installed], catalogs: [PluginStore.Catalog], auth: StoreAuth) async {
        let builder = builder
        let publishers = installer.publishers
        let toolchain = await Task.detached { PluginBuilder.hasToolchain }.value
        let refreshed = await PrebuiltHelpers.refresh(installed: installed, catalogs: catalogs, publishers: publishers, builder: builder, toolchain: toolchain, auth: auth)
        for id in refreshed {
            if let controller = controller(for: id), case .failed = controller.state { controller.reload() }
        }
    }

    /// Loads store plugins that had no helper at launch: each as soon as its
    /// helper arrives, and the rest (which then build here, or wait for a
    /// helper without a compiler) once the store has nothing more or after
    /// `limit`, so a slow network doesn't keep them out of the menu bar.
    private func loadAfterFetchingHelpers(_ waiting: [PluginInstaller.Installed], limit: Duration = .seconds(90)) async {
        guard !waiting.isEmpty else { return }
        let fetch = Task {
            let config = storeConfiguration
            let (catalogs, _) = await PluginStore.load(config.sources, auth: config.auth)
            let builder = builder
            let publishers = installer.publishers
            let toolchain = await Task.detached { PluginBuilder.hasToolchain }.value
            _ = await PrebuiltHelpers.refresh(installed: waiting, catalogs: catalogs, publishers: publishers, builder: builder, toolchain: toolchain, auth: config.auth) { record in
                await self.add(URL(fileURLWithPath: record.file))
            }
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await fetch.value }
            group.addTask { try? await Task.sleep(for: limit) }
            await group.next()
            group.cancelAll()
        }
        // `add` skips any already loaded.
        for record in waiting { add(URL(fileURLWithPath: record.file)) }
    }

    private static func normalized(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    func stop() async {
        prepareForTermination()
        for controller in controllers { await controller.stop() }
    }

    /// The synchronous part of shutting down: stop watching and serving.
    func prepareForTermination() {
        storeTimer?.invalidate()
        storeTimer = nil
        watcher?.stop()
        agentServer?.stop()
        agentServer = nil
        terminals.closeAll()
        services.storage.flushAll()
    }

    func add(_ source: URL) {
        let resolved = source.resolvingSymlinksInPath().standardizedFileURL
        guard !controllers.contains(where: { $0.source.resolvingSymlinksInPath().standardizedFileURL == resolved }) else { return }
        let controller = PluginController(source: source, model: self)
        controllers.append(controller)
        onPluginsChanged?()
        Task { await controller.load() }
    }

    func remove(_ controller: PluginController) async {
        terminals.closeAll(pluginID: controller.pluginID)
        await controller.stop()
        controllers.removeAll { $0 === controller }
        palette.remove(pluginID: controller.pluginID)
        commands.forget(pluginID: controller.pluginID)
        forgetWidget(controller.pluginID)
        onPluginsChanged?()
    }

    /// Removes a plugin (see `PluginInstallation.uninstall`): every copy
    /// loaded under the same id stops first, so nothing of it is left
    /// running. Its saved data stays unless `deleteData`, so installing it
    /// again picks up where it left off.
    /// Returns the files that could not be moved to the Trash.
    @discardableResult
    func uninstall(_ controller: PluginController, deleteData: Bool = false) async -> [URL] {
        let id = controller.pluginID
        let providers = controller.manifest?.capabilities.compactMap { capability -> OAuthProvider? in
            if case .oauth(let provider) = capability { return provider }
            return nil
        } ?? []
        let files = installation.files(of: id, loaded: [controller.source])
        let doomed = controllers.filter { $0 === controller || $0.pluginID == id || files.contains($0.source.standardizedFileURL) }
        for other in doomed { await remove(other) }
        let stuck = await installation.uninstall(id, loaded: doomed.map(\.source), deleteData: deleteData, providers: providers)
        try? Self.folderGrants.removeAll(for: id)
        refreshInstalled()
        return stuck
    }

    /// Removes an installed plugin by id, whether or not it is loaded.
    @discardableResult
    func uninstall(pluginID: String, deleteData: Bool = false) async -> [URL] {
        if let controller = controller(for: pluginID) {
            return await uninstall(controller, deleteData: deleteData)
        } else {
            let stuck = await installation.uninstall(pluginID, deleteData: deleteData)
            try? Self.folderGrants.removeAll(for: pluginID)
            refreshInstalled()
            return stuck
        }
    }

    /// Plugins installed from a store or a bundle, for the store pane.
    private(set) var installedPlugins: [PluginInstaller.Installed] = []

    func refreshInstalled() {
        installedPlugins = installer.installed
    }

    /// A plugin was turned off: take it out of the palette, commands,
    /// widgets and the menu bar until it is turned on again.
    func pluginTurnedOff(_ controller: PluginController) {
        terminals.closeAll(pluginID: controller.pluginID)
        palette.remove(pluginID: controller.pluginID)
        commands.forget(pluginID: controller.pluginID)
        forgetWidget(controller.pluginID)
        onPluginsChanged?()
    }

    /// `manifest`'s plugin is running and reported `commands`: hand over each
    /// plugin it `replaces` that hasn't been yet. Aliases, hotkeys, usage and
    /// favourites move to its commands with the same ids, and the old plugin
    /// is turned off (its page in Settings then offers to uninstall it).
    func handOver(to manifest: Manifest, commands specs: [CommandSpec]) {
        for oldID in handover.pending(for: manifest) {
            let old = controllers.first { $0.pluginID == oldID }
            let wasInstalled = old != nil || installer.installed.contains { $0.id == oldID }
            let oldTitles = Dictionary(commands.registry.commands(for: oldID).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            let moved = handover.hand(from: oldID, to: manifest.id, commands: Dictionary(specs.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }),
                                      oldTitles: oldTitles, preferences: commands.preferences, memory: commands.memory)
            guard wasInstalled else { continue }
            if let old, old.isEnabled {
                old.isEnabled = false
            } else {
                switches.set(oldID, on: false)
            }
            let oldName = old?.name ?? oldID
            let carried = moved.isEmpty ? "" : " Your shortcuts and aliases moved over."
            log.write(.info, "\(manifest.name) replaces \(oldName): turned it off, moved \(moved.count) command preferences", plugin: manifest.id)
            router.notify(HostNotification(pluginID: manifest.id, pluginName: "Stackbar", title: "\(manifest.name) replaces \(oldName)",
                                           body: "\(oldName) is turned off and can be uninstalled from Settings.\(carried)"))
        }
    }

    /// The name of the plugin that took `controller`'s plugin over, if one did.
    func replacement(for controller: PluginController) -> String? {
        guard let id = handover.replacement(of: controller.pluginID) else { return nil }
        return controllers.first { $0.pluginID == id }?.name
    }

    func controller(for pluginID: String) -> PluginController? {
        controllers.first { $0.pluginID == pluginID }
    }

    private func apply(_ change: DirectoryWatcher.Change) {
        for file in change.added { add(file) }
        for file in change.removed {
            if let controller = controllers.first(where: { $0.source.standardizedFileURL == file.standardizedFileURL }) {
                Task { await remove(controller) }
            }
        }
        for file in change.modified {
            controllers.first { $0.source.standardizedFileURL == file.standardizedFileURL }?.reload()
        }
    }

    /// `--plugin <path>` arguments, then every `.swift` file and plugin folder in the plugins folder.
    static func discover() -> [URL] {
        var sources: [URL] = []
        let arguments = CommandLine.arguments
        for (index, argument) in arguments.enumerated() where argument == "--plugin" && index + 1 < arguments.count {
            sources.append(URL(fileURLWithPath: arguments[index + 1]))
        }
        sources += PluginSource.discover(in: StackbarPaths.pluginsDirectory)
        return sources
    }

    /// Installs the first-party plugins from the signed bundles the app
    /// carries and copies the examples into the plugins folder (see
    /// `BundledStore`). Returns how many files were added.
    @discardableResult
    func installExamples() -> Int {
        let added = bundledStore.installMissing()
        for file in added { add(file) }
        refreshInstalled()
        return added.count
    }

    /// The carried plugins the welcome window's user picked.
    func installStarters(_ ids: Set<String>) {
        for file in bundledStore.install(ids: ids) { add(file) }
        refreshInstalled()
    }

    /// The plugins that ship with the app.
    var bundledStore: BundledStore {
        BundledStore(bundlesDirectory: builder.stackbarPackage.appendingPathComponent("Bundles", isDirectory: true),
                     examplesDirectory: builder.stackbarPackage.appendingPathComponent("Examples", isDirectory: true),
                     pluginsDirectory: StackbarPaths.pluginsDirectory,
                     record: StackbarPaths.dataDirectory.appendingPathComponent("bundled.json"),
                     installer: installer)
    }

    // MARK: - Cross-plugin features

    func panelChanged(_ controller: PluginController) {
        // On a copy: mutating `palette` in place tells an open palette it
        // changed even when this render offered the same things.
        var next = palette
        if next.update(pluginID: controller.pluginID, pluginName: controller.name, panel: controller.panel) { palette = next }
    }

    /// The registry or preferences changed: rebuild the palette's commands.
    func commandsChanged() {
        palette.setCommands(commands.registry.entries, preferences: commands.preferences.all)
    }

    func panelsChanged(_ controllers: [PluginController]) {
        palette.setPanels(controllers.map { (pluginID: $0.pluginID, name: $0.name) })
    }

    /// Opens a command of a plugin in the palette (a row's navigate action,
    /// a link, a hotkey).
    func openCommand(pluginID: String, target: CommandTarget, source: InvocationSource) {
        guard let entry = commands.registry.entry(CommandKey(pluginID: pluginID, commandID: target.command)) else {
            router.showHUD("\(target.command) is not a command of this plugin", true)
            return
        }
        commands.start(entry, arguments: target.arguments, source: source)
    }

    /// The widget extension posts a Darwin notification after leaving a
    /// press; presses left while Stackbar was starting are read at once.
    private func listenForWidgetActions() {
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), observer, { _, observer, _, _, _ in
            guard let observer else { return }
            let model = Unmanaged<AppModel>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor in model.drainWidgetActions() }
        }, WidgetActionInbox.notification as CFString, nil, .deliverImmediately)
        drainWidgetActions()
    }

    /// The extension asks for a fresh look when it is drawn at a size the
    /// app hasn't asked plugins for (a widget just added); the app also looks
    /// at launch and after writing widgets.
    private func listenForWidgetSizes() {
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), observer, { _, observer, _, _, _ in
            guard let observer else { return }
            let model = Unmanaged<AppModel>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor in await model.checkPlacedWidgetSizes() }
        }, WidgetSnapshotStore.sizesNotification as CFString, nil, .deliverImmediately)
        placedWidgetSizes = widgets.placedSizes()
        Task { await checkPlacedWidgetSizes() }
    }

    /// Asks WidgetKit which sizes are on the desktop and tells the plugins
    /// when that changed.
    func checkPlacedWidgetSizes() async {
        let sizes = await Platform.placedWidgetSizes()
        guard sizes != placedWidgetSizes else { return }
        placedWidgetSizes = sizes
        try? widgets.writePlacedSizes(sizes)
        for controller in controllers { controller.widgetSizesChanged(sizes) }
    }

    /// Sends each waiting widget press to its plugin, as a panel click would.
    func drainWidgetActions() {
        for press in widgetActions.drain() {
            guard let controller = controller(for: press.pluginID) else { continue }
            // A widget can't show "press again" in time (its reloads are
            // rationed), so an action that asks first opens the panel,
            // where the user presses it with the question in view.
            if controller.asksToConfirm(press.action) {
                router.showPanel(controller.pluginID)
            } else {
                controller.send(press.action, press.value)
            }
        }
    }

    /// A plugin rendered its widget. Renders are coalesced: one that matches
    /// what was last written is dropped, the rest are written together off
    /// the main thread, and WidgetKit is asked to reload at most every few
    /// seconds (it budgets reloads).
    func widgetChanged(_ controller: PluginController) {
        guard let node = controller.widget else { return }
        // The remote images fetched so far; the rest draw their placeholders
        // until they load, which calls this again.
        let sizes = controller.widgetSizes.filter { placedWidgetSizes.contains($0.key) && $0.value != node }
        var snapshot = WidgetSnapshot(pluginID: controller.pluginID, name: controller.name, node: node, sizes: sizes.isEmpty ? nil : sizes)
        var seen = Set<String>()
        let urls = snapshot.trees.flatMap(\.imageURLs).filter { seen.insert($0).inserted }
        let images = urls.prefix(WidgetImages.maxPerWidget).filter { services.images.data(for: $0) != nil }
        snapshot.images = images.isEmpty ? nil : Array(images)
        guard widgetQueue.change(snapshot), widgetFlush == nil else { return }
        let delay = widgetQueue.delay(now: Date())
        widgetFlush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            await self?.flushWidgets()
        }
    }

    private func flushWidgets() async {
        widgetFlush = nil
        let snapshots = widgetQueue.take(now: Date())
        guard !snapshots.isEmpty else { return }
        let store = widgets
        let fetched = services.images
        let failures = await Task.detached { () -> [(String, String)] in
            let failures = snapshots.compactMap { snapshot -> (String, String)? in
                do {
                    // Images first, so the extension never reads a snapshot
                    // naming one that isn't there yet.
                    for url in snapshot.images ?? [] where !store.hasImage(for: url) {
                        guard let data = fetched.data(for: url) else { continue }
                        try store.writeImage(WidgetImages.downsampled(data), for: url)
                    }
                    try store.write(snapshot)
                    return nil
                } catch {
                    return (snapshot.pluginID, "\(error)")
                }
            }
            store.pruneImages()
            return failures
        }.value
        for (pluginID, error) in failures {
            log.write(.warning, "widget: could not write the snapshot the widget shows: \(error)", plugin: pluginID)
        }
        // Removed or turned off while it was being written.
        for snapshot in snapshots where !widgetQueue.remembers(snapshot.pluginID) { widgets.remove(snapshot.pluginID) }
        Platform.reloadWidgets()
        await checkPlacedWidgetSizes()
    }

    private func forgetWidget(_ pluginID: String) {
        widgetQueue.forget(pluginID)
        widgets.remove(pluginID)
    }

    func secretMissing(pluginID: String, name: String) {
        controller(for: pluginID)?.secretMissing(name)
    }

    func runningSupervisors() -> [PluginSupervisor] {
        controllers.compactMap(\.supervisor)
    }

    private func updateAgentGateway() {
        agentServer?.stop()
        agentServer = nil
        agentGatewayError = nil
        guard agentGatewayEnabled else { return }
        let directory = AgentDirectory(model: self)
        let server = MCPServer(name: "stackbar", version: StackbarVersion.current, instructions: "Tools from the plugins running in Stackbar. Call stackbar_plugins to see them.", provider: RuntimeTools(consent: agentConsent) { await directory.supervisors() })
        do {
            try FileManager.default.createDirectory(at: StackbarPaths.dataDirectory, withIntermediateDirectories: true)
            agentServer = try UnixSocketServer(path: StackbarPaths.agentSocket.path) { line in await server.handle(line: line) }
        } catch {
            agentGatewayError = "\(error)"
        }
    }
}

struct ClipboardImageLoader: StackbarImageLoader {
    let store: ClipboardImageStore
    func callAsFunction(_ id: String) -> Data? { store.data(for: id) }
}

/// Lets `HostServices` (which is `Sendable` and built before `AppModel` finishes
/// `init`) call back into the model and its `AppRouter` without touching `AppDelegate.shared`.
final class AppModelBridge: @unchecked Sendable {
    @MainActor weak var model: AppModel?

    func routeSecretMissing(_ pluginID: String, _ name: String) {
        Task { @MainActor in self.model?.secretMissing(pluginID: pluginID, name: name) }
    }

    /// A plugin's declared command moved: its approval shows again.
    func reviewAgain(_ pluginID: String) {
        Task { @MainActor in self.model?.controller(for: pluginID)?.reviewAgain() }
    }

    @MainActor func notify(_ note: HostNotification) {
        model?.router.notify(note)
    }

    @MainActor func alert(_ note: HostNotification) {
        model?.router.showAlert(note)
    }

    @MainActor func showHUD(_ message: String, isError: Bool) {
        model?.router.showHUD(message, isError)
    }

    @MainActor func open(_ url: URL) {
        if let model {
            model.router.routeURL(url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor func handleWindow(_ pluginID: String, _ request: WindowRequest) {
        guard let model, let controller = model.controller(for: pluginID) else { return }
        model.router.handleWindow(controller, request)
    }
}

/// The running plugins, read on the main actor for the agent gateway.
final class AgentDirectory: @unchecked Sendable {
    @MainActor private weak var model: AppModel?

    @MainActor init(model: AppModel) { self.model = model }

    func supervisors() async -> [PluginSupervisor] {
        await MainActor.run { model?.runningSupervisors() ?? [] }
    }
}
#endif
