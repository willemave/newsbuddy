//
//  DigDeeperTextView.swift
//  newsly
//

import UIKit

/// Custom UITextView that adds "Dig Deeper" to the edit menu.
class DigDeeperTextView: UITextView {
    var onDigDeeper: ((String) -> Void)?
    var digSelectionNormalizer: (String) -> String? = { selection in
        selection.isEmpty ? nil : selection
    }

    /// SwiftUI sets text before it gives the view a size. The normal setter lays the text out
    /// immediately, and at zero width every character gets its own line, which takes ten times
    /// longer than a real layout for a long transcript. Until the view has a width, store the
    /// text only; the first real size lays it out.
    override var attributedText: NSAttributedString! {
        get { super.attributedText }
        set {
            if bounds.width == 0, let newValue {
                textStorage.setAttributedString(newValue)
            } else {
                super.attributedText = newValue
            }
        }
    }

    private func clearSelection() {
        selectedTextRange = nil
        resignFirstResponder()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // UIKit can abort while preparing drag items for attributed text (iOS 27.2).
        textDragInteraction?.isEnabled = false
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard onDigDeeper != nil, selectedTextForDigDeeper != nil else { return }

        let digDeeperAction = UIAction(
            title: "Dig Deeper",
            image: UIImage(systemName: "magnifyingglass")
        ) { [weak self] _ in
            self?.performDigDeeper()
        }

        let menu = UIMenu(title: "", options: .displayInline, children: [digDeeperAction])
        builder.insertChild(menu, atStartOfMenu: .standardEdit)
    }

    private func performDigDeeper() {
        guard let selectedText = selectedTextForDigDeeper else { return }

        let callback = onDigDeeper
        let captured = selectedText

        // Clear the highlight before returning to SwiftUI so nothing lingers
        // behind the dig panel.
        clearSelection()
        DispatchQueue.main.async {
            callback?(captured)
        }
    }

    private var selectedTextForDigDeeper: String? {
        guard let selectedTextRange,
              let selectedText = text(in: selectedTextRange)
        else { return nil }
        return digSelectionNormalizer(selectedText)
    }
}
