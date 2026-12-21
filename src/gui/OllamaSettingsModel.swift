import Combine
import Foundation

/// Settings-only controller for querying Ollama's local `/api/tags` list.
/// All model management stays in Ollama itself; Smersh only reads names.
/// State and fetch logic live in `OllamaSettingsController` (Foundation-only)
/// so they are testable without network access.
@MainActor
final class OllamaSettingsModel: ObservableObject {
    @Published private(set) var status: OllamaTagsViewState = .idle

    private let controller: OllamaSettingsController

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         fetch: OllamaSettingsController.Fetch? = nil) {
        let controller = OllamaSettingsController(
            environment: environment,
            fetch: fetch ?? OllamaSettingsController.sessionFetch
        )
        self.controller = controller
        controller.onStatusChange = { [weak self] newStatus in
            self?.status = newStatus
        }
    }

    func refresh() {
        controller.refresh()
    }

    func cancel() {
        controller.cancel()
    }
}
