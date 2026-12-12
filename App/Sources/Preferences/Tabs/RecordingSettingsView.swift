// App/Sources/Preferences/Tabs/RecordingSettingsView.swift
import SwiftUI
import SharedKit

struct RecordingSettingsView: View {
    @Bindable var viewModel: PreferencesViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Recording")
                .font(.system(size: 20, weight: .bold))

            SettingGroup(title: "Appearance") {
                SettingCard {
                    CaptureGlowThemePicker(
                        title: "Recording Border Color",
                        subtitle: "Color of the animated border and floating controls glow while recording",
                        previewKind: .recording,
                        selection: $viewModel.recordingGlowTheme
                    )
                }
            }

            SettingGroup(title: "Cursor") {
                SettingCard {
                    SettingRow(label: "Show Cursor") {
                        Toggle("", isOn: $viewModel.showCursor)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
            }

            SettingGroup(title: "Behavior") {
                SettingCard {
                    SettingRow(label: "Show Countdown", sublabel: "3-second countdown before recording") {
                        Toggle("", isOn: $viewModel.showCountdown)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    SettingRow(label: "Open Editor After Recording", sublabel: "Edit, trim, and add effects before exporting", showDivider: true) {
                        Toggle("", isOn: $viewModel.openEditorAfterRecording)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    SettingRow(
                        label: "Copy to Clipboard",
                        sublabel: "Copy the finished recording as an MP4 or GIF file",
                        showDivider: true
                    ) {
                        Toggle("", isOn: $viewModel.recordingAutoCopy)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    SettingRow(
                        label: "Save to Export Folder",
                        sublabel: "Save every finished recording to the export folder automatically",
                        showDivider: true
                    ) {
                        Toggle("", isOn: $viewModel.recordingAutoSave)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    SettingRow(
                        label: "Start Full Screen Recording Instantly",
                        sublabel: "Skip the setup toolbar. Press the shortcut again to stop",
                        showDivider: true
                    ) {
                        Toggle("", isOn: $viewModel.recordingSkipToolbar)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
            }
        }
    }
}
