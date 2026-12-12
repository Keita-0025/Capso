// App/Sources/QuickAccess/QuickAccessView.swift
import SwiftUI
import AppKit
import CaptureKit
import SharedKit

struct QuickAccessView: View {
    let thumbnail: NSImage
    let captureImage: CGImage
    let capturedAt: Date
    let sourceAppName: String?
    let sourceWindowTitle: String?
    let screenshotOutput: ScreenshotOutputOptions
    let screenshotFilenameTemplate: String
    let onAnnotate: () -> Void
    let onPreview: () -> Void
    let onDragStarted: () -> Void
    let onDragEnded: (Bool) -> Void
    let onHoverChanged: (Bool) -> Void
    let onClose: () -> Void

    @State private var isHovering = false
    @State private var dragFileStore = QuickAccessDragFileStore()
    @State private var dragFileID = UUID()
    @State private var preparedDragFileURL: URL?
    @State private var dragPreparationTask: Task<Void, Never>?
    @State private var dragError: QuickAccessDragFileStoreError?
    @State private var didDropDragFile = false
    @FocusState private var isFocused: Bool

    private typealias DragPreparationResult = Result<URL, QuickAccessDragFileStoreError>

    private var isRevealed: Bool { isHovering || isFocused }
    private static let thumbnailSize = CGSize(width: 268, height: 142)
    private static let thumbnailCornerRadius: CGFloat = 12

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    var body: some View {
        thumbnailFrame
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
            .background(hiddenEscapeButton)
            .offset(y: isRevealed ? -2 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: isRevealed)
            .onHover { hovering in
                isHovering = hovering
                onHoverChanged(hovering)
            }
            .onAppear {
                prepareDragFileIfNeeded()
            }
            .onDisappear { cleanupPreparedDragFile() }
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
    }

    // MARK: - Thumbnail

    private var thumbnailShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.thumbnailCornerRadius, style: .continuous)
    }

    private var thumbnailFrame: some View {
        Image(nsImage: thumbnail)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: Self.thumbnailSize.width, height: Self.thumbnailSize.height)
            .background(Color.black.opacity(0.12))
            .clipShape(thumbnailShape)
            .overlay(thumbnailShape.stroke(Color.primary.opacity(0.14), lineWidth: 0.5))
            .contentShape(thumbnailShape)
            .overlay {
                QuickAccessDragSourceView(
                    thumbnail: thumbnail,
                    dragImageSize: Self.thumbnailSize,
                    fileURLProvider: dragFileURL,
                    dragImageProvider: { ImageUtilities.nsImage(from: captureImage) },
                    onDragStarted: onDragStarted,
                    onDragEnded: { dropped in
                        if dropped { didDropDragFile = true }
                        onDragEnded(dropped)
                    },
                    onClick: onPreview
                )
                .accessibilityHidden(true)
            }
            .shadow(color: .black.opacity(0.28), radius: 7, y: 3)
            .help("Click to preview. Drag to drop into another app")
            .accessibilityLabel(Text("Screenshot preview"))
            .accessibilityHint(Text("Click to enlarge preview"))
            .overlay(alignment: .topTrailing) {
                if isRevealed {
                    GlassCloseButton(action: onClose)
                        .padding(7)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isRevealed {
                    annotateButton
                        .padding(7)
                        .transition(.opacity)
                }
            }
    }

    private var annotateButton: some View {
        Button(action: onAnnotate) {
            Label("Annotate", systemImage: "pencil")
                .font(.system(size: 12, weight: .semibold))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .liquidGlass(in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("e", modifiers: [.command])
        .help("Annotate")
        .accessibilityHint(Text("Open annotation editor"))
    }

    private func dragFileURL() -> URL? {
        if let preparedDragFileURL,
           FileManager.default.isReadableFile(atPath: preparedDragFileURL.path) {
            return preparedDragFileURL
        }

        dragPreparationTask?.cancel()
        dragPreparationTask = nil

        do {
            let url = try dragFileStore.fileURL(
                for: captureImage,
                id: dragFileID,
                output: screenshotOutput,
                date: capturedAt,
                sourceAppName: sourceAppName,
                sourceWindowTitle: sourceWindowTitle,
                template: screenshotFilenameTemplate
            )
            preparedDragFileURL = url
            dragError = nil
            return url
        } catch let error as QuickAccessDragFileStoreError {
            dragError = error
            return nil
        } catch {
            dragError = .storageUnavailable
            return nil
        }
    }

    private func prepareDragFileIfNeeded() {
        guard preparedDragFileURL == nil, dragPreparationTask == nil else { return }

        let image = captureImage
        let id = dragFileID
        let output = screenshotOutput
        let date = capturedAt
        let sourceAppName = sourceAppName
        let sourceWindowTitle = sourceWindowTitle
        let template = screenshotFilenameTemplate

        dragPreparationTask = Task { @MainActor in
            let result = await Task.detached(priority: .utility) { () -> DragPreparationResult in
                let store = QuickAccessDragFileStore()
                do {
                    let url = try store.fileURL(
                        for: image,
                        id: id,
                        output: output,
                        date: date,
                        sourceAppName: sourceAppName,
                        sourceWindowTitle: sourceWindowTitle,
                        template: template
                    )
                    return .success(url)
                } catch let error as QuickAccessDragFileStoreError {
                    return .failure(error)
                } catch {
                    return .failure(.storageUnavailable)
                }
            }.value

            dragPreparationTask = nil
            if Task.isCancelled {
                if case .success(let url) = result {
                    try? FileManager.default.removeItem(at: url)
                }
                return
            }

            switch result {
            case .success(let url):
                if let preparedDragFileURL, preparedDragFileURL != url {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                preparedDragFileURL = url
                dragError = nil
            case .failure(let error):
                dragError = error
            }
        }
    }

    private func cleanupPreparedDragFile() {
        dragPreparationTask?.cancel()
        dragPreparationTask = nil

        guard !didDropDragFile else { return }

        if let preparedDragFileURL {
            try? FileManager.default.removeItem(at: preparedDragFileURL)
            self.preparedDragFileURL = nil
        }

        try? dragFileStore.removeFile(for: dragFileID)
    }

    private var hiddenEscapeButton: some View {
        Button {
            EscapeKeyPressSwallower.shared.swallowRemainder(of: NSApp.currentEvent)
            onClose()
        } label: { EmptyView() }
            .keyboardShortcut(.escape, modifiers: [])
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
    }
}
