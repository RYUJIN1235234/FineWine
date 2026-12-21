import Foundation

/// A FineWine runtime published on its own on the releases page: a full release carries the
/// runtime that is inside its app (release.yml), a `support/<line>` branch publishes runtimes
/// alone (support.yml). The asset is `<runtime id>.tar.xz`, with one folder, `<runtime id>`,
/// inside. See docs/finewine-runtime-format.md.
public struct RuntimeDownload: Equatable, Identifiable, Sendable {
    public var release: ReleaseInfo
    public var asset: ReleaseInfo.Asset
    public var checksums: ReleaseInfo.Asset?
    /// The runtime's id, from the asset's name: what it is installed under.
    public var id: String

    public init(release: ReleaseInfo, asset: ReleaseInfo.Asset, checksums: ReleaseInfo.Asset?, id: String) {
        self.release = release
        self.asset = asset
        self.checksums = checksums
        self.id = id
    }

    /// A support branch's runtime (`support_3.3.x_…`), not a full release's.
    public var isSupportBuild: Bool { release.tag.lowercased().hasPrefix("support") }
}

public enum RuntimeCatalog {
    static let archiveSuffix = ".tar.xz"

    /// Releases are read a hundred at a time: nightlies come out often, and runtimes are only
    /// on releases and support builds.
    public static var feedURL: URL {
        URL(string: "https://api.github.com/repos/\(UpdateChecker.repository)/releases?per_page=100")!
    }

    /// The runtime id an asset's name gives ("finewine-12.0-rc1-3.4.0.tar.xz"), when the asset is
    /// a FineWine runtime.
    public static func runtimeID(fromAsset name: String) -> String? {
        guard name.hasPrefix("finewine-"), name.hasSuffix(archiveSuffix) else { return nil }
        let id = String(name.dropLast(archiveSuffix.count))
        return RuntimeStore.isSafeIdentifier(id) ? id : nil
    }

    /// Every runtime the releases offer, newest release first; a runtime on two releases is
    /// listed once, from the newer.
    public static func downloads(from releases: [ReleaseInfo]) -> [RuntimeDownload] {
        var seen = Set<String>()
        var result: [RuntimeDownload] = []
        let sorted = releases.filter { !$0.isDraft }
            .sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        for release in sorted {
            for asset in release.assets {
                guard let id = runtimeID(fromAsset: asset.name), seen.insert(id).inserted else { continue }
                result.append(RuntimeDownload(release: release, asset: asset, checksums: release.checksumsAsset, id: id))
            }
        }
        return result
    }

    /// Remote runtime catalog fetching is disabled in hardened offline builds.
    public static func fetch(session: URLSession = .shared) async throws -> [RuntimeDownload] {
        _ = session
        throw FineWineError(UpdateChecker.hardenedBuildDisabledMessage)
    }

    /// Installing remote runtime archives is disabled in hardened offline builds.
    /// Use local runtime folders via `RuntimeStore.addExternal(_:)` instead.
    @discardableResult
    public static func install(archive: URL, id: String, expectedSHA256: String?, into store: RuntimeStore,
                               log: (String) -> Void = { _ in }) throws -> WineRuntime {
        _ = (archive, id, expectedSHA256, store, log)
        throw FineWineError(UpdateChecker.hardenedBuildDisabledMessage)
    }
}

public extension RuntimeStore {
    /// The built-in runtime of an app bundle, if it has one.
    static func bundledManifest(ofApp app: URL) -> RuntimeManifest? {
        readManifest(in: app.appendingPathComponent("Contents/Resources/\(bundledFolderName)", isDirectory: true))
    }

    /// Keeps the runtime inside `oldApp` when FineWine is replaced by `newApp`: when the new app
    /// brings another runtime, the old one is copied into the Runtimes folder, so prefixes that
    /// use it keep it. The new app's runtime is the built-in one, which new prefixes get. On
    /// APFS the copy is a clone and takes no room until a file changes. Returns the kept runtime,
    /// or nil when there was nothing to keep.
    @discardableResult
    func keepBuiltInRuntime(ofReplacedApp oldApp: URL, newApp: URL) throws -> WineRuntime? {
        let oldRoot = oldApp.appendingPathComponent("Contents/Resources/\(Self.bundledFolderName)", isDirectory: true)
        guard let old = Self.readManifest(in: oldRoot), Self.isSafeIdentifier(old.id) else { return nil }
        if let new = Self.bundledManifest(ofApp: newApp), new.id == old.id { return nil }
        let fm = FileManager.default
        let destination = paths.runtimes.appendingPathComponent(old.id, isDirectory: true)
        if let there = Self.readManifest(in: destination), there.id == old.id {
            return WineRuntime(manifest: there, root: destination, kind: .managed)
        }
        try paths.ensureDirectories()
        let staging = paths.runtimes.appendingPathComponent(".keeping-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        // copyItem clones on APFS, and keeps the files' dates (the runtime's age, for a runtime
        // whose runtime.json has no "built").
        try fm.copyItem(at: oldRoot, to: staging)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: staging, to: destination)
        return WineRuntime(manifest: old, root: destination, kind: .managed)
    }
}

public extension WineRuntime {
    /// A runtime FineWine built (its id starts with "finewine-"), not another Wine.
    var isFineWineBuild: Bool { id.hasPrefix("finewine-") }

    /// When the runtime was built: `built` in runtime.json, or else when its runtime.json was
    /// written (older runtimes have no `built`; unpacking and keeping keep the file's date).
    var buildDate: Date? {
        if let date = manifest.builtDate { return date }
        let file = folder.appendingPathComponent(RuntimeStore.manifestName)
        return (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

public enum RuntimeUpgrade {
    /// Automatic runtime upgrade prompts are disabled in hardened builds; switch runtimes manually in Prefix Settings.
    public static func offer(for prefix: PrefixMetadata, among runtimes: [WineRuntime]) -> WineRuntime? {
        _ = (prefix, runtimes)
        return nil
    }
}
