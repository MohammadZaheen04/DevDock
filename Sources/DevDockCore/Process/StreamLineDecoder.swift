import Foundation

/// Incrementally decodes arbitrary byte chunks into clean lines:
/// - Preserves UTF-8 characters split across read boundaries.
/// - Handles partial lines buffered across chunks.
/// - Strips common ANSI CSI/OSC escape sequences and trailing carriage returns.
public struct StreamLineDecoder: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    /// Appends raw bytes and returns any complete decoded lines.
    public mutating func append(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        buffer.append(contentsOf: data)

        var lines: [String] = []
        var lineStart = 0
        var i = 0

        while i < buffer.count {
            if buffer[i] == 0x0A { // '\n'
                var lineEnd = i
                // Strip preceding '\r' if CRLF
                if lineEnd > lineStart && buffer[lineEnd - 1] == 0x0D {
                    lineEnd -= 1
                }
                let slice = buffer[lineStart..<lineEnd]
                let raw = String(decoding: slice, as: UTF8.self)
                lines.append(Self.cleanLine(raw))
                lineStart = i + 1
            }
            i += 1
        }

        if lineStart > 0 {
            buffer.removeFirst(lineStart)
        }
        return lines
    }

    /// Flushes any remaining partial line at EOF.
    public mutating func finish() -> [String] {
        guard !buffer.isEmpty else { return [] }
        var slice = buffer[...]
        if slice.last == 0x0D {
            slice = slice.dropLast()
        }
        let raw = String(decoding: slice, as: UTF8.self)
        buffer.removeAll(keepingCapacity: false)
        let cleaned = Self.cleanLine(raw)
        return cleaned.isEmpty ? [] : [cleaned]
    }

    /// Strips ANSI CSI/OSC/single-character escape sequences and leftover carriage-return overwrites.
    public static func cleanLine(_ input: String) -> String {
        // If a progress spinner wrote "step 1\rstep 2", keep the final overwritten segment.
        let segment: String
        if let lastCR = input.lastIndex(of: "\r") {
            let after = String(input[input.index(after: lastCR)...])
            segment = after.isEmpty ? String(input[..<lastCR]) : after
        } else {
            segment = input
        }

        return stripANSISequences(segment)
    }

    public static func stripANSISequences(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }

        var result = String()
        result.reserveCapacity(text.count)

        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar.value == 0x1B { // ESC
                if i + 1 < scalars.count {
                    let next = scalars[i + 1].value
                    if next == 0x5B { // '[' CSI sequence: ESC [ ... final byte (0x40...0x7E)
                        i += 2
                        while i < scalars.count {
                            let v = scalars[i].value
                            i += 1
                            if v >= 0x40 && v <= 0x7E {
                                break
                            }
                        }
                        continue
                    } else if next == 0x5D { // ']' OSC sequence: ESC ] ... (BEL or ESC \)
                        i += 2
                        while i < scalars.count {
                            let v = scalars[i].value
                            if v == 0x07 { // BEL
                                i += 1
                                break
                            }
                            if v == 0x1B && i + 1 < scalars.count && scalars[i + 1].value == 0x5C {
                                i += 2
                                break
                            }
                            i += 1
                        }
                        continue
                    } else if next >= 0x40 && next <= 0x5F {
                        i += 2
                        continue
                    }
                }
                i += 1
                continue
            }
            result.unicodeScalars.append(scalar)
            i += 1
        }
        return result
    }
}
