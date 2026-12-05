import Foundation

/// Renders raw terminal output with ANSI escape sequences into clean text.
///
/// Liang: replaces upstream's SwiftTerm emulator. SwiftTerm's `canImport(Subprocess)`
/// leaks into a SwiftPM command-line build and breaks it, and the full emulator only
/// served screen-scraped CLIs (`claude /usage`), which Liang never runs. This version
/// strips escape sequences and resolves carriage returns and backspaces, which is
/// enough for the line-oriented output our sources read.
///
/// Example:
/// ```swift
/// let renderer = TerminalRenderer()
/// let clean = renderer.render("\u{1B}[1mHello\u{1B}[0m World")  // "Hello World"
/// ```
public final class TerminalRenderer {
    private let cols: Int
    private let rows: Int

    /// The screen a CLI draws on: the terminal a fetch opens is this size,
    /// and its output is rendered at it, so both read these two values.
    public static let cols = 160
    public static let rows = 50

    /// Creates a terminal renderer with the specified dimensions.
    /// - Parameters:
    ///   - cols: Number of columns (default: the fetch's screen, `Self.cols`)
    ///   - rows: Number of rows (default: the fetch's screen, `Self.rows`)
    public init(cols: Int = TerminalRenderer.cols, rows: Int = TerminalRenderer.rows) {
        self.cols = cols
        self.rows = rows
    }

    /// Renders raw terminal output into clean text.
    ///
    /// - Parameter raw: Raw terminal output containing ANSI escape sequences
    /// - Returns: The text with escapes removed, one entry per line, trailing blanks trimmed
    public func render(_ raw: String) -> String {
        var lines: [String] = []
        var line: [Character] = []
        var cursor = 0
        var iterator = Array(raw).makeIterator()

        func put(_ char: Character) {
            if cursor < line.count {
                line[cursor] = char
            } else {
                line.append(contentsOf: repeatElement(" ", count: cursor - line.count))
                line.append(char)
            }
            cursor += 1
        }

        func endLine() {
            lines.append(String(line).trimmingCharacters(in: CharacterSet(charactersIn: " \t")))
            line = []
            cursor = 0
        }

        while let char = iterator.next() {
            switch char {
            case "\u{1B}":
                guard let kind = iterator.next() else { break }
                if kind == "[" {
                    // CSI: parameters, then one final byte in @...~
                    var params = ""
                    while let c = iterator.next() {
                        if let ascii = c.asciiValue, (0x40...0x7E).contains(ascii) {
                            let n = Int(params.filter(\.isNumber)) ?? 1
                            switch c {
                            case "C": cursor += n
                            case "D": cursor = max(0, cursor - n)
                            case "G": cursor = max(0, n - 1)
                            case "K": if cursor < line.count { line.removeSubrange(cursor...) }
                            default: break
                            }
                            break
                        }
                        params.append(c)
                    }
                } else if kind == "]" {
                    // OSC: runs to BEL or ESC \
                    while let c = iterator.next() {
                        if c == "\u{07}" { break }
                        if c == "\u{1B}" { _ = iterator.next(); break }
                    }
                }
                // Any other escape is a two-character sequence; both are dropped.
            case "\r\n", "\n":
                endLine()
            case "\r":
                cursor = 0
            case "\u{08}":
                cursor = max(0, cursor - 1)
            case "\t":
                repeat { put(" ") } while cursor % 8 != 0
            default:
                if let ascii = char.asciiValue, ascii < 0x20 { continue }
                put(char)
            }
        }
        if !line.isEmpty { endLine() }

        return lines
            .reversed()
            .drop(while: { $0.isEmpty })
            .reversed()
            .joined(separator: "\n")
    }
}
