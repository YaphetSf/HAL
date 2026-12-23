import AppKit
import Carbon.HIToolbox
import InputMethodKit
import OSLog

private let log = Logger(subsystem: "com.hal.inputmethod", category: "imk")

/// Translates key events into rendering commands. All input method logic lives in
/// Core/InputSession; this class only speaks IMK.
///
/// Deliberately not renamed with `@objc`: Info.plist declares the module-qualified name
/// `HAL_input.InputController`, which resolves through Swift's default runtime name (D15).
/// The module name follows the target's PRODUCT_NAME, so renaming the target means editing
/// that Info.plist string too -- a mismatch fails silently at controller instantiation.
///
/// Isolation note: IMK calls all of this on the main thread, but the overrides cannot say so
/// — an override may not add isolation its ObjC superclass lacks, and `@preconcurrency` only
/// moves the problem (the override then cannot pass `self`, `event` or `sender` to any
/// isolated method). So Core and Engine are plain nonisolated types, and the only
/// `MainActor.assumeIsolated` hops are the AppKit-bound panel calls, which capture nothing
/// but Sendable values.
final class InputController: IMKInputController {
    /// One for the whole input method (D32): IMK makes a controller per text field, but only
    /// the field with the keyboard can be composing.
    nonisolated(unsafe) private static let session = InputSession(engine: RimeEngine.shared,
                                                                  wordsDidChange: EngineRefresh.wordsDidChange)
    /// The controller whose client the composition, or the EN+ suggestion, is in.
    nonisolated(unsafe) private static weak var current: InputController?
    /// What the candidate window shows next, once `handle` has returned.
    nonisolated(unsafe) private static var pendingState: EngineState?

    /// English/Chinese is one setting for the whole input method, not one per client: a
    /// per-client flag would silently fall back to Chinese in every new text field.
    nonisolated(unsafe) private static var isAsciiMode = false

    /// Static so the isolation hop in `menu()` captures no `self`; only one input method
    /// menu can be open at a time anyway.
    nonisolated(unsafe) private static var modeMenu: NSMenu?

    /// A composition the next client cut short before this one was told to let go of it.
    private var leftover: EngineState?

    private var englishProfile: EnglishProfile = .direct
    private let englishCompletion = EnglishCompletionSession()
    private var englishSuggestionVisible = false

    /// IMK's "leave the document alone" marker for both range arguments.
    private static let noRange = NSRange(location: NSNotFound, length: 0)

    static var isComposing: Bool { session.isComposing }

    /// The menu behind the input method's own icon, showing the same mode the menu bar item
    /// shows.
    ///
    /// It is built inside the isolation hop and kept in a property rather than returned out
    /// of it, because NSMenu is not Sendable and so cannot cross.
    override func menu() -> NSMenu! {
        let isAscii = Self.isAsciiMode
        let englishProfile = englishProfile
        MainActor.assumeIsolated {
            let menu = Self.modeMenu ?? NSMenu()
            menu.removeAllItems()
            let title = isAscii ? (englishProfile == .assist ? "EN+" : "EN") : "中文"
            let mode = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            mode.isEnabled = false
            menu.addItem(mode)
            Self.modeMenu = menu
        }
        return Self.modeMenu
    }

    /// Caps Lock reaches HAL as F18 (D11), an ordinary key-down like any other, so this is
    /// the whole event mask the controller needs.
    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.rawValue)
    }

    // MARK: - Coming and going

    override func activateServer(_ sender: Any!) {
        let clientID = Self.clientID(sender)
        log.info("activateServer client=\(clientID, privacy: .public)")
        ActiveInputSource.clientDidActivate(clientID)
        settleLeftover(client: sender)
        takeOver()
        publishMode()
    }

    /// Leaving a client with marked text still on screen is the classic input method bug:
    /// the text stays in the app we just left and nothing can remove it.
    override func deactivateServer(_ sender: Any!) {
        log.info("deactivateServer client=\(Self.clientID(sender), privacy: .public)")
        commitComposition(sender)
        letGo()
    }

    /// IMK calls this when the client wants the composition resolved right now, such as on a
    /// click elsewhere in the document.
    override func commitComposition(_ sender: Any!) {
        settleLeftover(client: sender)
        guard Self.current === self else { return }
        AIEditClient.close()
        resetEnglishCompletion()
        finishComposition(client: sender)
    }

    override func hidePalettes() {
        guard Self.current === self else { return }
        AIEditClient.close()
        resetEnglishCompletion()
        hideCandidates()
        hideSwitchAnimation()
    }

    /// The client may be gone already, so nothing is sent to it.
    override func inputControllerWillClose() {
        letGo()
    }

    private func letGo() {
        guard Self.current === self else { return }
        AIEditClient.close()
        resetEnglishCompletion()
        hideSwitchAnimation()
        _ = Self.session.finish()
        hideCandidates()
        Self.current = nil
    }

    /// IMK does not promise that the last client was deactivated before the next one speaks
    /// up. Its composition must neither follow the keyboard nor be lost, but it may only be
    /// drawn from its own controller's callbacks: from here the client could be gone.
    private func takeOver() {
        guard Self.current !== self else { return }
        Self.current?.leftover = Self.session.finish()
        Self.current?.letGo()
        Self.current = self
    }

    private func settleLeftover(client sender: Any!) {
        guard let state = leftover else { return }
        leftover = nil
        if let client = sender as? IMKTextInput { Self.draw(state, client: client) }
    }

    /// Commits what was typed as it stands (D9).
    private func finishComposition(client sender: Any!) {
        guard let state = Self.session.finish() else { return }
        render(state, client: sender)
    }

    // MARK: - Keys

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        // `characters` is only readable on key events; other event types raise (D13).
        guard let event, event.type == .keyDown else { return false }
        #if DEBUG
        log.debug("keyDown code=\(event.keyCode) mods=\(event.modifierFlags.rawValue)")
        #endif
        let isModeKey = event.keyCode == UInt16(kVK_F18)
        // As F18, Caps Lock repeats like any other key: held for half a second it would
        // flip the mode a dozen times a second.
        if isModeKey, event.isARepeat { return true }
        takeOver()
        ActiveInputSource.keyDidArrive()
        if let handled = AIEditClient.handle(event, client: sender) { return handled }
        if isModeKey {
            if event.modifierFlags.contains(.option) { return beginAIEdit(client: sender) }
            return event.modifierFlags.contains(.shift)
                ? switchEnglishProfile(client: sender)
                : switchLanguage(client: sender)
        }
        let closedCard = MainActor.assumeIsolated {
            SwitchAnimationPanel.shared.dismiss()
            return ModeStatusPanel.closeIfOpen()
        }
        if closedCard, event.keyCode == UInt16(kVK_Escape) { return true }
        if Self.isAsciiMode { return handleEnglish(event, client: sender) }

        guard let key = KeyEventMapper.map(Self.keyEvent(from: event)) else { return false }
        let reply = Self.session.handle(key, isRepeat: event.isARepeat)
        if let state = reply.state { render(state, client: sender) }
        return reply.isHandled
    }

    /// Caps Lock, remapped to F18 before it reaches IMK (D11). Switching inside HAL rather
    /// than switching the system input source is what makes it instant: a real input-source
    /// switch takes 400 ms to 1.5 s to reach the client, and every key typed in that window
    /// lands in the source being left. Nothing here waits on anything.
    private func switchLanguage(client sender: Any!) -> Bool {
        resetEnglishCompletion()
        finishComposition(client: sender)
        Self.isAsciiMode.toggle()
        modeDidChange(client: sender)
        return true
    }

    /// Shift+Caps is a second, explicit axis: it changes how English behaves without asking
    /// HAL to guess whether the focused field contains chat or code (D22). From Chinese it
    /// goes straight to EN+, which keeps the common "I want assisted English now" gesture
    /// to one chord; ordinary Caps returns to Chinese afterwards.
    private func switchEnglishProfile(client sender: Any!) -> Bool {
        resetEnglishCompletion()
        finishComposition(client: sender)
        if !Self.isAsciiMode {
            Self.isAsciiMode = true
            englishProfile = .assist
        } else {
            englishProfile = englishProfile == .assist ? .direct : .assist
        }
        // The spelling server takes 90 ms to answer for the first time.
        if englishProfile == .assist {
            perform(#selector(warmUpSpelling), with: nil, afterDelay: 0)
        }
        modeDidChange(client: sender)
        return true
    }

    private func modeDidChange(client sender: Any!) {
        log.info("mode=\(String(describing: self.mode), privacy: .public)")
        publishMode()
        let mode = mode
        let caret = Self.caretRect(client: sender)
        MainActor.assumeIsolated { SwitchAnimationPanel.shared.show(mode, caret: caret) }
    }

    private var mode: SwitchAnimationMode {
        guard Self.isAsciiMode else { return .chinese }
        return englishProfile == .assist ? .englishAssist : .english
    }

    private func publishMode() {
        let isAscii = Self.isAsciiMode
        let profile = englishProfile
        MainActor.assumeIsolated {
            ModeState.shared.isAscii = isAscii
            ModeState.shared.englishProfile = profile
        }
    }

    private func hideSwitchAnimation() {
        MainActor.assumeIsolated { SwitchAnimationPanel.shared.hide() }
    }

    /// The selection is what gets edited, so whatever is being composed is settled first.
    private func beginAIEdit(client sender: Any!) -> Bool {
        resetEnglishCompletion()
        hideSwitchAnimation()
        finishComposition(client: sender)
        AIEditClient.open(client: sender)
        return true
    }

    // MARK: - Drawing

    /// The client gets its text first. The candidate window follows once `handle` has
    /// returned: it takes another round trip to the client and a layout, and neither should
    /// hold up the letter that was typed. Keys arriving faster than that share one update.
    private func render(_ state: EngineState, client sender: Any!) {
        if let client = sender as? IMKTextInput { Self.draw(state, client: client) }
        guard !state.candidates.isEmpty else { return hideCandidates() }
        Self.pendingState = state
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(showCandidates), object: nil)
        perform(#selector(showCandidates), with: nil, afterDelay: 0, inModes: [.common])
    }

    private static func draw(_ state: EngineState, client: any IMKTextInput) {
        if let commit = state.commitText {
            client.insertText(commit, replacementRange: noRange)
            // That took the marked text with it.
            if state.composition == nil { return }
        }
        let text = state.composition?.text ?? ""
        let underlined = NSAttributedString(string: text,
                                            attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue])
        client.setMarkedText(underlined,
                             selectionRange: NSRange(location: state.composition?.cursor ?? 0, length: 0),
                             replacementRange: noRange)
    }

    @objc private func showCandidates() {
        guard Self.current === self, let state = Self.pendingState else { return }
        Self.pendingState = nil
        let caret = Self.caretRect(client: client())
        MainActor.assumeIsolated { CandidatePanel.shared.show(state, caret: caret) }
    }

    private func hideCandidates() {
        Self.pendingState = nil
        MainActor.assumeIsolated { CandidatePanel.shared.hide() }
    }

    // MARK: - Clicks in HAL's panels

    static func pickCandidate(at index: Int) {
        guard let state = session.pick(onPageIndex: index) else { return }
        current?.render(state, client: current?.client())
    }

    static func turnPage(forward: Bool) {
        guard let state = session.turnPage(forward: forward) else { return }
        current?.render(state, client: current?.client())
    }

    static func acceptEnglish(at index: Int) {
        current?.acceptEnglish(at: index)
    }

    static func confirmAIEdit() {
        AIEditClient.confirm(client: current?.client())
    }

    // MARK: - English Assist

    /// EN passes through here untouched. EN+ also returns false for ordinary typing; it only
    /// consumes Tab, Shift+Tab, and Esc while its own suggestion is visibly active.
    /// Arrow keys always dismiss suggestions and remain available to the host editor.
    private func handleEnglish(_ event: NSEvent, client sender: Any!) -> Bool {
        guard englishProfile == .assist else { return false }

        let selection = Self.selectionRange(client: sender)
        if let action = englishCompletion.handleSuggestionKey(Self.keyEvent(from: event),
                                                               selection: selection,
                                                               visible: englishSuggestionVisible) {
            return perform(action, client: sender)
        }

        switch Int(event.keyCode) {
        case kVK_Delete:
            englishCompletion.deleteBackward(caretLocation: selection?.location,
                                             selectionLength: selection?.length ?? 0)
        default:
            guard englishCompletion.append(event.characters ?? "",
                                           caretLocation: selection?.location) else {
                resetEnglishCompletion()
                return false
            }
        }
        scheduleEnglishRefresh()
        return false
    }

    private func acceptEnglish(at index: Int) {
        guard englishSuggestionVisible,
              let action = englishCompletion.pick(index, selection: Self.selectionRange(client: client()))
        else { return resetEnglishCompletion() }
        _ = perform(action, client: client())
    }

    private func perform(_ action: EnglishCompletionSession.SuggestionKeyAction, client sender: Any!) -> Bool {
        switch action {
        case .showSuggestions:
            showEnglishSuggestions()
            return true
        case .passThrough:
            resetEnglishCompletion()
            return false
        case .dismiss:
            resetEnglishCompletion()
            return true
        case let .replace(text, range):
            resetEnglishCompletion()
            guard let client = sender as? IMKTextInput else { return false }
            client.insertText(text, replacementRange: range)
            log.info("EN+ accepted replacement length=\(text.utf16.count) range=\(NSStringFromRange(range), privacy: .public)")
            return true
        }
    }

    private func scheduleEnglishRefresh() {
        cancelEnglishRefresh()
        englishSuggestionVisible = false
        hideCandidates()
        guard englishCompletion.canRequestSuggestion else { return }
        perform(#selector(refreshEnglishSuggestion), with: nil,
                afterDelay: SettingsStore.load().englishCompletionDelay)
    }

    private func cancelEnglishRefresh() {
        NSObject.cancelPreviousPerformRequests(withTarget: self,
                                               selector: #selector(refreshEnglishSuggestion),
                                               object: nil)
    }

    @objc private func refreshEnglishSuggestion() {
        guard Self.current === self, Self.isAsciiMode, englishProfile == .assist,
              englishCompletion.canRequestSuggestion else { return }
        englishCompletion.updateSuggestions(Self.completions(for: englishCompletion.prefix))
        guard !englishCompletion.suggestions.isEmpty else { return }
        englishSuggestionVisible = true
        showEnglishSuggestions()
    }

    @objc private func warmUpSpelling() {
        _ = Self.completions(for: "the")
    }

    private static func completions(for prefix: String) -> [String] {
        NSSpellChecker.shared.completions(
            forPartialWordRange: NSRange(location: 0, length: prefix.utf16.count),
            in: prefix, language: "en_GB", inSpellDocumentWithTag: 0) ?? []
    }

    private func showEnglishSuggestions() {
        let prefix = englishCompletion.prefix
        let suggestions = englishCompletion.suggestions
        let highlightedIndex = englishCompletion.highlightedIndex
        let caret = Self.caretRect(client: client())
        MainActor.assumeIsolated {
            CandidatePanel.shared.showEnglish(prefix: prefix, suggestions: suggestions,
                                              highlightedIndex: highlightedIndex, caret: caret)
        }
    }

    private func resetEnglishCompletion() {
        cancelEnglishRefresh()
        englishCompletion.reset()
        guard englishSuggestionVisible else { return }
        englishSuggestionVisible = false
        hideCandidates()
    }

    // MARK: - Reading the client

    /// Screen rectangle of the composition's first character, which is what the candidate
    /// window hangs off. IMK counts from the start of the composition, not of the document.
    static func caretRect(client sender: Any!) -> NSRect {
        guard let client = sender as? IMKTextInput else { return .zero }
        var rect = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
        return rect
    }

    private static func selectionRange(client sender: Any!) -> NSRange? {
        guard let client = sender as? IMKTextInput else { return nil }
        let range = client.selectedRange()
        return range.location == NSNotFound ? nil : range
    }

    static func clientID(_ sender: Any!) -> String {
        (sender as? IMKTextInput)?.bundleIdentifier() ?? "unknown"
    }

    static func keyEvent(from event: NSEvent) -> KeyEvent {
        KeyEvent(keyCode: event.keyCode,
                 characters: event.characters,
                 modifiers: modifiers(from: event.modifierFlags))
    }

    private static func modifiers(from flags: NSEvent.ModifierFlags) -> KeyEvent.Modifiers {
        var modifiers: KeyEvent.Modifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.capsLock) { modifiers.insert(.capsLock) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }
}
