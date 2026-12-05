import SwiftUI
import AVFoundation
import AudioToolbox

/// A third-party Audio Unit effect selected for the playback chain.
struct HostedAudioUnitInfo: Codable, Hashable, Identifiable {
    let componentType: UInt32
    let componentSubType: UInt32
    let componentManufacturer: UInt32
    let name: String
    let manufacturer: String

    var id: String {
        "\(componentType)-\(componentSubType)-\(componentManufacturer)-\(name)"
    }

    var componentDescription: AudioComponentDescription {
        AudioComponentDescription(componentType: componentType,
                                  componentSubType: componentSubType,
                                  componentManufacturer: componentManufacturer,
                                  componentFlags: 0,
                                  componentFlagsMask: 0)
    }

    var isEffect: Bool {
        componentType == kAudioUnitType_Effect || componentType == kAudioUnitType_MusicEffect
    }

    init(componentType: UInt32,
         componentSubType: UInt32,
         componentManufacturer: UInt32,
         name: String,
         manufacturer: String) {
        self.componentType = componentType
        self.componentSubType = componentSubType
        self.componentManufacturer = componentManufacturer
        self.name = name
        self.manufacturer = manufacturer
    }

    init(component: AVAudioUnitComponent) {
        let description = component.audioComponentDescription
        self.init(componentType: description.componentType,
                  componentSubType: description.componentSubType,
                  componentManufacturer: description.componentManufacturer,
                  name: component.name,
                  manufacturer: component.manufacturerName)
    }
}

/// Persisted Audio Unit selection, including the plug-in's own state.
struct HostedAudioUnitState: Codable {
    var info: HostedAudioUnitInfo
    var enabled: Bool
    var fullState: Data?
}

/// A writable parameter exposed by a hosted Audio Unit.
struct HostedAudioUnitParameter: Identifiable {
    let parameter: AUParameter

    var id: String { String(parameter.address) }
    var name: String {
        parameter.displayName.isEmpty ? parameter.identifier : parameter.displayName
    }
    var minValue: Float { parameter.minValue }
    var maxValue: Float { parameter.maxValue }
    var unitName: String? { parameter.unitName }
    var value: Float { parameter.value }

    init?(_ parameter: AUParameter) {
        guard parameter.flags.contains(.flag_IsWritable),
              parameter.minValue.isFinite,
              parameter.maxValue.isFinite,
              parameter.maxValue > parameter.minValue else { return nil }
        self.parameter = parameter
    }
}

/// Picker and parameter editor for third-party Audio Unit effects.
struct AudioUnitHostView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @State private var components: [HostedAudioUnitInfo] = []
    @State private var search = ""
    @State private var showPicker = false
    @State private var isLoadingList = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if let info = engine.hostedAUInfo {
                    installedCard(info)
                }

                if let error = engine.hostedAUError {
                    errorCard(error)
                }

                if engine.hostedAULoading {
                    HStack(spacing: Theme.Space.s) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.string("Загрузка…"))
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }

                if engine.hostedAUInfo == nil, !engine.hostedAULoading {
                    picker
                } else if showPicker, !engine.hostedAULoading {
                    picker
                }

                if engine.hostedAUInfo != nil, !showPicker, !engine.hostedAULoading {
                    parameters
                }
            }
            .padding(Theme.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { reload() }
    }

    // MARK: Installed effect

    private func installedCard(_ info: HostedAudioUnitInfo) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .top, spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(info.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(info.manufacturer)
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: Theme.Space.s)

                Toggle(L10n.string("Включён"), isOn: $engine.isHostedAUEnabled)
                    .toggleStyle(.switch)
                    .font(Theme.Fonts.artist)
                    .foregroundStyle(Theme.secondaryText)
                    .disabled(engine.hostedAULoading)

                Button(L10n.string("Удалить"), role: .destructive) {
                    engine.removeHostedAudioUnit()
                    showPicker = true
                }
                .disabled(engine.hostedAULoading)
            }

            Text(L10n.string("Эффект встроен после эквалайзера и перед реверберацией."))
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.secondaryText)

            Button(showPicker
                   ? L10n.string("Скрыть список")
                   : L10n.string("Другой эффект…")) {
                showPicker.toggle()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(engine.hostedAULoading)
        }
        .padding(Theme.Space.m)
        .background(Theme.subtle.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func errorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(L10n.string("Скрыть")) {
                engine.clearHostedAUError()
            }
            .buttonStyle(.plain)
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.secondaryText)
        }
        .padding(Theme.Space.m)
        .background(Color.orange.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: Picker

    private var picker: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Text(L10n.string("Выберите эффект"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Button {
                    reload()
                } label: {
                    Label(L10n.string("Обновить"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            TextField(L10n.string("Поиск эффектов"), text: $search)
                .textFieldStyle(.roundedBorder)
                .font(Theme.Fonts.caption)

            if isLoadingList {
                ProgressView()
                    .controlSize(.small)
            } else if filteredComponents.isEmpty {
                Text(L10n.string("Audio Units не найдены. Установите AUv3-эффект в систему."))
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, Theme.Space.s)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(filteredComponents) { info in
                        componentRow(info)
                        Divider().overlay(Theme.separator)
                    }
                }
            }
        }
    }

    private func componentRow(_ info: HostedAudioUnitInfo) -> some View {
        HStack(alignment: .center, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(info.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(info.manufacturer)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: Theme.Space.s)
            Button(L10n.string("Выбрать")) {
                engine.loadHostedAudioUnit(info)
                showPicker = false
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 7)
    }

    private var filteredComponents: [HostedAudioUnitInfo] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return components }
        return components.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.manufacturer.localizedCaseInsensitiveContains(query)
        }
    }

    private func reload() {
        isLoadingList = true
        let description = AudioComponentDescription(componentType: 0,
                                                    componentSubType: 0,
                                                    componentManufacturer: 0,
                                                    componentFlags: 0,
                                                    componentFlagsMask: 0)
        let all = AVAudioUnitComponentManager.shared().components(matching: description)
        var seen = Set<String>()
        components = all
            .map(HostedAudioUnitInfo.init(component:))
            .filter(\.isEffect)
            .filter { seen.insert($0.id).inserted }
            .sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        isLoadingList = false
    }

    // MARK: Parameters

    private var parameters: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(L10n.string("Параметры"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.top, Theme.Space.s)

            if engine.hostedAUParameters.isEmpty {
                Text(L10n.string("У этого эффекта нет параметров."))
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
            } else {
                ForEach(engine.hostedAUParameters) { parameter in
                    HostedAudioUnitParameterRow(parameter: parameter)
                }
            }
        }
    }
}

private struct HostedAudioUnitParameterRow: View {
    @EnvironmentObject private var engine: PlayerEngine
    let parameter: HostedAudioUnitParameter
    @State private var value: Double

    init(parameter: HostedAudioUnitParameter) {
        self.parameter = parameter
        _value = State(initialValue: Double(parameter.value))
    }

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Text(parameter.name)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .frame(width: 180, alignment: .leading)

            Slider(value: $value,
                   in: Double(parameter.minValue)...Double(parameter.maxValue)) { editing in
                if !editing {
                    engine.persistHostedAudioUnitState()
                }
            }
            .onChange(of: value) { newValue in
                engine.setHostedAUParameter(id: parameter.id, value: newValue)
            }

            Text(formattedValue)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 96, alignment: .trailing)
        }
    }

    private var formattedValue: String {
        let number = String(format: "%.2f", value)
        if let unit = parameter.unitName, !unit.isEmpty {
            return "\(number) \(unit)"
        }
        return number
    }
}
