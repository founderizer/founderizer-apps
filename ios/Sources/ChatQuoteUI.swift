import FleetCore
import SwiftUI
import UIKit

/// **Quote and inline reply on iPhone** (the owner's approval of 2 December 2026:
/// `~/dev/founderizer-plans/chat-quote-reply-2026-12-02/answers/`).
///
/// Selecting any passage in an agent's reply adds **Quote** directly to the native iOS selection callout menu next to
/// Copy (`QuoteSelectableTextView`). Tapping **Quote** opens `QuoteInlineBar` docked cleanly above the composer and
/// keyboard; submitting adds a compact `ChatQuote` chip inside the composer capsule (`IOSQuotedChipsStrip`) so the
/// owner can keep scrolling and quoting multiple parts before tapping Send.

/// Non-editable selectable `UITextView` that inserts **Quote** into the native iOS edit menu when text is highlighted.
struct QuotableText: UIViewRepresentable {
    let attributed: AttributedString
    let font: UIFont
    let color: UIColor
    let onQuote: (String) -> Void

    func makeUIView(context: Context) -> QuoteSelectableTextView {
        let view = QuoteSelectableTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.linkTextAttributes = [.foregroundColor: UIColor(Brand.violet)]
        view.onQuote = onQuote
        return view
    }

    func updateUIView(_ uiView: QuoteSelectableTextView, context: Context) {
        uiView.onQuote = onQuote
        let styled = NSMutableAttributedString(attributed)
        let full = NSRange(location: 0, length: styled.length)
        styled.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            if attrs[.font] == nil { styled.addAttribute(.font, value: font, range: range) }
            if attrs[.foregroundColor] == nil && attrs[.link] == nil {
                styled.addAttribute(.foregroundColor, value: color, range: range)
            }
        }
        if uiView.attributedText != styled {
            uiView.attributedText = styled
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: QuoteSelectableTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIScreen.main.bounds.width
        let fit = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fit.height))
    }
}

final class QuoteSelectableTextView: UITextView {
    var onQuote: ((String) -> Void)?

    override func editMenu(for textRange: UITextRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        let selected = text(in: textRange) ?? ""
        guard let excerpt = ChatQuote.make(quote: selected)?.quote else {
            return UIMenu(children: suggestedActions)
        }
        let quoteAction = UIAction(title: String(l10n: "Quote"), image: UIImage(systemName: "quote.opening")) { [weak self] _ in
            self?.selectedTextRange = nil
            self?.onQuote?(excerpt)
        }
        var items = suggestedActions
        if let copyIndex = items.firstIndex(where: { ($0 as? UICommand)?.action == #selector(UIResponderStandardEditActions.copy(_:)) }) {
            items.insert(quoteAction, at: copyIndex + 1)
        } else {
            items.insert(quoteAction, at: 0)
        }
        return UIMenu(children: items)
    }
}

/// Compact inline reply bar docked right above the iPhone composer (and above the keyboard while open).
struct QuoteInlineBar: View {
    let excerpt: String
    @State private var reply: String
    let onCommit: (String) -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    init(excerpt: String, initialReply: String = "", onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.excerpt = excerpt
        self._reply = State(initialValue: initialReply)
        self.onCommit = onCommit
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Brand.violet)
                    .frame(width: 2)
                Text(excerpt)
                    .font(.caption)
                    .foregroundStyle(Brand.muted)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Brand.muted)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(l10n: "Cancel"))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(alignment: .bottom, spacing: 8) {
                TextField(String(l10n: "Add your reply…"), text: $reply, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .lineLimit(1...3)
                    .focused($focused)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                    .background(Brand.bubble, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Brand.violet.opacity(0.65), lineWidth: 1))
                    .submitLabel(.done)
                    .onSubmit { onCommit(reply) }
                    .accessibilityIdentifier("quote-inline-input")

                Button { onCommit(reply) } label: {
                    Text("Add")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Brand.canvas)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Color.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("quote-inline-add")
            }
        }
        .padding(10)
        .background(Brand.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Brand.cardEdge, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .onAppear { focused = true }
    }
}

/// Compact horizontal chips inside the iPhone composer capsule, above `AttachmentStrip`.
struct IOSQuotedChipsStrip: View {
    let quotes: [ChatQuote]
    let onTap: (ChatQuote) -> Void
    let onRemove: (UUID) -> Void

    var body: some View {
        if !quotes.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(quotes) { item in
                        HStack(alignment: .center, spacing: 8) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Brand.violet)
                                .frame(width: 2)
                                .padding(.vertical, 1)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: "“\(item.quote)”")
                                    .font(.caption)
                                    .foregroundStyle(Brand.muted)
                                    .lineLimit(1)
                                if !item.reply.isEmpty {
                                    Text(item.reply)
                                        .font(.footnote)
                                        .foregroundStyle(Color.primary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: 230, alignment: .leading)

                            Button { onRemove(item.id) } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Brand.muted)
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(l10n: "Remove quote"))
                        }
                        .padding(.vertical, 6)
                        .padding(.leading, 8)
                        .padding(.trailing, 6)
                        .background(Brand.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Brand.cardEdge, lineWidth: 0.5))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onTapGesture { onTap(item) }
                    }
                }
            }
            .accessibilityIdentifier("quoted-chips-strip")
        }
    }
}
