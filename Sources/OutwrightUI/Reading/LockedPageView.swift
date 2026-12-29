// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import WebKit

#if os(macOS)
import AppKit

/// The Mac's locked web view: it has no scroll view to report its content's size, so it measures
/// its page once laid out and again whenever its width changes, and it does not scroll itself
/// (the pane around it does). Its right-click menu only copies and looks up.
final class LockedPageView: WKWebView {
    /// The height measured last, which the coordinator passes on.
    var onHeight: ((CGFloat) -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { measure() }
    }

    /// Once a live resize ends the page is laid out at its last width: measured again then, in case
    /// a measurement during the drag ran before WebKit had caught up.
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        measure()
    }

    /// How tall the page's content is, from the top to the lowest bottom of its text and its
    /// elements, plus what stands under it inside the page: the body's bottom padding, border and
    /// margin, the root's, and the page's sideways scroll bar when it has one. The content, not the
    /// window it may set out to fill (`height:100%`), so nothing of it is out of sight below. The
    /// app's own script; the message's scripts stay off.
    static let measureScript = """
        (() => {
          const body = document.body;
          if (!body) return 0;
          const range = document.createRange();
          range.selectNodeContents(body);
          let bottom = range.getBoundingClientRect().bottom;
          for (const element of body.getElementsByTagName("*")) {
            const box = element.getBoundingClientRect();
            if (box.height > 0 && box.bottom > bottom) bottom = box.bottom;
          }
          const under = (element) => {
            const style = getComputedStyle(element);
            return ["paddingBottom", "borderBottomWidth", "marginBottom"]
              .reduce((sum, side) => sum + Math.max(parseFloat(style[side]) || 0, 0), 0);
          };
          const root = document.documentElement;
          let scrollBar = 0;
          if (root.scrollWidth > root.clientWidth) {
            const probe = document.createElement("div");
            probe.style.cssText = "position:absolute;top:0;width:100px;height:100px;overflow:scroll;visibility:hidden";
            root.appendChild(probe);
            scrollBar = Math.max(probe.offsetHeight - probe.clientHeight, 0);
            probe.remove();
          }
          return Math.ceil(bottom + under(body) + under(root) + scrollBar + window.scrollY);
        })()
        """

    func measure(_ done: @escaping () -> Void = {}) {
        evaluateJavaScript(Self.measureScript) { [weak self] value, _ in
            if let number = value as? NSNumber { self?.onHeight?(CGFloat(number.doubleValue)) }
            done()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }

    /// Keys not yet handled, in the order they came: a key a field could take waits for the page to say
    /// whether a field has the focus, and the keys after it wait for it, so typing keeps its order.
    private var keys: [NSEvent] = []
    /// The question the first waiting key is waiting on, if any.
    private var asking: UInt64?
    private var questions: UInt64 = 0
    /// The keys handed to the page: WebKit sends back a key the page left alone, and that one goes on
    /// up the chain at once, never queued or asked about again.
    private let passedOn = NSHashTable<NSEvent>.weakObjects()
    /// At most this many keys wait; more, typed while the page does not answer, are dropped.
    static let keysKept = 256
    /// How long the page has to say what has its focus before the pane takes the key.
    static let patience: Duration = .milliseconds(500)
    /// This view's patience: `patience`, or what a test gives it.
    var answerPatience = LockedPageView.patience
    /// Those waiting in `settle()` for the keys to be handled.
    private var settling: [CheckedContinuation<Void, Never>] = []
    /// Whether any wait in `settle()` now, for a test to see.
    var isSettling: Bool { !settling.isEmpty }

    /// The page never scrolls itself, so the keys that scroll move the pane around it instead, unless
    /// a field of the message's has the focus and the key is one it uses; every other key (copying,
    /// looking up, the menus', typing in a field) is the web view's.
    override func keyDown(with event: NSEvent) {
        if passedOn.contains(event) {
            passedOn.remove(event)
            super.keyDown(with: event)
            return
        }
        guard keys.count < Self.keysKept else { return }
        keys.append(event)
        handleKeys()
    }

    /// A key let go waits behind the keys still waiting, so a control pressed with the space bar (it
    /// acts on the key coming up) sees the press first.
    override func keyUp(with event: NSEvent) {
        guard asking != nil || !keys.isEmpty else {
            super.keyUp(with: event)
            return
        }
        guard keys.count < Self.keysKept else { return }
        keys.append(event)
    }

    private func handleKeys() {
        while asking == nil, !keys.isEmpty {
            let event = keys.removeFirst()
            if event.type == .keyUp {
                super.keyUp(with: event)
                continue
            }
            guard let key = PaneScrollKey(keyCode: event.keyCode, modifiers: event.modifierFlags) else {
                passOn(event)
                continue
            }
            guard key.fieldsUseIt else {
                scrollPane(key)
                continue
            }
            ask(about: event, key)
        }
        guard asking == nil, keys.isEmpty, !settling.isEmpty else { return }
        let settled = settling
        settling = []
        for waiting in settled { waiting.resume() }
    }

    /// Asks the page what has its focus before `key` goes to the pane or the page; no answer in time
    /// is nothing.
    private func ask(about event: NSEvent, _ key: PaneScrollKey) {
        questions &+= 1
        let question = questions
        asking = question
        evaluateJavaScript(Self.focusScript) { [weak self] value, _ in
            self?.answer(question, PageFocus(rawValue: value as? String ?? "") ?? .none, event, key)
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.answerPatience ?? Self.patience)
            self?.answer(question, .none, event, key)
        }
    }

    /// Returns once every key that came before it has been handled: none waits, none is asked about,
    /// and the page has taken those handed to it. Out of a window it returns at once: nothing more is
    /// handled there.
    func settle() async {
        if window != nil, asking != nil || !keys.isEmpty {
            await withCheckedContinuation { settling.append($0) }
        }
        guard window != nil else { return }
        _ = try? await evaluateJavaScript("0")
    }

    /// Taken out of its window, the page lets those waiting in `settle()` go: no key waiting is
    /// handled there any more.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil, !settling.isEmpty else { return }
        let settled = settling
        settling = []
        for waiting in settled { waiting.resume() }
    }

    private func answer(_ question: UInt64, _ focus: PageFocus, _ event: NSEvent, _ key: PaneScrollKey) {
        guard asking == question else { return }
        asking = nil
        if focus.takes(key) {
            passOn(event)
        } else {
            scrollPane(key)
        }
        handleKeys()
    }

    /// The key to the web view as if the pane had not looked at it.
    fileprivate func passOn(_ event: NSEvent) {
        passedOn.add(event)
        super.keyDown(with: event)
    }

    /// What has the page's focus, looking into shadow roots: a field that takes typing or the arrows,
    /// a control the space bar presses (a button, a checkbox, a `summary`), or nothing of the kind.
    /// Editable text that is no field (a `contenteditable` a message carries) is nothing: a message is
    /// read here, not written. The DOM's own getters are called, so a message's element named
    /// `activeElement` or `tagName` cannot stand in for them. The app's own script.
    static let focusScript = """
        (() => {
          const get = (type, name) => Object.getOwnPropertyDescriptor(type.prototype, name).get;
          const active = get(Document, "activeElement");
          const shadowActive = get(ShadowRoot, "activeElement");
          const shadowRoot = get(Element, "shadowRoot");
          const localName = get(Element, "localName");
          const attribute = Element.prototype.getAttribute;
          let element = active.call(document);
          for (let depth = 0; element && depth < 32; depth++) {
            const root = shadowRoot.call(element);
            const inner = root ? shadowActive.call(root) : null;
            if (!inner) break;
            element = inner;
          }
          if (!element) return "none";
          const name = localName.call(element);
          if (name === "input") {
            const type = (attribute.call(element, "type") || "text").toLowerCase();
            const pressed = ["checkbox", "submit", "button", "reset", "image", "file", "color"];
            return pressed.includes(type) ? "button" : "field";
          }
          if (name === "textarea" || name === "select") return "field";
          if (name === "button" || name === "summary") return "button";
          return "none";
        })()
        """

    private func scrollPane(_ key: PaneScrollKey) {
        if let scroll = enclosingScrollView { key.scroll(scroll) }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        Self.lockDown(menu)
    }

    /// What the right-click menu keeps: copying the text, a link's address or a picture, and
    /// looking a word up. Opening, downloading, sharing and searching would open or fetch what the
    /// owner has not seen the address of, past the locked page's rules.
    static let menuKept: Set<String> = [
        "WKMenuItemIdentifierCopy", "WKMenuItemIdentifierCopyLink", "WKMenuItemIdentifierCopyImage",
        "WKMenuItemIdentifierLookUp"
    ]

    static func lockDown(_ menu: NSMenu) {
        for item in menu.items where !menuKept.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
    }
}

extension LockedPageView: MacTypingResponder {
    /// A menu key that is a text key too (⌘⌫): typed in the page's field when one has the focus,
    /// else the menu item's own work. No answer in time does nothing: the item may destroy.
    func whenTyping(_ event: NSEvent, otherwise: @escaping @MainActor () -> Void) {
        var answered = false
        let settle: @MainActor (Bool) -> Void = { [weak self] typing in
            guard !answered else { return }
            answered = true
            if typing, let self {
                self.passOn(event)
            } else {
                otherwise()
            }
        }
        evaluateJavaScript(Self.focusScript) { value, _ in
            settle(PageFocus(rawValue: value as? String ?? "") == .field)
        }
        Task { @MainActor in
            try? await Task.sleep(for: Self.patience)
            answered = true
        }
    }
}

/// What has the focus inside the page, as `LockedPageView.focusScript` answers.
enum PageFocus: String {
    case field, button, none

    /// Whether the focused element takes `key` rather than the pane: a field the keys it uses (the
    /// space types, the arrows move in it), a control the space bar, which presses it.
    func takes(_ key: PaneScrollKey) -> Bool {
        switch self {
        case .field: key.fieldsUseIt
        case .button: key.isSpace
        case .none: false
        }
    }
}

/// A key that scrolls the reading pane, and where it scrolls it to: a screen (less a line, to keep
/// the reader's place) for Page Up and Down and the space bar, a line for the arrows, the ends for
/// Home and End.
enum PaneScrollKey: Equatable {
    case pageUp, pageDown, lineUp, lineDown, top, bottom
    /// The space bar: a page down, or up with Shift.
    case space(shifted: Bool)

    var isSpace: Bool {
        if case .space = self { return true }
        return false
    }

    /// A field of the page uses the space and the arrows; Page Up and Down, Home and End it does
    /// not (a field on the Mac has no use for them), so those always scroll the pane.
    var fieldsUseIt: Bool {
        switch self {
        case .space, .lineUp, .lineDown: true
        case .pageUp, .pageDown, .top, .bottom: false
        }
    }

    static let line: Double = 40

    /// The key for a key code with its modifiers, or nil for one that does not scroll the pane (with
    /// Command, Option or Control held, or an arrow with Shift, which selects).
    init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        let held = modifiers.intersection([.command, .option, .control, .shift])
        switch (keyCode, held) {
        case (121, []): self = .pageDown
        case (116, []): self = .pageUp
        case (49, []): self = .space(shifted: false)
        case (49, .shift): self = .space(shifted: true)
        case (125, []): self = .lineDown
        case (126, []): self = .lineUp
        case (119, []): self = .bottom
        case (115, []): self = .top
        default: return nil
        }
    }

    /// Scrolls `scroll` as the key does.
    @MainActor
    func scroll(_ scroll: NSScrollView) {
        guard let total = scroll.documentView?.frame.height else { return }
        let clip = scroll.contentView
        let offset = offset(
            from: clip.bounds.origin.y, visible: clip.bounds.height, total: total,
            insets: (top: clip.contentInsets.top, bottom: clip.contentInsets.bottom))
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: offset))
        scroll.reflectScrolledClipView(clip)
    }

    /// The offset scrolled to from `offset`, with `visible` of `total` in sight, kept inside the pane:
    /// from its top (above 0 by the top inset, what stands under a bar) to its end (past it by the
    /// bottom inset).
    func offset(
        from offset: Double, visible: Double, total: Double, insets: (top: Double, bottom: Double) = (0, 0)
    ) -> Double {
        let page = max(visible - Self.line, Self.line)
        let target: Double
        switch self {
        case .pageDown, .space(shifted: false): target = offset + page
        case .pageUp, .space(shifted: true): target = offset - page
        case .lineDown: target = offset + Self.line
        case .lineUp: target = offset - Self.line
        case .bottom: target = .greatestFiniteMagnitude
        case .top: target = -.greatestFiniteMagnitude
        }
        let first = -insets.top
        let last = max(total + insets.bottom - visible, first)
        return min(max(target, first), last)
    }
}
#endif

/// Where a navigation in the locked web view goes: our own page loads once, while a load is due; a
/// clicked link goes to the owner; everything else is cancelled.
enum ReadingNavigation {
    enum Decision: Equatable {
        case load, cancel
        case link(URL)
    }

    static func decide(url: URL?, isOther: Bool, isMainFrame: Bool, linkActivated: Bool, allowsLoad: Bool) -> Decision {
        if url?.absoluteString == "about:blank", isOther, isMainFrame, allowsLoad { return .load }
        if linkActivated, let url { return .link(url) }
        return .cancel
    }
}
