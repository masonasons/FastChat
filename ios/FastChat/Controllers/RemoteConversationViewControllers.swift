import UIKit

/// The models of one of your computers (or a computer shared with you), by
/// provider, to choose one there.
final class RemoteModelPickerViewController: UITableViewController, UISearchResultsUpdating {
    typealias Chosen = (_ provider: String, _ model: String) -> Void

    private struct Section {
        let provider: FCRemoteProvider
        var models: [FCModel] = []
        var error: String?
        var loading = true
    }

    private let device: FCDevice
    private let allowDefault: Bool
    private let selectedProvider: String
    private let selectedModel: String
    private let chosen: Chosen
    private var sections: [Section] = []
    private var defaultModel = ""
    private var loadError: String?
    private var loading = true
    private var filter = ""
    private let search = UISearchController(searchResultsController: nil)

    init(device: FCDevice, allowDefault: Bool, selectedProvider: String, selectedModel: String, chosen: @escaping Chosen) {
        self.device = device
        self.allowDefault = allowDefault
        self.selectedProvider = selectedProvider
        self.selectedModel = selectedModel
        self.chosen = chosen
        super.init(style: .insetGrouped)
        title = "Models on \(device.name)"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Search models"
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        FCRemote.providers(on: device) { [weak self] providers, defaultModel, _, error in
            guard let self else { return }
            self.loading = false
            self.loadError = error
            self.defaultModel = defaultModel
            self.sections = providers.map { Section(provider: $0) }
            self.tableView.reloadData()
            for p in providers {
                FCRemote.models(on: self.device, provider: p.identifier) { [weak self] models, error in
                    guard let self, let i = self.sections.firstIndex(where: { $0.provider.identifier == p.identifier }) else { return }
                    self.sections[i].models = models
                    self.sections[i].error = error
                    self.sections[i].loading = false
                    self.tableView.reloadData()
                }
            }
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        filter = searchController.searchBar.text?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        tableView.reloadData()
    }

    private func visible(_ s: Section) -> [FCModel] {
        guard !filter.isEmpty else { return s.models }
        return s.models.filter { $0.name.lowercased().contains(filter) || $0.identifier.lowercased().contains(filter) }
    }

    private var offset: Int { allowDefault ? 1 : 0 }

    override func numberOfSections(in tableView: UITableView) -> Int {
        loading || loadError != nil ? 1 : sections.count + offset
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if loading || loadError != nil || section < offset { return nil }
        return sections[section - offset].provider.name
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if loading || loadError != nil || section < offset { return 1 }
        let s = sections[section - offset]
        return s.loading || s.error != nil ? 1 : visible(s).count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 0
        if loading {
            content.text = "Asking \(device.name)"
            cell.selectionStyle = .none
        } else if let loadError {
            content.text = "\(device.name) did not answer"
            content.secondaryText = loadError
            cell.selectionStyle = .none
        } else if indexPath.section < offset {
            content.text = "Its default model"
            content.secondaryText = defaultModel
            if selectedProvider.isEmpty { cell.accessoryType = .checkmark }
        } else {
            let s = sections[indexPath.section - offset]
            if s.loading {
                content.text = "Loading the models"
                cell.selectionStyle = .none
            } else if let error = s.error {
                content.text = "The models could not be listed"
                content.secondaryText = error
                cell.selectionStyle = .none
            } else {
                let m = visible(s)[indexPath.row]
                content.text = m.name
                if m.name != m.identifier { content.secondaryText = m.identifier }
                if s.provider.identifier == selectedProvider && m.identifier == selectedModel { cell.accessoryType = .checkmark }
            }
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !loading, loadError == nil else { return }
        if indexPath.section < offset {
            chosen("", "")
        } else {
            let s = sections[indexPath.section - offset]
            guard !s.loading, s.error == nil else { return }
            chosen(s.provider.identifier, visible(s)[indexPath.row].identifier)
        }
        navigationController?.popViewController(animated: true)
    }
}

/// A conversation on another computer: its settings there.
final class RemoteConversationSettingsViewController: UITableViewController {
    private let session: FCRemoteSession

    private enum Row { case model, effort, permission, instructions, temperature, maxTokens, webTools }
    private let rows: [Row] = [.model, .effort, .permission, .instructions, .temperature, .maxTokens, .webTools]

    init(session: FCRemoteSession) {
        self.session = session
        super.init(style: .insetGrouped)
        title = "Conversation settings"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        session.hasDetails ? "Changed on \(session.deviceName), where the conversation is." : "Waiting to hear from \(session.deviceName)."
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    private func text(for row: Row) -> (String, String) {
        switch row {
        case .model:
            return ("Model", session.providerIdentifier.isEmpty ? "Its computer's default" : session.modelName)
        case .effort:
            let e = session.reasoningEffort
            return ("Reasoning effort", e.isEmpty ? "Default (\(session.effortDefault))" : SettingNames.efforts[e] ?? e)
        case .permission:
            let label = session.permissions.first { $0.key == session.permission }?.label
            return ("Permission mode", label ?? (session.permission.isEmpty ? "Default" : session.permission))
        case .instructions:
            guard let own = session.systemPrompt else { return ("Instructions", "Default") }
            return ("Instructions", own.isEmpty ? "None" : own)
        case .temperature:
            return ("Temperature", session.temperature.map { String(format: "%.2g", $0.doubleValue) } ?? "Default")
        case .maxTokens:
            return ("Longest response (tokens)", session.maxTokens.map { "\($0.intValue)" } ?? "Default")
        case .webTools:
            return ("Search the web and read pages", SettingNames.onOff(session.webTools, general: session.defaultWebTools))
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let (title, value) = text(for: rows[indexPath.row])
        var content = UIListContentConfiguration.subtitleCell()
        content.text = title
        content.secondaryText = value
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 2
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    private func change(_ changes: [String: Any], said: String) {
        session.change(changes) { [weak self] error in
            if let error {
                self?.showMessage(error)
            } else {
                announce(said)
                // The next watch brings what it is now.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.tableView.reloadData() }
            }
        }
    }

    private func number(_ title: String, _ value: NSNumber?, hint: String, parse: @escaping (String) -> NSNumber?, key: String) {
        let alert = UIAlertController(title: title, message: hint, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = value?.stringValue ?? ""
            field.keyboardType = .decimalPad
            field.placeholder = "Default"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Default", style: .default) { [weak self] _ in
            self?.change([key: NSNull()], said: "\(title) set to the default")
        })
        alert.addAction(UIAlertAction(title: "Set", style: .default) { [weak self] _ in
            let typed = (alert.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespaces)
            if typed.isEmpty {
                self?.change([key: NSNull()], said: "\(title) set to the default")
            } else if let n = parse(typed) {
                self?.change([key: n], said: "\(title) changed")
            } else {
                self?.showMessage("That is not a number FastChat can use here.")
            }
        })
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard session.hasDetails else {
            showMessage("Waiting to hear from \(session.deviceName).")
            return
        }
        let session = self.session
        switch rows[indexPath.row] {
        case .model:
            let picker = RemoteModelPickerViewController(device: session.device, allowDefault: true,
                                                         selectedProvider: session.providerIdentifier,
                                                         selectedModel: session.modelIdentifier) { [weak self] provider, model in
                self?.change(["provider": provider, "model": model], said: "Model changed")
            }
            navigationController?.pushViewController(picker, animated: true)
        case .effort:
            let keys = [""] + session.effortChoices
            if keys.count == 1 {
                showMessage("This conversation's model takes no reasoning effort setting.")
                return
            }
            let picker = ChoiceViewController(
                title: "Reasoning effort",
                options: keys.map { $0.isEmpty ? "Default (\(session.effortDefault))" : SettingNames.efforts[$0] ?? $0 },
                selected: keys.firstIndex(of: session.reasoningEffort) ?? 0) { [weak self] i in
                self?.change(["effort": keys[i]], said: "Reasoning effort changed")
            }
            navigationController?.pushViewController(picker, animated: true)
        case .permission:
            let choices = session.permissions
            if choices.isEmpty {
                showMessage("This conversation has no permission modes.")
                return
            }
            let picker = ChoiceViewController(title: "Permission mode", options: choices.map { $0.label },
                                              selected: choices.firstIndex { $0.key == session.permission } ?? 0,
                                              footer: "What it may do on \(session.deviceName) without asking.") { [weak self] i in
                self?.change(["permission": choices[i].key], said: "Permission mode changed")
            }
            navigationController?.pushViewController(picker, animated: true)
        case .instructions:
            let editor = PromptEditorViewController(
                title: "Instructions",
                explanation: "What the model is told before this conversation, on \(session.deviceName).",
                text: session.systemPrompt ?? session.defaultSystemPrompt,
                resetTitle: "Use the general instructions") { [weak self] text, reset in
                self?.change(["system_prompt": reset ? NSNull() : text], said: "Instructions changed")
            }
            navigationController?.pushViewController(editor, animated: true)
        case .temperature:
            number("Temperature", session.temperature, hint: "From 0 (focused) to 2 (varied). Empty for the default.",
                   parse: { Double($0.replacingOccurrences(of: ",", with: ".")).flatMap { (0...2).contains($0) ? NSNumber(value: $0) : nil } },
                   key: "temperature")
        case .maxTokens:
            number("Longest response", session.maxTokens, hint: "The most tokens a response may have. Empty for the default.",
                   parse: { Int($0).flatMap { $0 > 0 ? NSNumber(value: $0) : nil } }, key: "max_tokens")
        case .webTools:
            let value = session.webTools
            let picker = ChoiceViewController(title: "Search the web",
                                              options: ["Default (\(session.defaultWebTools ? "on" : "off"))", "On", "Off"],
                                              selected: value == nil ? 0 : (value!.boolValue ? 1 : 2)) { [weak self] i in
                self?.change(["web_tools": i == 0 ? NSNull() : NSNumber(value: i == 1)], said: "Web search changed")
            }
            navigationController?.pushViewController(picker, animated: true)
        }
    }
}

/// A new conversation on another computer: a chat, code in a folder there, or
/// computer use, with any of its models.
final class NewRemoteConversationViewController: UITableViewController, UITextFieldDelegate {
    private let device: FCDevice
    private let opened: (Int64, String) -> Void
    private let types = [("chat", "Chat"), ("code", "Code, in a folder there"), ("computer", "Computer use")]
    private var type = 0
    private let titleField = UITextField()
    private let folderField = UITextField()
    private var provider = ""
    private var model = ""
    private var modelName = "Its default model"
    private var creating = false

    init(device: FCDevice, opened: @escaping (Int64, String) -> Void) {
        self.device = device
        self.opened = opened
        super.init(style: .insetGrouped)
        title = "New conversation"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        titleField.placeholder = "Title (optional)"
        titleField.accessibilityLabel = "Title, optional"
        titleField.delegate = self
        folderField.placeholder = "Folder on \(device.name)"
        folderField.accessibilityLabel = "Folder on \(device.name)"
        folderField.autocapitalizationType = .none
        folderField.autocorrectionType = .no
        folderField.delegate = self
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Start", style: .done, target: self, action: #selector(create))
        // Where its code conversations start, as a hint for the folder.
        FCRemote.providers(on: device) { [weak self] _, defaultModel, codeFolder, _ in
            guard let self else { return }
            if !codeFolder.isEmpty { self.folderField.placeholder = "Folder (in \(codeFolder), or a full path)" }
            if !defaultModel.isEmpty && self.provider.isEmpty { self.modelName = "Its default model (\(defaultModel))" }
            self.tableView.reloadData()
        }
    }

    private var isCode: Bool { types[type].0 == "code" }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["Kind", nil, "Model"][section]
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        [types.count, isCode ? 2 : 1, 1][section]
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

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch indexPath.section {
        case 0:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = types[indexPath.row].1
            cell.contentConfiguration = content
            if indexPath.row == type {
                cell.accessoryType = .checkmark
                cell.accessibilityTraits.insert(.selected)
            }
            return cell
        case 1:
            return fieldCell(indexPath.row == 0 ? titleField : folderField)
        default:
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            var content = UIListContentConfiguration.subtitleCell()
            content.text = "Model"
            content.secondaryText = modelName
            content.secondaryTextProperties.color = .secondaryLabel
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 0:
            type = indexPath.row
            tableView.reloadData()
        case 2:
            let picker = RemoteModelPickerViewController(device: device, allowDefault: true, selectedProvider: provider,
                                                         selectedModel: model) { [weak self] provider, model in
                guard let self else { return }
                self.provider = provider
                self.model = model
                self.modelName = provider.isEmpty ? "Its default model" : model
                self.tableView.reloadData()
            }
            navigationController?.pushViewController(picker, animated: true)
        default:
            break
        }
    }

    @objc private func create() {
        guard !creating else { return }
        let folder = (folderField.text ?? "").trimmingCharacters(in: .whitespaces)
        if isCode && folder.isEmpty {
            showMessage("Say which folder on \(device.name) to work in.")
            return
        }
        creating = true
        announce("Starting it on \(device.name)")
        let title = (titleField.text ?? "").trimmingCharacters(in: .whitespaces)
        FCRemote.newConversation(on: device, type: types[type].0, title: title, folder: isCode ? folder : "",
                                 provider: provider, model: model) { [weak self] id, error in
            guard let self else { return }
            self.creating = false
            if let error {
                self.showMessage(error)
                return
            }
            self.opened(id, title)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
