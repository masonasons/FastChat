import UIKit

/// Remote sessions: signing in to Brynify, then your computers. Choosing one
/// lists its conversations.
final class RemoteViewController: UITableViewController, UITextFieldDelegate {
    private var devices: [FCDevice] = []
    private var loadError: String?
    private var loading = false
    private var stale = false  // the list being fetched was asked for before a computer was removed
    private let userField = UITextField()
    private let passwordField = UITextField()
    private var timer: Timer?

    init() {
        super.init(style: .insetGrouped)
        title = "Remote sessions"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        userField.placeholder = "Username or email"
        userField.accessibilityLabel = "Username or email"
        userField.autocapitalizationType = .none
        userField.autocorrectionType = .no
        userField.textContentType = .username
        userField.returnKeyType = .next
        userField.delegate = self
        passwordField.placeholder = "Password"
        passwordField.accessibilityLabel = "Password"
        passwordField.isSecureTextEntry = true
        passwordField.textContentType = .password
        passwordField.returnKeyType = .go
        passwordField.delegate = self
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(refresh), for: .valueChanged)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        showState()
        // The computers come and go: kept current while this is in front.
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    private func showState() {
        if FCRemote.signedIn {
            userField.text = ""
            passwordField.text = ""
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                image: UIImage(systemName: "arrow.clockwise"), style: .plain, target: self, action: #selector(refresh))
            navigationItem.rightBarButtonItem?.accessibilityLabel = "Refresh"
            refresh()
        } else {
            navigationItem.rightBarButtonItem = nil
            devices = []
            if userField.text?.isEmpty ?? true { userField.text = FCRemote.username }
        }
        tableView.reloadData()
    }

    @objc private func refresh() {
        guard FCRemote.signedIn, !loading else {
            refreshControl?.endRefreshing()
            return
        }
        loading = true
        FCRemote.devices { [weak self] devices, error, signedOut in
            guard let self else { return }
            self.loading = false
            self.refreshControl?.endRefreshing()
            if self.stale {
                self.stale = false
                if !signedOut {
                    self.refresh()
                    return
                }
            }
            if signedOut {
                self.showMessage(error ?? "Sign in again.", title: "Remote sessions")
                self.showState()
                return
            }
            self.devices = devices
            self.loadError = error
            self.tableView.reloadData()
        }
    }

    // MARK: Signing in

    private func signIn() {
        let user = (userField.text ?? "").trimmingCharacters(in: .whitespaces)
        let password = passwordField.text ?? ""
        guard !user.isEmpty, !password.isEmpty else {
            showMessage("Enter your Brynify username (or email) and password.", title: "Sign in")
            return
        }
        announce("Signing in")
        view.endEditing(true)
        FCRemote.signIn(as: user, password: password) { [weak self] error in
            guard let self else { return }
            if let error {
                self.showMessage("You are not signed in. " + error, title: "Sign in")
                return
            }
            announce("Signed in as " + FCRemote.username)
            self.showState()
        }
    }

    private func signOut() {
        confirm("Sign out of Brynify on this phone?", yes: "Sign out") { [weak self] in
            FCRemote.signOut()
            announce("Signed out")
            self?.showState()
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === userField {
            passwordField.becomeFirstResponder()
        } else {
            signIn()
        }
        return true
    }

    // MARK: Removing a computer

    /// Swiping a computer (VoiceOver's actions have it too). One another
    /// account shares is theirs to stop sharing.
    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard FCRemote.signedIn, indexPath.section == 0, indexPath.row < devices.count,
              !devices[indexPath.row].shared else { return nil }
        let device = devices[indexPath.row]
        let remove = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, done in
            done(false)  // the row goes when the list comes back without it
            self?.remove(device)
        }
        let actions = UISwipeActionsConfiguration(actions: [remove])
        actions.performsFirstActionWithFullSwipe = false
        return actions
    }

    private func remove(_ device: FCDevice) {
        confirm("Remove \(device.name) from your computers? FastChat there is signed out of Brynify. Its conversations stay on it. To have it back, sign in on it again.",
                yes: "Remove") { [weak self] in
            FCRemote.removeDevice(device.identifier) { error in
                guard let self else { return }
                if let error {
                    self.showMessage("\(device.name) was not removed: " + error, title: "Remote sessions")
                    return
                }
                announce("Removed " + device.name)
                self.devices.removeAll { !$0.shared && $0.identifier == device.identifier }
                self.tableView.reloadData()
                self.stale = self.loading
                self.refresh()
            }
        }
    }

    // MARK: Rows

    private enum SignedOutRow: Int, CaseIterable { case user, password, signIn, register }

    override func numberOfSections(in tableView: UITableView) -> Int { FCRemote.signedIn ? 2 : 1 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if !FCRemote.signedIn { return "Brynify account" }
        return section == 0 ? "Your computers, and those shared with you" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if !FCRemote.signedIn {
            return "Sign in with the Brynify account your computers are signed in to, to see their conversations, write in them, stop responses, and answer approvals and questions."
        }
        if section == 0 {
            return "FastChat must be running on a computer, signed in, and letting your other computers in, to be reached."
        }
        return "Signed in as " + FCRemote.username + "."
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if !FCRemote.signedIn { return SignedOutRow.allCases.count }
        return section == 0 ? max(devices.count, 1) : 1
    }

    private func fieldCell(_ field: UITextField) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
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

    private func buttonCell(_ title: String, destructive: Bool = false, link: Bool = false) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.text = title
        content.textProperties.color = destructive ? .systemRed : .tintColor
        cell.contentConfiguration = content
        cell.accessibilityTraits = link ? .link : .button
        return cell
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if !FCRemote.signedIn {
            switch SignedOutRow(rawValue: indexPath.row)! {
            case .user: return fieldCell(userField)
            case .password: return fieldCell(passwordField)
            case .signIn: return buttonCell("Sign in")
            case .register: return buttonCell("Create an account", link: true)
            }
        }
        if indexPath.section == 1 { return buttonCell("Sign out", destructive: true) }
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = .secondaryLabel
        if devices.isEmpty {
            content.text = loading ? "Loading" : (loadError.map { "Could not list your computers: " + $0 }
                ?? "None yet. Sign in to FastChat with this account on your computers.")
            content.textProperties.numberOfLines = 0
            cell.selectionStyle = .none
        } else {
            let d = devices[indexPath.row]
            content.text = d.name
            var detail = [d.platform].filter { !$0.isEmpty }
            if d.shared { detail.append("shared by \(d.owner)" + (d.watchOnly ? ", watch only" : "")) }
            detail.append(d.online ? "online" : "offline" + (d.lastSeen.isEmpty ? "" : ", last seen " + d.lastSeen))
            content.secondaryText = detail.joined(separator: ", ")
            cell.accessoryType = d.online ? .disclosureIndicator : .none
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if !FCRemote.signedIn {
            switch SignedOutRow(rawValue: indexPath.row)! {
            case .signIn: signIn()
            case .register: if let url = URL(string: FCRemote.registerUrl) { UIApplication.shared.open(url) }
            default: break
            }
            return
        }
        if indexPath.section == 1 {
            signOut()
            return
        }
        guard indexPath.row < devices.count else { return }
        let d = devices[indexPath.row]
        if !d.online {
            showMessage("\(d.name) is offline. FastChat must be running there, signed in, and letting your other computers in.")
            return
        }
        navigationController?.pushViewController(RemoteConversationsViewController(device: d), animated: true)
    }
}

/// The conversations on one of your computers.
final class RemoteConversationsViewController: UITableViewController {
    private let device: FCDevice
    private var conversations: [FCRemoteConversation] = []
    private var loadError: String?
    private var loading = false
    private var timer: Timer?

    init(device: FCDevice) {
        self.device = device
        super.init(style: .plain)
        title = device.name
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(refresh), for: .valueChanged)
        let refreshButton = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"), style: .plain, target: self, action: #selector(refresh))
        refreshButton.accessibilityLabel = "Refresh"
        var items = [refreshButton]
        if !device.watchOnly {
            let new = UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"), style: .plain,
                                      target: self, action: #selector(newConversation))
            new.accessibilityLabel = "New conversation"
            items.insert(new, at: 0)
        }
        navigationItem.rightBarButtonItems = items
    }

    @objc private func newConversation() {
        let vc = NewRemoteConversationViewController(device: device) { [weak self] id, title in
            guard let self, let nav = self.navigationController else { return }
            let session = FCRemoteSession(device: self.device, conversation: id, title: title)
            // Back from it comes to this list, not the form.
            var stack = nav.viewControllers
            stack.removeLast()
            stack.append(ChatViewController(session: session))
            nav.setViewControllers(stack, animated: true)
        }
        navigationController?.pushViewController(vc, animated: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    @objc private func refresh() {
        guard !loading else { return }
        loading = true
        FCRemote.conversations(on: device) { [weak self] conversations, error in
            guard let self else { return }
            self.loading = false
            self.refreshControl?.endRefreshing()
            self.loadError = error
            if error == nil { self.conversations = conversations }
            self.tableView.reloadData()
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(conversations.count, 1)
    }

    private func detail(_ c: FCRemoteConversation) -> String {
        var parts = [c.typeName]
        if !c.model.isEmpty { parts.append(c.model) }
        if c.waiting { parts.append("waiting for an answer") } else if c.busy { parts.append("responding") }
        parts.append(c.updated)
        parts.append(c.messageCount == 1 ? "1 message" : "\(c.messageCount) messages")
        return parts.joined(separator: ", ")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = .secondaryLabel
        if conversations.isEmpty {
            content.text = loadError.map { device.name + " did not answer: " + $0 }
                ?? (loading ? "Loading" : device.name + " has no conversations yet.")
            content.textProperties.numberOfLines = 0
            cell.selectionStyle = .none
        } else {
            let c = conversations[indexPath.row]
            content.text = (c.pinned ? "Pinned: " : "") + c.title
            content.secondaryText = detail(c)
            content.secondaryTextProperties.numberOfLines = 0
            cell.accessoryType = .disclosureIndicator
            if !device.watchOnly {
                cell.accessibilityCustomActions = [
                    voiceOverAction("Rename") { [weak self] in self?.rename(c) },
                    voiceOverAction(c.pinned ? "Unpin" : "Pin") { [weak self] in self?.togglePin(c) },
                    voiceOverAction("Delete") { [weak self] in self?.delete(c) },
                ]
            }
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !device.watchOnly, indexPath.row < conversations.count else { return nil }
        let c = conversations[indexPath.row]
        return UISwipeActionsConfiguration(actions: [
            UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
                self?.delete(c)
                done(true)
            },
            UIContextualAction(style: .normal, title: c.pinned ? "Unpin" : "Pin") { [weak self] _, _, done in
                self?.togglePin(c)
                done(true)
            },
        ])
    }

    private func finished(_ said: String) -> (String?) -> Void {
        { [weak self] error in
            if let error { self?.showMessage(error) } else { announce(said) }
            self?.refresh()
        }
    }

    private func rename(_ c: FCRemoteConversation) {
        askText("Rename", initial: c.hasTitle ? c.title : "", placeholder: "Title", done: "Rename") { [weak self] title in
            guard let self else { return }
            FCRemote.renameConversation(c.identifier, on: self.device, to: title, completion: self.finished("Renamed"))
        }
    }

    private func togglePin(_ c: FCRemoteConversation) {
        FCRemote.setConversation(c.identifier, on: device, pinned: !c.pinned, completion: finished(c.pinned ? "Unpinned" : "Pinned"))
    }

    private func delete(_ c: FCRemoteConversation) {
        confirm("Delete \(c.title) on \(device.name)?", yes: "Delete") { [weak self] in
            guard let self else { return }
            FCRemote.deleteConversation(c.identifier, on: self.device, completion: self.finished("Deleted"))
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < conversations.count else { return }
        let c = conversations[indexPath.row]
        let session = FCRemoteSession(device: device, conversation: c.identifier, title: c.hasTitle ? c.title : "")
        navigationController?.pushViewController(ChatViewController(session: session), animated: true)
    }
}
