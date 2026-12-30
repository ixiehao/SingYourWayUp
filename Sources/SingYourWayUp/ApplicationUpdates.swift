import Foundation

enum ApplicationVersion {
    static var release: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }

    static var display: String {
        guard let release else { return String(localized: "本地开发") }
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              build != release else { return release }
        return "\(release) (\(build))"
    }
}

enum ApplicationUpdates {
    static var hasOfficialSource: Bool {
        guard let repository = Bundle.main.object(forInfoDictionaryKey: "SingYourWayUpReleaseRepository") as? String else { return false }
        return validRepository(repository)
    }

    enum Result: Equatable {
        case localPreview, current, unpublished, unavailable, rateLimited
        case available(String, URL)
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    static func check(repository: String? = Bundle.main.object(forInfoDictionaryKey: "SingYourWayUpReleaseRepository") as? String,
                      installed: String? = ApplicationVersion.release) async -> Result {
        guard let repository, validRepository(repository) else { return .localPreview }
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return .unavailable }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.url == url else { return .unavailable }
            if http.statusCode == 429 || (http.statusCode == 403 && http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0") {
                return .rateLimited
            }
            return result(for: data, status: http.statusCode, repository: repository, installed: installed)
        } catch {
            return .unavailable
        }
    }

    static func result(for data: Data, status: Int, repository: String, installed: String?) -> Result {
        if status == 404 { return .unpublished }
        guard status == 200, let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease,
              let next = versionParts(release.tag_name), let installed, let current = versionParts(installed)
        else { return .unavailable }
        guard current.lexicographicallyPrecedes(next) else { return .current }
        guard validRepository(repository),
              let page = URL(string: "https://github.com/\(repository)/releases/tag/\(release.tag_name)") else { return .unavailable }
        return .available(release.tag_name, page)
    }

    private static func validRepository(_ value: String) -> Bool {
        value.wholeMatch(of: #/[A-Za-z0-9-]+/[A-Za-z0-9_.-]+/#) != nil
            && !value.hasSuffix("/.") && !value.hasSuffix("/..")
    }

    private static func versionParts(_ value: String) -> [Int]? {
        let version = value.hasPrefix("v") ? value.dropFirst() : value[...]
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = components.compactMap { part in
            part.utf8.allSatisfy { (48...57).contains($0) } ? Int(part) : nil
        }
        guard (1...3).contains(components.count), numbers.count == components.count else { return nil }
        return numbers + Array(repeating: 0, count: 3 - numbers.count)
    }
}

@MainActor
extension PracticeModel {
    func checkUpdates() {
        guard !checkingForUpdate else { return }
        checkingForUpdate = true
        updateResult = nil
        Task {
            updateResult = await ApplicationUpdates.check()
            checkingForUpdate = false
        }
    }
}
