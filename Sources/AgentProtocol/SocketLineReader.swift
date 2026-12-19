import Darwin
import Foundation

/// Reads LF-delimited bytes. Only the current line can grow beyond one socket read.
package struct SocketLineReader {
    private var chunk: Data
    private var unread = 0..<0

    package init(capacity: Int = 64 * 1024) {
        chunk = Data(count: capacity)
    }

    package mutating func reset() { unread = 0..<0 }

    package mutating func nextLine(from fd: Int32, acceptFinalLine: Bool = false) -> Data? {
        var line = Data()
        while true {
            if unread.isEmpty {
                let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n == 0, acceptFinalLine, !line.isEmpty { return line }
                guard n > 0 else { return nil }
                unread = 0..<n
            }
            // Scan just this chunk. Keep any following lines in place for the next call.
            let newline = chunk.withUnsafeBytes { bytes -> Int? in
                let base = bytes.baseAddress!
                return memchr(base + unread.lowerBound, 0x0A, unread.count).map { base.distance(to: $0) }
            }
            if let newline {
                line.append(chunk[unread.lowerBound..<newline])
                unread = (newline + 1)..<unread.upperBound
                return line
            }
            line.append(chunk[unread])
            unread = 0..<0
        }
    }
}
