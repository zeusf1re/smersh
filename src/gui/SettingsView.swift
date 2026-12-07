import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel

    private var pasteBinding: Binding<Bool> {
        Binding(
            get: { model.config.paste != 0 },
            set: { model.config.paste = $0 ? 1 : 0 }
        )
    }

    private var soundsBinding: Binding<Bool> {
        Binding(
            get: { model.config.sounds != 0 },
            set: { model.config.sounds = $0 ? 1 : 0 }
        )
    }

    var body: some View {
        Form {
            if model.runningFromDiskImage || model.hasQuarantine {
                Section {
                    if model.runningFromDiskImage {
                        Label("Smersh запущен из DMG. Перетащите приложение в Applications.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                    if model.hasQuarantine {
                        Text("У приложения есть атрибут quarantine. Выполните:\nxattr -dr com.apple.quarantine \(Bundle.main.bundleURL.path)")
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }
            }

            Section {
                header
            }

            Section("Диктовка") {
                LabeledContent("Горячая клавиша") {
                    Text("⌥⌘R")
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }

                Picker("Язык", selection: $model.config.lang) {
                    Text("Русский").tag("ru")
                    Text("English").tag("en")
                    Text("Определять автоматически").tag("auto")
                }

                Stepper(value: $model.config.maxSeconds, in: 1...600, step: 5) {
                    Text("Максимальная длительность: \(model.config.maxSeconds) с")
                }
            }

            Section("Вставка") {
                Picker("Режим", selection: pasteBinding) {
                    Text("Только в буфер").tag(false)
                    Text("Автовставка").tag(true)
                }
                .pickerStyle(.segmented)

                Text(pasteBinding.wrappedValue
                     ? "Текст вставляется через Cmd+V. Нужно разрешение Accessibility."
                     : "Текст остаётся в буфере обмена — нажмите ⌘V в нужном приложении.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Разрешения") {
                PermissionRow(
                    title: "Микрофон",
                    status: model.micStatusText,
                    granted: model.micGranted,
                    primaryTitle: model.micAuthorization == .notDetermined ? "Запросить" : nil,
                    primaryAction: { model.requestMicrophone() },
                    secondaryTitle: "Настройки",
                    secondaryAction: { model.openMicrophoneSettings() }
                )

                PermissionRow(
                    title: "Accessibility",
                    subtitle: "Device Control and Data Access",
                    status: model.axStatusText,
                    granted: model.axTrusted,
                    primaryTitle: model.axTrusted ? nil : "Запросить",
                    primaryAction: { model.requestAccessibility() },
                    secondaryTitle: "Настройки",
                    secondaryAction: { model.openAccessibilitySettings() }
                )
            }

            Section("Звуки") {
                Toggle("Звуковые сигналы старта и стопа", isOn: soundsBinding)
            }

            Section("Движок") {
                HStack {
                    Image(systemName: model.daemonRunning ? "checkmark.circle" : "xmark.circle")
                        .foregroundStyle(.secondary)
                    Text(model.daemonRunning ? "Запущен" : "Остановлен")
                    Spacer()
                    Button("Перезапустить") { model.restartEngine() }
                    Button("Открыть лог") { model.openLog() }
                }
                Button("Скопировать диагностику") { model.copyDiagnostics() }
                    .controlSize(.small)

                if let error = model.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let error = model.hotkeyError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Модель") {
                LabeledContent("Файл", value: "ggml-large-v3-turbo-q5_0")
                LabeledContent("Размер", value: "547 МБ")
                LabeledContent("Распознавание", value: "локально, whisper.cpp")
            }

            Section("О программе") {
                LabeledContent("Версия", value: model.version)
                Text("Голос не отправляется в интернет. Всё работает на этом Mac.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .tint(.gray)
        .onChange(of: model.config) { _, _ in
            model.applyConfig()
        }
        .onAppear {
            model.requestMicrophoneIfNeeded()
        }
        .frame(minWidth: 600, minHeight: 560)
    }

    private var header: some View {
        HStack(spacing: 16) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
            } else {
                Image(systemName: "number")
                    .font(.system(size: 48, weight: .semibold))
                    .frame(width: 64, height: 64)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Smersh")
                    .font(.system(size: 26, weight: .semibold))
                HStack(spacing: 6) {
                    Image(systemName: model.statusSymbol)
                    Text(model.statusText)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }
}

private struct PermissionRow: View {
    let title: String
    var subtitle: String? = nil
    let status: String
    let granted: Bool
    var primaryTitle: String? = nil
    var primaryAction: (() -> Void)? = nil
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 5) {
                Image(systemName: granted ? "checkmark.circle" : "xmark.circle")
                Text(status)
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            if let primaryTitle, let primaryAction {
                Button(primaryTitle, action: primaryAction)
                    .controlSize(.small)
            }
            if let secondaryTitle, let secondaryAction {
                Button(secondaryTitle, action: secondaryAction)
                    .controlSize(.small)
            }
        }
    }
}
