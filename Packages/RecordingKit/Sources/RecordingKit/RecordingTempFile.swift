import Foundation

/// The raw capture `ScreenRecorder` writes while recording. The app exports
/// it and deletes it once nothing reads it any more.
public enum RecordingTempFile {
    static let namePrefix = "capso_recording_"

    static func makeURL(in directory: URL) -> URL {
        directory.appendingPathComponent("\(namePrefix)\(UUID().uuidString).mov")
    }

    /// Deletes the raw captures an earlier run left in `directory`, except
    /// `kept`: the interrupted recording being recovered. Call it only when
    /// no other copy of the app may be recording into `directory`.
    public static func removeLeftovers(in directory: URL, keeping kept: URL?) {
        let keptPath = kept?.resolvingSymlinksInPath().path
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        for file in files where file.lastPathComponent.hasPrefix(namePrefix) &&
            file.pathExtension == "mov" &&
            file.resolvingSymlinksInPath().path != keptPath {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
