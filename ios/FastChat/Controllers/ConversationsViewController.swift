import UIKit

/// The conversations, pinned first, then the latest. Each row has VoiceOver
/// actions (and swipe actions): rename, pin, delete.
final class ConversationsViewController: UITableViewController {
    private var conversations: [FCConversation] = []

    init() {
        super.init(style: .plain)
        title = "FastChat"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "conversation")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.pencil"), style: .plain, target: self, action: #selector(newConversation))
        navigationItem.rightBarButtonItem?.accessibilityLabel = "New conversation"
        let settings = UIBarButtonItem(
            image: UIImage(systemName: "gear"), style: .plain, target: self, action: #selector(openSettings))
        settings.accessibilityLabel = "Settings"
        let remote = UIBarButtonItem(
            image: UIImage(systemName: "desktopcomputer"), style: .plain, target: self, action: #selector(openRemote))
        remote.accessibilityLabel = "Remote sessions"
        navigationItem.leftBarButtonItems = [settings, remote]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if FCCore.providers().isEmpty && !askedForProvider {
            askedForProvider = true
            let alert = UIAlertController(
                title: "Welcome to FastChat",
                message: "To start, add an AI provider such as OpenRouter, OpenAI, Anthropic, Google Gemini or Ollama.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Add a provider", style: .default) { [weak self] _ in
                self?.navigationController?.pushViewController(ProviderKindsViewController(), animated: true)
            })
            alert.addAction(UIAlertAction(title: "Later", style: .cancel))
            present(alert, animated: true)
        }
    }

    private var askedForProvider = false

    func reload() {
        conversations = FCCore.conversations()
        tableView.reloadData()
        if conversations.isEmpty {
            let label = UILabel()
            label.text = "No conversations yet. New conversation starts one."
            label.numberOfLines = 0
            label.textAlignment = .center
            label.textColor = .secondaryLabel
            tableView.backgroundView = label
        } else {
            tableView.backgroundView = nil
        }
    }

    @objc private func newConversation() {
        guard let c = FCCore.createConversation() else {
            showMessage("The conversation could not be created.")
            return
        }
        open(c.identifier, isNew: true)
    }

    @objc private func openRemote() {
        navigationController?.pushViewController(RemoteViewController(), animated: true)
    }

    @objc private func openSettings() {
        navigationController?.pushViewController(SettingsViewController(), animated: true)
    }

    private func open(_ identifier: Int64, isNew: Bool = false) {
        guard let session = FCChatSession(conversation: identifier) else {
            showMessage("That conversation could not be opened.")
            reload()
            return
        }
        navigationController?.pushViewController(ChatViewController(session: session, isNew: isNew), animated: true)
    }

    // MARK: Rows

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        conversations.count
    }

    private func detail(_ c: FCConversation) -> String {
        var parts = [c.updatedText]
        parts.append(c.messageCount == 1 ? "1 message" : "\(c.messageCount) messages")
        if c.totalCost > 0 { parts.append(String(format: "$%.4f", c.totalCost)) }
        return parts.joined(separator: ", ")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "conversation", for: indexPath)
        let c = conversations[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = c.title
        content.secondaryText = detail(c)
        content.secondaryTextProperties.color = .secondaryLabel
        if c.pinned { content.image = UIImage(systemName: "pin.fill") }
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityLabel = (c.pinned ? "Pinned, " : "") + c.title
        cell.accessibilityValue = detail(c)
        cell.accessibilityCustomActions = actions(for: c)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        open(conversations[indexPath.row].identifier)
    }

    private func actions(for c: FCConversation) -> [UIAccessibilityCustomAction] {
        [
            voiceOverAction("Rename") { [weak self] in self?.rename(c) },
            voiceOverAction(c.pinned ? "Unpin" : "Pin") { [weak self] in self?.togglePin(c) },
            voiceOverAction("Delete") { [weak self] in self?.delete(c) },
        ]
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let c = conversations[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            self?.delete(c)
            done(true)
        }
        let pin = UIContextualAction(style: .normal, title: c.pinned ? "Unpin" : "Pin") { [weak self] _, _, done in
            self?.togglePin(c)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete, pin])
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
        let c = conversations[indexPath.row]
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "Rename", image: UIImage(systemName: "pencil")) { _ in self?.rename(c) },
                UIAction(title: c.pinned ? "Unpin" : "Pin", image: UIImage(systemName: "pin")) { _ in self?.togglePin(c) },
                UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self?.delete(c) },
            ])
        })
    }

    private func rename(_ c: FCConversation) {
        askText("Rename", initial: c.hasTitle ? c.title : "", placeholder: "Title", done: "Rename") { [weak self] title in
            FCCore.renameConversation(c.identifier, to: title)
            self?.reload()
        }
    }

    private func togglePin(_ c: FCConversation) {
        FCCore.setConversation(c.identifier, pinned: !c.pinned)
        reload()
        announce(c.pinned ? "Unpinned" : "Pinned")
    }

    private func delete(_ c: FCConversation) {
        let go = { [weak self] in
            FCCore.deleteConversation(c.identifier)
            self?.reload()
            announce("Deleted")
        }
        if FCCore.confirmDeletes {
            confirm("Delete \(c.title)?", yes: "Delete", action: go)
        } else {
            go()
        }
    }
}
