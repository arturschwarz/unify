import SwiftUI

/// The equalizer's rows in Settings: on or off, a preset, and a slider for each band.
struct EqualizerSettingsRows: View {
    @Bindable var equalizer: Equalizer

    var body: some View {
        SettingsToggle("Equalizer", isOn: $equalizer.enabled)
        SettingsRow(label: "Preset") {
            Picker("Preset", selection: Binding(get: { equalizer.preset?.name ?? "" }, set: { name in
                if let preset = EqualizerPreset.all.first(where: { $0.name == name }) { equalizer.apply(preset) }
            })) {
                ForEach(EqualizerPreset.all) { Text($0.name).tag($0.name) }
                if equalizer.preset == nil {
                    Divider()
                    Text("Custom").tag("")
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
        HStack(alignment: .bottom, spacing: 0) {
            ScaleLabels()
            ForEach(Equalizer.frequencies.indices, id: \.self) { band in
                VStack(spacing: 6) {
                    Text(Self.gainLabel(equalizer.gains[band]))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    BandSlider(value: Binding(get: { equalizer.gains[band] }, set: { equalizer.setGain($0, band: band) }),
                               label: Self.frequencyLabel(Equalizer.frequencies[band]))
                    Text(Self.frequencyLabel(Equalizer.frequencies[band]))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 6)
        .opacity(equalizer.enabled ? 1 : 0.45)
        .disabled(!equalizer.enabled)
        SettingsRow(label: "Set every band to 0 dB") {
            Button("Reset") { equalizer.apply(.flat) }
                .disabled(equalizer.preset == .flat)
        }
    }

    static func frequencyLabel(_ hertz: Double) -> String {
        hertz >= 1000 ? "\(Int(hertz / 1000))k" : "\(Int(hertz))"
    }

    static func gainLabel(_ gain: Double) -> String {
        if gain == 0 { return "0" }
        let text = gain.rounded() == gain ? String(Int(gain)) : String(format: "%.1f", gain)
        return gain > 0 ? "+" + text : text
    }
}

/// The decibels by the sliders' top, middle and bottom.
private struct ScaleLabels: View {
    var body: some View {
        VStack(alignment: .trailing) {
            Text("+12")
            Spacer()
            Text("0")
            Spacer()
            Text("−12")
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.tertiary)
        .frame(height: BandSlider.height)
        // Lined up with the sliders, between the labels above and below them.
        .padding(.bottom, 20)
        .padding(.trailing, 4)
    }
}

/// A vertical slider for one band, filled in the theme's lime from 0 dB to its value. A double
/// click sets it back to 0 dB; the arrow keys move it by half a decibel.
struct BandSlider: View {
    @Binding var value: Double
    let label: String

    static let height: CGFloat = 132
    private static let knob: CGFloat = 14

    var body: some View {
        let range = Equalizer.range
        GeometryReader { geometry in
            let height = geometry.size.height
            let travel = height - Self.knob
            let y = { (gain: Double) in Self.knob / 2 + CGFloat((range.upperBound - gain) / (range.upperBound - range.lowerBound)) * travel }
            ZStack(alignment: .top) {
                Capsule().fill(Theme.text.opacity(0.12)).frame(width: 4)
                Rectangle()
                    .fill(Theme.ink)
                    .frame(width: 4, height: abs(y(value) - y(0)))
                    .offset(y: min(y(value), y(0)))
                Circle()
                    .fill(Theme.text)
                    .frame(width: Self.knob, height: Self.knob)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .offset(y: y(value) - Self.knob / 2)
            }
            .frame(width: geometry.size.width, height: height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let fraction = Double((drag.location.y - Self.knob / 2) / travel)
                value = range.upperBound - fraction * (range.upperBound - range.lowerBound)
            })
            .onTapGesture(count: 2) { value = 0 }
        }
        .frame(width: 28, height: Self.height)
        .accessibilityElement()
        .accessibilityLabel("\(label) hertz")
        .accessibilityValue("\(EqualizerSettingsRows.gainLabel(value)) decibels")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value += 0.5
            case .decrement: value -= 0.5
            @unknown default: break
            }
        }
        .focusable()
        .onKeyPress(.upArrow) { value += 0.5; return .handled }
        .onKeyPress(.downArrow) { value -= 0.5; return .handled }
    }
}
