import AppKit
import Darwin
import Foundation
import SwiftUI

enum LLMModelError: Equatable {
    case insufficientSpace(required: Int64, available: Int64)
    case freeSpaceUnavailable
    case httpStatus(Int)
    case network(String)
    case verificationFailed
    case deleteFailed(String)
    case fileError(String)
}

enum LLMModelStatus: Equatable {
    case notInstalled
    case downloading(Double)
    case verifying
    case installed
    case failed(LLMModelError)
}

extension LLMModelError {
    @MainActor
    func message(model: AppModel) -> String {
        switch self {
        case .insufficientSpace(let required, let available):
            return String(format: model.t("Недостаточно места на диске: нужно %@, доступно %@."),
                          model.formatBytes(required),
                          model.formatBytes(available))
        case .freeSpaceUnavailable:
            return model.t("Не удалось определить свободное место на диске.")
        case .httpStatus(let code):
            return String(format: model.t("Не удалось скачать модель (HTTP %d). Повторите попытку позже."),
                          code)
        case .network(let detail):
            return String(format: model.t("Ошибка загрузки: %@"), detail)
        case .verificationFailed:
            return model.t("Проверка модели не пройдена (размер или SHA-256 не совпали). Частичный файл удалён.")
        case .deleteFailed(let detail):
            return String(format: model.t("Не удалось удалить модель: %@"), detail)
        case .fileError(let detail):
            return String(format: model.t("Ошибка файла модели: %@"), detail)
        }
    }
}

extension LLMModelStatus {
    @MainActor
    func settingsText(model: AppModel) -> String {
        switch self {
        case .installed:
            return model.t("Модель скачана")
        case .notInstalled:
            return model.t("Модель не скачана — при включённой постобработке будет использована очистка по правилам")
        case .downloading(let progress):
            return String(format: model.t("Модель загружается: %d%%"),
                          Int((progress * 100).rounded()))
        case .verifying:
            return model.t("Проверка модели…")
        case .failed(let error):
            return error.message(model: model)
        }
    }

    @MainActor
    func managerText(model: AppModel) -> String {
        switch self {
        case .notInstalled:
            return model.t("Не скачана")
        case .downloading(let progress):
            return String(format: model.t("Загрузка: %d%%"), Int((progress * 100).rounded()))
        case .verifying:
            return model.t("Проверка SHA-256…")
        case .installed:
            return model.t("Скачана")
        case .failed(let error):
            return error.message(model: model)
        }
    }
}

@MainActor
final class LLMModelsModel: ObservableObject {
    static let shared = LLMModelsModel()

    @Published private(set) var statuses: [String: LLMModelStatus] = [:]
    @Published private(set) var freeSpaceBytes: Int64?

    private enum VerificationOutcome {
        case verified
        case verificationFailed
        case cancelled
    }

    private final class ActiveDownload {
        let id: UUID
        let session: URLSession
        let task: URLSessionDownloadTask
        let delegate: LLMDownloadDelegate

        init(id: UUID, session: URLSession, task: URLSessionDownloadTask,
             delegate: LLMDownloadDelegate) {
            self.id = id
            self.session = session
            self.task = task
            self.delegate = delegate
        }
    }

    private struct ActiveVerification {
        let id: UUID
        let cancellation: LLMCancellationToken
    }

    private let directory: URL
    private let fileManager = FileManager.default
    private var active: [String: ActiveDownload] = [:]
    private var verifying: [String: ActiveVerification] = [:]

    init(directory: URL? = nil) {
        self.directory = directory ?? LLMModelStore.modelDirectory()
        refresh()
    }

    func status(for preset: LLMModelPreset) -> LLMModelStatus {
        statuses[preset.id] ?? .notInstalled
    }

    func isBusy(_ preset: LLMModelPreset) -> Bool {
        active[preset.id] != nil || verifying[preset.id] != nil
    }

    var isAnyBusy: Bool {
        !active.isEmpty || !verifying.isEmpty
    }

    func hasLocalFiles(_ preset: LLMModelPreset) -> Bool {
        fileManager.fileExists(atPath: LLMModelStore.fileURL(for: preset, in: directory).path)
            || fileManager.fileExists(atPath: LLMModelStore.partURL(for: preset, in: directory).path)
    }

    func refresh() {
        for preset in LLMModelCatalog.all {
            if active[preset.id] != nil || verifying[preset.id] != nil { continue }
            removePartial(preset)
            // Keep a user-visible failure until the user explicitly retries
            // (Download) or removes the model, rather than clearing it on
            // window reopen/refresh.
            if case .failed = statuses[preset.id] { continue }
            let installed = LLMModelStore.isInstalled(preset, in: directory)
            statuses[preset.id] = installed ? .installed : .notInstalled
        }
        refreshFreeSpace()
    }

    func download(_ preset: LLMModelPreset) {
        // Only one download/verification at a time, so two large downloads
        // cannot both pass preflight and exhaust the disk.
        guard active.isEmpty, verifying.isEmpty else { return }
        if LLMModelStore.isInstalled(preset, in: directory) {
            statuses[preset.id] = .installed
            refreshFreeSpace()
            return
        }

        do {
            try LLMModelStore.ensureModelDirectory(at: directory)
        } catch {
            statuses[preset.id] = .failed(.fileError(error.localizedDescription))
            refreshFreeSpace()
            return
        }
        removePartial(preset)

        guard let available = LLMModelStore.availableBytes(at: directory) else {
            statuses[preset.id] = .failed(.freeSpaceUnavailable)
            refreshFreeSpace()
            return
        }
        let required = LLMModelStore.requiredFreeBytes(for: preset)
        guard LLMModelStore.hasEnoughFreeSpace(for: preset, availableBytes: available) else {
            statuses[preset.id] = .failed(.insufficientSpace(required: required,
                                                             available: available))
            refreshFreeSpace()
            return
        }

        let partURL = LLMModelStore.partURL(for: preset, in: directory)
        let token = UUID()
        let presetID = preset.id
        let expectedSize = preset.expectedSize
        let delegate = LLMDownloadDelegate(
            partURL: partURL,
            expectedSize: expectedSize,
            onProgress: { [weak self] written in
                DispatchQueue.main.async {
                    guard let self, self.active[presetID]?.id == token else { return }
                    let total = Double(expectedSize)
                    let progress = total > 0 ? min(max(Double(written) / total, 0), 1) : 0
                    self.statuses[presetID] = .downloading(progress)
                }
            },
            onComplete: { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.active[presetID]?.id == token else { return }
                    self.handleDownloadComplete(preset: preset, result: result)
                }
            }
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "com.smersh.llm-download.\(presetID)"
        let session = URLSession(configuration: configuration, delegate: delegate,
                                 delegateQueue: queue)
        let request = URLRequest(url: preset.downloadURL,
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 60)
        let task = session.downloadTask(with: request)
        active[presetID] = ActiveDownload(id: token, session: session, task: task,
                                          delegate: delegate)
        statuses[presetID] = .downloading(0)
        task.resume()
    }

    func cancel(_ preset: LLMModelPreset) {
        guard active[preset.id] != nil || verifying[preset.id] != nil else { return }
        if let operation = active.removeValue(forKey: preset.id) {
            operation.delegate.requestCancel()
            operation.task.cancel()
            operation.session.invalidateAndCancel()
        }
        if let verification = verifying.removeValue(forKey: preset.id) {
            verification.cancellation.cancel()
        }
        removePartial(preset)
        statuses[preset.id] = LLMModelStore.isInstalled(preset, in: directory)
            ? .installed : .notInstalled
        refreshFreeSpace()
        schedulePartialCleanupIfIdle(preset)
    }

    func delete(_ preset: LLMModelPreset) {
        guard !isBusy(preset) else { return }
        let urls = [
            LLMModelStore.fileURL(for: preset, in: directory),
            LLMModelStore.partURL(for: preset, in: directory),
        ]
        var firstError: Error?
        for url in urls {
            guard fileManager.fileExists(atPath: url.path) else { continue }
            do {
                try fileManager.removeItem(at: url)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError {
            statuses[preset.id] = .failed(.deleteFailed(firstError.localizedDescription))
        } else {
            statuses[preset.id] = .notInstalled
        }
        refreshFreeSpace()
    }

    private func handleDownloadComplete(preset: LLMModelPreset,
                                        result: Result<URL, Error>) {
        guard let operation = active.removeValue(forKey: preset.id) else { return }
        operation.session.finishTasksAndInvalidate()

        switch result {
        case .success(let partURL):
            statuses[preset.id] = .verifying
            // The .part file now occupies its full size on disk; update the
            // free-space label before the streaming SHA-256 check starts.
            refreshFreeSpace()
            let token = UUID()
            let cancellation = LLMCancellationToken()
            verifying[preset.id] = ActiveVerification(id: token, cancellation: cancellation)
            let expectedSize = preset.expectedSize
            let expectedSHA = preset.expectedSHA256
            Task.detached(priority: .userInitiated) {
                let verificationResult = LLMModelStore.verifyFile(
                    url: partURL,
                    expectedSize: expectedSize,
                    expectedSHA256: expectedSHA,
                    shouldCancel: { cancellation.isCancelled }
                )
                let outcome: VerificationOutcome
                switch verificationResult {
                case .verified:
                    outcome = .verified
                case .failed:
                    outcome = .verificationFailed
                case .cancelled:
                    outcome = .cancelled
                }
                await MainActor.run { [weak self] in
                    self?.finishVerification(preset: preset, token: token, outcome: outcome)
                }
            }
        case .failure(let error):
            removePartial(preset)
            if Self.isCancellation(error) {
                statuses[preset.id] = LLMModelStore.isInstalled(preset, in: directory)
                    ? .installed : .notInstalled
            } else if let httpError = error as? LLMHTTPError,
                      case .status(let code) = httpError {
                statuses[preset.id] = .failed(.httpStatus(code))
            } else {
                statuses[preset.id] = .failed(.network(error.localizedDescription))
            }
            refreshFreeSpace()
        }
    }

    private func finishVerification(preset: LLMModelPreset, token: UUID,
                                    outcome: VerificationOutcome) {
        guard let operation = verifying[preset.id], operation.id == token else { return }
        verifying.removeValue(forKey: preset.id)
        let partURL = LLMModelStore.partURL(for: preset, in: directory)
        let finalURL = LLMModelStore.fileURL(for: preset, in: directory)
        switch outcome {
        case .verified:
            if operation.cancellation.isCancelled {
                try? fileManager.removeItem(at: partURL)
                statuses[preset.id] = LLMModelStore.isInstalled(preset, in: directory)
                    ? .installed : .notInstalled
            } else {
                do {
                    try LLMModelStore.promoteVerifiedFile(partURL: partURL,
                                                          finalURL: finalURL)
                    if LLMModelStore.isInstalled(preset, in: directory) {
                        statuses[preset.id] = .installed
                    } else {
                        try? fileManager.removeItem(at: partURL)
                        statuses[preset.id] = .failed(.verificationFailed)
                    }
                } catch LLMModelStoreError.renameFailed(let code) {
                    try? fileManager.removeItem(at: partURL)
                    statuses[preset.id] = .failed(.fileError(String(cString: strerror(code))))
                } catch {
                    try? fileManager.removeItem(at: partURL)
                    statuses[preset.id] = .failed(.fileError(error.localizedDescription))
                }
            }
        case .verificationFailed:
            try? fileManager.removeItem(at: partURL)
            statuses[preset.id] = .failed(.verificationFailed)
        case .cancelled:
            try? fileManager.removeItem(at: partURL)
            statuses[preset.id] = LLMModelStore.isInstalled(preset, in: directory)
                ? .installed : .notInstalled
        }
        refreshFreeSpace()
    }

    private func removePartial(_ preset: LLMModelPreset) {
        let partURL = LLMModelStore.partURL(for: preset, in: directory)
        if fileManager.fileExists(atPath: partURL.path) {
            try? fileManager.removeItem(at: partURL)
        }
    }

    private func schedulePartialCleanupIfIdle(_ preset: LLMModelPreset) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self,
                  self.active[preset.id] == nil,
                  self.verifying[preset.id] == nil else { return }
            self.removePartial(preset)
        }
    }

    private func refreshFreeSpace() {
        freeSpaceBytes = LLMModelStore.availableBytes(at: directory)
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }
}

private final class LLMDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private static let minProgressInterval: TimeInterval = 0.1

    private let partURL: URL
    private let expectedSize: Int64
    private let onProgress: (Int64) -> Void
    private let onComplete: (Result<URL, Error>) -> Void
    private let lock = NSLock()
    private var cancelRequested = false
    private var moveError: Error?
    private var delivered = false
    private var lastProgressPercent = -1
    private var lastProgressTime: TimeInterval = -1

    init(partURL: URL,
         expectedSize: Int64,
         onProgress: @escaping (Int64) -> Void,
         onComplete: @escaping (Result<URL, Error>) -> Void) {
        self.partURL = partURL
        self.expectedSize = expectedSize
        self.onProgress = onProgress
        self.onComplete = onComplete
    }

    func requestCancel() {
        lock.lock()
        cancelRequested = true
        lock.unlock()
    }

    private func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelRequested
    }

    private func shouldReportProgress(written: Int64, total: Int64) -> Bool {
        let denominator = expectedSize > 0 ? expectedSize : total
        let fraction = denominator > 0
            ? min(max(Double(written) / Double(denominator), 0), 1)
            : 0
        let percent = Int((fraction * 100).rounded())
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        if percent != lastProgressPercent || now - lastProgressTime >= Self.minProgressInterval {
            lastProgressPercent = percent
            lastProgressTime = now
            return true
        }
        return false
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard shouldReportProgress(written: totalBytesWritten,
                                   total: totalBytesExpectedToWrite) else { return }
        onProgress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        if isCancelled() {
            try? fm.removeItem(at: location)
            try? fm.removeItem(at: partURL)
            return
        }
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(response.statusCode) {
            moveError = LLMHTTPError.status(response.statusCode)
            try? fm.removeItem(at: location)
            try? fm.removeItem(at: partURL)
            return
        }
        do {
            let directory = partURL.deletingLastPathComponent()
            try LLMModelStore.ensureModelDirectory(at: directory)
            if fm.fileExists(atPath: partURL.path) {
                try fm.removeItem(at: partURL)
            }
            do {
                try fm.moveItem(at: location, to: partURL)
            } catch {
                try fm.copyItem(at: location, to: partURL)
                try? fm.removeItem(at: location)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partURL.path)
            moveError = nil
        } catch {
            moveError = error
            try? fm.removeItem(at: partURL)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        if isCancelled() {
            try? FileManager.default.removeItem(at: partURL)
        }
        guard !delivered else { return }
        delivered = true
        if isCancelled() {
            onComplete(.failure(CancellationError()))
            return
        }
        if let error {
            onComplete(.failure(error))
        } else if let moveError {
            onComplete(.failure(moveError))
        } else {
            onProgress(expectedSize)
            onComplete(.success(partURL))
        }
    }
}

struct LLMModelsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var manager: LLMModelsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.t("Модели постобработки"))
                .font(.title2.weight(.semibold))
            Text(model.t("Модели скачиваются локально в ~/.local/share/smersh/models/llm/ и работают офлайн. Автоматической загрузки нет — только по кнопке."))
                .font(.callout)
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(LLMModelCatalog.all) { preset in
                        presetCard(preset)
                    }
                }
                .padding(.vertical, 2)
            }

            HStack {
                if let freeSpace = manager.freeSpaceBytes {
                    Text(String(format: model.t("Свободно на диске: %@"),
                                model.formatBytes(freeSpace)))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.t("Свободное место: неизвестно"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.t("Обновить")) { manager.refresh() }
            }
            Text(model.t("Модели Qwen3.5 от unsloth распространяются по лицензии Apache-2.0. Скачивание идёт напрямую с Hugging Face."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 500)
        .onAppear { manager.refresh() }
    }

    private func presetCard(_ preset: LLMModelPreset) -> some View {
        let status = manager.status(for: preset)
        let busy = manager.isBusy(preset)
        let otherBusy = manager.isAnyBusy && !busy
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(presetTitle(preset))
                    .font(.headline)
                Text(presetApproximateSize(preset))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(status.managerText(model: model))
                    .font(.callout)
                    .foregroundStyle(statusColor(status))
            }
            Text(preset.filename)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            if case .downloading(let progress) = status {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
            } else if case .verifying = status {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            Text(String(format: model.t("Требуется: %@ (включая запас 200 МБ)"),
                        model.formatBytes(LLMModelStore.requiredFreeBytes(for: preset))))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button(model.t("Скачать")) { requestDownload(preset) }
                    .disabled(busy || manager.isAnyBusy || status == .installed)
                if isDownloading(status) || isVerifying(status) {
                    Button(model.t("Отменить")) { manager.cancel(preset) }
                }
                Button(model.t("Удалить модель")) { requestDelete(preset) }
                    .disabled(busy || !manager.hasLocalFiles(preset))
            }
            if otherBusy {
                Text(model.t("Дождитесь завершения текущей загрузки или проверки другой модели."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text(model.t("Лицензия: Apache-2.0"))
                Text("·")
                Link(preset.repository, destination: preset.modelPageURL)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if preset.id == "smart" {
                Label(model.t("Умная модель (9B) требует больше ОЗУ: на Mac с 8 ГБ памяти она может работать медленно или не запуститься."),
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }

    private func presetTitle(_ preset: LLMModelPreset) -> String {
        preset.id == "smart" ? model.t("Умная модель (9B)") : model.t("Лёгкая модель (2B)")
    }

    private func presetApproximateSize(_ preset: LLMModelPreset) -> String {
        preset.id == "smart" ? model.t("~5,7 ГБ") : model.t("~1,3 ГБ")
    }

    private func isDownloading(_ status: LLMModelStatus) -> Bool {
        if case .downloading = status { return true }
        return false
    }

    private func isVerifying(_ status: LLMModelStatus) -> Bool {
        if case .verifying = status { return true }
        return false
    }

    private func statusColor(_ status: LLMModelStatus) -> Color {
        switch status {
        case .installed: return .green
        case .failed: return .red
        case .downloading, .verifying: return .orange
        case .notInstalled: return .secondary
        }
    }

    private func requestDelete(_ preset: LLMModelPreset) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(format: model.t("Удалить модель «%@»?"), presetTitle(preset))
        alert.informativeText = model.t("Скачанный файл модели будет удалён с диска. Для использования модели её придётся скачать снова.")
        alert.addButton(withTitle: model.t("Удалить модель"))
        alert.addButton(withTitle: model.t("Отмена"))
        if alert.runModal() == .alertFirstButtonReturn {
            manager.delete(preset)
        }
    }

    private func requestDownload(_ preset: LLMModelPreset) {
        if preset.id == "smart" &&
            LLMModelStore.needsLowRAMWarning(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = model.t("Скачать умную модель (9B) на Mac с 8 ГБ ОЗУ?")
            alert.informativeText = model.t("Умной модели может не хватить памяти: возможны подтормаживания или отказ запуска. Лёгкая модель (2B) работает стабильнее. Продолжить?")
            alert.addButton(withTitle: model.t("Продолжить"))
            alert.addButton(withTitle: model.t("Отмена"))
            if alert.runModal() == .alertFirstButtonReturn {
                manager.download(preset)
            }
        } else {
            manager.download(preset)
        }
    }
}

@MainActor
final class LLMModelsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = LLMModelsWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = AppModel.shared.t("Модели постобработки")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 640, height: 500)
        window.contentViewController = NSHostingController(
            rootView: LLMModelsView(model: AppModel.shared, manager: LLMModelsModel.shared)
        )
        window.setContentSize(NSSize(width: 700, height: 600))
        window.setFrameAutosaveName("SmershLLMModelsWindow")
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
