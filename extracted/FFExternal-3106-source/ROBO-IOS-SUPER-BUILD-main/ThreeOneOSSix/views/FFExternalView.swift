import SwiftUI

// MARK: - View model

/// SwiftUI needs `@Published` to drive redraws, but the controller is an
/// Objective-C singleton. The model polls it on a light timer and writes
/// user edits straight back, so there is one source of truth.
final class FFXViewModel: ObservableObject {

    // Session
    @Published var state: FFXSessionState = .idle
    @Published var statusMessage: String?
    @Published var entityCount: Int = 0
    @Published var frameRate: Double = 0
    @Published var layoutSummary: String = "—"
    @Published var logLines: [String] = []

    // ESP
    @Published var espEnabled: Bool = true
    @Published var drawBox: Bool = true
    @Published var drawHealth: Bool = true
    @Published var drawName: Bool = true
    @Published var drawDistance: Bool = true
    @Published var drawFOV: Bool = true
    @Published var overlayOpacity: Double = 1.0

    // Aim
    @Published var aimEnabled: Bool = false
    @Published var aimFOV: Double = 220
    @Published var aimSmoothing: Double = 6
    @Published var aimDistance: Double = 250
    @Published var targetMode: Int = 0
    @Published var triggerbot: Bool = false
    @Published var humanize: Bool = true

    // Offsets
    @Published var offsetsJSON: String = ""
    @Published var offsetsError: String?

    private let controller = FFXController.sharedController()
    private var timer: Timer?

    init() {
        pullFromController()
        // Scheduled on the main run loop, so the callback already runs on
        // the main thread — no hop needed.
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.pullFromController()
        }
    }

    deinit {
        timer?.invalidate()
    }

    // MARK: Session

    private func pullFromController() {
        state = controller.state
        statusMessage = controller.statusMessage
        entityCount = Int(controller.entityCount)
        frameRate = controller.frameRate
        layoutSummary = controller.layoutSummary
        logLines = controller.logLines
    }

    func attach() {
        controller.attach()
    }

    func detach() {
        controller.detach()
        controller.saveSettings()
    }

    func rescan() {
        controller.rescan()
    }

    var isBusy: Bool {
        state == .booting || state == .scanning
    }

    var isAttached: Bool {
        state == .attached
    }

    // MARK: ESP

    func applyESP() {
        let config = controller.espConfig
        config.isEnabled = espEnabled
        config.drawBox = drawBox
        config.drawHealth = drawHealth
        config.drawName = drawName
        config.drawDistance = drawDistance
        config.drawFOV = drawFOV
        config.opacity = CGFloat(overlayOpacity)
        controller.setOverlayVisible(espEnabled && isAttached)
        controller.saveSettings()
    }

    // MARK: Aim

    func applyAim() {
        let config = controller.aimConfig
        config.isEnabled = aimEnabled
        config.fovRadius = Float(aimFOV)
        config.smoothing = Float(aimSmoothing)
        config.maxDistance = Float(aimDistance)
        config.targetMode = FFXAimTargetMode(rawValue: targetMode) ?? .crosshair
        config.triggerbot = triggerbot
        config.humanize = humanize
        controller.saveSettings()
    }

    // MARK: Offsets

    func loadOffsetsJSON() {
        guard let data = controller.currentOffsetsJSON() else { return }
        offsetsJSON = String(data: data, encoding: .utf8) ?? "{}"
    }

    func saveOffsetsJSON() -> Bool {
        guard let data = offsetsJSON.data(using: .utf8) else {
            offsetsError = "encoding"
            return false
        }
        do {
            try controller.applyOffsetsJSON(data)
            offsetsError = nil
            return true
        } catch {
            offsetsError = error.localizedDescription
            return false
        }
    }

    func clearLog() {
        controller.clearLog()
    }
}

// MARK: - View

struct FFExternalView: View {
    @Environment(\.appLanguage) private var language
    @StateObject private var model = FFXViewModel()
    @State private var showOffsets = false

    var body: some View {
        Form {
            statusSection
            actionSection
            espSection
            aimSection
            offsetsSection
            logSection
        }
        .navigationTitle(language.text("ffx.title"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showOffsets) {
            offsetsEditor
        }
    }

    // MARK: Status

    private var statusSection: some View {
        Section {
            LabeledContent(language.text("ffx.state"), value: stateText)

            if let message = model.statusMessage, !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            LabeledContent(language.text("ffx.entities"),
                           value: "\(model.entityCount)")
            LabeledContent(language.text("ffx.fps"),
                           value: String(format: "%.0f", model.frameRate))
            LabeledContent(language.text("ffx.layout"), value: model.layoutSummary)

            if !FFXHID.sharedHID().available {
                Text(language.text("ffx.hid_unavailable"))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text(language.text("ffx.section.status"))
        }
    }

    private var stateText: String {
        switch model.state {
        case .idle: return language.text("ffx.state.idle")
        case .booting: return language.text("ffx.state.booting")
        case .scanning: return language.text("ffx.state.scanning")
        case .attached: return language.text("ffx.state.attached")
        case .failed: return language.text("ffx.state.failed")
        @unknown default: return "—"
        }
    }

    // MARK: Actions

    private var actionSection: some View {
        Section {
            if model.isAttached {
                Button(role: .destructive) {
                    model.detach()
                } label: {
                    Label(language.text("ffx.detach"), systemImage: "stop.circle")
                }

                Button {
                    model.rescan()
                } label: {
                    Label(language.text("ffx.rescan"), systemImage: "arrow.clockwise")
                }
            } else {
                Button {
                    model.attach()
                } label: {
                    HStack {
                        Label(language.text("ffx.attach"), systemImage: "bolt.horizontal.circle")
                        Spacer()
                        if model.isBusy {
                            ProgressView()
                        }
                    }
                }
                .disabled(model.isBusy)
            }
        } header: {
            Text(language.text("ffx.section.session"))
        } footer: {
            Text(language.text("ffx.attach_hint"))
        }
    }

    // MARK: ESP

    private var espSection: some View {
        Section {
            Toggle(language.text("ffx.esp.enabled"), isOn: $model.espEnabled)
                .onChange(of: model.espEnabled) { _ in model.applyESP() }

            Group {
                Toggle(language.text("ffx.esp.box"), isOn: $model.drawBox)
                Toggle(language.text("ffx.esp.health"), isOn: $model.drawHealth)
                Toggle(language.text("ffx.esp.name"), isOn: $model.drawName)
                Toggle(language.text("ffx.esp.distance"), isOn: $model.drawDistance)
                Toggle(language.text("ffx.esp.fov"), isOn: $model.drawFOV)
            }
            .onChange(of: model.drawBox) { _ in model.applyESP() }
            .onChange(of: model.drawHealth) { _ in model.applyESP() }
            .onChange(of: model.drawName) { _ in model.applyESP() }
            .onChange(of: model.drawDistance) { _ in model.applyESP() }
            .onChange(of: model.drawFOV) { _ in model.applyESP() }

            VStack(alignment: .leading) {
                Text("\(language.text("ffx.esp.opacity")) \(Int(model.overlayOpacity * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $model.overlayOpacity, in: 0.1...1.0, step: 0.05)
                    .onChange(of: model.overlayOpacity) { _ in model.applyESP() }
            }
        } header: {
            Text(language.text("ffx.section.esp"))
        }
    }

    // MARK: Aim

    private var aimSection: some View {
        Section {
            Toggle(language.text("ffx.aim.enabled"), isOn: $model.aimEnabled)
                .onChange(of: model.aimEnabled) { _ in model.applyAim() }

            VStack(alignment: .leading) {
                Text("\(language.text("ffx.aim.fov")) \(Int(model.aimFOV)) pt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $model.aimFOV, in: 40...600, step: 10)
                    .onChange(of: model.aimFOV) { _ in model.applyAim() }
            }

            VStack(alignment: .leading) {
                Text("\(language.text("ffx.aim.smoothing")) \(String(format: "%.1f", model.aimSmoothing))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $model.aimSmoothing, in: 1...20, step: 0.5)
                    .onChange(of: model.aimSmoothing) { _ in model.applyAim() }
            }

            VStack(alignment: .leading) {
                Text("\(language.text("ffx.aim.distance")) \(Int(model.aimDistance)) m")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $model.aimDistance, in: 20...400, step: 10)
                    .onChange(of: model.aimDistance) { _ in model.applyAim() }
            }

            Picker(language.text("ffx.aim.mode"), selection: $model.targetMode) {
                Text(language.text("ffx.aim.mode.crosshair")).tag(0)
                Text(language.text("ffx.aim.mode.distance")).tag(1)
                Text(language.text("ffx.aim.mode.health")).tag(2)
            }
            .onChange(of: model.targetMode) { _ in model.applyAim() }

            Toggle(language.text("ffx.aim.triggerbot"), isOn: $model.triggerbot)
                .onChange(of: model.triggerbot) { _ in model.applyAim() }

            Toggle(language.text("ffx.aim.humanize"), isOn: $model.humanize)
                .onChange(of: model.humanize) { _ in model.applyAim() }
        } header: {
            Text(language.text("ffx.section.aim"))
        } footer: {
            Text(language.text("ffx.aim.hint"))
        }
    }

    // MARK: Offsets

    private var offsetsSection: some View {
        Section {
            Button {
                model.loadOffsetsJSON()
                showOffsets = true
            } label: {
                Label(language.text("ffx.offsets.edit"), systemImage: "doc.text")
            }
        } header: {
            Text(language.text("ffx.section.offsets"))
        } footer: {
            Text(language.text("ffx.offsets.hint"))
        }
    }

    private var offsetsEditor: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error = model.offsetsError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                }

                TextEditor(text: $model.offsetsJSON)
                    .font(.system(.caption, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(8)
            }
            .navigationTitle(language.text("ffx.offsets.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("common.cancel")) {
                        showOffsets = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.text("common.done")) {
                        if model.saveOffsetsJSON() {
                            showOffsets = false
                        }
                    }
                }
            }
        }
    }

    // MARK: Log

    private var logSection: some View {
        Section {
            if model.logLines.isEmpty {
                Text(language.text("ffx.log.empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.logLines.suffix(60).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 160)
            }

            Button(role: .destructive) {
                model.clearLog()
            } label: {
                Text(language.text("ffx.log.clear"))
            }
        } header: {
            Text(language.text("ffx.section.log"))
        }
    }
}
