// App/Sources/History/HistoryItemView.swift
import AVFoundation
import SwiftUI
import HistoryKit

struct HistoryItemView: View {
    let entry: HistoryEntry
    let coordinator: HistoryCoordinator
    var isSelected = false
    /// Lets the grid around the card decide what a drag carries: every
    /// selected card when this one is among them.
    var dragsWithSelection = false
    var onHoverChanged: (Bool) -> Void = { _ in }
    @State private var isHovered = false
    @State private var thumbnailImage: NSImage?
    @State private var showDeleteConfirm = false
    @State private var durationText: String?

    private static let cornerRadius: CGFloat = 12

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    }

    private var timeString: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: entry.createdAt, relativeTo: Date())
    }

    private var isScreenshot: Bool {
        switch entry.captureMode {
        case .area, .fullscreen, .window, .pdfPage:
            return true
        case .recording, .gif:
            return false
        }
    }

    var body: some View {
        ZStack {
            Color.clear
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                .overlay { thumbnailView }
                .overlay {
                    if isHovered, entry.captureMode == .recording, let url = coordinator.fullImageURL(for: entry) {
                        LoopingVideoView(url: url)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(shape)
                .contentShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))

            if isHovered {
                glassPill { Text(timeString) }
                    .padding(7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            }

            if !isScreenshot {
                glassPill {
                    HStack(spacing: 4) {
                        Circle().fill(.red).frame(width: 6, height: 6)
                        Text(durationText ?? (entry.captureMode == .gif ? "GIF" : String(localized: "Recording")))
                            .monospacedDigit()
                    }
                }
                .padding(7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            if isHovered {
                hoverActionButtons
                    .padding(7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.opacity)
            }
        }
        .shadow(color: .black.opacity(isHovered ? 0.32 : 0.18), radius: isHovered ? 12 : 5, y: isHovered ? 6 : 2)
        .overlay {
            if isSelected {
                LightRing(shape: RoundedRectangle(cornerRadius: Self.cornerRadius + 4, style: .continuous))
                    .padding(-4)
                    .transition(.opacity)
            }
        }
        .scaleEffect(isHovered ? 1.035 : 1.0)
        .offset(y: isHovered ? -2 : 0)
        .animation(.spring(duration: 0.3, bounce: 0.3), value: isHovered)
        .animation(.easeOut(duration: 0.2), value: isSelected)
        .onHover { hovering in
            isHovered = hovering
            onHoverChanged(hovering)
        }
        .onReceive(NotificationCenter.default.publisher(for: HistoryWindow.clearHoverRequested)) { _ in
            isHovered = false
        }
        .modifier(HistoryCardDrag(
            entryID: entry.id,
            withSelection: dragsWithSelection,
            url: { coordinator.dragURL(for: entry) }
        ))
        .onAppear {
            coordinator.prepareDragFile(for: entry)
            loadThumbnail()
            loadDurationIfNeeded()
        }
        .onChange(of: entry.fileSize) { _, _ in loadThumbnail() }
        .onChange(of: entry.imageWidth) { _, _ in loadThumbnail() }
        .onChange(of: entry.imageHeight) { _, _ in loadThumbnail() }
        .contextMenu { contextMenu }
        .alert(String(localized: "Delete capture?"), isPresented: $showDeleteConfirm) {
            Button(String(localized: "Cancel"), role: .cancel) {}
            Button(String(localized: "Delete"), role: .destructive) {
                coordinator.deleteEntry(entry)
            }
        } message: {
            Text("This will remove the capture from this Mac.")
        }
    }

    private func glassPill<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .liquidGlass(in: Capsule())
    }

    // MARK: - Hover Action Buttons

    private var hoverActionButtons: some View {
        HStack(spacing: 5) {
            actionButton("doc.on.doc") { coordinator.copyToClipboard(entry) }
                .help(String(localized: "Copy to Clipboard"))

            actionButton("pencil") { coordinator.editEntry(entry) }
                .help(String(localized: "Edit"))
        }
    }

    // MARK: - Thumbnail

    @ViewBuilder
    private var thumbnailView: some View {
        if let thumbnailImage {
            Image(nsImage: thumbnailImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            Rectangle()
                .fill(.quaternary.opacity(0.3))
                .overlay {
                    Image(systemName: "photo")
                        .font(.system(size: 20))
                        .foregroundStyle(.quaternary)
                }
        }
    }

    private func actionButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            actionButtonFace(systemImage)
        }
        .buttonStyle(.plain)
    }

    private func actionButtonFace(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 26, height: 26)
            .liquidGlass(in: Circle())
            .contentShape(Circle())
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Copy to Clipboard") { coordinator.copyToClipboard(entry) }
        Button("Save to...") { coordinator.saveToFile(entry) }
        Button("Edit") { coordinator.editEntry(entry) }
        Divider()
        Button("Show in Finder") { coordinator.showInFinder(entry) }
        Divider()
        Button("Delete from History", role: .destructive) {
            showDeleteConfirm = true
        }
    }

    private func loadDurationIfNeeded() {
        guard !isScreenshot, durationText == nil,
              let url = coordinator.fullImageURL(for: entry) else { return }
        Task {
            let seconds = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
            guard seconds.isFinite, seconds > 0 else { return }
            let total = Int(seconds.rounded())
            durationText = String(format: "%d:%02d", total / 60, total % 60)
        }
    }

    private func loadThumbnail() {
        guard let url = coordinator.thumbnailURL(for: entry) else { return }
        thumbnailImage = NSImage(contentsOf: url)
    }
}

// MARK: - Hover video

/// Plays a recording silently on a loop, for the card under the pointer.
private struct LoopingVideoView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.play(url)
        return view
    }

    func updateNSView(_ nsView: PlayerView, context: Context) {}

    static func dismantleNSView(_ nsView: PlayerView, coordinator: ()) {
        nsView.stop()
    }

    final class PlayerView: NSView {
        private let playerLayer = AVPlayerLayer()
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(playerLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            playerLayer.frame = bounds
        }

        func play(_ url: URL) {
            let player = AVQueuePlayer()
            player.isMuted = true
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            playerLayer.player = player
            self.player = player
            player.play()
        }

        func stop() {
            player?.pause()
            looper = nil
            player = nil
            playerLayer.player = nil
        }
    }
}

private struct HistoryCardDrag: ViewModifier {
    let entryID: UUID
    let withSelection: Bool
    let url: () -> URL?

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), withSelection {
            content.draggable(containerItemID: entryID)
        } else {
            content.onDrag {
                guard let url = url() else { return NSItemProvider() }
                DragTrail.followPointerUntilRelease()
                return NSItemProvider(object: url as NSURL)
            }
        }
    }
}
