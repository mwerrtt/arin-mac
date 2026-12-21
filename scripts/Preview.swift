import SwiftUI

@main
struct Preview {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let renderer = ImageRenderer(content: ContentView().frame(width: 1020, height: 760))
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: URL(fileURLWithPath: "docs/preview.png"))
    }
}
