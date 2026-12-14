import LumaLanguage
import AppKit
import Combine
import SwiftUI

struct ScreenshotDetection {
    static let bundles: Set<String> = ["com.apple.screencaptureui", "com.apple.screenshot.launcher"]
    private(set) var paused = false
    private var resumeAfter: TimeInterval = 0

    /// A short grace period bridges the hand-off from Screenshot.app to its helper.
    mutating func update(enabled: Bool, active: Bool, now: TimeInterval) {
        if !enabled { resumeAfter = 0; paused = false; return }
        if active { resumeAfter = now + 0.3 }
        paused = active || now < resumeAfter
    }
}

/// No event tap, keyboard shortcut, screen recording or window-list access.
/// A weak set contains only attached LightKit overlays. Removing an effect
/// during a screenshot also removes it from the eventual restoration.
@MainActor
final class ScreenshotPause: ObservableObject {
    static let shared = ScreenshotPause()
    private static let key = "LumaDeck.DisableOverlaysOnScreenshot"
    private static let rateKey = "LumaDeck.ScreenshotCheckFrequency"
    static let rates = [2, 5, 10, 20]
    @Published var enabled = UserDefaults.standard.bool(forKey: key) {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.key); configure() }
    }
    @Published var checks: Int = {
        let n = UserDefaults.standard.integer(forKey: rateKey)
        return rates.contains(n) ? n : 5
    }()
    {
        didSet { UserDefaults.standard.set(checks, forKey: Self.rateKey); configure() }
    }
    private var state = ScreenshotDetection()
    var paused: Bool { state.paused }
    private let panels = NSHashTable<EffectPanel>.weakObjects()
    private var timer: AnyCancellable?
    private var changes: AnyCancellable?

    func attach(_ panel: EffectPanel) {
        if !panels.contains(panel) {
            panels.add(panel)
            if enabled && timer == nil { configure() }
        }
        if !state.paused && !panel.isVisible { panel.orderFrontRegardless() }
    }

    func detach(_ panel: EffectPanel) {
        panels.remove(panel)
        panel.orderOut(nil)
        if panels.allObjects.isEmpty { configure() }
    }

    private func configure() {
        changes = nil
        timer = nil
        guard enabled, !panels.allObjects.isEmpty else { update(active: false, enabled: false); return }
        let center = NSWorkspace.shared.notificationCenter
        changes = center.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .merge(with: center.publisher(for: NSWorkspace.didTerminateApplicationNotification))
            .compactMap { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
            .filter { ScreenshotDetection.bundles.contains($0.bundleIdentifier ?? "") }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] app in self?.poll(launched: !app.isTerminated) }
        timer = Timer.publish(every: 1.0 / Double(max(1, checks)), on: .main, in: .common)
            .autoconnect().sink { [weak self] _ in self?.poll() }
        poll()
    }

    private func poll(launched: Bool = false) {
        guard enabled, !panels.allObjects.isEmpty else { configure(); return }
        let active =
            launched
            || ScreenshotDetection.bundles.contains { identifier in
                NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains { !$0.isTerminated }
            }
        update(active: active, enabled: true)
    }

    private func update(active: Bool, enabled: Bool) {
        let was = state.paused
        state.update(enabled: enabled, active: active, now: ProcessInfo.processInfo.systemUptime)
        guard was != state.paused else { return }
        for panel in panels.allObjects {
            if state.paused {
                panel.orderOut(nil)
            } else {
                panel.orderFrontRegardless(); panel.contentView?.needsDisplay = true
            }
        }
    }
}

extension EffectPanel {
    func showEffect() { ScreenshotPause.shared.attach(self) }
    func removeEffect() { ScreenshotPause.shared.detach(self) }
}

@MainActor
struct ScreenshotOptions: View {
    @ObservedObject private var observer = ScreenshotPause.shared
    var body: some View {
        Toggle(
            L10n.text("Скрывать слои при системном снимке экрана", "Hide overlays during macOS screenshots"),
            isOn: $observer.enabled
        )
        .toggleStyle(.switch).controlSize(.small)
        if observer.enabled {
            Picker(L10n.text("Проверок в секунду", "Checks per second"), selection: $observer.checks) {
                ForEach(ScreenshotPause.rates, id: \.self) { Text("\($0)").tag($0) }
            }.pickerStyle(.segmented)
            Text(
                L10n.text(
                    "При выборе окна или области подождите, пока исчезнут затемнение и фильтры. Мгновенный снимок может их захватить. Настройка действует на всех экранах.",
                    "When capturing a window or selection, wait for dimming and filters to disappear. Instant screenshots may include them. This setting applies to all displays."
                )
            )
            .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary).font(.callout)
        }
    }
}
