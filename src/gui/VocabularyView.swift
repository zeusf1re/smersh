import AppKit
import SwiftUI

struct ReplacementRule: Identifiable, Equatable {
    let id = UUID()
    var from: String
    var to: String
}

@MainActor
final class VocabularyModel: ObservableObject {
    @Published var promptText: String = ""
    @Published var rules: [ReplacementRule] = []

    private let fileManager = FileManager.default
    private let configDir: URL

    var promptURL: URL { configDir.appendingPathComponent("vocab.txt") }
    var rulesURL: URL { configDir.appendingPathComponent("replacements") }

    init() {
        configDir = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/smersh")
        load()
    }

    private func load() {
        if let text = try? String(contentsOf: promptURL, encoding: .utf8) {
            promptText = text
        }
        guard let raw = try? String(contentsOf: rulesURL, encoding: .utf8) else {
            return
        }
        var loaded: [ReplacementRule] = []
        for rawLine in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let from = line[..<eq].trimmingCharacters(in: .whitespaces)
            let to = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !from.isEmpty else { continue }
            loaded.append(ReplacementRule(from: from, to: to))
        }
        rules = loaded
    }

    func addRule() {
        rules.append(ReplacementRule(from: "", to: ""))
    }

    func removeRule(_ id: UUID) {
        rules.removeAll { $0.id == id }
    }

    func save() {
        do {
            try fileManager.createDirectory(at: configDir, withIntermediateDirectories: true)
            var prompt = promptText
            if !prompt.isEmpty && !prompt.hasSuffix("\n") {
                prompt += "\n"
            }
            try prompt.write(to: promptURL, atomically: true, encoding: .utf8)
            let lines: [String] = rules.compactMap { rule in
                let from = rule.from.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !from.isEmpty else { return nil }
                let to = rule.to.trimmingCharacters(in: .whitespacesAndNewlines)
                return "\(from)=\(to)"
            }
            let body = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
            try body.write(to: rulesURL, atomically: true, encoding: .utf8)
        } catch {
            AppModel.shared.lastError = String(
                format: AppModel.shared.t("Не удалось сохранить словарь: %@"),
                error.localizedDescription)
        }
    }
}

struct VocabularyView: View {
    @ObservedObject var model: AppModel
    @StateObject private var vocab = VocabularyModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.t("Словарь и замены"))
                .font(.title2.weight(.semibold))
            Text(model.t("Подсказка помогает whisper правильно писать имена, проекты и термины."))
                .font(.callout)
                .foregroundStyle(.secondary)

            Text(model.t("Подсказка для whisper"))
                .font(.headline)
            TextEditor(text: $vocab.promptText)
                .font(.body)
                .frame(minHeight: 120)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(.quaternary)
                )

            Text(model.t("Замены после распознавания"))
                .font(.headline)
            Text(model.t("Применяются по порядку сверху вниз; регистр учитывается."))
                .font(.callout)
                .foregroundStyle(.secondary)

            List {
                ForEach($vocab.rules) { $rule in
                    HStack(spacing: 8) {
                        TextField(model.t("Было"), text: $rule.from)
                        Image(systemName: "arrow.right")
                            .foregroundStyle(.secondary)
                        TextField(model.t("Стало"), text: $rule.to)
                        Button {
                            let id = rule.id
                            vocab.removeRule(id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help(model.t("Удалить"))
                    }
                }
            }
            .frame(minHeight: 190)
            .border(.quaternary)

            HStack {
                Button(model.t("Добавить замену")) {
                    vocab.addRule()
                }
                Spacer()
                Text(model.t("Сохранено"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(model.t("Файлы: ~/.config/smersh/vocab.txt и ~/.config/smersh/replacements"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 540)
        .onChange(of: vocab.promptText) { _, _ in
            vocab.save()
        }
        .onChange(of: vocab.rules) { _, _ in
            vocab.save()
        }
    }
}

@MainActor
final class VocabularyWindowController: NSWindowController, NSWindowDelegate {
    static let shared = VocabularyWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = AppModel.shared.t("Словарь и замены")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 620, height: 520)
        window.contentViewController = NSHostingController(
            rootView: VocabularyView(model: AppModel.shared)
        )
        window.setContentSize(NSSize(width: 660, height: 580))
        window.setFrameAutosaveName("SmershVocabularyWindow")
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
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
