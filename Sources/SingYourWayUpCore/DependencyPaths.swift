import Foundation

public enum DependencyPaths {
    public static var profile: URL {
        ApplicationIdentity.profile()
    }

    public static func installed(in profile: URL) -> URL {
        profile.appending(path: "Dependencies/1", directoryHint: .isDirectory)
    }
}
