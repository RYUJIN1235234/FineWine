import SwiftUI
import AppKit
import FineWineCore

/// The FineWine runtimes on the project's releases page, under Settings → Wine Runtimes: a
/// runtime of an older release (or of a support branch) can be downloaded and then chosen for
/// a prefix like any other. Nothing is read from GitHub until Settings is opened.
@MainActor
final class RuntimeDownloadsModel: ObservableObject {
    static let shared = RuntimeDownloadsModel()

    enum State: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var available: [RuntimeDownload] = []
    /// Downloads in progress: runtime id → fraction done (0…1, or -1 while unpacking).
    @Published private(set) var progress: [String: Double] = [:]

    private var tasks: [String: UpdateDownload] = [:]

    /// Remote runtime catalog fetching is disabled in hardened offline builds (no-op).
    func loadOnce() {}

    /// Remote runtime catalog fetching is disabled in hardened offline builds (no-op).
    func load() async {
        available = []
        state = .idle
    }

    func isInstalled(_ download: RuntimeDownload) -> Bool {
        AppModel.shared.runtimes.contains { $0.id == download.id }
    }

    func cancel(_ download: RuntimeDownload) {
        tasks[download.id]?.cancel()
    }

    /// Remote runtime downloads are disabled in hardened offline builds (no-op).
    func install(_ download: RuntimeDownload) async {
        _ = download
    }
}

/// Remote runtime downloads UI is disabled in hardened offline builds.
struct RuntimeDownloadsSection: View {
    var body: some View {
        EmptyView()
    }
}
