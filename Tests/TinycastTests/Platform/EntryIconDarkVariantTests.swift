import AppKit
import Foundation
import Testing

@testable import Tinycast

/// Extensions ship `icon@dark.png` beside `icon.png`; a dark surface paints the sibling.
/// On the main actor, like `EntryIconTests`, so the surface flip never straddles another test.
@MainActor
struct EntryIconDarkVariantTests {
    private let scratch: ScratchDirectory

    init() throws {
        scratch = try ScratchDirectory("entry-icon-dark")
    }

    @Test func aDarkSurfacePaintsTheDarkSiblingAndFallsBackWithoutIt() throws {
        let light = scratch.url.appending(path: "icon.png")
        let dark = scratch.url.appending(path: "icon@dark.png")
        try square(.red).write(to: light)
        try square(.blue).write(to: dark)
        let entry = EntryIcon.artwork(path: light.path, extent: 0.76)
        defer { IconCache.setDarkSurface(false) }

        IconCache.setDarkSurface(false)
        let onLight = IconCache.icon(for: entry, fileURL: light).tiffRepresentation
        IconCache.setDarkSurface(true)
        let onDark = IconCache.icon(for: entry, fileURL: light).tiffRepresentation
        #expect(onLight != nil && onDark != nil)
        #expect(onLight != onDark, "the dark surface paints the @dark sibling")

        try FileManager.default.removeItem(at: dark)
        IconCache.invalidateStyled()
        IconCache.setDarkSurface(false)
        #expect(IconCache.icon(for: entry, fileURL: light).tiffRepresentation == onLight)
    }

    private func square(_ color: NSColor) throws -> Data {
        let side = 64
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        color.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
