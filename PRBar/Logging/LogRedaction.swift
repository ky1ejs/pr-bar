import Foundation

/// Rebuilds a log message from its format string and arguments, keeping only
/// the values logged as public.
///
/// `Logger` turns `"\(count, privacy: .public) of \(title)"` into a printf
/// format such as `"%{public}ld of %{private}s"` and keeps the values apart.
/// A value is kept when its placeholder says `public`, or when it says
/// nothing and is a number, which is what unified logging itself shows.
/// Every other value, and any message whose arguments don't line up with
/// its placeholders, comes out as `<private>`.
enum LogRedaction {
    static let redacted = "<private>"

    /// One argument of a logged message.
    enum Argument: Equatable, Sendable {
        case text(String?)
        case number(String)
        /// Bytes, an object, or a value of no known kind.
        case other
    }

    static func message(format: String, arguments: [Argument]) -> String {
        let pieces = parse(format)
        let placeholders = pieces.compactMap { piece -> String? in
            if case .placeholder(let text) = piece { text } else { nil }
        }
        // Can't tell which value goes where: show none.
        let aligned = placeholders.count == arguments.count
        var message = ""
        var index = 0
        for piece in pieces {
            switch piece {
            case .literal(let text):
                message += text
            case .placeholder(let placeholder):
                message += aligned ? shown(arguments[index], placeholder: placeholder) : redacted
                index += 1
            }
        }
        return message
    }

    private static func shown(_ argument: Argument, placeholder: String) -> String {
        let privacy = placeholder.range(of: #"\{[^}]*\}"#, options: .regularExpression)
            .map { placeholder[$0].lowercased() } ?? ""
        let isPublic = privacy.contains("public")
        let isPrivate = privacy.contains("private") || privacy.contains("sensitive") || privacy.contains("mask")
        switch argument {
        case .text(let value):
            guard isPublic, !isPrivate, let value else { return redacted }
            return value
        case .number(let value):
            return isPrivate ? redacted : value
        case .other:
            return redacted
        }
    }

    private enum Piece: Equatable {
        case literal(String)
        case placeholder(String)
    }

    /// Splits a printf format into literal text and placeholders. `%%` is a
    /// literal percent sign.
    private static func parse(_ format: String) -> [Piece] {
        let pattern = #"%%|%(\{[^}]*\})?[-+ #0']*(\d+|\*)?(\.(\d+|\*))?(hh|h|ll|l|j|z|t|L|q)?[a-zA-Z@]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [.literal(format)] }
        let text = format as NSString
        var pieces: [Piece] = []
        var location = 0
        for match in regex.matches(in: format, range: NSRange(location: 0, length: text.length)) {
            if match.range.location > location {
                pieces.append(.literal(text.substring(with: NSRange(location: location, length: match.range.location - location))))
            }
            let token = text.substring(with: match.range)
            pieces.append(token == "%%" ? .literal("%") : .placeholder(token))
            location = match.range.location + match.range.length
        }
        if location < text.length {
            pieces.append(.literal(text.substring(from: location)))
        }
        return pieces
    }
}
