import SwiftUI

/// tvOS capsule search field rendered via a custom focusable UIKit pill container.
/// Avoids tvOS `UITextField`'s inner rectangular focus platter inside the outer capsule while
/// presenting the native full-screen tvOS keyboard / Siri dictation sheet on Select.
struct TVPillSearchField<FocusID: Hashable>: View {
    @Binding var text: String
    let prompt: String
    let focusBinding: FocusState<FocusID?>.Binding
    let focusID: FocusID
    let onSubmit: () -> Void

    var body: some View {
        #if canImport(UIKit)
        TVPillSearchFieldRepresentable(
            text: $text,
            prompt: prompt,
            isTargetFocus: focusBinding.wrappedValue == focusID,
            onFocusChanged: { focused in
                if focused {
                    if focusBinding.wrappedValue != focusID {
                        focusBinding.wrappedValue = focusID
                    }
                }
            },
            onSubmit: onSubmit
        )
        .frame(maxWidth: .infinity)
        .frame(height: 64)
        #else
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused(focusBinding, equals: focusID)
                .autocorrectionDisabled(true)
                .submitLabel(.search)
                .onSubmit(onSubmit)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity)
        .frame(height: 64)
        .background(Capsule().fill(Color.white.opacity(0.09)))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        #endif
    }
}

#if canImport(UIKit)
import UIKit

@MainActor
private struct TVPillSearchFieldRepresentable: UIViewRepresentable {
    @Binding var text: String
    let prompt: String
    let isTargetFocus: Bool
    let onFocusChanged: (Bool) -> Void
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var wasTargetFocus = false
    }

    func makeUIView(context: Context) -> TVPillSearchFieldUIView {
        let view = TVPillSearchFieldUIView()
        applyState(to: view)
        return view
    }

    func updateUIView(_ uiView: TVPillSearchFieldUIView, context: Context) {
        applyState(to: uiView)
        if isTargetFocus && !context.coordinator.wasTargetFocus && !uiView.isFocused {
            uiView.requestFocus()
        }
        context.coordinator.wasTargetFocus = isTargetFocus
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TVPillSearchFieldUIView, context: Context) -> CGSize? {
        let width = max(320, proposal.width ?? 1200)
        return CGSize(width: width, height: 64)
    }

    private func applyState(to uiView: TVPillSearchFieldUIView) {
        uiView.onTextChanged = { updated in
            if text != updated {
                text = updated
            }
        }
        uiView.onFocusChanged = onFocusChanged
        uiView.onSubmit = onSubmit
        uiView.configure(text: text, prompt: prompt)
    }
}

@MainActor
private final class HiddenInputTextField: UITextField {
    var allowFocus = false
    override var canBecomeFocused: Bool { allowFocus }
}

@MainActor
private final class TVPillSearchFieldUIView: UIView, UITextFieldDelegate {
    var onTextChanged: ((String) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var onSubmit: (() -> Void)?

    private var currentText = ""
    private var promptText = ""
    private var isEditingText = false
    private var committedByReturn = false

    private let contentStack = UIStackView()
    private let iconView = UIImageView()
    private let displayLabel = UILabel()
    private let hiddenTextField = HiddenInputTextField()
    private var pendingSelectPress = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool { true }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 64)
    }

    private func setupViews() {
        layer.cornerCurve = .continuous
        layer.masksToBounds = false

        contentStack.axis = .horizontal
        contentStack.alignment = .center
        contentStack.spacing = 14
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        let iconConfig = UIImage.SymbolConfiguration(
            pointSize: UIFont.preferredFont(forTextStyle: .title3).pointSize,
            weight: .semibold
        )
        iconView.image = UIImage(systemName: "magnifyingglass", withConfiguration: iconConfig)
        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        displayLabel.font = .preferredFont(forTextStyle: .callout)
        displayLabel.lineBreakMode = .byTruncatingTail
        displayLabel.numberOfLines = 1
        displayLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        contentStack.addArrangedSubview(iconView)
        contentStack.addArrangedSubview(displayLabel)

        hiddenTextField.translatesAutoresizingMaskIntoConstraints = false
        hiddenTextField.alpha = 0.015
        hiddenTextField.backgroundColor = .clear
        hiddenTextField.borderStyle = .none
        hiddenTextField.textColor = .clear
        hiddenTextField.tintColor = .clear
        hiddenTextField.autocorrectionType = .no
        hiddenTextField.autocapitalizationType = .none
        hiddenTextField.returnKeyType = .search
        hiddenTextField.enablesReturnKeyAutomatically = false
        hiddenTextField.isUserInteractionEnabled = false
        hiddenTextField.delegate = self
        hiddenTextField.addTarget(self, action: #selector(handleEditingChanged(_:)), for: .editingChanged)
        addSubview(hiddenTextField)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 64),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            hiddenTextField.leadingAnchor.constraint(equalTo: leadingAnchor),
            hiddenTextField.trailingAnchor.constraint(equalTo: trailingAnchor),
            hiddenTextField.topAnchor.constraint(equalTo: topAnchor),
            hiddenTextField.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        updateAppearance(animated: false)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2.0
    }

    func configure(text: String, prompt: String) {
        currentText = text
        promptText = prompt
        if !isEditingText && hiddenTextField.text != text {
            hiddenTextField.text = text
        }
        hiddenTextField.placeholder = prompt
        updateDisplayLabel()
        updateAppearance(animated: false)
    }

    private func updateDisplayLabel() {
        if currentText.isEmpty {
            displayLabel.text = promptText
        } else {
            displayLabel.text = currentText
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let nowFocused = isFocused
        coordinator.addCoordinatedAnimations({
            self.updateAppearance(animated: false)
        }, completion: nil)
        Task { @MainActor [weak self] in
            self?.onFocusChanged?(nowFocused)
        }
    }

    func requestFocus() {
        guard window != nil else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.window != nil else { return }
            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self)
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
        }
    }

    private func updateAppearance(animated: Bool) {
        let focused = isFocused
        let hasText = !currentText.isEmpty

        let apply = {
            if focused {
                self.backgroundColor = .white
                self.layer.borderColor = UIColor.clear.cgColor
                self.layer.borderWidth = 0
                self.transform = CGAffineTransform(scaleX: 1.025, y: 1.025)
                self.layer.shadowColor = UIColor.white.cgColor
                self.layer.shadowOpacity = 0.22
                self.layer.shadowRadius = 12
                self.layer.shadowOffset = CGSize(width: 0, height: 6)

                self.iconView.tintColor = .black
                self.displayLabel.textColor = hasText ? .black : UIColor.black.withAlphaComponent(0.58)
            } else {
                self.backgroundColor = UIColor.white.withAlphaComponent(0.09)
                self.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
                self.layer.borderWidth = 1
                self.transform = .identity
                self.layer.shadowOpacity = 0

                self.iconView.tintColor = .secondaryLabel
                self.displayLabel.textColor = hasText ? .label : .secondaryLabel
            }
        }

        if animated {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: apply)
        } else {
            apply()
        }
    }

    // MARK: - Remote Select & Keyboard Presentation

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) {
            pendingSelectPress = true
            beginTextEntry()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if pendingSelectPress && presses.contains(where: { $0.type == .select }) {
            pendingSelectPress = false
            return
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if pendingSelectPress && presses.contains(where: { $0.type == .select }) {
            pendingSelectPress = false
            return
        }
        super.pressesCancelled(presses, with: event)
    }

    private func beginTextEntry() {
        guard !isEditingText else { return }
        isEditingText = true
        committedByReturn = false
        hiddenTextField.text = currentText
        hiddenTextField.placeholder = promptText
        hiddenTextField.allowFocus = true
        hiddenTextField.isUserInteractionEnabled = true
        if !hiddenTextField.becomeFirstResponder() {
            isEditingText = false
            hiddenTextField.allowFocus = false
            hiddenTextField.isUserInteractionEnabled = false
        }
    }

    @objc private func handleEditingChanged(_ sender: UITextField) {
        let updated = sender.text ?? ""
        currentText = updated
        updateDisplayLabel()
        onTextChanged?(updated)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        committedByReturn = true
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidEndEditing(_ textField: UITextField, reason: UITextField.DidEndEditingReason) {
        let updated = textField.text ?? ""
        currentText = updated
        updateDisplayLabel()
        onTextChanged?(updated)

        isEditingText = false
        hiddenTextField.allowFocus = false
        hiddenTextField.isUserInteractionEnabled = false

        let shouldSubmit = committedByReturn || reason == .committed
        committedByReturn = false
        requestFocus()

        if shouldSubmit {
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.onSubmit?()
            }
        }
    }
}
#endif
