import Foundation
import StackbarProtocol
#if canImport(CryptoKit)
import CryptoKit
#endif

/// A signed, distributable plugin: one `.stackbarplugin` JSON file with the
/// source, its manifest, and an Ed25519 signature by its publisher.
///
/// Format 1 carries a single Swift file (`source`). Format 2 carries a folder
/// plugin's Swift files (`files`) and optional base64-encoded `Resources/`
/// (`resources`), signed over the canonical `stackbartree/1` `sourceDigest`.
///
/// Bundles carry source, not binaries: the host builds every plugin locally,
/// which is what makes the per-plugin sandbox possible, and lets anyone read
/// what they install. The signature covers the source and the manifest, and
/// the host pins each plugin id to the first publisher key it saw (trust on
/// first use), so an update signed by someone else is refused.
public struct PluginBundle: Codable, Equatable, Sendable {
    public static let fileExtension = "stackbarplugin"

    public struct Publisher: Codable, Equatable, Sendable {
        public var name: String
        /// Raw 32-byte Ed25519 public key, base64.
        public var publicKey: String
    }

    public var format = 1
    public var manifest: Manifest
    /// Single-file source (format 1). Empty for format 2 folder bundles.
    public var source: String
    /// Folder plugin Swift sources keyed by normalized relative path (format 2).
    public var files: [String: String]?
    /// Folder plugin `Resources/` files keyed by normalized relative path, base64-encoded (format 2).
    public var resources: [String: String]?
    /// SHA-256 of `source` (format 1) or canonical `stackbartree/1` digest (format 2), hex.
    public var sourceDigest: String
    public var publisher: Publisher
    /// Ed25519 signature of `signedBytes`, base64.
    public var signature: String

    public var isFolder: Bool { format == 2 }

    public init(
        format: Int = 1,
        manifest: Manifest,
        source: String = "",
        files: [String: String]? = nil,
        resources: [String: String]? = nil,
        sourceDigest: String,
        publisher: Publisher,
        signature: String
    ) {
        self.format = format
        self.manifest = manifest
        self.source = source
        self.files = files
        self.resources = resources
        self.sourceDigest = sourceDigest
        self.publisher = publisher
        self.signature = signature
    }

    enum CodingKeys: String, CodingKey {
        case format, manifest, source, files, resources, sourceDigest, publisher, signature
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decodeIfPresent(Int.self, forKey: .format) ?? 1
        manifest = try container.decode(Manifest.self, forKey: .manifest)
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        files = try container.decodeIfPresent([String: String].self, forKey: .files)
        resources = try container.decodeIfPresent([String: String].self, forKey: .resources)
        sourceDigest = try container.decode(String.self, forKey: .sourceDigest)
        publisher = try container.decode(Publisher.self, forKey: .publisher)
        signature = try container.decode(String.self, forKey: .signature)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(format, forKey: .format)
        try container.encode(manifest, forKey: .manifest)
        if format == 1 {
            try container.encode(source, forKey: .source)
        } else {
            try container.encode(files ?? [:], forKey: .files)
            if let resources, !resources.isEmpty {
                try container.encode(resources, forKey: .resources)
            }
        }
        try container.encode(sourceDigest, forKey: .sourceDigest)
        try container.encode(publisher, forKey: .publisher)
        try container.encode(signature, forKey: .signature)
    }

    /// What the signature covers: the format, the manifest (canonical JSON)
    /// and the source digest.
    public static func signedBytes(format: Int = 1, manifest: Manifest, sourceDigest: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data("stackbarplugin/\(format)\n".utf8)
        data.append(try encoder.encode(manifest))
        data.append(Data("\n\(sourceDigest)".utf8))
        return data
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> PluginBundle {
        let bundle = try JSONDecoder().decode(PluginBundle.self, from: data)
        guard bundle.format == 1 || bundle.format == 2 else { throw BundleError.unsupportedFormat(bundle.format) }
        return bundle
    }

    /// Checks the digest, folder safety rules (format 2), and the signature.
    /// Doesn't check who the publisher is; `PublisherStore` does that.
    public func verify() throws {
        switch format {
        case 1:
            guard SHA256.hex(Data(source.utf8)) == sourceDigest else { throw BundleError.digestMismatch }
        case 2:
            let (swiftData, resourceData) = try decodedFolderContents()
            guard PluginSource.treeDigest(swiftFiles: swiftData, resources: resourceData) == sourceDigest else {
                throw BundleError.digestMismatch
            }
        default:
            throw BundleError.unsupportedFormat(format)
        }
        let problems = manifest.problems
        guard problems.isEmpty else { throw BundleError.badManifest(problems) }
        guard let key = Data(base64Encoded: publisher.publicKey), let signatureData = Data(base64Encoded: signature) else {
            throw BundleError.badSignature
        }
        guard try Signing.verify(signatureData, of: Self.signedBytes(format: format, manifest: manifest, sourceDigest: sourceDigest), publicKey: key) else {
            throw BundleError.badSignature
        }
    }

    /// Validates and decodes a format 2 bundle's files and resources.
    func decodedFolderContents() throws -> (swiftFiles: [String: Data], resources: [String: Data]) {
        guard let files, !files.isEmpty else { throw BundleError.invalidFiles("folder bundle has no Swift files") }
        let hasEntry = files.keys.contains(where: PluginSource.isEntryFileName)
        guard hasEntry else { throw BundleError.invalidFiles("folder bundle has no \(PluginSource.entryFileName) entry file") }

        var swiftData: [String: Data] = [:]
        for (path, text) in files {
            try PluginSource.validateRelativePath(path)
            guard path.hasSuffix(".swift") else { throw BundleError.invalidFiles("non-Swift file in files: \(path)") }
            guard path != "main.swift" else { throw BundleError.invalidFiles("folder bundle cannot contain main.swift") }
            swiftData[path] = Data(text.utf8)
        }

        var resourceData: [String: Data] = [:]
        var totalBytes = 0
        if let resources {
            for (path, b64) in resources {
                try PluginSource.validateRelativePath(path)
                guard let data = Data(base64Encoded: b64) else {
                    throw BundleError.invalidFiles("resource \(path) is not valid base64")
                }
                guard data.count <= PluginSource.maxResourceFileBytes else {
                    throw BundleError.invalidFiles("resource \(path) exceeds \(PluginSource.maxResourceFileBytes) bytes")
                }
                totalBytes += data.count
                guard totalBytes <= PluginSource.maxTotalResourceBytes else {
                    throw BundleError.invalidFiles("resources exceed \(PluginSource.maxTotalResourceBytes) bytes")
                }
                resourceData[path] = data
            }
        }
        guard swiftData.count + resourceData.count <= PluginSource.maxFiles else {
            throw BundleError.invalidFiles("bundle exceeds \(PluginSource.maxFiles) files")
        }
        return (swiftData, resourceData)
    }

    /// Writes the bundle's source to `destination` (single file for format 1,
    /// atomically staged directory for format 2).
    public func write(to destination: URL) throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        if format == 1 {
            try source.write(to: destination, atomically: true, encoding: .utf8)
            return
        }
        let (swiftFiles, resources) = try decodedFolderContents()
        let staging = parent.appendingPathComponent(".stackbar-staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        for (path, data) in swiftFiles {
            let target = staging.appendingPathComponent(path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
        }
        if !resources.isEmpty {
            let resRoot = staging.appendingPathComponent(PluginSource.resourcesDirectoryName, isDirectory: true)
            for (path, data) in resources {
                let target = resRoot.appendingPathComponent(path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target)
            }
        }
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
    }

    public enum BundleError: Error, CustomStringConvertible, Equatable {
        case unsupportedFormat(Int)
        case digestMismatch
        case badSignature
        case badManifest([String])
        case invalidFiles(String)
        case manifestMismatch
        case publisherChanged(pluginID: String, pinned: String, offered: String)
        case signingUnavailable

        public var description: String {
            switch self {
            case .unsupportedFormat(let format): return "bundle format \(format) is newer than this Stackbar understands"
            case .digestMismatch: return "the source does not match its digest; the bundle was modified"
            case .badSignature: return "the signature is not valid for this bundle"
            case .badManifest(let problems): return "the manifest has problems: " + problems.joined(separator: "; ")
            case .invalidFiles(let reason): return "invalid bundle files: \(reason)"
            case .manifestMismatch: return "the manifest in the bundle doesn't match the one the source declares"
            case .publisherChanged(let id, let pinned, let offered): return "\(id) was published by \(pinned); this update is signed by \(offered) and was refused"
            case .signingUnavailable: return "signing needs macOS (CryptoKit)"
            }
        }
    }
}

/// Ed25519 keys and signatures. CryptoKit on macOS; elsewhere signing is
/// unavailable (bundles still decode and their digests still check).
public enum Signing {
    /// A new private key, raw 32 bytes, and its public key.
    public static func generateKey() throws -> (privateKey: Data, publicKey: Data) {
        #if canImport(CryptoKit)
        let key = Curve25519.Signing.PrivateKey()
        return (key.rawRepresentation, key.publicKey.rawRepresentation)
        #else
        throw PluginBundle.BundleError.signingUnavailable
        #endif
    }

    public static func publicKey(for privateKey: Data) throws -> Data {
        #if canImport(CryptoKit)
        return try Curve25519.Signing.PrivateKey(rawRepresentation: privateKey).publicKey.rawRepresentation
        #else
        throw PluginBundle.BundleError.signingUnavailable
        #endif
    }

    public static func sign(_ data: Data, privateKey: Data) throws -> Data {
        #if canImport(CryptoKit)
        return try Curve25519.Signing.PrivateKey(rawRepresentation: privateKey).signature(for: data)
        #else
        throw PluginBundle.BundleError.signingUnavailable
        #endif
    }

    public static func verify(_ signature: Data, of data: Data, publicKey: Data) throws -> Bool {
        #if canImport(CryptoKit)
        return try Curve25519.Signing.PublicKey(rawRepresentation: publicKey).isValidSignature(signature, for: data)
        #else
        throw PluginBundle.BundleError.signingUnavailable
        #endif
    }

    /// Signs a single-file plugin's source into a format 1 bundle.
    public static func bundle(source: String, manifest: Manifest, publisherName: String, privateKey: Data) throws -> PluginBundle {
        let digest = SHA256.hex(Data(source.utf8))
        let signature = try sign(PluginBundle.signedBytes(format: 1, manifest: manifest, sourceDigest: digest), privateKey: privateKey)
        return PluginBundle(format: 1, manifest: manifest, source: source, sourceDigest: digest, publisher: .init(name: publisherName, publicKey: try publicKey(for: privateKey).base64EncodedString()), signature: signature.base64EncodedString())
    }

    /// Signs a single-file (format 1) or folder (format 2) plugin on disk.
    public static func bundle(from sourceURL: URL, manifest: Manifest, publisherName: String, privateKey: Data) throws -> PluginBundle {
        let snapshot = try PluginSource.load(sourceURL)
        if !snapshot.isFolder {
            let data = snapshot.swiftFiles[snapshot.entryFile] ?? Data()
            guard let text = String(data: data, encoding: .utf8) else {
                throw PluginSource.SourceError.unreadableUTF8(snapshot.entryFile)
            }
            return try bundle(source: text, manifest: manifest, publisherName: publisherName, privateKey: privateKey)
        }
        var files: [String: String] = [:]
        for (path, data) in snapshot.swiftFiles {
            guard let text = String(data: data, encoding: .utf8) else {
                throw PluginSource.SourceError.unreadableUTF8(path)
            }
            files[path] = text
        }
        var encodedResources: [String: String]?
        if !snapshot.resources.isEmpty {
            var map: [String: String] = [:]
            for (path, data) in snapshot.resources { map[path] = data.base64EncodedString() }
            encodedResources = map
        }
        let digest = snapshot.sourceDigest
        let signature = try sign(PluginBundle.signedBytes(format: 2, manifest: manifest, sourceDigest: digest), privateKey: privateKey)
        return PluginBundle(
            format: 2,
            manifest: manifest,
            files: files,
            resources: encodedResources,
            sourceDigest: digest,
            publisher: .init(name: publisherName, publicKey: try publicKey(for: privateKey).base64EncodedString()),
            signature: signature.base64EncodedString()
        )
    }
}

/// Trust on first use: the publisher key each plugin id was first installed
/// with. Later bundles for the same id must be signed by the same key.
public final class PublisherStore: @unchecked Sendable {
    public let file: URL
    private let lock = NSLock()
    private var pins: [String: PluginBundle.Publisher]

    public init(file: URL) {
        self.file = file
        self.pins = JSONFile.read(from: file) ?? [:]
    }

    public func publisher(for pluginID: String) -> PluginBundle.Publisher? {
        lock.withLock { pins[pluginID] }
    }

    /// Accepts the bundle's publisher for its plugin id, pinning it the first
    /// time; throws when the id is pinned to another key.
    public func accept(_ bundle: PluginBundle) throws {
        try lock.withLock {
            if let pinned = pins[bundle.manifest.id] {
                guard pinned.publicKey == bundle.publisher.publicKey else {
                    throw PluginBundle.BundleError.publisherChanged(pluginID: bundle.manifest.id, pinned: pinned.name, offered: bundle.publisher.name)
                }
                return
            }
            pins[bundle.manifest.id] = bundle.publisher
            try JSONFile.write(pins, to: file, encoder: .ledger)
        }
    }

    public func forget(_ pluginID: String) throws {
        try lock.withLock {
            pins[pluginID] = nil
            try JSONFile.write(pins, to: file, encoder: .ledger)
        }
    }
}
