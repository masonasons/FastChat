import UIKit

// Shared by FastChat's screens.

/// Says something through VoiceOver (when it is running).
func announce(_ text: String) {
    guard UIAccessibility.isVoiceOverRunning, !text.isEmpty else { return }
    UIAccessibility.post(notification: .announcement, argument: text)
}

extension UIViewController {
    func showMessage(_ message: String, title: String = "FastChat") {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    /// Asks a yes-or-no question; `action` runs on yes.
    func confirm(_ question: String, yes: String, destructive: Bool = true, action: @escaping () -> Void) {
        let alert = UIAlertController(title: question, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: yes, style: destructive ? .destructive : .default) { _ in action() })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    /// Asks for a line of text.
    func askText(_ title: String, message: String? = nil, initial: String = "", placeholder: String = "",
                 done: String = "OK", action: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
            field.placeholder = placeholder
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: done, style: .default) { _ in
            action(alert.textFields?.first?.text ?? "")
        })
        present(alert, animated: true)
    }

    /// Pushes a screen that shows `text` to read, select and copy.
    func showText(_ text: String, title: String) {
        navigationController?.pushViewController(TextViewController(text: text, title: title), animated: true)
    }
}

/// A VoiceOver action that runs a closure.
func voiceOverAction(_ name: String, _ handler: @escaping () -> Void) -> UIAccessibilityCustomAction {
    UIAccessibilityCustomAction(name: name) { _ in
        handler()
        return true
    }
}

/// Read-only text, to read line by line, select and copy.
final class TextViewController: UIViewController {
    private let text: String
    private let textView = UITextView()

    init(text: String, title: String) {
        self.text = text
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        textView.text = text
        textView.isEditable = false
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(title: "Copy", image: UIImage(systemName: "doc.on.doc"), primaryAction: UIAction { [weak self] _ in
                UIPasteboard.general.string = self?.text
                announce("Copied")
            }),
            UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(share)),
        ]
    }

    @objc private func share() {
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.last
        present(sheet, animated: true)
    }
}
