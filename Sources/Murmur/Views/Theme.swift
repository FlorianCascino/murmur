import SwiftUI

/// Murmur's look: macOS 26 Liquid Glass for the chrome, New York for the words people said.
enum Theme {
    // Palette
    static let accent = Color(red: 0x6B / 255, green: 0x5B / 255, blue: 0xD2 / 255)   // violet
    static let record = Color(red: 0xE5 / 255, green: 0x48 / 255, blue: 0x4D / 255)   // signal red
    static let speakerPalette: [Color] = [
        Color(red: 0x2A / 255, green: 0x9D / 255, blue: 0x8F / 255),  // teal
        Color(red: 0xD9 / 255, green: 0x95 / 255, blue: 0x2B / 255),  // amber
        Color(red: 0xCF / 255, green: 0x5C / 255, blue: 0x7A / 255),  // rose
        Color(red: 0x3F / 255, green: 0x8F / 255, blue: 0xD2 / 255),  // sky
        Color(red: 0x7E / 255, green: 0x9A / 255, blue: 0x3C / 255),  // moss
        Color(red: 0x9B / 255, green: 0x6B / 255, blue: 0xC8 / 255),  // lilac
    ]

    // Type
    static let reading = Font.system(size: 15, design: .serif)
    static let readingSmall = Font.system(size: 13, design: .serif)
    static let timer = Font.system(size: 30, weight: .medium, design: .rounded).monospacedDigit()
    static let numeral = Font.system(.caption, design: .rounded).monospacedDigit()
}

extension View {
    /// A Liquid Glass surface on macOS 26, a material on older systems.
    @ViewBuilder
    func glassSurface(_ radius: CGFloat = 18, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: .rect(cornerRadius: radius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.12)))
        }
    }

    /// A capsule of glass, for chips and small controls.
    @ViewBuilder
    func glassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: .capsule)
        } else {
            self.background((tint ?? .clear).opacity(0.18), in: Capsule())
                .background(.thinMaterial, in: Capsule())
        }
    }

    /// A glass circle.
    @ViewBuilder
    func glassCircle(tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: true), in: .circle)
        } else {
            self.background((tint ?? .clear).opacity(0.85), in: Circle())
                .background(.thinMaterial, in: Circle())
        }
    }

    @available(macOS 26.0, *)
    fileprivate static func glass(tint: Color?, interactive: Bool) -> Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }

    /// Glass buttons on macOS 26; bordered buttons before.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
}

/// Groups glass shapes so they blend into each other on macOS 26.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// The record control: a glass orb whose bars follow the voice in the room.
struct RecordOrb: View {
    var isRecording: Bool
    var level: Float
    var size: CGFloat = 64
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isRecording {
                    VoiceBars(level: level).frame(width: size * 0.5, height: size * 0.42)
                } else {
                    Circle().fill(Theme.record).frame(width: size * 0.34, height: size * 0.34)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .glassCircle(tint: isRecording ? Theme.record : nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
    }
}

/// Five bars that breathe with the input level.
struct VoiceBars: View {
    var level: Float
    private let shape: [CGFloat] = [0.45, 0.75, 1.0, 0.7, 0.5]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: geo.size.width * 0.08) {
                ForEach(shape.indices, id: \.self) { i in
                    Capsule()
                        .fill(.white)
                        .frame(height: max(geo.size.height * 0.16, geo.size.height * shape[i] * CGFloat(max(0.15, level))))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level)
        }
    }
}

/// A speaker's name as a tinted glass chip.
struct SpeakerChip: View {
    let name: String
    /// The voice's own label, so its color stays when it gets a name.
    var colorKey: String?
    var compact = false

    var body: some View {
        Text(name)
            .font(compact ? .caption.weight(.semibold) : .callout.weight(.semibold))
            .foregroundStyle(SpeakerColor.color(for: colorKey ?? name))
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 2 : 4)
            .glassCapsule(tint: SpeakerColor.color(for: colorKey ?? name).opacity(0.25))
    }
}
