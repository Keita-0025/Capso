import Testing
import Foundation
@testable import RecordingKit

@Suite("Recording temp files")
struct RecordingTempFileTests {
    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecordingTempFileTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeFile(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data([0]).write(to: url)
        return url
    }

    @Test("Leftover captures are deleted, other files are not")
    func leftoversAreDeleted() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let leftover = RecordingTempFile.makeURL(in: directory)
        try Data([0]).write(to: leftover)
        let others = try [
            makeFile("capso_clipboard_\(UUID().uuidString).mp4", in: directory),
            makeFile("capso_recording_notes.txt", in: directory),
            makeFile("screen.mov", in: directory),
        ]

        RecordingTempFile.removeLeftovers(in: directory, keeping: nil)

        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        for file in others {
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test("The interrupted recording being recovered is kept")
    func recoveredRecordingIsKept() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recovering = RecordingTempFile.makeURL(in: directory)
        let leftover = RecordingTempFile.makeURL(in: directory)
        try Data([0]).write(to: recovering)
        try Data([0]).write(to: leftover)

        // The marker stores a plain path, so the kept URL may name the
        // folder through a different spelling (/var vs /private/var).
        RecordingTempFile.removeLeftovers(
            in: directory,
            keeping: URL(fileURLWithPath: recovering.resolvingSymlinksInPath().path)
        )

        #expect(FileManager.default.fileExists(atPath: recovering.path))
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
    }
}
