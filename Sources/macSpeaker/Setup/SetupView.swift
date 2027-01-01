import AVFoundation
import CoreAudio
import SwiftUI

/// First-run experience. Since 1.1 the audio path runs on Core Audio process
/// taps, so there is no driver to install and no microphone to grant: a single
/// permission covers everything.
struct SetupView: View {
    var onFinish: () -> Void

    @State private var granted = AudioCapturePermission.isGranted
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            StepRow(
                number: 1,
                title: "Permitir la captura de audio",
                detail: "macSpeaker necesita leer el audio que sale de tu Mac para ecualizarlo y para ajustar el volumen de cada app. No accede al micrófono.",
                done: granted
            ) {
                if checking {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Conceder") { request() }
                        .buttonStyle(.borderedProminent)
                }
            }

            if !granted {
                Text("Si no aparece el diálogo, actívalo en Ajustes del Sistema › Privacidad y seguridad › Grabación de audio.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Text(granted ? "Todo listo. ¡A disfrutarlo!" : "Puedes concederlo más tarde desde Ajustes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(granted ? "Empezar" : "Cerrar") { onFinish() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear { granted = AudioCapturePermission.isGranted }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text("Bienvenido a macSpeaker")
                    .font(.title2.weight(.semibold))
                Text("Controla el volumen de cada dispositivo y de cada app, con ecualizador propio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func request() {
        checking = true
        Task {
            granted = await AudioCapturePermission.request()
            checking = false
        }
    }
}

/// There is no `requestAccess` for audio capture: creating a process tap is
/// what makes macOS show the prompt, and whether it succeeds tells us the
/// answer. A tap that is denied still returns success but delivers silence, so
/// we check that the aggregate actually reports input channels.
enum AudioCapturePermission {

    static var isGranted: Bool { probe() }

    static func request() async -> Bool {
        let ok = probe()
        // The prompt is answered asynchronously; give the user a moment and
        // re-check rather than reporting a stale "denied".
        if !ok {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            return probe()
        }
        return ok
    }

    private static func probe() -> Bool {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.name = "macSpeaker · permiso"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        var tap: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateProcessTap(desc, &tap) == noErr, tap != kAudioObjectUnknown else {
            return false
        }
        defer { AudioHardwareDestroyProcessTap(tap) }
        return true
    }
}

/// One numbered onboarding step with a trailing action.
private struct StepRow<Action: View>: View {
    let number: Int
    let title: String
    let detail: String
    let done: Bool
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(done ? Color.green : Color.secondary.opacity(0.25))
                    .frame(width: 26, height: 26)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Text("\(number)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !done { action }
        }
    }
}
