import AppKit
import Combine
import SwiftUI

@MainActor
final class RecordingWindows: NSObject, NSWindowDelegate {
    weak var mainWindow: NSWindow?
    weak var workspaceWindow: NSWindow?
    var openWorkspaceWindow: (() -> Void)?

    private let recorder: Recorder
    private var observation: AnyCancellable?
    private var panel: NSPanel?
    private var showing = false
    private var restoreMain = false
    private let positionKey = "recordingControlsPosition"

    init(recorder: Recorder) {
        self.recorder = recorder
        super.init()
        observation = recorder.$phase
            .map(\.showsControls)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] visible in self?.update(visible: visible) }
    }

    func openWorkspace(_ tab: RecordingWorkspaceTab) {
        guard recorder.phase.showsControls else { return }
        recorder.workspaceTab = tab
        NSApp.activate()
        if workspaceWindow?.isMiniaturized == true {
            workspaceWindow?.deminiaturize(nil)
        }
        openWorkspaceWindow?()
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        UserDefaults.standard.set(NSStringFromPoint(window.frame.origin), forKey: positionKey)
    }

    private func update(visible: Bool) {
        guard visible != showing else { return }
        showing = visible
        if visible {
            restoreMain = mainWindow?.isVisible == true && mainWindow?.isMiniaturized == false
            if restoreMain { mainWindow?.miniaturize(nil) }
            if workspaceWindow?.isVisible == true && workspaceWindow?.isMiniaturized == false {
                workspaceWindow?.miniaturize(nil)
            }

            let panel = panel ?? makePanel()
            self.panel = panel
            position(panel)
            panel.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
            if let workspaceWindow, workspaceWindow.isVisible || workspaceWindow.isMiniaturized {
                workspaceWindow.close()
            }
            if restoreMain, mainWindow?.isMiniaturized == true {
                mainWindow?.deminiaturize(nil)
            }
            restoreMain = false
        }
    }

    private func makePanel() -> NSPanel {
        let content = RecordingControls(recorder: recorder) { [weak self] tab in
            self?.openWorkspace(tab)
        }
        let hosting = ControlsHostingView(rootView: content)
        let size = hosting.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Controles de grabación"
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        return panel
    }

    private func position(_ panel: NSPanel) {
        let screens = NSScreen.screens
        let saved = UserDefaults.standard.string(forKey: positionKey).map(NSPointFromString)
        let screen = saved.flatMap { point in screens.first { $0.frame.contains(point) } }
            ?? screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let bounds = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let origin = saved ?? NSPoint(x: bounds.maxX - size.width - 24, y: bounds.maxY - size.height - 18)
        let x = min(max(origin.x, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
        let y = min(max(origin.y, bounds.minY), max(bounds.minY, bounds.maxY - size.height))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

struct RecordingWindowRegistration: NSViewRepresentable {
    let register: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView(register: register)
    }

    func updateNSView(_ view: RegistrationView, context: Context) {}

    final class RegistrationView: NSView {
        private let register: @MainActor (NSWindow) -> Void

        init(register: @escaping @MainActor (NSWindow) -> Void) {
            self.register = register
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { register(window) }
        }
    }
}

private struct RecordingControls: View {
    @ObservedObject var recorder: Recorder
    let openWorkspace: (RecordingWorkspaceTab) -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 30)
                .overlay { PanelDragHandle() }
                .help("Arrastrar controles")
                .accessibilityHidden(true)

            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                HStack(spacing: 5) {
                    Circle()
                        .fill(recorder.isRecording ? Color.red : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(recordingTimestamp(recorder.elapsed(at: context.date)))
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(width: 57, alignment: .leading)
                .accessibilityLabel(recorder.isRecording ? "Tiempo de grabación" : "Grabación en pausa")
                .accessibilityValue(recordingTimestamp(recorder.elapsed(at: context.date)))
            }

            control("Notas", icon: "note.text") { openWorkspace(.notes) }
            control("Transcripción", icon: "captions.bubble") { openWorkspace(.transcript) }
            control(recorder.phase == .paused ? "Reanudar" : "Pausar",
                    icon: recorder.phase == .paused ? "play.fill" : "pause.fill") {
                Task { await recorder.togglePause() }
            }
            .disabled(!recorder.canTogglePause)
            control("Detener", icon: "stop.fill", color: .red) { Task { await recorder.stop() } }
        }
        .padding(6)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 1).allowsHitTesting(false) }
        .fixedSize()
    }

    private func control(_ title: String, icon: String, color: Color = .primary,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 29, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
        .help(title)
    }
}

private final class ControlsHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PanelDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ nsView: Handle, context: Context) {}

    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
