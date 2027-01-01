import SwiftUI

/// Per-output-device EQ editor: enable toggle, preset picker, 10 band sliders,
/// preamp, and save-as-custom.
struct EQPanelView: View {
    let device: AudioDevice
    @Bindable var eq: EQController

    @State private var showingSaveDialog = false
    @State private var newPresetName = ""

    private var config: DeviceEQConfig { eq.store.config(forUID: device.uid) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            // Without this the toggle just springs back and the user never
            // learns why (missing audio permission, engine failure…).
            if let error = eq.lastError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if config.enabled {
                presetPicker
                bands
                preampAndActions
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .alert("Guardar preset", isPresented: $showingSaveDialog) {
            TextField("Nombre", text: $newPresetName)
            Button("Cancelar", role: .cancel) {}
            Button("Guardar") {
                let name = newPresetName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { eq.store.saveCurrentAsCustom(named: name, uid: device.uid) }
                newPresetName = ""
            }
        } message: {
            Text("Guarda la curva actual como preset personalizado.")
        }
    }

    private var header: some View {
        Toggle(isOn: Binding(
            get: { config.enabled },
            set: { eq.setEnabled($0, for: device) }
        )) {
            HStack(spacing: 5) {
                Image(systemName: "slider.vertical.3")
                Text("Ecualizador").font(.body.weight(.semibold))
                if eq.isActive(uid: device.uid) {
                    Text("• activo").font(.callout).foregroundStyle(.green)
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private var presetPicker: some View {
        HStack {
            Text("Preset").font(.callout).foregroundStyle(.secondary)
            Spacer()
            Menu(config.preset.name) {
                ForEach(eq.store.allPresets) { preset in
                    Button(preset.name) {
                        eq.store.apply(preset: preset, uid: device.uid)
                        eq.presetChanged(for: device)
                    }
                }
                if !eq.store.customPresets.isEmpty {
                    Divider()
                    ForEach(eq.store.customPresets) { preset in
                        Button(role: .destructive) { eq.store.deleteCustom(id: preset.id) } label: {
                            Label("Borrar “\(preset.name)”", systemImage: "trash")
                        }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(.callout)
        }
    }

    private var bands: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<EQConstants.bandCount, id: \.self) { i in
                VerticalGainSlider(
                    value: Binding(
                        get: { config.preset.gains[i] },
                        set: {
                            eq.store.setBandGain($0, band: i, uid: device.uid)
                            eq.presetChanged(for: device)
                        }
                    ),
                    label: EQConstants.label(for: EQConstants.frequencies[i])
                )
            }
        }
        .frame(height: 120)
    }

    private var preampAndActions: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text("Preamp").font(.callout).foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { Double(config.preset.preamp) },
                        set: {
                            eq.store.setPreamp(Float($0), uid: device.uid)
                            eq.presetChanged(for: device)
                        }
                    ),
                    in: Double(EQConstants.minGain)...Double(EQConstants.maxGain)
                )
                Text(String(format: "%+.0f", config.preset.preamp))
                    .font(.callout.monospacedDigit())
                    .frame(width: 32, alignment: .trailing)
            }
            HStack {
                Button("Plano") {
                    eq.store.resetToFlat(uid: device.uid)
                    eq.presetChanged(for: device)
                }
                .font(.callout)
                Spacer()
                Button("Guardar como…") { showingSaveDialog = true }
                    .font(.callout)
            }
            .buttonStyle(.borderless)
        }
    }
}

/// A vertical gain slider (−12…+12 dB) with a frequency label underneath.
private struct VerticalGainSlider: View {
    @Binding var value: Float
    let label: String

    var body: some View {
        VStack(spacing: 2) {
            Slider(value: $value, in: EQConstants.minGain...EQConstants.maxGain)
                .rotationEffect(.degrees(-90))
                .frame(width: 90, height: 20)
                .frame(width: 22, height: 96)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }
}
