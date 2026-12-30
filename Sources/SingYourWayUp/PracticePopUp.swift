import AppKit
import SwiftUI

extension LocalizedStringResource {
    func inLocale(_ locale: Locale) -> String {
        var resource = self
        resource.locale = locale
        return String(localized: resource)
    }
}

struct PhraseMenuItem {
    let title: LocalizedStringResource?
    var enabled = true
    var checked = false
    var action: () -> Void = {}

    init(_ title: LocalizedStringResource, enabled: Bool = true, checked: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.enabled = enabled
        self.checked = checked
        self.action = action
    }

    private init() { title = nil }
    static let separator = PhraseMenuItem()
}

struct PhraseMenu: View {
    let title: LocalizedStringResource
    var accessibilityTitle: LocalizedStringResource? = nil
    var icon: String? = nil
    let items: [PhraseMenuItem]
    var quiet = false
    /// Quiet menus default to full ink; pass a softer ink (e.g. ink2) for
    /// utility menus that sit beside glyph buttons — hovering lifts it back.
    var titleTint: Color?
    @Environment(\.locale) private var locale

    var body: some View {
        let label = title.inLocale(locale)
        NativePracticePopUp(title: icon == nil ? label : "",
                          accessibilityTitle: (accessibilityTitle ?? title).inLocale(locale),
                          titleColor: titleTint.map { NSColor($0) },
                          icon: icon,
                          quiet: quiet,
                          rows: items.map { item in
                              .init(title: item.title?.inLocale(locale), enabled: item.enabled, checked: item.checked)
                          },
                          selected: nil,
                          activate: { items[$0].action() })
            .frame(width: width(for: label), height: quiet ? PhraseControl.smallHeight : PhraseControl.height)
    }

    private func width(for label: String) -> CGFloat {
        let font = quiet ? NativePracticePopUp.smallFont : NativePracticePopUp.font
        let width = icon == nil ? (label as NSString).size(withAttributes: [.font: font]).width
            : PhraseControl.icon
        if quiet { return max(PhraseControl.smallHeight, ceil(width) + PracticePopUpButton.quietHorizontalPadding) }
        return max(52, ceil(width) + PhraseControl.inset * 2 + PhraseControl.chevron + PhraseControl.spacing)
    }
}

struct PhraseChoice<Value: Hashable>: View {
    let title: LocalizedStringResource
    @Binding var selection: Value
    let options: [Value]
    let width: CGFloat
    /// Tints the displayed value, e.g. the transpose pop-up turning accent as
    /// soon as the key leaves "original". Text alone never said which case it
    /// was in without being read.
    var titleTint: Color?
    let label: (Value) -> String
    @Environment(\.locale) private var locale

    init(title: LocalizedStringResource, selection: Binding<Value>, options: [Value], width: CGFloat,
         titleTint: Color? = nil, label: @escaping (Value) -> String) {
        self.title = title
        self._selection = selection
        self.options = options
        self.width = width
        self.titleTint = titleTint
        self.label = label
    }

    var body: some View {
        let values = options.contains(selection) ? options : options + [selection]
        NativePracticePopUp(title: label(selection), accessibilityTitle: title.inLocale(locale),
                          titleColor: titleTint.map { NSColor($0) },
                          rows: values.map { .init(title: label($0)) },
                          selected: values.firstIndex(of: selection)) { index in
            if values[index] != selection { selection = values[index] }
        }
        .frame(width: width, height: PhraseControl.height)
    }
}

struct PhraseFormRow<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: () -> Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        HStack(spacing: PhraseControl.spacing) {
            Text(title).font(PhraseControl.font).accessibilityHidden(true)
            Spacer(minLength: 0)
            content()
        }
    }
}

// Reuses the native pop-up pattern in ChengWen. AppKit still owns the menu,
// focus ring, hit testing, keyboard navigation, and accessibility.
struct NativePracticePopUp: NSViewRepresentable {
    struct Row: Equatable {
        let title: String?
        var enabled = true
        var checked = false
    }

    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let smallFont = NSFont.systemFont(ofSize: PhraseControl.smallFontSize, weight: .medium)
    let title: String
    let accessibilityTitle: String
    var titleColor: NSColor? = nil
    var icon: String? = nil
    var quiet = false
    let rows: [Row]
    let selected: Int?
    let activate: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PracticePopUpButton {
        let button = PracticePopUpButton(frame: .zero, pullsDown: selected == nil)
        button.autoenablesItems = false
        button.quiet = quiet
        button.font = quiet ? Self.smallFont : Self.font
        button.focusRingType = .default
        if selected != nil {
            button.target = context.coordinator
            button.action = #selector(Coordinator.select(_:))
        }
        return button
    }

    func updateNSView(_ button: PracticePopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.activate = activate
        if coordinator.rows != rows {
            coordinator.rows = rows
            let menu = NSMenu()
            menu.autoenablesItems = false
            if button.pullsDown { menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: "")) }
            for (index, row) in rows.enumerated() {
                guard let title = row.title else {
                    menu.addItem(.separator())
                    continue
                }
                let action = button.pullsDown ? #selector(Coordinator.choose(_:)) : nil
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.tag = index
                item.target = coordinator
                item.isEnabled = row.enabled
                item.state = row.checked ? .on : .off
                menu.addItem(item)
            }
            button.menu = menu
        }
        if let selected, button.indexOfSelectedItem != selected {
            button.selectItem(at: selected)
        }
        button.displayTitle = title
        button.titleColor = titleColor
        button.symbol = icon
        button.isEnabled = context.environment.isEnabled
        button.setAccessibilityLabel(accessibilityTitle)
        button.toolTip = accessibilityTitle
        if let selected {
            button.setAccessibilityValue(rows[selected].title)
        }
        button.needsDisplay = true
    }

    final class Coordinator: NSObject {
        var rows: [Row]?
        var activate: ((Int) -> Void)?

        @objc func choose(_ item: NSMenuItem) { activate?(item.tag) }

        @objc func select(_ button: NSPopUpButton) {
            if let item = button.selectedItem { choose(item) }
        }
    }
}

final class PracticePopUpButton: NSPopUpButton {
    private static let quietInset: CGFloat = 8
    private static let quietChevron: CGFloat = 12
    private static let quietGap: CGFloat = 4
    static let quietHorizontalPadding = quietInset * 2 + quietChevron + quietGap

    var displayTitle = ""
    var titleColor: NSColor?
    var symbol: String?
    var quiet = false
    private var hovering = false
    private var trackingArea: NSTrackingArea?

    override var intrinsicContentSize: NSSize {
        // Width is owned by SwiftUI (`PhraseMenu` computes it from the title);
        // reporting AppKit's menu-driven width made icon-only menus draw wider
        // than their frame and spill over the neighbouring size group.
        NSSize(width: 8, height: quiet ? PhraseControl.smallHeight : PhraseControl.height)
    }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = quiet ? 6 : 8
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if !quiet || isHighlighted || hovering {
            // Quiet hover is fill-1, not the brighter plate of a real button.
            let alpha = isHighlighted ? (dark ? 0.08 : 0.06) : (quiet ? (dark ? 0.05 : 0.03) : (dark ? 0.07 : 0.05))
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            box.fill()
        }
        if !quiet {
            NSColor.labelColor.withAlphaComponent(dark ? 0.10 : 0.06).setStroke()
            box.stroke()
        }

        let baseInk = isEnabled ? (titleColor ?? NSColor.labelColor) : NSColor.tertiaryLabelColor
        // A tinted quiet menu lifts to full ink while hovered.
        let ink = quiet && hovering && isEnabled ? NSColor.labelColor : baseInk
        let chevronInk: NSColor = quiet && isEnabled
            ? NSColor.labelColor.withAlphaComponent(0.46)
            : baseInk
        let font = font ?? NativePracticePopUp.font
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let inset = quiet ? Self.quietInset : PhraseControl.inset
        let size = quiet ? Self.quietChevron : PhraseControl.chevron
        let gap = quiet ? Self.quietGap : PhraseControl.spacing
        let available = bounds.width - inset * 2 - size - gap
        let text = NSAttributedString(string: displayTitle,
                                      attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph])
        text.draw(in: NSRect(x: inset, y: (bounds.height - text.size().height) / 2,
                             width: max(0, available), height: text.size().height))

        if let symbol, let image = Self.tabler(symbol, size: PhraseControl.icon, color: ink) {
            image.draw(in: NSRect(x: inset, y: (bounds.height - PhraseControl.icon) / 2,
                                  width: PhraseControl.icon, height: PhraseControl.icon))
        }
        if let chevron = Self.tabler("chevron-down", size: size, color: chevronInk) {
            chevron.draw(in: NSRect(x: bounds.maxX - inset - size, y: (bounds.height - size) / 2,
                                    width: size, height: size), from: .zero, operation: .sourceOver,
                         fraction: isEnabled ? 0.8 : 0.4, respectFlipped: true, hints: nil)
        }
    }

    private static func tabler(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        guard let url = Tabler.resourceURL(name),
              let image = NSImage(contentsOf: url) else { return nil }
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { frame in
            image.draw(in: frame)
            color.setFill()
            frame.fill(using: .sourceAtop)
            return true
        }
    }
}
