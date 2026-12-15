// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import ColorSync
import CoreGraphics
import Foundation

/// A width and height, in whatever unit its owner says.
public struct DisplayModeSize: Sendable, Equatable, Hashable {
    public let width: Int
    public let height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
}

/// A display's current size in points, which is how Wine sees it with
/// Retina resolution off, and how many pixels it has per point.
public struct DisplayPointSize: Sendable, Equatable, Hashable {
    public let width: Int
    public let height: Int
    /// 2 on Retina screens, 1 on most external ones.
    public let scale: Double
    /// The sizes of the display's modes as CoreGraphics lists them with
    /// low-resolution duplicates (points for scaled modes), which is the list
    /// Wine's Mac driver reports. Empty when unknown.
    public let modes: [DisplayModeSize]
    public init(width: Int, height: Int, scale: Double, modes: [DisplayModeSize] = []) {
        self.width = width; self.height = height; self.scale = scale; self.modes = modes
    }
}

public struct ConnectedDisplay: Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let isMain: Bool
    /// nil when CoreGraphics did not report the display's mode.
    public let pointSize: DisplayPointSize?
    public init(id: String, name: String, isMain: Bool, pointSize: DisplayPointSize? = nil) {
        self.id = id; self.name = name; self.isMain = isMain; self.pointSize = pointSize
    }
}

public protocol DisplayProbe: Sendable {
    /// Wine numbers the main display first; a failed probe returns an empty list.
    func connectedDisplays() -> [ConnectedDisplay]
}

public struct FixedDisplayProbe: DisplayProbe {
    private let displays: [ConnectedDisplay]
    public init(_ displays: [ConnectedDisplay] = []) { self.displays = displays }
    public func connectedDisplays() -> [ConnectedDisplay] { displays }
}

/// CoreGraphics-only: callers on launch supervision never need the main actor.
/// The app enriches names from NSScreen on the main actor.
public struct SystemDisplayProbe: DisplayProbe {
    package enum DisplayList: Sendable, Equatable { case active, online }
    package typealias Enumeration = @Sendable (DisplayList) -> [(display: ConnectedDisplay, mirrors: Bool)]
    private let enumerate: Enumeration
    public init() { enumerate = Self.systemDisplays }
    package init(enumerate: @escaping Enumeration) { self.enumerate = enumerate }

    // Wine's cocoa_display.m enumerates online displays, including sleeping ones.
    public func connectedDisplays() -> [ConnectedDisplay] { Self.ordered(enumerate(.online)) }

    private static func systemDisplays(_ list: DisplayList) -> [(display: ConnectedDisplay, mirrors: Bool)] {
        let getDisplayList = list == .online ? CGGetOnlineDisplayList : CGGetActiveDisplayList
        var count: UInt32 = 0
        guard getDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard getDisplayList(count, &ids, &count) == .success else { return [] }
        let main = CGMainDisplayID()
        var candidates: [(display: ConnectedDisplay, mirrors: Bool)] = []
        for id in ids.prefix(Int(count)) {
            let mirrors = CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay
            // Keep the mirror source; only displays mirroring another are skipped.
            if mirrors { continue }
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                let name = CFUUIDCreateString(nil, uuid) else { return [] }
            candidates.append((ConnectedDisplay(id: name as String, name: "", isMain: id == main,
                pointSize: pointSize(of: id)), false))
        }
        return candidates
    }

    private static func pointSize(of id: CGDirectDisplayID) -> DisplayPointSize? {
        let bounds = CGDisplayBounds(id)
        guard let mode = CGDisplayCopyDisplayMode(id), bounds.width >= 1, bounds.height >= 1,
              bounds.width <= 100_000, bounds.height <= 100_000 else { return nil }
        // A rotated display swaps its bounds but not its mode's pixel size.
        let pixels = Double(max(mode.pixelWidth, mode.pixelHeight))
        let points = Double(max(bounds.width, bounds.height))
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        let all = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        var modes: [DisplayModeSize] = []
        for mode in all.prefix(1024) where mode.width > 0 && mode.height > 0 && mode.width <= 100_000 && mode.height <= 100_000 {
            let size = DisplayModeSize(width: mode.width, height: mode.height)
            if !modes.contains(size) { modes.append(size) }
        }
        return DisplayPointSize(width: Int(bounds.width.rounded()), height: Int(bounds.height.rounded()),
            scale: pixels / points, modes: modes)
    }

    /// Stable partition: preserve CoreGraphics order among the non-main displays.
    public static func ordered(_ candidates: [(display: ConnectedDisplay, mirrors: Bool)]) -> [ConnectedDisplay] {
        let displays = candidates.filter { !$0.mirrors }.map(\.display)
        return displays.filter(\.isMain) + displays.filter { !$0.isMain }
    }
}
