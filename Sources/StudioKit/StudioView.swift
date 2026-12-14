import SwiftUI
import LumaLanguage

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
                            Label(
                                L10n.text("Активные показы", "Active Streams"),
                                systemImage: "play.rectangle.on.rectangle"
                            )
                            .font(.headline)
                            Spacer()
                            Button(L10n.text("Остановить все", "Stop All")) { controller.stopPreview() }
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
                Label(
                    controller.isStreaming
                        ? L10n.text("Новый показ", "New Stream")
                        : L10n.text("Картинка в картинке", "Picture in Picture"), systemImage: "pip"
                )
                .font(.headline)
                VStack(alignment: .leading, spacing: 12) {
                    Picker(L10n.text("Источник", "Source"), selection: $controller.captureKind) {
                        ForEach(CaptureKind.allCases, id: \.self) { kind in
                            Text(kind.localizedTitle).tag(kind)
                        }
                    }.pickerStyle(.segmented)
                    if controller.captureKind == .display {
                        Label(
                            controller.targets.first { $0.id == displayID }?.name
                                ?? L10n.text("Выбранный дисплей", "Selected Display"),
                            systemImage: "display"
                        ).foregroundStyle(.secondary)
                    }
                    HStack {
                        Picker(L10n.text("Вывод", "Destination"), selection: $controller.targetID) {
                            Text(L10n.text("Поверх окон", "Picture in Picture")).tag(CGDirectDisplayID(0))
                            ForEach(controller.targets) { target in
                                Text(L10n.text("На весь экран · \(target.name)", "Full Screen · \(target.name)")).tag(
                                    target.id
                                )
                                .disabled(controller.occupied.contains(target.id))
                            }
                        }
                        Picker(L10n.text("Кадры в секунду", "Frame Rate"), selection: $controller.fps) {
                            Text(L10n.text("Без лимита", "Unlimited")).tag(0)
                            ForEach([1, 5, 10, 15, 24, 30, 48, 60, 90, 120, 144, 165, 200], id: \.self) { fps in
                                Text(L10n.text("\(fps) кадр/с", "\(fps) fps")).tag(fps)
                            }
                        }.labelsHidden().frame(width: 111)
                    }
                    Picker(L10n.text("Размер кадра", "Frame Size"), selection: $controller.detail) {
                        ForEach(CaptureDetail.allCases, id: \.self) { detail in Text(detail.description).tag(detail) }
                    }
                    if controller.detail == .native {
                        Text(
                            L10n.text(
                                "На больших экранах исходное разрешение требует больше видеопамяти. При ошибке захвата выберите меньший размер.",
                                "Native resolution on large displays uses more video memory. If capture fails, choose a smaller frame size."
                            )
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 16) {
                        Toggle(L10n.text("Курсор", "Show Pointer"), isOn: $controller.showCursor)
                        Toggle(
                            L10n.text("Отразить по горизонтали", "Flip Horizontally"),
                            isOn: $controller.effects.mirrored)
                        Toggle("HDR", isOn: $controller.captureHDR)
                            .disabled(!canRequestHDR)
                            .help(
                                L10n.text(
                                    "Для HDR требуется Apple Silicon, macOS 15 и экран с запасом EDR.",
                                    "HDR requires Apple silicon, macOS 15 or later, and a display with EDR headroom."))
                    }
                    EffectsEditor(effects: $controller.effects, isFloating: controller.targetID == 0)
                }
                .disabled(controller.busy)
                Divider()
                if let error = controller.previewError { StudioIssue(message: error) }
                if controller.permissionDenied {
                    Button(L10n.text("Настройки записи экрана…", "Screen Recording Settings…")) {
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
                        ProgressView().controlSize(.small).accessibilityLabel(
                            L10n.text("Подготовка показа", "Preparing Stream"))
                        Button(L10n.text("Отменить", "Cancel")) { controller.cancelPending() }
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
        if sameDisplay {
            return L10n.text(
                "Для показа на весь экран выберите другой дисплей.", "Choose another display for full-screen streaming."
            )
        }
        if controller.targetID != 0 {
            return L10n.text(
                "Для выхода нажмите Esc или дважды щёлкните по изображению.",
                "Press Esc or double-click the image to exit.")
        }
        return controller.captureKind == .display
            ? L10n.text(
                "Показ только на этом Mac. При первом запуске потребуется доступ к записи экрана.",
                "Streams stay on this Mac. The first time you start a stream, allow LumaDeck to record the screen.")
            : L10n.text(
                "Выберите содержимое в системном меню. Звук не передаётся.",
                "Select content in the macOS picker. Audio isn’t included.")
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
                    Text(session.title + " → " + (target ?? L10n.text("Поверх окон", "Picture in Picture")))
                        .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(session.frozen ? L10n.text("Продолжить", "Resume") : L10n.text("Стоп-кадр", "Pause")) {
                    session.toggleFreeze()
                }
                Button(L10n.text("Показать", "Show")) {
                    if session.window.isMiniaturized { session.window.deminiaturize(nil) }
                    session.window.makeKeyAndOrderFront(nil)
                }
                Button(L10n.text("Остановить", "Stop"), action: stop)
            }
            if let error = session.freezeError { StudioIssue(message: error) }
            if session.frozen {
                Text(
                    L10n.text(
                        "Кадр зафиксирован. Захват продолжается, при возобновлении вы увидите текущий кадр.",
                        "The preview is paused, but capture continues. When you resume, the preview returns to the live image."
                    )
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            SessionTools(session: session, pointer: session.pointer, save: save)
            EffectsEditor(effects: $session.effects, isFloating: session.request.targetID == 0, live: true)
        }
    }

    private var summary: String {
        "\(session.size.width) × \(session.size.height) · "
            + (session.request.fps == 0
                ? L10n.text("без лимита", "unlimited")
                : L10n.text("до \(session.request.fps) кадр/с", "up to \(session.request.fps) fps"))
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
    func studioActionLabel(_ label: String) -> some View {
        help(label).accessibilityLabel(label)
    }

    @ViewBuilder func studioPrimary() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }
}
