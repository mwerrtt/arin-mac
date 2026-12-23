import SwiftUI

// Only aggregate values cross this boundary. No paths, disk IDs or filenames.
struct CleanupReceipt {
    let sample: Bool
    let stopped: Bool
    let count: Int
    let selected: Int64
    let eligible: Int64
    let daily: Int64?
    let previous: Int64?
    var lowerBound = false

    var status: String {
        if stopped { return "Örnek işlem durduruldu" }
        return sample ? "Örnek işlem tamamlandı" : "Salt okunur prova tamamlandı"
    }
    var comparison: String {
        guard let previous else { return "Karşılaştırılabilir bir önceki temizlik yok." }
        return "Önceki temizlikte taşınan · " + (lowerBound ? "en az " : "") + Volume.format(previous)
    }
    var metrics: [(String, String)] {
        [("Seçilen", Volume.format(selected)),
         (sample ? "Örnek taşıma" : "Provaya uygun", Volume.format(eligible)),
         ("Boş alan değişimi", sample ? "0 MB" : "Ölçülmedi")]
    }
}

struct ReceiptCard: View {
    let receipt: CleanupReceipt
    let golden: Bool
    let bee: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Arın  ·  Temizlik makbuzu").font(.headline).foregroundStyle(golden ? .yellow : .cyan)
                    Text(receipt.status).font(.title2.bold())
                    Text("\(receipt.count) öğe  ·  Gerçek dosya taşınmadı").font(.callout)
                }
                Spacer()
                ZStack {
                    art("Honey", "level\(HistoryJar.level(receipt.daily))", 86).offset(x: -20)
                    if bee { art("Bee", receipt.stopped ? "wait0" : "joy0", 64).offset(x: 24, y: -10) }
                }.frame(width: 115)
            }
            Divider().overlay(.white.opacity(0.25))
            ForEach(0..<3, id: \.self) { index in
                let row = receipt.metrics[index]
                HStack {
                    Text(row.0).opacity(0.8)
                    Spacer()
                    Text(row.1).font(.headline.monospacedDigit())
                }
            }
            Text("Günlük boş alan değişimi · " + HistoryDisplay.delta(receipt.daily)).font(.callout)
            Text("Küçük bir arı, büyük bir temizlik.").font(.caption).opacity(0.75)
        }.foregroundStyle(.white).padding(26).frame(width: 500)
        .background(LinearGradient(colors: [golden ? Color(red: 0.34, green: 0.22, blue: 0.08) : Color(red: 0.08, green: 0.25, blue: 0.39), Color(white: 0.09)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    @ViewBuilder private func art(_ folder: String, _ name: String, _ size: CGFloat) -> some View {
        if let url = Bundle.assets.url(forResource: name, withExtension: "png", subdirectory: folder),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size)
        }
    }

    @MainActor func data(pdf: Bool) throws -> Data {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        if !pdf {
            guard let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return bytes
        }
        let data = NSMutableData()
        var rect = CGRect(x: 0, y: 0, width: image.width / 2, height: image.height / 2)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &rect, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        context.draw(image, in: rect)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

struct ReceiptSheet: View {
    let receipt: CleanupReceipt
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showBee") private var bee = true
    @State private var golden = true
    @State private var message = ""
    private var card: ReceiptCard { ReceiptCard(receipt: receipt, golden: golden, bee: bee) }
    var body: some View {
        VStack(spacing: 16) {
            Picker("Renk", selection: $golden) {
                Text("Bal").tag(true)
                Text("Gece").tag(false)
            }.pickerStyle(.segmented).frame(width: 235)
            card.clipShape(RoundedRectangle(cornerRadius: 18))
            Text(message.isEmpty ? "Makbuz dosya adlarını, yolları ve disk kimliklerini içermez." : message)
                .foregroundStyle(.secondary)
            HStack {
                Button("Kapat") { dismiss() }
                Spacer()
                Button("PNG kaydet") { save(pdf: false) }
                Button("PDF kaydet") { save(pdf: true) }.buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }.padding(22).frame(width: 550)
    }

    private func save(pdf: Bool) {
        do {
            let folder = URL.applicationSupportDirectory.appending(path: "Arin/Receipts", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "Arin-\(UUID())." + (pdf ? "pdf" : "png"))
            try card.data(pdf: pdf).write(to: url, options: .withoutOverwriting)
            message = "Makbuz kaydedildi."
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { message = "Makbuz kaydedilemedi." }
    }
}
