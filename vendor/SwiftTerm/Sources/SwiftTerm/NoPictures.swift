//
//  NoPictures.swift
//
//  Aere's own, not SwiftTerm's (README.md). A few bytes of a file somebody prints can be a picture of many megabytes, again and again on the
//  same lines, until the app is out of memory. So a terminal in Aere takes none, says so to programs that ask, and keeps no endless word of theirs.
//

extension Terminal {
    public func takeNoPictures() {
        options.enableSixelReported = false
        options.inlineImages = InlineImageConfiguration(maximumPixelDimension: 0, maximumDecodedBytes: 0, maximumDisplayDimension: 0, maximumDisplayRows: 0)
        options.kittyGraphics = KittyGraphicsConfiguration(storageLimitBytes: 0, maximumImageDimension: 0, maximumImageBytes: 0, maximumPlacementCells: 0, maximumPlacementStripePixels: 0)
        parser.maximumOscBytes = 1 << 20
        parser.maximumApcBytes = 1 << 20
    }
}
