// App/Sources/Recording/RecordingToolbar.swift
import SwiftUI
import AVFoundation
import SharedKit

enum RecordingFormatChoice: String, CaseIterable {
    case video
    case gif
}

/// Microphone choice shown in the recording toolbar, restored from settings.
struct RecordingMicSelection: Equatable {
    var enabled: Bool
    var deviceID: String?

    /// Restores the last microphone choice against the devices available now.
    /// - A remembered device that is still connected stays selected.
    /// - If it's gone, the mic stays on and the system default is marked.
    /// - With no microphones at all, the mic is turned off.
    static func restored(
        enabled: Bool,
        storedDeviceID: String?,
        availableDeviceIDs: [String],
        defaultDeviceID: String?
    ) -> RecordingMicSelection {
        guard enabled, !availableDeviceIDs.isEmpty else {
            return RecordingMicSelection(enabled: false, deviceID: nil)
        }
        if let storedDeviceID, availableDeviceIDs.contains(storedDeviceID) {
            return RecordingMicSelection(enabled: true, deviceID: storedDeviceID)
        }
        if let defaultDeviceID, availableDeviceIDs.contains(defaultDeviceID) {
            return RecordingMicSelection(enabled: true, deviceID: defaultDeviceID)
        }
        return RecordingMicSelection(enabled: true, deviceID: nil)
    }
}

/// Recording toolbar with a two-section layout: controls row + action rows.
struct RecordingToolbarView: View {
    let width: Int
    let height: Int
    @Binding var micEnabled: Bool
    @Binding var systemAudioEnabled: Bool
    let settings: SharedKit.AppSettings
    let onRecordVideo: () -> Void
    let onRecordGIF: () -> Void
    let onChangeArea: () -> Void
    let onCancel: () -> Void

    @State private var selectedMicID: String?

    var body: some View {
        VStack(spacing: 0) {
            // Top section: dimensions + controls
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text("\(width)")
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(minWidth: 48)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 4))

                    Text("\u{00D7}")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.5))

                    Text("\(height)")
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(minWidth: 48)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 4))

                    Text("px")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }

                // Controls row
                HStack(spacing: 4) {
                    micMenuButton

                    toolbarToggle(
                        icon: systemAudioEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                        isOn: $systemAudioEnabled,
                        tooltip: "System Audio"
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()
                .background(.white.opacity(0.15))

            // Action rows
            VStack(spacing: 0) {
                Button(action: onRecordGIF) {
                    HStack(spacing: 10) {
                        Text("GIF")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.purple.opacity(0.6))
                            .clipShape(RoundedRectangle(cornerRadius: 4))

                        Text("Record GIF")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)

                        Spacer()

                        HStack(spacing: 2) {
                            shortcutKey("\u{2325}")
                            shortcutKey("\u{21A9}")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider()
                    .background(.white.opacity(0.1))

                Button(action: onRecordVideo) {
                    HStack(spacing: 10) {
                        Image(systemName: "record.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.red)

                        Text("Record Video")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)

                        Spacer()

                        shortcutKey("\u{21A9}")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider()
                    .background(.white.opacity(0.1))

                Button(action: onChangeArea) {
                    HStack(spacing: 10) {
                        Image(systemName: "selection.pin.in.out")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.8))

                        Text("Change Area")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)

                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 220)
        .background(.black.opacity(0.8))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(.white.opacity(0.1), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
        .environment(\.colorScheme, .dark)
        .onAppear { restoreMicSelection() }
    }

    // MARK: - Mic Menu

    private var micMenuButton: some View {
        Menu {
            Button {
                micEnabled = false
                selectedMicID = nil
                persistMicSelection()
            } label: {
                if !micEnabled {
                    Label("Do Not Record Microphone", systemImage: "checkmark")
                } else {
                    Text("Do Not Record Microphone")
                }
            }

            Divider()

            ForEach(micDevices(), id: \.uniqueID) { device in
                Button {
                    micEnabled = true
                    selectedMicID = device.uniqueID
                    persistMicSelection()
                } label: {
                    if micEnabled && selectedMicID == device.uniqueID {
                        Label(device.localizedName, systemImage: "checkmark")
                    } else {
                        Text(device.localizedName)
                    }
                }
            }
        } label: {
            Image(systemName: micEnabled ? "mic.fill" : "mic.slash.fill")
                .font(.system(size: 14))
                .foregroundStyle(micEnabled ? .white : .white.opacity(0.4))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 36, height: 30)
        .background(micEnabled ? .white.opacity(0.15) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .help("Microphone")
    }

    private func restoreMicSelection() {
        let selection = RecordingMicSelection.restored(
            enabled: settings.recordingMicEnabled,
            storedDeviceID: settings.recordingMicDeviceID,
            availableDeviceIDs: micDevices().map(\.uniqueID),
            defaultDeviceID: AVCaptureDevice.default(for: .audio)?.uniqueID
        )
        micEnabled = selection.enabled
        selectedMicID = selection.deviceID
    }

    private func persistMicSelection() {
        settings.recordingMicEnabled = micEnabled
        settings.recordingMicDeviceID = micEnabled ? selectedMicID : nil
    }

    // MARK: - Helpers

    private func toolbarToggle(icon: String, isOn: Binding<Bool>, tooltip: LocalizedStringKey) -> some View {
        Button(action: { isOn.wrappedValue.toggle() }) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(isOn.wrappedValue ? .white : .white.opacity(0.4))
                .frame(width: 36, height: 30)
                .background(isOn.wrappedValue ? .white.opacity(0.15) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    private func shortcutKey(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.4))
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private func micDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        ).devices
    }
}
