import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TranscribeItem: Identifiable {
    enum Status: Equatable {
        case waiting
        case running
        case done
        case failed
        case cancelled
    }

    let id = UUID()
    let url: URL
    var status: Status = .waiting
    var outputs: [URL] = []
    var message: String?
}

@MainActor
final class TranscribeModel: ObservableObject {
    @Published var items: [TranscribeItem] = []
    @Published var isRunning = false
    @Published var format = "both"
    @Published var language = "ru"
    @Published var outputDir: URL?
    @Published var error: String?
    @Published var isDropTargeted = false

    private var process: Process?
    private var cancelled = false
    private var stderrTail = ""

    var cliURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/smersh-cli")
    }

    var canStart: Bool {
        !isRunning && items.contains { $0.status == .waiting || $0.status == .failed }
    }

    func add(_ urls: [URL]) {
        let known = Set(items.map { $0.url.standardizedFileURL })
        for url in urls where !known.contains(url.standardizedFileURL) {
            items.append(TranscribeItem(url: url))
        }
    }

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie, .quickTimeMovie]
        if panel.runModal() == .OK {
            add(panel.urls)
        }
    }

    func pickOutputDir() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK {
            outputDir = panel.url
        }
    }

    func clearFinished() {
        items.removeAll { $0.status == .done || $0.status == .cancelled }
    }

    func start() {
        guard !isRunning else { return }
        guard FileManager.default.isExecutableFile(atPath: cliURL.path) else {
            error = AppModel.shared.t("Не найден smersh-cli в бандле.")
            return
        }
        cancelled = false
        error = nil
        isRunning = true
        for index in items.indices where items[index].status == .failed {
            items[index].status = .waiting
        }
        runNext()
    }

    func cancel() {
        guard isRunning else { return }
        cancelled = true
        process?.terminate()
    }

    private func runNext() {
        guard !cancelled else {
            finish()
            return
        }
        guard let index = items.firstIndex(where: { $0.status == .waiting }) else {
            finish()
            return
        }

        items[index].status = .running
        items[index].message = nil
        stderrTail = ""

        let item = items[index]
        let process = Process()
        process.executableURL = cliURL
        var arguments = ["transcribe", item.url.path,
                         "--lang", language,
                         "--format", format]
        if let outputDir {
            arguments.append(contentsOf: ["--out", outputDir.path])
        }
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                self?.collectOutputs(text)
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.stderrTail += text
                if self.stderrTail.count > 6000 {
                    self.stderrTail = String(self.stderrTail.suffix(6000))
                }
            }
        }

        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self else { return }
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                self.process = nil
                self.finishItem(at: index, status: proc.terminationStatus)
            }
        }

        do {
            try process.run()
            self.process = process
        } catch {
            items[index].status = .failed
            items[index].message = error.localizedDescription
            finishItem(at: index, status: 1)
        }
    }

    private func collectOutputs(_ text: String) {
        for line in text.split(separator: "\n") {
            let path = String(line).trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty, path.hasPrefix("/") else { continue }
            let url = URL(fileURLWithPath: path)
            if let index = items.lastIndex(where: { $0.status == .running }),
               !items[index].outputs.contains(url) {
                items[index].outputs.append(url)
            }
        }
    }

    private func finishItem(at index: Int, status: Int32) {
        guard items.indices.contains(index) else {
            finish()
            return
        }
        if cancelled {
            items[index].status = .cancelled
        } else if status == 0 {
            items[index].status = .done
        } else {
            items[index].status = .failed
            let line = stderrTail.split(separator: "\n")
                .last(where: { $0.contains("smersh-cli:") })
            items[index].message = line.map(String.init)
        }
        runNext()
    }

    private func finish() {
        isRunning = false
        cancelled = false
    }

    func reveal(_ item: TranscribeItem) {
        let targets = item.outputs.isEmpty ? [item.url] : item.outputs
        NSWorkspace.shared.activateFileViewerSelecting(targets)
    }
}

struct TranscribeView: View {
    @StateObject private var transcribe = TranscribeModel()
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.t("Транскрипция файлов"))
                .font(.title2.weight(.semibold))
            Text(model.t("Аудио и видео обрабатываются локально: wav, mp3, flac, ogg, m4a, mp4, mov."))
                .font(.callout)
                .foregroundStyle(.secondary)

            dropZone

            List {
                ForEach(transcribe.items) { item in
                    row(item)
                }
            }
            .frame(minHeight: 140)
            .border(.quaternary)

            controls
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 520)
    }

    private var dropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(model.t("Перетащите файлы сюда"))
                .font(.headline)
            Button(model.t("Выбрать файлы…")) {
                transcribe.pickFiles()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                .foregroundStyle(transcribe.isDropTargeted ? .primary : .quaternary)
        )
        .onDrop(of: [.fileURL], isTargeted: $transcribe.isDropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async {
                        transcribe.add([url])
                    }
                }
            }
            return true
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker(model.t("Формат"), selection: $transcribe.format) {
                    Text("TXT").tag("txt")
                    Text("SRT").tag("srt")
                    Text(model.t("TXT и SRT")).tag("both")
                }
                .frame(width: 210)

                TextField(model.t("Язык"), text: $transcribe.language)
                    .frame(width: 90)

                Button(transcribe.outputDir?.lastPathComponent ?? model.t("Рядом с файлом")) {
                    transcribe.pickOutputDir()
                }
                if transcribe.outputDir != nil {
                    Button(model.t("Сбросить")) {
                        transcribe.outputDir = nil
                    }
                }
            }

            HStack {
                if transcribe.isRunning {
                    ProgressView()
                        .controlSize(.small)
                    Button(model.t("Отменить")) {
                        transcribe.cancel()
                    }
                } else {
                    Button(model.t("Транскрибировать")) {
                        transcribe.start()
                    }
                    .disabled(!transcribe.canStart)
                    if transcribe.items.contains(where: { $0.status == .done || $0.status == .cancelled }) {
                        Button(model.t("Очистить готовые")) {
                            transcribe.clearFinished()
                        }
                    }
                }
                Spacer()
            }

            if let error = transcribe.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .onAppear {
            transcribe.language = model.config.lang
        }
    }

    private func row(_ item: TranscribeItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol(for: item.status))
                .foregroundStyle(color(for: item.status))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent)
                if let message = item.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if item.status == .running {
                ProgressView().controlSize(.small)
            }
            if item.status == .done {
                Button(model.t("Показать")) {
                    transcribe.reveal(item)
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func symbol(for status: TranscribeItem.Status) -> String {
        switch status {
        case .waiting: return "clock"
        case .running: return "waveform"
        case .done: return "checkmark.circle"
        case .failed: return "xmark.octagon"
        case .cancelled: return "slash.circle"
        }
    }

    private func color(for status: TranscribeItem.Status) -> Color {
        switch status {
        case .waiting: return .secondary
        case .running: return .blue
        case .done: return .green
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }
}

@MainActor
final class TranscribeWindowController: NSWindowController, NSWindowDelegate {
    static let shared = TranscribeWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = AppModel.shared.t("Транскрипция файлов")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 620, height: 500)
        window.contentViewController = NSHostingController(
            rootView: TranscribeView(model: AppModel.shared)
        )
        window.setContentSize(NSSize(width: 660, height: 560))
        window.setFrameAutosaveName("SmershTranscribeWindow")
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
