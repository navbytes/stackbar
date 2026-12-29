#if canImport(SwiftUI) && canImport(AppKit)
import AppKit
import SwiftUI

/// Apps' icons by bundle id, for rows that name an app. Looked up once.
///
/// `icon` and `fileIcon` look up at once, on the caller's thread, for
/// snapshots (which can't wait). A row on screen uses `cached` and `load`
/// (see `LookupIcon`): the Workspace lookup and the bitmap are done off the
/// main thread, so the first draw of a list of many apps doesn't stall.
@MainActor
public enum AppIcons {
    private static var cache: [String: NSImage?] = [:]
    private static var files: [String: NSImage] = [:]

    /// A picture handed from the task that drew it; it is not touched again there.
    private struct Drawn: @unchecked Sendable {
        let image: NSImage?
    }

    /// A file or folder's Finder icon, kept for the next draw.
    public static func fileIcon(_ path: String) -> NSImage {
        if let cached = files[path] { return cached }
        if files.count > 500 { files = [:] }
        let image = flattened(NSWorkspace.shared.icon(forFile: path))
        files[path] = image
        return image
    }

    public static func icon(_ bundleID: String) -> NSImage? {
        if let cached = cache[bundleID] { return cached }
        let image = renderApp(bundleID)
        cache[bundleID] = image
        return image
    }

    /// The icon if it was looked up before; nothing is fetched.
    public static func cached(appIcon: String?, fileIcon path: String?) -> NSImage? {
        // A remembered miss (`.some(nil)`) is not an answer: the file icon
        // is still tried.
        if let appIcon, let known = cache[appIcon], let image = known { return image }
        if let path, let known = files[path] { return known }
        return nil
    }

    /// The icon of the app or file, looked up off the main thread and kept.
    /// An app wins when both are named, as in a row. Nil when there is none.
    public static func load(appIcon: String?, fileIcon path: String?) async -> NSImage? {
        if let appIcon {
            // A remembered miss (`.some(nil)`) falls through to the file icon.
            var image: NSImage?
            if let known = cache[appIcon] {
                image = known
            } else {
                let drawn = await Task.detached(priority: .userInitiated) { Drawn(image: renderApp(appIcon)) }.value
                cache[appIcon] = drawn.image
                image = drawn.image
            }
            if let image { return image }
        }
        guard let path else { return nil }
        if let known = files[path] { return known }
        let drawn = await Task.detached(priority: .userInitiated) { Drawn(image: renderFile(path)) }.value
        if files.count > 500 { files = [:] }
        files[path] = drawn.image
        return drawn.image
    }

    private nonisolated static func renderApp(_ bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { url in
            flattened(NSWorkspace.shared.icon(forFile: url.path))
        }
    }

    private nonisolated static func renderFile(_ path: String) -> NSImage {
        flattened(NSWorkspace.shared.icon(forFile: path))
    }

    /// The icon drawn once into a plain bitmap. Workspace icons are lazy,
    /// many-sized images that `ImageRenderer` draws as a grey veil over the
    /// whole snapshot; a bitmap draws like any other picture.
    private nonisolated static func flattened(_ icon: NSImage) -> NSImage {
        let points = NSSize(width: 32, height: 32)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            icon.size = points
            return icon
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        icon.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = points
        let image = NSImage(size: points)
        image.addRepresentation(bitmap)
        return image
    }
}

/// A row's app or file icon, drawn when it is known and `placeholder` until
/// then, so a list of many apps appears at once and the icons fill in. A
/// snapshot looks the icon up at once: it draws a single frame.
public struct LookupIcon<Icon: View, Placeholder: View>: View {
    let appIcon: String?
    let fileIcon: String?
    let icon: (NSImage) -> Icon
    let placeholder: Placeholder
    @State private var loaded: NSImage?
    @Environment(\.stackbarSnapshot) private var snapshot

    public init(appIcon: String?, fileIcon: String?, @ViewBuilder icon: @escaping (NSImage) -> Icon, @ViewBuilder placeholder: () -> Placeholder) {
        self.appIcon = appIcon
        self.fileIcon = fileIcon
        self.icon = icon
        self.placeholder = placeholder()
    }

    public var body: some View {
        Group {
            if let image = known {
                icon(image)
            } else {
                placeholder
            }
        }
        .task(id: "\(appIcon ?? "")|\(fileIcon ?? "")") {
            guard !snapshot, AppIcons.cached(appIcon: appIcon, fileIcon: fileIcon) == nil else { return }
            loaded = await AppIcons.load(appIcon: appIcon, fileIcon: fileIcon)
        }
    }

    private var known: NSImage? {
        if snapshot { return appIcon.flatMap(AppIcons.icon) ?? fileIcon.map(AppIcons.fileIcon) }
        return AppIcons.cached(appIcon: appIcon, fileIcon: fileIcon) ?? loaded
    }
}
#endif
