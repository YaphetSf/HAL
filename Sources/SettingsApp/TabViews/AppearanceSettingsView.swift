import SwiftUI
import UniformTypeIdentifiers

/// How the candidate window looks (D21) and what a mode switch plays (D26), each under a
/// preview drawn by the code that draws the real thing.
struct AppearanceSettingsView: View {
    let schemes: ColorSchemes

    var body: some View {
        Page {
            CandidateWindowSettings(schemes: schemes)
            SwitchAnimationSettings(scheme: schemes.current)
        }
    }
}

// MARK: - Candidate window

private struct CandidateWindowSettings: View {
    let schemes: ColorSchemes

    @State private var pageSize = SettingsStore.load().candidatePageSize
    @State private var maxWidth = SettingsStore.load().candidateWindowMaxWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CandidateWindowPreview(scheme: schemes.current, pageSize: pageSize, maxWidth: maxWidth)
            ColorSchemePicker(schemes: schemes)
            Rows {
                Setting(name: "Candidates per page") {
                    Choice(name: "Candidates per page", options: Array(UserSettings.candidatePageSizeRange),
                           selection: $pageSize, scheme: schemes.current) { "\($0)" }
                }
                Setting(name: "Maximum width") {
                    ValueSlider(value: $maxWidth, range: UserSettings.candidateWindowMaxWidthRange, step: 20,
                                name: "Maximum width", label: "\(Int(maxWidth)) pt")
                }
            }
        }
        .onChange(of: pageSize) { SettingsStore.saveCandidatePageSize(pageSize) }
        .autosave(maxWidth, SettingsStore.saveCandidateWindowMaxWidth)
    }
}

/// The real window at the width it would really take, scaled down only when that is more
/// than the page has.
private struct CandidateWindowPreview: View {
    let scheme: CandidateColorScheme
    let pageSize: Int
    let maxWidth: Double

    @State private var window: CGSize?
    @State private var room: CGFloat = 0

    /// What rime-ice answers "paopao" with, in its own order.
    private static let candidates = ["泡泡", "🫧", "跑跑", "刨刨", "炮炮", "抛抛", "袍袍", "咆咆", "庖庖"]
        .map { Candidate(text: $0, comment: nil) }

    var body: some View {
        let scale = window.map { min(1, room / max($0.width, 1)) } ?? 1
        Stage {
            VStack(alignment: .leading, spacing: -6) {
                TypedLine(text: "pao pao", isComposing: true)
                    .padding(.leading, PanelSurface.margin)
                CandidateView(candidates: Array(Self.candidates.prefix(pageSize)), highlightedIndex: 0,
                              page: EngineState.Page(index: 0, hasPrev: false, hasNext: true),
                              scheme: scheme, maxWidth: maxWidth)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self, of: \.size) { window = $0 }
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: window.map { $0.width * scale }, height: window.map { $0.height * scale },
                           alignment: .topLeading)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { room = $0 }
            .padding(.top, 20)
            .padding(.bottom, 6)
            .padding(.horizontal, 4)
        }
    }
}

/// The presets, the user's own schemes, and the palette for the latter.
private struct ColorSchemePicker: View {
    let schemes: ColorSchemes

    @Environment(\.undoManager) private var undoManager
    @State private var isEditing = false

    var body: some View {
        let editable = schemes.editable
        VStack(alignment: .leading, spacing: 14) {
            Pictures {
                ForEach(CandidateColorPreset.allCases) { preset in
                    swatch(.preset(preset), name: preset.displayName, isCurrent: schemes.current.preset == preset) {
                        pick(.preset(preset))
                    }
                }
                ForEach(schemes.custom.enumerated(), id: \.element.id) { index, entry in
                    let isCurrent = entry.id == editable?.id
                    swatch(.custom(entry), name: "Custom \(index + 1)", isCurrent: isCurrent) {
                        if isCurrent { isEditing.toggle() } else { pick(.custom(entry)) }
                    }
                }
                IconButton(symbol: "plus", name: "New scheme") {
                    schemes.add()
                    isEditing = true
                }
            } accessory: {
                if editable != nil {
                    IconButton(symbol: isEditing ? "checkmark" : "slider.horizontal.3",
                               name: isEditing ? "Done" : "Edit colors") { isEditing.toggle() }
                }
            }
            if isEditing, let editable {
                PaletteEditor(colors: Binding(get: { schemes.current.custom }, set: schemes.recolor), commit: schemes.save) {
                    schemes.remove(editable, undo: undoManager)
                }
                // Its hue is state of its own, which must not follow it to another scheme.
                .id(editable.id)
                .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.25), value: isEditing)
    }

    private func swatch(_ scheme: CandidateColorScheme, name: String, isCurrent: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Rectangle().fill(scheme.accent)
        }
        .buttonStyle(PictureStyle(isCurrent: isCurrent))
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func pick(_ scheme: CandidateColorScheme) {
        schemes.pick(scheme)
        isEditing = false
    }
}

/// Small pictures to pick from, with what can be done to the current one at the far end.
private struct Pictures<Content: View, Accessory: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            FlowLayout(spacing: 6) { content }
            Spacer(minLength: 0)
            accessory.frame(height: PictureStyle.height)
        }
        .padding(.horizontal, -PictureStyle.gap)
    }
}

/// Ringed while it is the one in use.
private struct PictureStyle: ButtonStyle {
    static let height = size.height + 2 * gap
    /// Between the picture and its ring.
    static let gap: CGFloat = 4
    private static let size = CGSize(width: 46, height: 32)

    let isCurrent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(Self.gap)
            .overlay {
                RoundedRectangle(cornerRadius: 7 + Self.gap, style: .continuous)
                    .strokeBorder(.white.opacity(isCurrent ? 0.9 : 0), lineWidth: 1.5)
            }
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

// MARK: - Switch animation

private struct SwitchAnimationSettings: View {
    let scheme: CandidateColorScheme

    @Environment(\.appearsActive) private var appearsActive
    @State private var choice = SettingsStore.load().switchAnimation
    @State private var imported = SwitchAnimationArtwork.installedNames
    @State private var plays: UInt = 1
    @State private var isChoosingFile = false
    @State private var isTargeted = false
    @State private var importError: String?

    var body: some View {
        PageSection(title: "Switch animation") {
            VStack(alignment: .leading, spacing: 14) {
                stage
                Pictures {
                    picture(.miku, name: "Miku")
                    picture(.serve, name: "Tennis")
                    ForEach(imported, id: \.self) { name in
                        picture(.custom(name), name: SwitchAnimationArtwork.index(of: name).map { "Custom \($0)" } ?? name)
                    }
                    IconButton(symbol: "plus", name: "Add a picture") { isChoosingFile = true }
                } accessory: {
                    if case .custom(let name) = choice {
                        IconButton(symbol: "trash", name: "Remove") { remove(name) }
                    }
                }
                if let importError {
                    Text(importError).foregroundStyle(.orange)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            urls.first.map(importArtwork)
            return !urls.isEmpty
        } isTargeted: { isTargeted = $0 }
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.image, .pdf, .svg]) { result in
            if case .success(let url) = result { importArtwork(from: url) }
        }
    }

    /// Plays the way the panel does, one mode after another.
    private var stage: some View {
        let style = SwitchAnimationStyle(choice)
        return Stage(alignment: .center) {
            SwitchAnimationScene(
                presentation: SwitchAnimationPresentation(id: plays, mode: [.chinese, .english, .englishAssist][Int(plays % 3)],
                                                          scheme: scheme),
                artwork: SwitchAnimationArtwork.image(for: choice),
                placement: SwitchAnimationPlacement(origin: .zero, horizontalDirection: .right, verticalDirection: .below),
                style: style)
                .frame(height: 150)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(scheme.accent, lineWidth: 1.5)
                .opacity(isTargeted ? 1 : 0)
        }
        .onTapGesture { plays &+= 1 }
        .task(id: appearsActive) {
            guard appearsActive else { return }
            while (try? await Task.sleep(for: .seconds(2.4))) != nil { plays &+= 1 }
        }
    }

    private func picture(_ option: SwitchAnimationChoice, name: String) -> some View {
        Button {
            pick(option)
        } label: {
            ZStack {
                Color.black.opacity(0.32)
                if let image = SwitchAnimationArtwork.image(for: option) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(3)
                } else {
                    Image(systemName: option == .serve ? "tennisball.fill" : "photo")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(scheme.accent)
                }
            }
        }
        .buttonStyle(PictureStyle(isCurrent: choice == option))
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(choice == option ? .isSelected : [])
    }

    private func pick(_ option: SwitchAnimationChoice) {
        choice = option
        importError = nil
        plays &+= 1
        SettingsStore.saveSwitchAnimation(option)
    }

    private func remove(_ name: String) {
        pick(.miku)
        SwitchAnimationArtwork.remove(named: name)
        imported = SwitchAnimationArtwork.installedNames
    }

    private func importArtwork(from url: URL) {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let name = try SwitchAnimationArtwork.install(from: url)
            imported = SwitchAnimationArtwork.installedNames
            pick(.custom(name))
        } catch SwitchAnimationArtwork.ImportError.tooLarge {
            importError = "\(url.lastPathComponent) is larger than \(SwitchAnimationArtwork.maximumByteCount / 1024 / 1024) MB"
        } catch {
            importError = "\(url.lastPathComponent) is not a picture macOS can read"
        }
    }
}
