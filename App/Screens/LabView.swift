import SwiftUI

/// The Audio Lab: presets, a 10-band equalizer drawn as a curve, and reverb, speed, bass and 8D.
struct LabView: View {
    @EnvironmentObject private var lab: AudioLab
    @EnvironmentObject private var player: Player
    @State private var band = 1
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        Screen(title: "Audio Lab") {
            HStack {
                if let track = player.current {
                    ArtworkView(track: track, size: 32, radius: 7)
                    (Text(track.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                     + Text(lab.effects.enabled ? " · effects on" : " · effects off").font(.system(size: 14)).foregroundStyle(Theme.secondary))
                        .lineLimit(1)
                } else {
                    Text("Changes apply to everything you play.").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Toggle("Effects", isOn: Binding(get: { lab.effects.enabled }, set: { lab.setEnabled($0) }))
                    .labelsHidden()
                    .tint(Theme.navy)
                    .accessibilityLabel("Effects on")
                    .accessibilityIdentifier("effects-switch")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(lab.presets) { p in
                        Chip(title: p.name, selected: lab.presetName == p.name) { lab.choose(p) }
                            .contextMenu {
                                if !p.builtIn { Button(role: .destructive) { lab.delete(p) } label: { Label("Delete preset", systemImage: "trash") } }
                            }
                    }
                    Button { newName = ""; naming = true } label: {
                        Label("Save", systemImage: "plus").font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 14).frame(height: 36)
                            .overlay(Capsule().strokeBorder(Theme.text.opacity(0.25)))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.text)
                    .accessibilityLabel("Save as preset")
                }
            }
            .scrollClipDisabled()

            Group {
                equalizer
                VStack(spacing: 6) {
                    reverbRow
                    speedRow
                    knob("Bass boost", symbol: "speaker.wave.3", value: lab.effects.bass, range: 0...12, step: 1,
                         text: lab.effects.bass == 0 ? "Off" : String(format: "+%.0f dB", lab.effects.bass)) { v in lab.update { $0.bass = v } }
                    orbitRow
                }
            }
            .opacity(lab.effects.enabled ? 1 : 0.4)
            .disabled(!lab.effects.enabled)

            Text(reachNote)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .accessibilityIdentifier("lab-note")
        }
        .alert("Save as preset", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") { lab.saveCurrent(as: newName) }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Says plainly when the effects can't reach what is playing.
    private var reachNote: String {
        switch player.output {
        case .stream:
            player.current?.isLive == true
                ? "This station streams in a format the Lab can't process, so effects are off for it."
                : "Effects start in a moment, once this has finished downloading."
        case .live: "Every effect works on this station except speed: live radio plays as it arrives."
        case .spotify: "Spotify plays its own audio, so the Lab can't reach Spotify songs."
        case .engine: "Works on everything Vesper plays: your files, servers, radio and podcasts."
        }
    }

    // MARK: Equalizer

    private var equalizer: some View {
        let gains = lab.effects.eq
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Equalizer").font(.system(size: 18, weight: .bold)).foregroundStyle(Theme.text)
                Spacer()
                Text("\(Effects.bandLabels[band]) Hz · \(gains[band] > 0 ? "+" : "")\(Int(gains[band])) dB")
                    .font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.secondary)
            }
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                let xs = (0..<10).map { 16 + Double($0) * (w - 32) / 9 }
                let ys = gains.map { h / 2 - Double($0) * (h / 2 - 10) / 12 }
                ZStack(alignment: .topLeading) {
                    Path { p in p.move(to: CGPoint(x: 0, y: h / 2)); p.addLine(to: CGPoint(x: w, y: h / 2)) }
                        .stroke(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                    curve(xs: xs, ys: ys, w: w, closeTo: h)
                        .fill(LinearGradient(colors: [Theme.navy.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom))
                    curve(xs: xs, ys: ys, w: w, closeTo: nil)
                        .stroke(Theme.sky, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    ForEach(0..<10, id: \.self) { i in
                        Button { band = i } label: {
                            Circle().fill(i == band ? Color.white : Theme.sky)
                                .frame(width: i == band ? 16 : 10, height: i == band ? 16 : 10)
                                .overlay(Circle().strokeBorder(Theme.ground, lineWidth: 2))
                                .frame(width: 32, height: h)
                                .offset(y: ys[i] - h / 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .position(x: xs[i], y: h / 2)
                        .accessibilityLabel("\(Effects.bandLabels[i]) hertz band")
                        .accessibilityValue("\(Int(gains[i])) decibels")
                        .accessibilityAddTraits(i == band ? .isSelected : [])
                    }
                }
            }
            .frame(height: 132)
            HStack {
                ForEach(0..<10, id: \.self) { i in
                    Text(Effects.bandLabels[i]).frame(maxWidth: .infinity)
                        .foregroundStyle(i == band ? Theme.text : Theme.secondary)
                }
            }
            .font(.system(size: 11).monospacedDigit())
            Slider(value: Binding(get: { Double(gains[band]) }, set: { v in lab.update { $0.eq[band] = Float(v.rounded()) } }),
                   in: Double(Effects.gainRange.lowerBound)...Double(Effects.gainRange.upperBound), step: 1)
                .tint(Theme.navy)
                .accessibilityLabel("Gain for \(Effects.bandLabels[band]) hertz")
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func curve(xs: [Double], ys: [Double], w: Double, closeTo bottom: Double?) -> Path {
        Path { p in
            p.move(to: CGPoint(x: 0, y: ys[0]))
            p.addLine(to: CGPoint(x: xs[0], y: ys[0]))
            for i in 0..<9 {
                let mx = (xs[i] + xs[i + 1]) / 2
                p.addCurve(to: CGPoint(x: xs[i + 1], y: ys[i + 1]), control1: CGPoint(x: mx, y: ys[i]), control2: CGPoint(x: mx, y: ys[i + 1]))
            }
            p.addLine(to: CGPoint(x: w, y: ys[9]))
            if let bottom {
                p.addLine(to: CGPoint(x: w, y: bottom))
                p.addLine(to: CGPoint(x: 0, y: bottom))
                p.closeSubpath()
            }
        }
    }

    // MARK: Rows

    private var reverbRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            knob("Reverb", symbol: "dot.radiowaves.left.and.right", value: lab.effects.reverb, range: 0...100, step: 1,
                 text: lab.effects.reverb == 0 ? "Off" : "\(lab.effects.space.rawValue) · \(Int(lab.effects.reverb))%") { v in lab.update { $0.reverb = v } }
            HStack(spacing: 8) {
                ForEach(Effects.Space.allCases, id: \.self) { s in
                    Chip(title: s.rawValue, selected: lab.effects.space == s) { lab.update { $0.space = s } }
                }
            }
            .padding(.leading, 54)
        }
    }

    private var speedRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            knob("Speed", symbol: "gauge.with.dots.needle.33percent", value: lab.effects.speed, range: 0.5...1.5, step: 0.01,
                 text: String(format: "%.2f×", lab.effects.speed) + (lab.effects.pitchFollowsSpeed ? " · pitch follows" : " · same pitch")) { v in lab.update { $0.speed = v } }
            Toggle("Pitch follows speed", isOn: Binding(get: { lab.effects.pitchFollowsSpeed }, set: { on in lab.update { $0.pitchFollowsSpeed = on } }))
                .font(.system(size: 14))
                .foregroundStyle(Theme.text)
                .tint(Theme.navy)
                .padding(.leading, 54)
        }
    }

    private var orbitRow: some View {
        HStack(spacing: 14) {
            OrbitIcon(seconds: lab.effects.orbit)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("8D orbit").font(Theme.body).foregroundStyle(Theme.text)
                    Spacer()
                    Text(lab.effects.orbit == 0 ? "Off" : "One turn every \(Int(lab.effects.orbit)) s")
                        .font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.secondary)
                }
                Slider(value: Binding(get: { Double(lab.effects.orbit) }, set: { v in lab.update { $0.orbit = Float(v.rounded()) } }), in: 0...30, step: 1)
                    .tint(Theme.navy)
                    .accessibilityLabel("8D orbit")
            }
        }
        .frame(minHeight: 54)
    }

    private func knob(_ name: String, symbol: String, value: Float, range: ClosedRange<Double>, step: Double, text: String,
                      set: @escaping (Float) -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundStyle(Theme.sky)
                .frame(width: 40, height: 40)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(name).font(Theme.body).foregroundStyle(Theme.text)
                    Spacer()
                    Text(text).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.secondary)
                }
                Slider(value: Binding(get: { Double(value) }, set: { set(Float($0)) }), in: range, step: step)
                    .tint(Theme.navy)
                    .accessibilityLabel(name)
            }
        }
        .frame(minHeight: 54)
    }
}

/// A dot circling a head: the 8D orbit at its own speed.
struct OrbitIcon: View {
    let seconds: Float
    @State private var turn = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07))
            Circle().strokeBorder(Theme.sky.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])).padding(6)
            Circle().fill(Theme.text).frame(width: 8, height: 8)
            Circle().fill(Theme.sky).frame(width: 7, height: 7)
                .offset(y: -14)
                .rotationEffect(.degrees(turn ? 360 : 0))
                .animation(seconds > 0 ? .linear(duration: Double(seconds)).repeatForever(autoreverses: false) : .default, value: turn)
        }
        .frame(width: 40, height: 40)
        .onAppear { turn = seconds > 0 }
        .onChange(of: seconds) { _, s in turn = false; DispatchQueue.main.async { turn = s > 0 } }
        .accessibilityHidden(true)
    }
}
