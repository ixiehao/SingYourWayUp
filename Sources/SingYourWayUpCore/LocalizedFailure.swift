import Foundation

package protocol LocalizedFailure: LocalizedError {
    var presentationText: LocalizedStringResource { get }
}

extension LocalizedFailure {
    package var errorDescription: String? { String(localized: presentationText) }
}

extension Error {
    package var presentationText: LocalizedStringResource {
        (self as? any LocalizedFailure)?.presentationText
            ?? LocalizedStringResource("\(localizedDescription)")
    }
}
