import AppKit
import StitchWindowCore

/// 更新按钮长出的内容：版本号、更新要点和操作按钮。
@MainActor
final class UpdateCard: NSView, GrowthContent {
    static let width: CGFloat = 276
    private static let inset: CGFloat = 18

    var onInstall: (() -> Void)?
    var onLater: (() -> Void)?
    var isEnabled = true { didSet { buttons.forEach { $0.isEnabled = isEnabled } } }
    private let stack = NSStackView()
    private var buttons: [NSButton] = []

    var preferredHeight: CGFloat { stack.fittingSize.height + Self.inset * 2 }

    init(release: Release, problem: String?, palette: Palette) {
        super.init(frame: .zero)
        weak var target: UpdateCard?
        let install = PillButton(problem == nil ? "更新并重启" : "重试", style: .primary, palette: palette) { target?.onInstall?() }
        let later = PillButton("以后再说", style: .plain, palette: palette) { target?.onLater?() }
        buttons = [install, later]

        let title = Self.label("有新版本 \(release.version)", size: 15, color: palette.text, weight: .semibold)
        let notes = release.highlights.map { Self.note($0, color: palette.secondaryText) }
        let warning = problem.map { Self.label($0, size: 12.5, color: palette.danger) }
        let actions = NSStackView(views: buttons)
        actions.spacing = 4
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        ([title] + notes + [warning].compactMap { $0 } + [actions]).forEach(stack.addArrangedSubview)
        stack.setCustomSpacing(10, after: title)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            stack.widthAnchor.constraint(equalToConstant: Self.width - Self.inset * 2)
        ])
        target = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private static func label(_ text: String, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.isSelectable = false
        label.maximumNumberOfLines = 2
        label.cell?.truncatesLastVisibleLine = true
        label.preferredMaxLayoutWidth = width - inset * 2
        return label
    }

    /// 圆点单独一列，换行后的文字与第一行对齐。
    private static func note(_ text: String, color: NSColor) -> NSView {
        let body = label(text, size: 12.5, color: color)
        body.preferredMaxLayoutWidth = width - inset * 2 - 13
        let row = NSStackView(views: [label("•", size: 12.5, color: color), body])
        row.alignment = .firstBaseline
        row.spacing = 6
        return row
    }
}
