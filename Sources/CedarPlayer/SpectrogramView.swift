import SwiftUI

/// Rolling history of spectrum columns shown as a watermark spectrogram.
final class SpectrogramStore: ObservableObject {
    private(set) var columns: [[Float]] = []
    let capacity = 512

    var count: Int { columns.count }

    func append(_ bands: [Float]) {
        columns.append(Array(bands.prefix(SpectrumAnalyzer.bandCount)))
        if columns.count > capacity {
            columns.removeFirst(columns.count - capacity)
        }
    }

    func clear() {
        columns.removeAll()
    }
}

/// Waterfall spectrogram fed by the playback spectrum analyzer.
struct SpectrogramView: View {
    @EnvironmentObject private var engine: PlayerEngine
    /// Re-renders localized strings on language change without resetting view state.
    @AppStorage("appLanguage") private var appLanguage = AppLanguage.system.rawValue
    @StateObject private var store: SpectrogramStore

    init(store: SpectrogramStore? = nil) {
        if let store {
            _store = StateObject(wrappedValue: store)
        } else {
            _store = StateObject(wrappedValue: SpectrogramStore())
        }
    }

    var body: some View {
        Canvas { context, size in
            let columns = store.columns
            let history = max(1, store.count)
            let columnWidth = size.width / CGFloat(store.capacity)
            let bandCount = columns.first?.count ?? 0
            guard bandCount > 0, size.width > 0, size.height > 0 else { return }
            let rowHeight = size.height / CGFloat(bandCount)

            for (offset, bands) in columns.enumerated() {
                let x = size.width - CGFloat(history - offset) * columnWidth
                for (index, value) in bands.enumerated() {
                    let rect = CGRect(x: x,
                                      y: size.height - CGFloat(index + 1) * rowHeight,
                                      width: columnWidth + 0.5,
                                      height: rowHeight + 0.5)
                    context.fill(Path(rect), with: .color(color(for: value)))
                }
            }
        }
        .background(Color.black)
        .onReceive(engine.$spectrum) { bands in
            store.append(bands)
        }
        .onReceive(engine.$currentTrack) { _ in
            store.clear()
        }
        .frame(minWidth: 520, minHeight: 320)
        .background(Color.black)
    }

    private func color(for value: Float) -> Color {
        let t = min(1, max(0, value))
        let red = min(1, t * 1.7)
        let green = min(1, t * 1.25)
        let blue = 0.30 + 0.70 * t
        return Color(red: Double(red), green: Double(green), blue: Double(blue))
    }
}