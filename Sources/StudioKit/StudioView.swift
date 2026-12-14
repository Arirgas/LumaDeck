import SwiftUI

@MainActor
public struct StudioView: View {
    @ObservedObject private var controller: StudioController
    private let displayID: CGDirectDisplayID
    private let onCreate: (VirtualConfiguration) -> Void

    public init(
        controller: StudioController, displayID: CGDirectDisplayID,
        onCreate: @escaping (VirtualConfiguration) -> Void
    ) {
        self.onCreate = onCreate
        self.controller = controller
        self.displayID = displayID
    }

    private var sameDisplay: Bool {
        controller.captureKind == .display && controller.targetID == displayID
    }

    private var canRequestHDR: Bool {
        if #available(macOS 15, *) {
            return controller.targets.contains { $0.edr && (controller.targetID == 0 || controller.targetID == $0.id) }
        }
        return false
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if controller.isStreaming {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Активные показы", systemImage: "play.rectangle.on.rectangle")
                                .font(.headline)
                            Spacer()
                            Button("Остановить все") { controller.stopPreview() }
                        }
                        ForEach(controller.sessions) { session in
                            Divider()
                            SessionRow(
                                session: session,
                                target:
                                    controller.targets.first { $0.id == session.request.targetID }?.name,
                                stop: { controller.stop(session.id) },
                                save: { try controller.saveSession(session, name: $0) })
                        }
                    }.padding(9)
                }
            }
            if !controller.presets.isEmpty { SavedCaptures(controller: controller) }
            VirtualEditor(controller: controller, onCreate: onCreate)
            previewSection
        }
        .onAppear {
            controller.refreshScreens()
            if !canRequestHDR { controller.captureHDR = false }
        }
        .onChange(of: canRequestHDR) { _, available in
            if !available { controller.captureHDR = false }
        }
    }

    private var previewSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 13) {
                Label(controller.isStreaming ? "Новый показ" : "Картинка в картинке", systemImage: "pip")
                    .font(.headline)
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Источник", selection: $controller.captureKind) {
                        ForEach(CaptureKind.allCases, id: \.self) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }.pickerStyle(.segmented)
                    if controller.captureKind == .display {
                        Label(
                            controller.targets.first { $0.id == displayID }?.name ?? "Выбранный дисплей",
                            systemImage: "display"
                        ).foregroundStyle(.secondary)
                    }
                    HStack {
                        Picker("Вывод", selection: $controller.targetID) {
                            Text("Поверх окон").tag(CGDirectDisplayID(0))
                            ForEach(controller.targets) { target in
                                Text("На весь экран · \(target.name)").tag(target.id)
                                    .disabled(controller.occupied.contains(target.id))
                            }
                        }
                        Picker("Кадры в секунду", selection: $controller.fps) {
                            Text("Без лимита").tag(0)
                            ForEach([1, 5, 10, 15, 24, 30, 48, 60, 90, 120, 144, 165, 200], id: \.self) { fps in
                                Text("\(fps) кадр/с").tag(fps)
                            }
                        }.labelsHidden().frame(width: 111)
                    }
                    Picker("Размер кадра", selection: $controller.detail) {
                        ForEach(CaptureDetail.allCases, id: \.self) { detail in Text(detail.description).tag(detail) }
                    }
                    if controller.detail == .native {
                        Text(
                            "На больших экранах исходное разрешение требует больше видеопамяти. При ошибке захвата выберите меньший размер."
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 16) {
                        Toggle("Курсор", isOn: $controller.showCursor)
                        Toggle("Отразить по горизонтали", isOn: $controller.effects.mirrored)
                        Toggle("HDR", isOn: $controller.captureHDR)
                            .disabled(!canRequestHDR)
                            .help("Для HDR требуется Apple Silicon, macOS 15 и экран с запасом EDR.")
                    }
                    EffectsEditor(effects: $controller.effects, isFloating: controller.targetID == 0)
                }
                .disabled(controller.busy)
                Divider()
                if let error = controller.previewError { StudioIssue(message: error) }
                if controller.permissionDenied {
                    Button("Настройки записи экрана…") {
                        if let url = URL(
                            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                        {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                HStack(spacing: 12) {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if controller.busy {
                        ProgressView().controlSize(.small)
                        Button("Отменить") { controller.cancelPending() }
                    } else {
                        Button {
                            controller.start(displayID: displayID)
                        } label: {
                            Label(controller.captureKind.action, systemImage: "play.fill")
                        }
                        .studioPrimary()
                        .disabled(sameDisplay || controller.occupied.contains(controller.targetID))
                    }
                }
            }.padding(9)
        }
    }

    private var hint: String {
        if sameDisplay { return "Для показа на весь экран выберите другой дисплей." }
        if controller.targetID != 0 { return "Для выхода нажмите Esc или дважды щёлкните по изображению." }
        return controller.captureKind == .display
            ? "Показ только на этом Mac. При первом запуске потребуется доступ к записи экрана."
            : "Выберите содержимое в системном меню. Звук не передаётся."
    }
}

@MainActor
private struct SessionRow: View {
    @ObservedObject var session: CaptureSession
    let target: String?
    let stop: () -> Void
    let save: (String) throws -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Circle().fill(session.frozen ? Color.orange : Color.green).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(session.title) → \(target ?? "Поверх окон")")
                        .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(session.frozen ? "Продолжить" : "Стоп-кадр") { session.toggleFreeze() }
                Button("Показать") {
                    if session.window.isMiniaturized { session.window.deminiaturize(nil) }
                    session.window.makeKeyAndOrderFront(nil)
                }
                Button("Остановить", action: stop)
            }
            if let error = session.freezeError { StudioIssue(message: error) }
            if session.frozen {
                Text("Кадр зафиксирован. Захват продолжается, при возобновлении вы увидите текущий кадр.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SessionTools(session: session, pointer: session.pointer, save: save)
            EffectsEditor(effects: $session.effects, isFloating: session.request.targetID == 0, live: true)
        }
    }

    private var summary: String {
        "\(session.size.width) × \(session.size.height) · "
            + (session.request.fps == 0 ? "без лимита" : "до \(session.request.fps) кадр/с")
            + (session.request.hdr ? " · HDR" : " · SDR")
    }
}

struct StudioIssue: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    @ViewBuilder func studioPrimary() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }
}
