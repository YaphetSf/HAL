import SwiftUI

// What a page is made of (D21): rows on hairlines and plain text. The one thing that stands
// out is the current choice, which looks the same everywhere in HAL: the way the candidate
// window marks its highlight.

// MARK: - Layout

/// One column on the glass pane. A header stays in place while the rest scrolls under it.
struct Page<Header: View, Content: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let header: Header

    var body: some View {
        VStack(spacing: 0) {
            column(header)
            ScrollView {
                column(VStack(alignment: .leading, spacing: 28) { content })
                    .padding(.vertical, 28)
            }
            .scrollIndicators(.never)
            // Rows fade out under the header instead of being cut off along a line.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 16)
                    Color.black
                }
            }
        }
    }

    private func column(_ content: some View) -> some View {
        content
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity)
    }
}

extension Page where Header == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() })
    }
}

/// A group whose rows do not explain themselves gets a title.
struct PageSection<Content: View, Accessory: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder let content: Content
    @ViewBuilder let accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let count {
                    Text(count, format: .number)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                accessory
            }
            content
        }
    }
}

extension PageSection where Accessory == EmptyView {
    init(title: String, count: Int? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, count: count, content: content, accessory: { EmptyView() })
    }
}

/// Rows with a hairline between them.
struct Rows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    VStack(spacing: 0) {
                        if row.id != rows.first?.id { Hairline() }
                        row.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    }
                }
            }
        }
    }
}

/// Lays its views out like words, a new line where the edge is.
struct FlowLayout: Layout {
    var spacing: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, in: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews, in: bounds.width).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.midY), anchor: .leading,
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, in width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0
        let lineHeight = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
            }
            frames.append(CGRect(x: x, y: y, width: min(size.width, width), height: lineHeight))
            x += size.width + spacing
        }
        return (CGSize(width: frames.map(\.maxX).max() ?? 0, height: subviews.isEmpty ? 0 : y + lineHeight), frames)
    }
}

struct Hairline: View {
    @Environment(\.pixelLength) private var pixel

    var body: some View {
        Rectangle().fill(.white.opacity(0.15)).frame(height: pixel)
    }
}

/// A setting's name and its control.
struct Setting<Control: View>: View {
    let name: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 16) {
            Text(name)
            Spacer(minLength: 0)
            control
        }
    }
}

/// The dark ground previews stand on.
struct Stage<Content: View>: View {
    var alignment = Alignment.leading
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .frame(maxWidth: .infinity, alignment: alignment)
            .background(shape.fill(.black.opacity(0.32)))
            .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 1).allowsHitTesting(false))
            .clipShape(shape)
    }
}

/// A line of text being typed, for a preview to hang its window under.
struct TypedLine: View {
    let text: String
    /// Underlined, as letters are that have not become words yet.
    var isComposing = false

    @Environment(\.appearsActive) private var appearsActive
    private static let blink: TimeInterval = 0.53

    var body: some View {
        HStack(spacing: 1) {
            Text(text)
                .font(.system(size: 17))
                .underline(isComposing, color: .white.opacity(0.5))
            TimelineView(.periodic(from: .now, by: Self.blink)) { timeline in
                let phase = Int(timeline.date.timeIntervalSinceReferenceDate / Self.blink)
                Rectangle()
                    .frame(width: 1.5, height: 19)
                    .opacity(phase.isMultiple(of: 2) || !appearsActive ? 1 : 0)
            }
        }
        .foregroundStyle(.white.opacity(0.88))
        .accessibilityHidden(true)
    }
}

// MARK: - Controls

/// A few options side by side.
struct Choice<Value: Hashable>: View {
    let name: String
    let options: [Value]
    @Binding var selection: Value
    let scheme: CandidateColorScheme
    let label: (Value) -> String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isCurrent = option == selection
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .monospacedDigit()
                        .foregroundStyle(isCurrent ? AnyShapeStyle(scheme.onAccent) : AnyShapeStyle(.secondary))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background {
                            if isCurrent {
                                AccentHighlight(scheme: scheme)
                                    .matchedGeometryEffect(id: "highlight", in: highlight)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8), value: selection)
        .accessibilityRepresentation {
            Picker(name, selection: $selection) {
                ForEach(options, id: \.self) { Text(label($0)).tag($0) }
            }
        }
    }
}

/// What the current choice sits on.
struct AccentHighlight: View {
    let scheme: CandidateColorScheme
    var corner: CGFloat = 6

    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(scheme.accent)
            .shadow(color: scheme.glow.color.opacity(0.45), radius: 6)
    }
}

/// A slider with its value in words.
struct ValueSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let name: String
    let label: String

    var body: some View {
        HStack(spacing: 12) {
            // Rounded here: a slider given a step draws a tick for every one of them.
            Slider(value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }), in: range) {
                Text(name)
            }
            .labelsHidden()
            .frame(width: 240)
            .accessibilityValue(label)
            Text(label)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
    }
}

/// A text field in a dark well. The edge takes the accent while it is being edited.
struct Field: View {
    let placeholder: String
    @Binding var text: String
    let scheme: CandidateColorScheme
    /// Letters to be typed rather than words.
    var isCode = false

    @FocusState private var isFocused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundStyle(.white.opacity(0.3)))
            .textFieldStyle(.plain)
            .fontDesign(isCode ? .monospaced : nil)
            .autocorrectionDisabled()
            .focused($isFocused)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(shape.fill(.black.opacity(0.32)))
            .overlay(shape.strokeBorder(isFocused ? scheme.accentStart.color : .white.opacity(0.12), lineWidth: 1))
            .contentShape(shape)
            .onTapGesture { isFocused = true }
    }
}

/// A symbol that lights up under the pointer.
struct IconButton: View {
    static let size: CGFloat = 26
    /// From its edge to the symbol. A button at the end of a row hangs over by this much, so
    /// that the symbol and not its hover ends where the hairline does.
    static let inset: CGFloat = 8

    let symbol: String
    let name: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(!isEnabled ? 0.2 : isHovered ? 0.95 : 0.5))
                .frame(width: Self.size, height: Self.size)
                .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(isHovered && isEnabled ? 0.12 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(name)
        .accessibilityLabel(name)
    }
}

/// A button on the pane, or on the accent when it is what the page is for.
struct PaneButtonStyle: ButtonStyle {
    var accent: CandidateColorScheme?

    func makeBody(configuration: Configuration) -> some View {
        PaneButton(configuration: configuration, accent: accent)
    }

    private struct PaneButton: View {
        let configuration: Configuration
        let accent: CandidateColorScheme?

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            let accent = isEnabled ? accent : nil
            configuration.label
                .fontWeight(.medium)
                .foregroundStyle(accent?.onAccent ?? (configuration.role == .destructive ? .red : .white))
                .opacity(isEnabled ? 1 : 0.4)
                .padding(.horizontal, 14)
                .frame(minHeight: 28)
                .background {
                    if let accent {
                        shape.fill(accent.accent)
                            .shadow(color: accent.glow.color.opacity(isHovered ? 0.6 : 0.35), radius: 6)
                    } else {
                        shape.fill(.white.opacity(configuration.isPressed ? 0.06 : isHovered && isEnabled ? 0.17 : 0.1))
                    }
                }
                .contentShape(shape)
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { isHovered = $0 }
        }
    }
}

/// A link out of HAL.
struct ExternalLink: View {
    let title: String
    let url: String
    let scheme: CandidateColorScheme

    var body: some View {
        if let url = URL(string: url) {
            Link(destination: url) {
                HStack(spacing: 5) {
                    Text(title)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(scheme.accentEnd.color)
            }
            .pointerStyle(.link)
        }
    }
}

// MARK: - Keys

/// A key as it is printed on the keyboard.
struct Keycap: View {
    let legend: String

    var body: some View {
        Text(legend)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 7)
            .frame(minWidth: 26, minHeight: 24)
            .background(KeycapFace(corner: 6))
    }
}

/// The face of a key, lit from above.
struct KeycapFace: View {
    let corner: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        shape
            .fill(LinearGradient(colors: [.white.opacity(0.17), .white.opacity(0.06)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(.white.opacity(0.2), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
    }
}

// MARK: - Saving

extension View {
    /// Saves a value that changes many times a second, or a letter at a time, once it has
    /// been left alone for a moment, and in any case before the page or the app goes away.
    func autosave<Value: Equatable>(_ value: Value, _ save: @escaping (Value) -> Void) -> some View {
        modifier(Autosave(value: value, save: save))
    }
}

private struct Autosave<Value: Equatable>: ViewModifier {
    let value: Value
    let save: (Value) -> Void

    @State private var unsaved: Value?

    func body(content: Content) -> some View {
        content
            .onChange(of: value) { _, value in unsaved = value }
            .task(id: unsaved) {
                guard unsaved != nil, (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
                flush()
            }
            .onDisappear(perform: flush)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in flush() }
    }

    private func flush() {
        guard let value = unsaved else { return }
        unsaved = nil
        save(value)
    }
}
