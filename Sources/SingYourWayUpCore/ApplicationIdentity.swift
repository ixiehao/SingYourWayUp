import Foundation

/// Current project names and the compatibility boundary for existing installations.
public enum ApplicationIdentity {
    public static let name = "SingYourWayUp"
    // These persisted identifiers are intentionally retained, not current branding.
    public static let legacyProfileDirectory = "PhraseSing"
    static let legacyCalibrationMarker = "[phrasesing:1:"
    private static let legacyEnvironmentPrefix = "PHRASESING_"
    private static let environmentPrefix = "SINGYOURWAYUP_"

    public static var environment: [String: String] {
        normalizedEnvironment(ProcessInfo.processInfo.environment)
    }

    /// New settings win, including an explicitly empty value. Legacy settings remain readable.
    public static func normalizedEnvironment(_ values: [String: String]) -> [String: String] {
        var result = values.filter { !$0.key.hasPrefix(legacyEnvironmentPrefix) }
        for (key, value) in values where key.hasPrefix(legacyEnvironmentPrefix) {
            let current = environmentPrefix + key.dropFirst(legacyEnvironmentPrefix.count)
            if result[current] == nil { result[current] = value }
        }
        return result
    }

    /// Existing user data stays in place; a fresh installation uses the current name.
    public static func profile(applicationSupport: URL = .applicationSupportDirectory,
                               environment: [String: String] = ApplicationIdentity.environment) -> URL {
        if let path = normalizedEnvironment(environment)[environmentPrefix + "DATA_DIR"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let current = applicationSupport.appending(path: name, directoryHint: .isDirectory)
        let previous = applicationSupport.appending(path: legacyProfileDirectory, directoryHint: .isDirectory)
        let manager = FileManager.default
        let currentLibrary = current.appending(path: "Library.json")
        let previousLibrary = previous.appending(path: "Library.json")
        let hasExistingLibrary = !manager.fileExists(atPath: currentLibrary.path)
            && manager.fileExists(atPath: previousLibrary.path)
        let hasExistingProfile = !manager.fileExists(atPath: current.path) && manager.fileExists(atPath: previous.path)
        return hasExistingLibrary || hasExistingProfile ? previous : current
    }
}
