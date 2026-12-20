import Foundation

extension Optional where Wrapped == String {
    /// Nil when there is nothing to read. The feed sends a single space for
    /// some values it doesn't have.
    var nonBlank: String? {
        guard let self, !self.allSatisfy(\.isWhitespace) else {
            return nil
        }
        return self
    }
}

extension String {
    var normalized: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current)
    }
}
