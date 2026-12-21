import SwiftUI

@main
struct Icon {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let renderer = ImageRenderer(content: DockIcon())
        guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image)
            .representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: URL(fileURLWithPath: ".build/ArinIcon.png"))
    }
}
