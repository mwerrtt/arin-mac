import AppKit

enum Artwork {
    static func load(_ name: String) -> NSImage? {
        guard let url = Bundle.assets.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url), image.isValid else { return nil }
        return image
    }

    static let bee = load("Biz")
        ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Bız")
        ?? NSImage()
}
