import UIKit

/// The providers added, and adding one.
final class ProvidersViewController: UITableViewController {
    private var providers: [FCProvider] = []

    init() {
        super.init(style: .insetGrouped)
        title = "Providers"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(add))
        navigationItem.rightBarButtonItem?.accessibilityLabel = "Add a provider"
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        providers = FCCore.providers()
        tableView.reloadData()
    }

    @objc private func add() {
        navigationController?.pushViewController(ProviderKindsViewController(), animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(providers.count, 1)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        if providers.isEmpty {
            content.text = "Add a provider"
            content.secondaryText = "OpenRouter, OpenAI, Anthropic, Gemini, Ollama and more"
            content.textProperties.color = .tintColor
            cell.contentConfiguration = content
            return cell
        }
        let p = providers[indexPath.row]
        let isDefault = p.identifier == FCCore.defaultProviderIdentifier()
        content.text = p.name + (isDefault ? " (default)" : "")
        content.secondaryText = p.kindName + (p.enabled ? "" : ", off")
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityCustomActions = [
            voiceOverAction("Delete") { [weak self] in self?.delete(p) },
        ]
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if providers.isEmpty {
            add()
        } else {
            navigationController?.pushViewController(ProviderEditViewController(provider: providers[indexPath.row]), animated: true)
        }
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !providers.isEmpty else { return nil }
        let p = providers[indexPath.row]
        return UISwipeActionsConfiguration(actions: [
            UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
                self?.delete(p)
                done(true)
            },
        ])
    }

    private func delete(_ p: FCProvider) {
        confirm("Delete \(p.name)?", yes: "Delete") { [weak self] in
            FCCore.deleteProvider(withIdentifier: p.identifier)
            self?.providers = FCCore.providers()
            self?.tableView.reloadData()
            announce("Deleted")
        }
    }
}

/// The kinds of provider, to add one.
final class ProviderKindsViewController: UITableViewController {
    private let kinds = FCCore.providerKinds()

    init() {
        super.init(style: .insetGrouped)
        title = "Add a provider"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { kinds.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let k = kinds[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = k.name
        content.secondaryText = k.summary
        content.secondaryTextProperties.numberOfLines = 0
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let k = kinds[indexPath.row]
        let p = FCProvider()
        p.kind = k.key
        p.name = k.name
        let edit = ProviderEditViewController(provider: p)
        // Back from adding it goes to the providers, not this list.
        guard let nav = navigationController else { return }
        var stack = nav.viewControllers
        stack.removeLast()
        stack.append(edit)
        nav.setViewControllers(stack, animated: true)
    }
}

/// A provider's name, key, address and default model; Test asks it to say hello.
final class ProviderEditViewController: UITableViewController, UITextFieldDelegate {
    private let provider: FCProvider
    private let isNew: Bool
    private let kind: FCProviderKind?
    private let nameField = UITextField()
    private let keyField = UITextField()
    private let urlField = UITextField()
    private let enabledSwitch = UISwitch()

    private enum Row { case name, key, getKey, address, model, enabled, test }
    private var rows: [[Row]] = []

    init(provider: FCProvider) {
        self.provider = provider.copy() as! FCProvider
        self.isNew = provider.identifier.isEmpty
        self.kind = FCCore.providerKind(forKey: provider.kind)
        super.init(style: .insetGrouped)
        title = isNew ? (kind?.name ?? "Provider") : provider.name
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save, target: self, action: #selector(save))

        func setUp(_ field: UITextField, _ label: String, _ text: String, placeholder: String) {
            field.text = text
            field.placeholder = placeholder
            field.accessibilityLabel = label
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing
            field.delegate = self
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
        }
        setUp(nameField, "Name", provider.name, placeholder: kind?.name ?? "Name")
        nameField.autocapitalizationType = .words
        setUp(keyField, "API key", provider.apiKey, placeholder: kind?.needsApiKey == true ? "Required" : "Optional")
        keyField.isSecureTextEntry = true
        keyField.textContentType = .password
        setUp(urlField, "Address", provider.baseUrl, placeholder: kind?.defaultBaseUrl ?? "")
        urlField.keyboardType = .URL
        enabledSwitch.isOn = provider.enabled
        enabledSwitch.accessibilityLabel = "On"

        var first: [Row] = [.name, .key]
        if let url = kind?.keyPageUrl, !url.isEmpty { first.append(.getKey) }
        rows = [first, [.address, .model, .enabled], [.test]]
    }

    override func numberOfSections(in tableView: UITableView) -> Int { rows.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows[section].count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0: return kind?.summary
        case 1: return "Leave the address empty for \(kind?.name ?? "the service")'s own."
        default: return nil
        }
    }

    private func fieldCell(_ label: String, _ field: UITextField) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        let title = UILabel()
        title.text = label
        title.font = .preferredFont(forTextStyle: .body)
        title.isAccessibilityElement = false
        title.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [title, field])
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.bottomAnchor),
        ])
        cell.selectionStyle = .none
        return cell
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch rows[indexPath.section][indexPath.row] {
        case .name: return fieldCell("Name", nameField)
        case .key: return fieldCell("API key", keyField)
        case .address: return fieldCell("Address", urlField)
        case .getKey:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = "Get a key"
            content.textProperties.color = .tintColor
            cell.contentConfiguration = content
            cell.accessibilityTraits = .link
            return cell
        case .model:
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            var content = UIListContentConfiguration.valueCell()
            content.text = "Default model"
            content.secondaryText = provider.defaultModel.isEmpty ? "The service's own" : provider.defaultModel
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            return cell
        case .enabled:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = "On"
            cell.contentConfiguration = content
            cell.accessoryView = enabledSwitch
            cell.selectionStyle = .none
            return cell
        case .test:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = "Test"
            content.textProperties.color = .tintColor
            cell.contentConfiguration = content
            cell.accessibilityTraits = .button
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch rows[indexPath.section][indexPath.row] {
        case .getKey:
            if let url = URL(string: kind?.keyPageUrl ?? "") { UIApplication.shared.open(url) }
        case .model:
            chooseModel()
        case .test:
            test()
        default:
            break
        }
    }

    private func collect() {
        provider.name = (nameField.text ?? "").trimmingCharacters(in: .whitespaces)
        if provider.name.isEmpty { provider.name = kind?.name ?? provider.kind }
        provider.apiKey = (keyField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        provider.baseUrl = (urlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        provider.enabled = enabledSwitch.isOn
    }

    private func chooseModel() {
        collect()
        // The models are listed with what is typed here.
        FCCore.save(provider)
        let picker = ModelPickerViewController(onlyProvider: provider.identifier, selectedModel: provider.defaultModel) {
            [weak self] _, model in
            guard let self else { return }
            self.provider.defaultModel = model
            FCCore.save(self.provider)
            self.tableView.reloadData()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func test() {
        collect()
        if kind?.needsApiKey == true && provider.apiKey.isEmpty {
            showMessage("Enter the API key first.")
            return
        }
        announce("Testing")
        FCCore.testProvider(provider, model: provider.defaultModel) { [weak self] reply, error in
            if let reply {
                self?.showMessage("It works. The model said: \(reply)", title: "Test")
            } else {
                self?.showMessage(error ?? "It did not answer.", title: "Test failed")
            }
        }
    }

    @objc private func save() {
        collect()
        if kind?.needsApiKey == true && provider.apiKey.isEmpty {
            showMessage("Enter the API key.")
            return
        }
        FCCore.save(provider)
        navigationController?.popViewController(animated: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
