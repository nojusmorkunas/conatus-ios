import ConatusKit
import SwiftUI
import UIKit

/// What quick add knows about the account: the project and label names it may recognise, and today.
struct QuickAddContext: Equatable {
    var projects: [String] = []
    var labels: [String] = []
    var today: LocalDate

    /// The same reading the task gets when it's added, so what's highlighted is what's saved.
    func preview(_ text: String) -> QuickAddResult {
        parseQuickAddPreview(text, today: today.iso, projectNames: projects, labelNames: labels)
    }
}

/// The text field every quick add uses: recognised phrases get a soft background as they're typed,
/// and a priority also takes its colour. A UITextView, because a SwiftUI field can't style its text.
struct QuickAddField: UIViewRepresentable {
    @Binding var text: String
    let context: QuickAddContext
    var placeholder = "Task name"
    var onSubmit: () -> Void
    /// The height the whole text would take, which can be more than it's given.
    var onFittedHeight: ((CGFloat) -> Void)?

    func makeUIView(context: Context) -> UITextView {
        let view = PlaceholderTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.returnKeyType = .send
        view.enablesReturnKeyAutomatically = true
        view.adjustsFontForContentSizeCategory = true
        view.placeholder = placeholder
        view.accessibilityLabel = placeholder
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        DispatchQueue.main.async { view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text {
            view.text = text
        }
        style(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let fitted = max(size.height, 28)
        // With less room than the text needs, it scrolls inside the field and what's around it stays in view.
        let height = min(fitted, max(proposal.height ?? .infinity, Self.font.lineHeight))
        uiView.isScrollEnabled = fitted > height + 0.5
        if let report = onFittedHeight { DispatchQueue.main.async { report(fitted) } }
        return CGSize(width: width, height: height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    fileprivate static var font: UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: HankenGrotesk.uiFont(size: 18))
    }

    private func style(_ view: UITextView) {
        let selected = view.selectedRange
        let styled = NSMutableAttributedString(string: view.text ?? "", attributes: [.font: Self.font, .foregroundColor: UIColor(Palette.onSurface)])
        for token in self.context.preview(view.text ?? "").tokens {
            let range = NSRange(location: token.start, length: token.end - token.start)
            guard range.location + range.length <= styled.length else { continue }
            styled.addAttribute(.backgroundColor, value: UIColor(Palette.onSurface).withAlphaComponent(0.09), range: range)
            if token.kind == .priority, let priority = Int(token.value) {
                styled.addAttribute(.foregroundColor, value: UIColor(Palette.priority(priority)), range: range)
            }
        }
        if view.attributedText != styled {
            view.attributedText = styled
            view.selectedRange = selected
        }
        view.typingAttributes = [.font: Self.font, .foregroundColor: UIColor(Palette.onSurface)]
        (view as? PlaceholderTextView)?.refresh()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: QuickAddField

        init(_ parent: QuickAddField) { self.parent = parent }

        func textViewDidChange(_ view: UITextView) {
            parent.text = view.text
            parent.style(view)
            view.invalidateIntrinsicContentSize()
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            // Return adds the task instead of a new line. Shift+Return on a keyboard makes one.
            if text == "\n", (view as? PlaceholderTextView)?.insertingNewLine != true {
                parent.onSubmit()
                return false
            }
            return true
        }
    }
}

/// A text view that shows a placeholder while empty.
private final class PlaceholderTextView: UITextView {
    var placeholder = "" {
        didSet { label.text = placeholder }
    }

    /// Shift+Return is typing this line break, so it isn't taken for submitting.
    fileprivate var insertingNewLine = false

    private let label = UILabel()

    // Shift+Return on a hardware keyboard: a new line, where Return alone adds the task. The key
    // is taken before the text system sees it, which would only report a line break either way.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: Self.isShiftReturn) {
            insertNewLine()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: Self.isShiftReturn) { return }
        super.pressesEnded(presses, with: event)
    }

    private static func isShiftReturn(_ press: UIPress) -> Bool {
        guard let key = press.key else { return false }
        return (key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter) && key.modifierFlags.contains(.shift)
    }

    private func insertNewLine() {
        let range = selectedRange
        insertingNewLine = true
        defer { insertingNewLine = false }
        guard delegate?.textView?(self, shouldChangeTextIn: range, replacementText: "\n") ?? true else { return }
        textStorage.replaceCharacters(in: range, with: "\n")
        selectedRange = NSRange(location: range.location + 1, length: 0)
        delegate?.textViewDidChange?(self)
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        label.textColor = UIColor(Palette.onSurfaceVariant)
        label.font = QuickAddField.font
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isAccessibilityElement = false
        addSubview(label)
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor), label.topAnchor.constraint(equalTo: topAnchor)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func refresh() { label.isHidden = !(text ?? "").isEmpty }
}

/// Chips that follow the text as it's typed: the project, date, repeat and so on the task will get.
struct QuickAddChips: View {
    let text: String
    let context: QuickAddContext
    let into: String

    var body: some View {
        let parsed = context.preview(text).parsed
        let date = { (value: String?) in value.flatMap(LocalDate.init(iso:)).map { dueLabel($0, today: context.today) } }
        let when = [date(parsed.dueDate), parsed.dueTime.map { timeLabel($0, use24Hour: DueText.use24Hour) }].compactMap { $0 }.joined(separator: " ")
        FlowLayout(spacing: 8, lineSpacing: 6) {
            DetailChip(symbol: "folder", text: parsed.projectName ?? into)
            DetailChip(symbol: "calendar", text: when.isEmpty ? "No date" : when)
            if let rule = parsed.recurrence { DetailChip(symbol: "repeat", text: rule.prefix(1).uppercased() + rule.dropFirst()) }
            if let deadline = date(parsed.deadlineDate) { DetailChip(symbol: "flag", text: deadline) }
            if let minutes = parsed.durationMinutes { DetailChip(symbol: "timer", text: durationLabel(minutes)) }
            if parsed.priority < 4 { DetailChip(symbol: "flag.fill", text: "P\(parsed.priority)", color: Palette.priority(parsed.priority)) }
            ForEach(parsed.labelNames, id: \.self) { DetailChip(symbol: "tag", text: $0) }
            if let reminder = parsed.reminderAt {
                DetailChip(symbol: "alarm", text: reminderText(reminder))
            }
        }
    }

    private func reminderText(_ value: String) -> String {
        let parts = value.split(separator: "T").map(String.init)
        guard parts.count == 2, let date = LocalDate(iso: parts[0]) else { return value }
        return dueLabel(date, today: context.today) + " " + timeLabel(parts[1], use24Hour: DueText.use24Hour)
    }
}

