import SwiftUI
import AppKit
import FineWineCore

/// Looking for, showing and installing updates of FineWine itself.
///
/// Releases are read from the project's GitHub page. Which ones count is the user's choice of
/// channel (release, beta, nightly). A check is made a little after FineWine starts and every
/// few hours after that, unless that is turned off, and whenever the user asks for one. An
/// update the user skipped is not shown again by the checks FineWine makes by itself; a check
/// the user asks for shows it.
@MainActor
final class UpdateModel: ObservableObject {
    static let shared = UpdateModel()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available
        case downloading
        case installing
        case failed(String)
    }

    struct LogLine: Identifiable, Equatable {
        let id = UUID()
        let time: Date
        let text: String
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var offer: UpdateOffer?
    @Published private(set) var received: Int64 = 0
    @Published private(set) var expected: Int64 = 0
    /// What is being done right now, for the line above the progress bar.
    @Published private(set) var stage: String = ""
    @Published private(set) var log: [LogLine] = []
    @Published private(set) var lastChecked: Date?

    let current = BuildIdentity.of()

    /// Set by the menu bar label, which is the one view that always exists.
    var openUpdateWindow: () -> Void = {}

    private static let channelKey = "UpdateChannel"
    private static let automaticKey = "UpdateChecksAutomatically"
    private static let skippedKey = "UpdateSkippedTag"
    private static let lastCheckedKey = "UpdateLastChecked"
    /// How often FineWine looks by itself.
    private static let interval: TimeInterval = 6 * 60 * 60

    private var timer: Timer?
    private var download: UpdateDownload?

    private init() {
        lastChecked = UserDefaults.standard.object(forKey: Self.lastCheckedKey) as? Date
    }

    // MARK: Settings

    var channel: UpdateChannel {
        get {
            UserDefaults.standard.string(forKey: Self.channelKey).flatMap(UpdateChannel.init)
                ?? UpdateChannel.natural(for: current.channel)
        }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.channelKey)
            // what was found, or skipped, on another channel says nothing about this one
            if phase == .available || phase == .upToDate { phase = .idle; offer = nil }
        }
    }

    var checksAutomatically: Bool {
        get { false }
        set {
            _ = newValue
            objectWillChange.send()
            UserDefaults.standard.set(false, forKey: Self.automaticKey)
            schedule()
        }
    }

    private var skippedTag: String? {
        get { UserDefaults.standard.string(forKey: Self.skippedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.skippedKey) }
    }

    var isBusy: Bool { phase == .checking || phase == .downloading || phase == .installing }

    /// Where the running app is, when it is an app that can be replaced.
    var installedApp: URL? {
        let url = Bundle.main.bundleURL
        return url.pathExtension == "app" ? url : nil
    }

    // MARK: Checking

    /// Disabled in hardened offline builds (no-op).
    func start() {
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
    }

    /// Update checks are disabled in hardened offline builds (no-op).
    func check(manual: Bool) async {
        _ = manual
        offer = nil
        phase = .idle
    }

    /// Not this one: FineWine's own checks leave it alone from now on.
    func skip() {
        guard let offer else { return }
        skippedTag = offer.release.tag
        self.offer = nil
        phase = .idle
    }

    func dismissResult() {
        if phase == .upToDate { phase = .idle }
        if case .failed = phase { phase = offer == nil ? .idle : .available }
    }

    // MARK: Installing

    private func note(_ text: String) {
        log.append(LogLine(time: Date(), text: text))
        stage = text
    }

    func cancelDownload() {
        download?.cancel()
    }

    /// Downloading and self-replacing the app is disabled in hardened offline builds (no-op).
    func install(closingPrograms: Bool) async {
        _ = closingPrograms
        download?.cancel()
        download = nil
        offer = nil
        phase = .idle
    }

    /// Lets work that is off the main thread add lines to the log.
    private final class LogRelay: @unchecked Sendable {
        func say(_ text: String) {
            Task { @MainActor in UpdateModel.shared.note(text) }
        }
    }
}

// MARK: - The update window

struct UpdateWindow: View {
    @ObservedObject private var updates = UpdateModel.shared
    @ObservedObject private var l10n = LanguageManager.shared
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch updates.phase {
            case .available:
                if let offer = updates.offer { available(offer) } else { quiet(l10n.tr("update.up_to_date_title")) }
            case .downloading, .installing:
                progress
            case .failed(let message):
                failed(message)
            case .checking:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(l10n.tr("update.checking"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .upToDate, .idle:
                quiet(l10n.tr("update.up_to_date_title"))
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 560)
        .background { Backdrop() }
    }

    private func header(_ title: String, symbol: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(Look.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.semibold))
                Text(l10n.tr("update.current_build", updates.current.summary))
                    .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
        }
    }

    private func kindName(_ kind: ReleaseKind) -> String {
        switch kind {
        case .release: return l10n.tr("update.channel_release")
        case .beta: return l10n.tr("update.channel_beta")
        case .nightly: return l10n.tr("update.channel_nightly")
        }
    }

    @ViewBuilder private func available(_ offer: UpdateOffer) -> some View {
        header(l10n.tr("update.available_title"), symbol: "arrow.down.circle")
        HStack(spacing: 6) {
            Text(offer.release.name).font(.headline).lineLimit(2)
            Spacer()
            Pill(text: kindName(offer.release.kind), symbol: "tag")
            if let date = offer.release.publishedAt {
                Pill(text: date.formatted(date: .abbreviated, time: .shortened), symbol: "calendar")
            }
            Pill(text: ByteCountFormatter.string(fromByteCount: offer.asset.size, countStyle: .file), symbol: "arrow.down")
        }
        ScrollView {
            MarkdownView(markdown: offer.release.notes.isEmpty ? l10n.tr("update.no_notes") : offer.release.notes)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .glassCard()
        if model.hasRunningPrograms {
            Label(l10n.tr("update.programs_running_note"), systemImage: "exclamationmark.triangle")
                .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button(l10n.tr("update.skip")) { updates.skip(); dismiss() }
                .fwButton().help(l10n.tr("update.skip_help"))
            if let page = offer.release.pageURL {
                Button(l10n.tr("update.open_page")) { NSWorkspace.shared.open(page) }.fwButton()
            }
            Spacer()
            Button(l10n.tr("update.later")) { dismiss() }.fwButton()
            Button(model.hasRunningPrograms ? l10n.tr("update.install_closing") : l10n.tr("update.install")) {
                Task { await updates.install(closingPrograms: true) }
            }
            .fwProminentButton()
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var progress: some View {
        header(updates.phase == .downloading ? l10n.tr("update.downloading_title") : l10n.tr("update.installing_title"),
               symbol: updates.phase == .downloading ? "arrow.down.circle" : "shippingbox")
        if let offer = updates.offer { Text(offer.release.name).font(.headline).lineLimit(2) }
        VStack(alignment: .leading, spacing: 6) {
            if updates.phase == .downloading, updates.expected > 0 {
                ProgressView(value: Double(min(updates.received, updates.expected)), total: Double(updates.expected))
                Text(l10n.tr("update.download_progress",
                             ByteCountFormatter.string(fromByteCount: updates.received, countStyle: .file),
                             ByteCountFormatter.string(fromByteCount: updates.expected, countStyle: .file),
                             Int(Double(updates.received) / Double(updates.expected) * 100)))
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                ProgressView().progressViewStyle(.linear)
                Text(updates.stage).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        logView
        HStack {
            Spacer()
            if updates.phase == .downloading {
                Button(l10n.tr("app.cancel")) { updates.cancelDownload() }.fwButton()
            }
        }
    }

    @ViewBuilder private func failed(_ message: String) -> some View {
        header(l10n.tr("update.failed_title"), symbol: "exclamationmark.triangle")
        Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        if !updates.log.isEmpty { logView } else { Spacer() }
        HStack {
            Button(l10n.tr("update.open_releases")) { NSWorkspace.shared.open(UpdateChecker.releasesPageURL) }.fwButton()
            Spacer()
            Button(l10n.tr("app.close")) { updates.dismissResult(); dismiss() }.fwButton()
            if updates.offer != nil {
                Button(l10n.tr("update.try_again")) { Task { await updates.install(closingPrograms: true) } }.fwProminentButton()
            } else {
                Button(l10n.tr("update.check_now")) { Task { await updates.check(manual: true) } }.fwProminentButton()
            }
        }
    }

    @ViewBuilder private func quiet(_ title: String) -> some View {
        header(title, symbol: "checkmark.circle")
        Text(l10n.tr("update.up_to_date_detail", channelName(updates.channel)))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let last = updates.lastChecked {
            Text(l10n.tr("update.last_checked", last.formatted(date: .abbreviated, time: .shortened)))
                .font(.footnote).foregroundStyle(.secondary)
        }
        Spacer()
        HStack {
            Button(l10n.tr("update.open_releases")) { NSWorkspace.shared.open(UpdateChecker.releasesPageURL) }.fwButton()
            Spacer()
            Button(l10n.tr("update.check_now")) { Task { await updates.check(manual: true) } }.fwButton()
            Button(l10n.tr("app.close")) { updates.dismissResult(); dismiss() }.fwProminentButton()
                .keyboardShortcut(.defaultAction)
        }
    }

    private func channelName(_ channel: UpdateChannel) -> String {
        switch channel {
        case .release: return l10n.tr("update.channel_release")
        case .beta: return l10n.tr("update.channel_beta")
        case .nightly: return l10n.tr("update.channel_nightly")
        }
    }

    /// What has been done so far, newest at the bottom and kept in view.
    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(updates.log) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(line.time.formatted(date: .omitted, time: .standard))
                                .foregroundStyle(.tertiary)
                            Text(line.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.caption.monospaced())
                        .id(line.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .glassCard()
            .onChange(of: updates.log.count) { _, _ in
                if let last = updates.log.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }
}

// MARK: - Settings

struct UpdatesCard: View {
    @ObservedObject private var updates = UpdateModel.shared
    @ObservedObject private var l10n = LanguageManager.shared

    var body: some View {
        Card(title: l10n.tr("update.card"), symbol: "lock.shield",
             footnote: "Automatic update checks, remote runtime downloads, and self-replacement are disabled in this hardened offline build.") {
            Row(label: l10n.tr("update.current_build", updates.current.summary),
                detail: "Hardened offline build — automatic updates disabled") {
                Pill(text: "Offline", symbol: "lock.shield")
            }
        }
    }
}

// MARK: - Release notes

/// Release notes as GitHub shows them, near enough: headings, paragraphs, lists, quotes, code,
/// tables and rules, with bold, links and `code` inside them.
struct MarkdownView: View {
    let blocks: [MarkdownBlock]

    init(markdown: String) { blocks = MarkdownBlocks.parse(markdown) }
    init(blocks: [MarkdownBlock]) { self.blocks = blocks }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.inline(text))
                .font(level <= 1 ? .title2.weight(.bold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level <= 2 ? 4 : 0)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let text):
            Text(Self.inline(text)).fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker).foregroundStyle(.secondary).monospacedDigit()
                        Text(Self.inline(item.text)).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * 18)
                }
            }
        case .quote(let inner):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Look.accent.opacity(0.6)).frame(width: 3)
                MarkdownView(blocks: inner).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.callout.monospaced()).padding(10)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        case .table(let header, let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(Self.inline(cell)).fontWeight(.semibold)
                    }
                }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(Self.inline(cell)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        case .rule:
            Divider()
        }
    }
}
