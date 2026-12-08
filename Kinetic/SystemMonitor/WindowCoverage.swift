import CoreGraphics
import Foundation

/// Bounds only: no window titles, pixels, screen capture or Accessibility access.
enum WindowCoverage {
    static let pauseThreshold = 0.70

    static func windows(from info: [[String: Any]]) -> [CGRect] {
        info.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0.01,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), valid(rect) else { return nil }
            return rect
        }
    }

    /// Exact rectangle union per screen. Overlapping windows count once, and
    /// windows on another display cannot inflate this display's coverage.
    static func ratio(windows: [CGRect], screen: CGRect) -> Double {
        guard valid(screen) else { return 0 }
        let rects = windows.filter(valid).map { $0.intersection(screen) }.filter(valid)
        let edges = Set(rects.flatMap { [$0.minX, $0.maxX] }).sorted()
        guard edges.count > 1 else { return 0 }
        var area: CGFloat = 0
        for index in 0..<(edges.count - 1) {
            let left = edges[index], right = edges[index + 1]
            let intervals = rects.filter { $0.minX < right && $0.maxX > left }
                .map { ($0.minY, $0.maxY) }.sorted { $0.0 < $1.0 }
            guard let first = intervals.first else { continue }
            var start = first.0, end = first.1, height: CGFloat = 0
            for interval in intervals.dropFirst() {
                if interval.0 <= end { end = max(end, interval.1) }
                else { height += end - start; start = interval.0; end = interval.1 }
            }
            height += end - start; area += (right - left) * height
        }
        return min(1, max(0, Double(area / (screen.width * screen.height))))
    }

    private static func valid(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite && rect.width > 0 && rect.height > 0
    }
}
