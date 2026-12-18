import AppKit
import SwiftUI

private struct RawHistoryEntry: Decodable {
    let ts: Int64
    let lang: String?
    let duration: Double?
    let text: String
}

struct HistoryEntry: Identifiable, Equatable {
    let id = UUID()
    let ts: Int64
    let lang: String
    let duration: Double
    let text: String
}

@MainActor
final class HistoryModel: ObservableObject {
    @Published var entries: [HistoryEntry] = []
    @Published var query = ""
    @Published var copiedID: UUID?
    @Published var confirmClear = false

    private var lastModified: Date?
    private let fileManager = FileManager.default
    private var fileURL: URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/smersh/history.jsonl")
    }

    var filtered: [HistoryEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return entries }
        return entries.filter { $0.text.localizedCaseInsensitiveContains(needle) }
    }

    func reloadIfNeeded() {
        let modified = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        if modified != lastModified {
            reload()
        }
    }

    func reload() {
        lastModified = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else {
            entries = []
            return
        }
        let decoder = JSONDecoder()
        var loaded: [HistoryEntry] = []
        for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8),
                  let item = try? decoder.decode(RawHistoryEntry.self, from: data) else {
                continue
            }
            loaded.append(HistoryEntry(ts: item.ts,
                                       lang: item.lang ?? "",
                                       duration: item.duration ?? 0,
                                       text: item.text))
        }
        entries = loaded.reversed()
    }

    func clear() {
        let dir = fileURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data().write(to: fileURL)
        entries = []
        lastModified = nil
    }

    func copy(_ entry: HistoryEntry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
        copiedID = entry.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            if self?.copiedID == entry.id {
                self?.copiedID = nil
            }
        }
    }
}

struct HistoryView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var history: HistoryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.t("История диктовок"))
                    .font(.title2.weight(.semibold))
                Spacer()
                Button(model.t("Обновить")) {
                    history.reload()
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(model.t("Поиск по истории"), text: $history.query)
                    .textFieldStyle(.plain)
            }
            .padding(6)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

            if history.filtered.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    Text(history.entries.isEmpty
                         ? model.t("История пуста.")
                         : model.t("Ничего не найдено."))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                Spacer()
            } else {
                List {
                    ForEach(history.filtered) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.text)
                                .textSelection(.enabled)
                            HStack(spacing: 10) {
                                Text(Self.dateText(entry.ts))
                                if !entry.lang.isEmpty {
                                    Text(entry.lang)
                                }
                                if entry.duration > 0 {
                                    Text(String(format: "%.1f s", entry.duration))
                                }
                                Spacer()
                                Button(history.copiedID == entry.id
                                       ? model.t("Скопировано")
                                       : model.t("Скопировать")) {
                                    history.copy(entry)
                                }
                                .controlSize(.small)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .frame(minHeight: 260)
                .border(.quaternary)
            }

            HStack {
                Text(String(format: model.t("Записей: %d"), history.filtered.count))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(model.t("Очистить историю"), role: .destructive) {
                    history.confirmClear = true
                }
                .disabled(history.entries.isEmpty)
            }
            Text(model.t("Хранится локально: ~/.local/share/smersh/history.jsonl"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 520)
        .alert(model.t("Очистить всю историю?"), isPresented: $history.confirmClear) {
            Button(model.t("Очистить"), role: .destructive) {
                history.clear()
                history.confirmClear = false
            }
            Button(model.t("Отмена"), role: .cancel) {}
        } message: {
            Text(model.t("Это действие нельзя отменить."))
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            history.reloadIfNeeded()
        }
    }

    private static func dateText(_ ts: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ts))
        return DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .medium)
    }
}

@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    static let shared = HistoryWindowController()
    let historyModel = HistoryModel()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = AppModel.shared.t("История диктовок")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 620, height: 500)
        window.contentViewController = NSHostingController(
            rootView: HistoryView(model: AppModel.shared, history: historyModel)
        )
        window.setContentSize(NSSize(width: 680, height: 560))
        window.setFrameAutosaveName("SmershHistoryWindow")
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        historyModel.reload()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let visible = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
            if !visible {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
