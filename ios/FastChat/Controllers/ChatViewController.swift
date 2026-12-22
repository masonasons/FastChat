import UIKit

/// One conversation: its messages, the response streaming in, and the message
/// box. With VoiceOver, each message has actions (copy, open, edit, regenerate,
/// delete...), rotors move between your messages, responses and errors, and the
/// two-finger double tap (magic tap) sends, or stops a response.
final class ChatViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextViewDelegate,
    FCChatSessionDelegate {
    private let session: FCConversationSource
    /// A conversation on this phone (nil: on another computer), for what only that can do.
    private var local: FCChatSession? { session as? FCChatSession }
    /// A conversation on another computer.
    private var remote: FCRemoteSession? { session as? FCRemoteSession }
    /// Whether messages can be sent and the conversation changed (not on a
    /// computer shared to watch only).
    private var canChange: Bool { local != nil || remote?.watchOnly == false }
    /// The prompt being asked, and what is showing it.
    private var openPrompt: (FCPrompt, UIViewController)?
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let statusLabel = UILabel()
    private let inputView_ = UITextView()
    private let placeholder = UILabel()
    private let sendButton = UIButton(type: .system)
    private let stopButton = UIButton(type: .system)
    private let attachButton = UIButton(type: .system)
    private let attachmentBar = UIStackView()
    private var attachments: [FCAttachment] = []
    private let isNew: Bool
    private var announcedOpen = false
    private var streamUpdatePending = false

    init(session: FCConversationSource, isNew: Bool = false) {
        self.session = session
        self.isNew = isNew
        super.init(nibName: nil, bundle: nil)
        session.delegate = self
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = session.title
        navigationItem.largeTitleDisplayMode = .never

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "message")
        tableView.keyboardDismissMode = .interactive
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.accessibilityLabel = "Messages"

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 2
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        inputView_.font = .preferredFont(forTextStyle: .body)
        inputView_.adjustsFontForContentSizeCategory = true
        inputView_.isScrollEnabled = false
        inputView_.layer.cornerRadius = 8
        inputView_.layer.borderWidth = 1
        inputView_.layer.borderColor = UIColor.separator.cgColor
        inputView_.delegate = self
        inputView_.accessibilityLabel = "Message"
        inputView_.translatesAutoresizingMaskIntoConstraints = false

        placeholder.text = "Message"
        placeholder.textColor = .placeholderText
        placeholder.font = inputView_.font
        placeholder.isAccessibilityElement = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        inputView_.addSubview(placeholder)

        sendButton.setTitle("Send", for: .normal)
        sendButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        sendButton.addTarget(self, action: #selector(send), for: .touchUpInside)
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.setContentHuggingPriority(.required, for: .horizontal)

        stopButton.setTitle("Stop", for: .normal)
        stopButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        stopButton.tintColor = .systemRed
        stopButton.addTarget(self, action: #selector(stop), for: .touchUpInside)
        stopButton.translatesAutoresizingMaskIntoConstraints = false
        stopButton.setContentHuggingPriority(.required, for: .horizontal)

        attachButton.setImage(UIImage(systemName: "paperclip"), for: .normal)
        attachButton.accessibilityLabel = "Attach"
        attachButton.menu = attachMenu()
        attachButton.showsMenuAsPrimaryAction = true
        attachButton.setContentHuggingPriority(.required, for: .horizontal)
        attachButton.isHidden = !canChange

        attachmentBar.axis = .vertical
        attachmentBar.spacing = 4
        attachmentBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(attachmentBar)

        let bar = UIStackView(arrangedSubviews: [attachButton, inputView_, stopButton, sendButton])
        bar.axis = .horizontal
        bar.spacing = 8
        bar.alignment = .bottom
        bar.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(tableView)
        view.addSubview(statusLabel)
        view.addSubview(bar)
        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -4),
            statusLabel.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            statusLabel.bottomAnchor.constraint(equalTo: attachmentBar.topAnchor, constant: -4),
            attachmentBar.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            attachmentBar.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            attachmentBar.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -6),
            bar.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            inputView_.heightAnchor.constraint(greaterThanOrEqualToConstant: 38),
            inputView_.heightAnchor.constraint(lessThanOrEqualToConstant: 160),
            placeholder.leadingAnchor.constraint(equalTo: inputView_.leadingAnchor, constant: 5 + inputView_.textContainer.lineFragmentPadding),
            placeholder.topAnchor.constraint(equalTo: inputView_.topAnchor, constant: inputView_.textContainerInset.top),
        ])

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Conversation", image: UIImage(systemName: "ellipsis.circle"),
            menu: local != nil ? conversationMenu()
                : UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.remoteMenuItems() ?? []) }]))
        navigationItem.rightBarButtonItem?.accessibilityLabel = "Conversation menu"
        tableView.accessibilityCustomRotors = rotors()
#if DEBUG
        // Tests: a picture already attached (the photo picker cannot be driven from a test).
        if local != nil, ProcessInfo.processInfo.environment["FASTCHAT_TEST_ATTACHMENT"] != nil {
            let square = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
                UIColor.systemPurple.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            }
            add(image: square, name: "square.jpg")
        }
#endif
        updateRunning()
        updateStatus()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        (session as? FCRemoteSession)?.start()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !announcedOpen {
            announcedOpen = true
            local?.openedNew(isNew)
        }
        scrollToEnd(animated: false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Leaving the conversation (not just covering it): a response here
        // stops; one on another computer goes on there, unwatched.
        if isMovingFromParent { session.close() }
    }

    // MARK: Sending

    @objc private func send() {
        let text = inputView_.text ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else { return }
        var problem: NSString?
        let sent: Bool
        if let local {
            sent = local.sendText(text, attachments: attachments, error: &problem)
        } else if let remote, !remote.watchOnly {
            remote.sendText(text, attachments: attachments)
            sent = true
        } else {
            sent = session.send(text, error: &problem)
        }
        if sent {
            inputView_.text = ""
            textViewDidChange(inputView_)
            attachments = []
            updateAttachments()
            updateRunning()
        } else if let problem {
            showMessage(problem as String)
        }
    }

    // MARK: Attachments

    private func attachMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: "Photo Library", image: UIImage(systemName: "photo")) { [weak self] _ in self?.pickPhotos() },
            UIAction(title: "Take Photo", image: UIImage(systemName: "camera")) { [weak self] _ in self?.takePhoto() },
            UIAction(title: "Files", image: UIImage(systemName: "folder")) { [weak self] _ in self?.pickFiles() },
            UIAction(title: "Paste", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in self?.pasteAttachment() },
        ])
    }

    func add(name: String, data: Data) {
        var problem: NSString?
        if let a = FCAttachment(name: name, data: data, error: &problem) {
            attachments.append(a)
            updateAttachments()
            announce("Attached " + a.summary)
        } else {
            showMessage("\(name) cannot be attached: " + ((problem as String?) ?? "it could not be read"))
        }
    }

    /// A photo as a JPEG models take: at most 2048 pixels on its long side.
    func add(image: UIImage, name: String) {
        let longest = max(image.size.width, image.size.height)
        var picture = image
        if longest > 2048 {
            let scale = 2048 / longest
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            picture = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        }
        guard let data = picture.jpegData(compressionQuality: 0.85) else { return }
        add(name: name, data: data)
    }

    private func updateAttachments() {
        attachmentBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, a) in attachments.enumerated() {
            let button = UIButton(type: .system)
            var config = UIButton.Configuration.gray()
            config.title = a.summary
            config.image = UIImage(systemName: a.isImage ? "photo" : "doc")
            config.imagePadding = 6
            config.titleLineBreakMode = .byTruncatingMiddle
            button.configuration = config
            button.contentHorizontalAlignment = .leading
            button.accessibilityLabel = "Attachment: " + a.summary
            button.menu = UIMenu(children: [
                UIAction(title: "Remove", image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in
                    self?.removeAttachment(at: i)
                },
            ])
            button.showsMenuAsPrimaryAction = true
            button.accessibilityCustomActions = [voiceOverAction("Remove") { [weak self] in self?.removeAttachment(at: i) }]
            attachmentBar.addArrangedSubview(button)
        }
    }

    private func removeAttachment(at index: Int) {
        guard index < attachments.count else { return }
        let gone = attachments.remove(at: index)
        updateAttachments()
        announce("Removed " + gone.name)
    }

    @objc private func stop() {
        session.stop()
    }

    override func accessibilityPerformMagicTap() -> Bool {
        if session.running && (inputView_.text ?? "").isEmpty {
            stop()
        } else {
            send()
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !(textView.text ?? "").isEmpty
        let fits = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude)).height
        textView.isScrollEnabled = fits > 160
    }

    private func updateRunning() {
        stopButton.isHidden = !session.running || !canChange
        // Watch only: nothing to write or attach.
        for v in [inputView_, sendButton, attachButton] as [UIView] { v.isHidden = !canChange }
    }

    private func updateStatus() {
        var parts: [String] = []
        if remote?.watchOnly == true { parts.append("Watch only") }
        if !session.status.isEmpty { parts.append(session.status) }
        parts.append(session.modelProblem ?? session.modelName)
        statusLabel.text = parts.joined(separator: ". ")
    }

    // MARK: Conversation menu

    private func conversationMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: "Change model", image: UIImage(systemName: "cpu")) { [weak self] _ in self?.changeModel() },
            UIAction(title: "Rename", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.rename() },
            UIAction(title: "Conversation settings", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                guard let self, let session = self.local else { return }
                self.navigationController?.pushViewController(ConversationSettingsViewController(session: session), animated: true)
            },
            UIAction(title: "Regenerate the last response", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                self?.local?.regenerate()
            },
            UIAction(title: "Status", image: UIImage(systemName: "info.circle")) { [weak self] _ in self?.showStatus() },
            UIAction(title: "Delete all messages", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirm("Delete every message in this conversation?", yes: "Delete all") { self?.local?.clearMessages() }
            },
        ])
    }

    /// A conversation on another computer: what can be done to it there.
    private func remoteMenuItems() -> [UIMenuElement] {
        let status = UIAction(title: "Status", image: UIImage(systemName: "info.circle")) { [weak self] _ in self?.showStatus() }
        guard let remote, !remote.watchOnly else { return [status] }
        let done: (String, String?) -> Void = { [weak self] what, error in
            if let error { self?.showMessage(error) } else { announce(what) }
        }
        return [
            UIAction(title: "Change model", image: UIImage(systemName: "cpu")) { [weak self] _ in
                guard let self else { return }
                let picker = RemoteModelPickerViewController(device: remote.device, allowDefault: true,
                                                             selectedProvider: remote.providerIdentifier,
                                                             selectedModel: remote.modelIdentifier) { provider, model in
                    remote.change(["provider": provider, "model": model]) { done("Model changed", $0) }
                }
                self.navigationController?.pushViewController(picker, animated: true)
            },
            UIAction(title: "Conversation settings", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.navigationController?.pushViewController(RemoteConversationSettingsViewController(session: remote), animated: true)
            },
            UIAction(title: "Rename", image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.askText("Rename", initial: remote.hasTitle ? (self?.remoteTitle ?? "") : "", placeholder: "Title",
                              done: "Rename") { title in
                    remote.change(["title": title]) { done("Renamed", $0) }
                }
            },
            UIAction(title: remote.pinned ? "Unpin" : "Pin", image: UIImage(systemName: "pin")) { _ in
                remote.change(["pinned": NSNumber(value: !remote.pinned)]) { done(remote.pinned ? "Pinned" : "Unpinned", $0) }
            },
            UIAction(title: "Regenerate the last response", image: UIImage(systemName: "arrow.clockwise")) { _ in
                remote.edit("regenerate", message: nil) { if let e = $0 { done("", e) } }
            },
            UIAction(title: "Compact the conversation", image: UIImage(systemName: "arrow.down.right.and.arrow.up.left")) { _ in
                remote.edit("compact", message: nil) { if let e = $0 { done("", e) } }
            },
            UIAction(title: "Account and credits", image: UIImage(systemName: "creditcard")) { [weak self] _ in
                remote.account { title, text, error in
                    if let error { self?.showMessage(error) } else { self?.showText(text ?? "", title: title ?? "Account") }
                }
            },
            status,
            UIAction(title: "Delete all messages", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirm("Delete every message in this conversation, on \(remote.deviceName)?", yes: "Delete all") {
                    remote.edit("clear", message: nil) { done("Deleted all messages", $0) }
                }
            },
        ]
    }

    /// The conversation's own title (without "on its computer").
    private var remoteTitle: String {
        guard let remote else { return "" }
        let suffix = " on " + remote.deviceName
        return remote.title.hasSuffix(suffix) ? String(remote.title.dropLast(suffix.count)) : remote.title
    }

    private func changeModel() {
        guard let session = local else { return }
        let picker = ModelPickerViewController(allowDefault: true,
                                               selectedProvider: session.providerIdentifier,
                                               selectedModel: session.modelIdentifier) { [weak self] provider, model in
            session.setProvider(provider, model: model)
            self?.updateStatus()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func rename() {
        guard let session = local else { return }
        askText("Rename", initial: session.hasTitle ? session.title : "", placeholder: "Title", done: "Rename") { [weak self] t in
            session.rename(t)
        }
    }

    private func editInstructions() {
        guard let session = local else { return }
        let editor = PromptEditorViewController(
            title: "Instructions",
            explanation: "What the model is told before this conversation. Leave it as the general instructions to use those.",
            text: session.systemPrompt ?? FCCore.chatSystemPrompt,
            resetTitle: "Use the general instructions") { [weak self] text, reset in
            session.systemPrompt = reset ? nil : text
        }
        navigationController?.pushViewController(editor, animated: true)
    }

    private func showStatus() {
        showMessage(session.statusFields.joined(separator: "\n"), title: "Status")
    }

    // MARK: Rows

    private var showsStreamRow: Bool { session.running }

    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? session.messages.count : (showsStreamRow ? 1 : 0)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "message", for: indexPath)
        if indexPath.section == 1 {
            configureStreamCell(cell)
            return cell
        }
        let m = session.messages[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = m.speaker + (m.timeText.isEmpty ? "" : ", " + m.timeText)
        content.textProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.textProperties.color = color(for: m)
        content.secondaryText = m.text + (m.stopped ? " (stopped)" : "")
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .body)
        content.secondaryTextProperties.color = .label
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        cell.accessibilityLabel = accessibilityText(for: m)
        cell.accessibilityHint = nil
        cell.accessibilityCustomActions = actions(for: m)
        return cell
    }

    private func color(for m: FCMessage) -> UIColor {
        switch m.kind {
        case .user: return .systemBlue
        case .error: return .systemRed
        case .assistant: return .systemGreen
        default: return .secondaryLabel
        }
    }

    private func accessibilityText(for m: FCMessage) -> String {
        var text: String
        switch m.kind {
        case .user, .assistant: text = m.speaker + ": " + m.text
        case .tool: text = "Tool: " + m.text
        case .error: text = "Error: " + m.text
        default: text = m.summary
        }
        if m.stopped { text += " (stopped)" }
        if m.attachmentCount > 0 { text += m.attachmentCount == 1 ? ", 1 attachment" : ", \(m.attachmentCount) attachments" }
        if !m.timeText.isEmpty { text += ", " + m.timeText }
        return text
    }

    private func configureStreamCell(_ cell: UITableViewCell) {
        var content = UIListContentConfiguration.subtitleCell()
        content.text = session.streamSpeaker
        content.textProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.textProperties.color = .systemGreen
        let text = session.streamText.isEmpty ? (session.status.isEmpty ? "Waiting" : session.status) : session.streamText
        content.secondaryText = text
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .body)
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        cell.accessibilityLabel = session.streamSpeaker + ": " + text
        cell.accessibilityCustomActions = [voiceOverAction("Stop") { [weak self] in self?.stop() }]
        if !session.streamReasoning.isEmpty {
            cell.accessibilityCustomActions?.append(voiceOverAction("Show thinking") { [weak self] in
                guard let self else { return }
                self.showText(self.session.streamReasoning, title: "Thinking")
            })
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard indexPath.section == 0 else { return }
        open(session.messages[indexPath.row])
    }

    /// A message's whole text (one from another computer may have come cut short).
    private func withFull(_ m: FCMessage, _ then: @escaping (FCMessage) -> Void) {
        guard m.cut else { return then(m) }
        announce("Getting the whole message")
        session.fullMessage(m) { [weak self] full, error in
            if let full { then(full) } else { self?.showMessage(error ?? "The whole message could not be brought over.") }
        }
    }

    private func open(_ m: FCMessage) {
        withFull(m) { [weak self] full in self?.showText(full.text, title: full.speaker) }
    }

    // MARK: What can be done to a message

    private func actions(for m: FCMessage) -> [UIAccessibilityCustomAction] {
        var list: [UIAccessibilityCustomAction] = [
            voiceOverAction("Copy") { [weak self] in
                self?.withFull(m) { full in
                    UIPasteboard.general.string = full.text
                    announce("Copied")
                }
            },
            voiceOverAction("Open") { [weak self] in self?.open(m) },
        ]
        if !m.reasoning.isEmpty {
            list.append(voiceOverAction("Show thinking") { [weak self] in self?.showText(m.reasoning, title: "Thinking") })
        }
        if m.codeBlockCount > 0 {
            list.append(voiceOverAction(m.codeBlockCount == 1 ? "Copy the code block" : "Copy the \(m.codeBlockCount) code blocks") {
                [weak self] in
                self?.withFull(m) { full in
                    UIPasteboard.general.string = full.codeBlocks
                    announce("Copied")
                }
            })
        }
        if canChange && m.kind == .user {
            list.append(voiceOverAction("Edit and send again") { [weak self] in self?.edit(m) })
        }
        if canChange && m.kind == .assistant {
            list.append(voiceOverAction("Regenerate") { [weak self] in
                guard let self else { return }
                if let local = self.local {
                    local.regenerate(from: m)
                } else {
                    self.remote?.edit("regenerate_from", message: m) { [weak self] error in
                        if let error { self?.showMessage(error) }
                    }
                }
            })
        }
        if !m.details.isEmpty {
            list.append(voiceOverAction("Details") { [weak self] in self?.showText(m.details, title: "Details") })
        }
        list.append(voiceOverAction("Share") { [weak self] in self?.share(m) })
        if canChange {
            list.append(voiceOverAction("Delete") { [weak self] in self?.delete(m, andAfter: false) })
            list.append(voiceOverAction("Delete this and everything after it") { [weak self] in self?.delete(m, andAfter: true) })
        }
        return list
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.section == 0 else { return nil }
        let m = session.messages[indexPath.row]
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            return UIMenu(children: self.actions(for: m).map { action in
                UIAction(title: action.name) { _ in _ = action.actionHandler?(action) }
            })
        })
    }

    private func edit(_ m: FCMessage) {
        if let remote {
            // There: it and what came after go; its text comes back here to edit.
            let go: () -> Void = { [weak self] in
                self?.withFull(m) { full in
                    remote.edit("truncate_from", message: full) { error in
                        guard let self else { return }
                        if let error {
                            self.showMessage(error)
                            return
                        }
                        self.inputView_.text = full.text
                        self.textViewDidChange(self.inputView_)
                        self.inputView_.becomeFirstResponder()
                        if full.attachmentCount > 0 { announce("Its attachments stay on \(remote.deviceName); attach them again") }
                    }
                }
            }
            if FCCore.confirmDeletes {
                confirm("Editing this message removes it and everything after it, on \(remote.deviceName).", yes: "Edit", action: go)
            } else {
                go()
            }
            return
        }
        guard let session = local else { return }
        let go = { [weak self] in
            guard let self else { return }
            self.attachments = session.attachments(of: m)
            self.updateAttachments()
            self.inputView_.text = session.takeBack(m)
            self.textViewDidChange(self.inputView_)
            self.inputView_.becomeFirstResponder()
        }
        if session.countToDelete(m, andAfter: true) > 1 && FCCore.confirmDeletes {
            confirm("Editing this message removes it and everything after it.", yes: "Edit", action: go)
        } else {
            go()
        }
    }

    private func delete(_ m: FCMessage, andAfter: Bool) {
        if let remote {
            if remote.running {
                showMessage("Stop the response before deleting messages.")
                return
            }
            let go = { [weak self] in
                remote.edit(andAfter ? "delete_after" : "delete", message: m) { error in
                    if let error { self?.showMessage(error) } else { announce("Deleted") }
                }
            }
            if FCCore.confirmDeletes {
                confirm(andAfter ? "Delete this message and everything after it?" : "Delete this message?", yes: "Delete", action: go)
            } else {
                go()
            }
            return
        }
        guard let session = local else { return }
        if session.running {
            showMessage("Stop the response before deleting messages.")
            return
        }
        let count = session.countToDelete(m, andAfter: andAfter)
        let go = {
            session.delete(m, andAfter: andAfter)
            announce(count == 1 ? "Deleted" : "Deleted \(count) messages")
        }
        if FCCore.confirmDeletes {
            confirm(count == 1 ? "Delete this message?" : "Delete these \(count) messages?", yes: "Delete", action: go)
        } else {
            go()
        }
    }

    private func share(_ m: FCMessage) {
        withFull(m) { [weak self] full in
            guard let self else { return }
            let sheet = UIActivityViewController(activityItems: [full.text], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = self.view
            self.present(sheet, animated: true)
        }
    }

    // MARK: Rotors: your messages, responses, errors

    private func rotors() -> [UIAccessibilityCustomRotor] {
        [rotor("Your messages") { $0.kind == .user },
         rotor("Responses") { $0.kind == .assistant },
         rotor("Errors") { $0.kind == .error }]
    }

    private func rotor(_ name: String, matching: @escaping (FCMessage) -> Bool) -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(name: name) { [weak self] predicate in
            guard let self else { return nil }
            let messages = self.session.messages
            var row = messages.count
            if let cell = predicate.currentItem.targetElement as? UITableViewCell,
               let path = self.tableView.indexPath(for: cell), path.section == 0 {
                row = path.row
            } else if predicate.searchDirection == .next {
                row = -1
            }
            let step = predicate.searchDirection == .next ? 1 : -1
            var i = row + step
            while i >= 0 && i < messages.count {
                if matching(messages[i]) {
                    let path = IndexPath(row: i, section: 0)
                    self.tableView.scrollToRow(at: path, at: .middle, animated: false)
                    self.tableView.layoutIfNeeded()
                    guard let cell = self.tableView.cellForRow(at: path) else { return nil }
                    return UIAccessibilityCustomRotorItemResult(targetElement: cell, targetRange: nil)
                }
                i += step
            }
            return nil
        }
    }

    // MARK: The session's reports

    private func isNearEnd() -> Bool {
        let visible = tableView.contentOffset.y + tableView.bounds.height
        return visible >= tableView.contentSize.height - 120
    }

    private func scrollToEnd(animated: Bool) {
        let streaming = showsStreamRow
        let section = streaming ? 1 : 0
        let rows = tableView.numberOfRows(inSection: section)
        guard rows > 0 else { return }
        tableView.scrollToRow(at: IndexPath(row: rows - 1, section: section), at: .bottom, animated: animated)
    }

    func sessionDidReloadMessages(_ session: FCConversationSource) {
        tableView.reloadData()
        updateStatus()
    }

    func session(_ session: FCConversationSource, didAppendMessageAt index: Int) {
        let follow = isNearEnd()
        tableView.reloadData()
        if follow { scrollToEnd(animated: true) }
        updateStatus()
    }

    func sessionStreamDidChange(_ session: FCConversationSource) {
        // Deltas come fast: the row is redrawn a few times a second at most.
        guard !streamUpdatePending else { return }
        streamUpdatePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.streamUpdatePending = false
            let follow = self.isNearEnd()
            let shown = self.tableView.numberOfRows(inSection: 1)
            if shown != (self.showsStreamRow ? 1 : 0) {
                self.tableView.reloadSections(IndexSet(integer: 1), with: .none)
            } else if shown == 1, let cell = self.tableView.cellForRow(at: IndexPath(row: 0, section: 1)) {
                self.configureStreamCell(cell)
                UIView.performWithoutAnimation {
                    self.tableView.beginUpdates()
                    self.tableView.endUpdates()
                }
            }
            if follow { self.scrollToEnd(animated: false) }
            self.updateRunning()
        }
    }

    func session(_ session: FCConversationSource, statusDidChange status: String) {
        updateStatus()
        updateRunning()
    }

    func session(_ session: FCConversationSource, didFinishWith outcome: FCOutcome, error: String, responseText: String) {
        updateRunning()
        updateStatus()
        // The events (Settings > Sounds and Speech) sound and speak the ending.
        tableView.reloadSections(IndexSet(integer: 1), with: .none)
    }

    func sessionTitleDidChange(_ session: FCConversationSource) {
        title = session.title
    }

    // MARK: Approvals, questions and plans

    func session(_ session: FCConversationSource, show prompt: FCPrompt, answer: @escaping (FCPromptAnswer) -> Void) {
        let done: (FCPromptAnswer) -> Void = { [weak self] a in
            self?.openPrompt = nil
            answer(a)
        }
        let shown: UIViewController
        switch prompt.kind {
        case .questions:
            let vc = QuestionsViewController(prompt: prompt, done: done)
            shown = UINavigationController(rootViewController: vc)
        case .plan:
            let vc = PlanViewController(prompt: prompt, done: done)
            shown = UINavigationController(rootViewController: vc)
        default:
            let alert = UIAlertController(title: prompt.title, message: prompt.question + "\n\n" + prompt.what,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: prompt.yesLabel, style: .default) { _ in
                let a = FCPromptAnswer()
                a.allow = true
                done(a)
            })
            if !prompt.allLabel.isEmpty {
                alert.addAction(UIAlertAction(title: prompt.allLabel, style: .default) { _ in
                    let a = FCPromptAnswer()
                    a.allow = true
                    a.all = true
                    done(a)
                })
            }
            alert.addAction(UIAlertAction(title: prompt.noLabel, style: .cancel) { _ in done(FCPromptAnswer()) })
            shown = alert
        }
        openPrompt = (prompt, shown)
        announce(prompt.kind == .approve ? prompt.question : prompt.asker + " is asking")
        // Over whatever is showing (a message being read, say).
        var top: UIViewController = self
        while let next = top.presentedViewController { top = next }
        top.present(shown, animated: true)
    }

    func session(_ session: FCConversationSource, promptWasAnsweredElsewhere prompt: FCPrompt) {
        guard let (open, shown) = openPrompt, open === prompt else { return }
        openPrompt = nil
        shown.dismiss(animated: true)
        announce("Answered on the other computer")
    }
}

/// Instructions (a system prompt) to edit, with a way back to the default.
final class PromptEditorViewController: UIViewController {
    private let explanation: String
    private let initial: String
    private let resetTitle: String?
    private let done: (String, Bool) -> Void
    private let textView = UITextView()

    init(title: String, explanation: String, text: String, resetTitle: String?, done: @escaping (String, Bool) -> Void) {
        self.explanation = explanation
        self.initial = text
        self.resetTitle = resetTitle
        self.done = done
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let label = UILabel()
        label.text = explanation
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        textView.text = initial
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.accessibilityLabel = title
        textView.layer.borderColor = UIColor.separator.cgColor
        textView.layer.borderWidth = 1
        textView.layer.cornerRadius = 8
        let stack = UIStackView(arrangedSubviews: [label, textView])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
        ])
        var items = [UIBarButtonItem(barButtonSystemItem: .save, target: self, action: #selector(save))]
        if let resetTitle {
            items.append(UIBarButtonItem(title: resetTitle, primaryAction: UIAction { [weak self] _ in
                self?.done("", true)
                self?.navigationController?.popViewController(animated: true)
            }))
        }
        navigationItem.rightBarButtonItems = items
    }

    @objc private func save() {
        done(textView.text ?? "", false)
        navigationController?.popViewController(animated: true)
    }
}
