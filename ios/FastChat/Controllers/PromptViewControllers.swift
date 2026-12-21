import UIKit

/// Questions with choices (Claude Code's, from a conversation on another
/// computer): one section per question; a choice, or your own answer.
final class QuestionsViewController: UITableViewController, UITextFieldDelegate {
    private let prompt: FCPrompt
    private let done: (FCPromptAnswer) -> Void
    private var chosen: [Set<Int>]
    private var own: [UITextField] = []
    private var finished = false

    init(prompt: FCPrompt, done: @escaping (FCPromptAnswer) -> Void) {
        self.prompt = prompt
        self.done = done
        chosen = prompt.questions.map { _ in [] }
        super.init(style: .insetGrouped)
        title = prompt.asker + " asks"
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        own = prompt.questions.map { q in
            let field = UITextField()
            field.placeholder = "Or your own answer"
            field.accessibilityLabel = "Your own answer to: " + q.question
            field.clearButtonMode = .whileEditing
            field.delegate = self
            return field
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Answer", style: .done, target: self, action: #selector(answer))
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Don't answer", style: .plain, target: self, action: #selector(skip))
    }

    override func numberOfSections(in tableView: UITableView) -> Int { prompt.questions.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let q = prompt.questions[section]
        return (q.header.isEmpty ? "" : q.header + ": ") + q.question + (q.multiSelect ? " (choose any)" : "")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        prompt.questions[section].options.count + 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let q = prompt.questions[indexPath.section]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        if indexPath.row == q.options.count {
            let field = own[indexPath.section]
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                field.topAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.topAnchor),
                field.bottomAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.bottomAnchor),
            ])
            cell.selectionStyle = .none
            return cell
        }
        var content = UIListContentConfiguration.subtitleCell()
        content.text = q.options[indexPath.row]
        content.secondaryText = q.optionDescriptions[indexPath.row]
        content.secondaryTextProperties.numberOfLines = 0
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        let on = chosen[indexPath.section].contains(indexPath.row)
        cell.accessoryType = on ? .checkmark : .none
        cell.accessibilityTraits = on ? [.button, .selected] : .button
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let q = prompt.questions[indexPath.section]
        guard indexPath.row < q.options.count else { return }
        if q.multiSelect {
            if chosen[indexPath.section].contains(indexPath.row) {
                chosen[indexPath.section].remove(indexPath.row)
            } else {
                chosen[indexPath.section].insert(indexPath.row)
            }
        } else {
            chosen[indexPath.section] = [indexPath.row]
        }
        tableView.reloadSections(IndexSet(integer: indexPath.section), with: .none)
    }

    @objc private func answer() {
        var answers: [String] = []
        for (i, q) in prompt.questions.enumerated() {
            let typed = (own[i].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty {
                answers.append(typed)
            } else {
                answers.append(chosen[i].sorted().map { q.options[$0] }.joined(separator: ", "))
            }
        }
        if answers.contains(where: { $0.isEmpty }) {
            showMessage("Answer every question, or choose Don't answer.")
            return
        }
        let a = FCPromptAnswer()
        a.answered = true
        a.answers = answers
        finish(a)
    }

    @objc private func skip() {
        finish(FCPromptAnswer())
    }

    private func finish(_ a: FCPromptAnswer) {
        guard !finished else { return }
        finished = true
        dismiss(animated: true)
        done(a)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}

/// A plan to start on, or to keep working on (Claude Code's or Codex's plan mode).
final class PlanViewController: UIViewController {
    private let prompt: FCPrompt
    private let done: (FCPromptAnswer) -> Void
    private let feedback = UITextView()
    private var finished = false

    init(prompt: FCPrompt, done: @escaping (FCPromptAnswer) -> Void) {
        self.prompt = prompt
        self.done = done
        super.init(nibName: nil, bundle: nil)
        title = "Plan ready"
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let question = UILabel()
        question.text = prompt.asker + " has a plan. Start on it?"
        question.font = .preferredFont(forTextStyle: .headline)
        question.numberOfLines = 0
        let plan = UITextView()
        plan.text = prompt.plan.isEmpty ? "(no plan text)" : prompt.plan
        plan.isEditable = false
        plan.font = .preferredFont(forTextStyle: .body)
        plan.accessibilityLabel = "Plan"
        let feedbackLabel = UILabel()
        feedbackLabel.text = "What to change, to keep planning (optional)"
        feedbackLabel.font = .preferredFont(forTextStyle: .footnote)
        feedbackLabel.isAccessibilityElement = false
        feedback.font = .preferredFont(forTextStyle: .body)
        feedback.accessibilityLabel = "What to change, to keep planning"
        feedback.layer.borderColor = UIColor.separator.cgColor
        feedback.layer.borderWidth = 1
        feedback.layer.cornerRadius = 8

        var buttons: [UIButton] = []
        func button(_ title: String, _ handler: @escaping () -> Void) {
            var config = UIButton.Configuration.bordered()
            config.title = title
            buttons.append(UIButton(configuration: config, primaryAction: UIAction { _ in handler() }))
        }
        if !prompt.codex {
            button("Start, accepting edits") { [weak self] in self?.start(mode: "acceptEdits") }
        }
        button(prompt.codex ? "Start in the workspace sandbox" : "Start, asking before edits") { [weak self] in
            self?.start(mode: "default")
        }
        button("Keep planning") { [weak self] in
            let a = FCPromptAnswer()
            a.start = false
            a.feedback = self?.feedback.text ?? ""
            self?.finish(a)
        }
        let stack = UIStackView(arrangedSubviews: [question, plan, feedbackLabel, feedback] + buttons)
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            feedback.heightAnchor.constraint(equalToConstant: 80),
        ])
        plan.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    private func start(mode: String) {
        let a = FCPromptAnswer()
        a.start = true
        a.mode = mode
        finish(a)
    }

    private func finish(_ a: FCPromptAnswer) {
        guard !finished else { return }
        finished = true
        dismiss(animated: true)
        done(a)
    }
}
