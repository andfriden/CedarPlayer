import SwiftUI

/// DSP controls embedded in the unified audio processing window.
struct DSPControls: View {
    @EnvironmentObject private var engine: PlayerEngine

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            toneSection
            stereoSection
            filterSection
            reverbSection
        }
    }

    private var toneSection: some View {
        section("Тон") {
            Toggle("Treble Enhance", isOn: binding(\.trebleEnhance))
                .toggleStyle(.checkbox)
            Toggle("Dynamic Bass Control", isOn: binding(\.dynamicBass))
                .toggleStyle(.checkbox)
            Text("Bass Freq: 140 Гц")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.secondaryText)
        }
    }

    private var stereoSection: some View {
        section("Стерео") {
            Toggle("Stereo Enhance", isOn: binding(\.stereoEnhance))
                .toggleStyle(.checkbox)
            HStack(spacing: Theme.Space.s) {
                Text("Width")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
                Slider(value: binding(\.stereoWidth), in: 0...2, step: 0.05)
                Text(String(format: "%.2f×", engine.dsp.stereoWidth))
                    .font(Theme.Fonts.captionMono)
                    .foregroundStyle(Theme.text)
                    .frame(width: 52, alignment: .trailing)
            }
            .disabled(!engine.dsp.stereoEnhance)
            Toggle("Stereo To Mono", isOn: binding(\.stereoToMono))
                .toggleStyle(.checkbox)
        }
    }

    private var filterSection: some View {
        section("Фильтры") {
            filterRow("Low Pass Filter",
                      enabled: binding(\.lowPassEnabled),
                      frequency: binding(\.lowPassFrequency),
                      q: binding(\.lowPassQ))
            filterRow("High Pass Filter",
                      enabled: binding(\.highPassEnabled),
                      frequency: binding(\.highPassFrequency),
                      q: binding(\.highPassQ))
            filterRow("Notch Filter",
                      enabled: binding(\.notchEnabled),
                      frequency: binding(\.notchFrequency),
                      q: binding(\.notchQ))
        }
    }

    private var reverbSection: some View {
        section("Реверберация") {
            Toggle("Reverb", isOn: binding(\.reverbEnabled))
                .toggleStyle(.checkbox)
            HStack(spacing: Theme.Space.s) {
                Text("Room")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
                Slider(value: binding(\.reverbRoom), in: 0...1, step: 0.01)
                Text(roomTitle)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.text)
                    .frame(width: 68, alignment: .trailing)
            }
            .disabled(!engine.dsp.reverbEnabled)
            HStack(spacing: Theme.Space.s) {
                Text("Wet")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
                Slider(value: binding(\.reverbWet), in: 0...1, step: 0.01)
                Text(String(format: "%.0f%%", engine.dsp.reverbWet * 100))
                    .font(Theme.Fonts.captionMono)
                    .foregroundStyle(Theme.text)
                    .frame(width: 52, alignment: .trailing)
            }
            .disabled(!engine.dsp.reverbEnabled)
        }
    }

    private var roomTitle: String {
        switch engine.dsp.reverbRoom {
        case ..<0.2: return "Small"
        case ..<0.4: return "Medium"
        case ..<0.6: return "Large"
        case ..<0.8: return "Hall"
        default: return "Cathedral"
        }
    }

    private func section<Content: View>(_ title: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
                .textCase(.uppercase)
            content()
        }
        .padding(Theme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.medium))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.medium)
                .strokeBorder(Theme.separator, lineWidth: 1)
        }
        .disabled(engine.dsp.bypass)
        .opacity(engine.dsp.bypass ? 0.5 : 1)
    }

    private func filterRow(_ title: String,
                           enabled: Binding<Bool>,
                           frequency: Binding<Double>,
                           q: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Toggle(title, isOn: enabled)
                .toggleStyle(.checkbox)
            HStack(spacing: Theme.Space.s) {
                TextField("", value: clamped(frequency, range: 20...20000), format: .number)
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.Fonts.captionMono)
                    .frame(width: 88)
                Text("Гц")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
                Text("Q")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
                TextField("", value: clamped(q, range: 0.1...10), format: .number)
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.Fonts.captionMono)
                    .frame(width: 70)
            }
            .disabled(!enabled.wrappedValue)
            .opacity(enabled.wrappedValue ? 1 : 0.5)
        }
    }

    private func clamped(_ value: Binding<Double>, range: ClosedRange<Double>) -> Binding<Double> {
        Binding(get: { value.wrappedValue },
                set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) })
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<DSPState, Value>) -> Binding<Value> {
        Binding(get: { engine.dsp[keyPath: keyPath] },
                set: { engine.dsp[keyPath: keyPath] = $0 })
    }
}
