import UIKit

/// FastChat's settings: providers, the default model, the instructions every
/// chat starts with, and how it behaves.
final class SettingsViewController: UITableViewController {
    private enum Row {
        case providers, defaultModel, instructions, sounds, speech, events
        case toggle(String, () -> Bool, (Bool) -> Void)
        case about
    }

    private var sections: [(String?, [Row])] = []

    init() {
        super.init(style: .insetGrouped)
        title = "Settings"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        sections = [
            ("AI", [.providers, .defaultModel, .instructions]),
            ("Chats", [
                .toggle("Search the web and read pages", { FCCore.webTools }, { FCCore.webTools = $0 }),
                .toggle("Name conversations automatically", { FCCore.autoTitle }, { FCCore.autoTitle = $0 }),
                .toggle("Ask before deleting", { FCCore.confirmDeletes }, { FCCore.confirmDeletes = $0 }),
            ]),
            ("Sounds and speech", [.sounds, .speech, .events]),
            (nil, [.about]),
        ]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].0 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].1.count }

    private func defaultModelText() -> String {
        guard let pid = FCCore.defaultProviderIdentifier(), let p = FCCore.provider(withIdentifier: pid) else { return "None" }
        let model = FCCore.defaultModel().isEmpty ? p.defaultModel : FCCore.defaultModel()
        if model.isEmpty { return p.name }
        return FCCore.modelDisplayName(forProvider: pid, model: model) + " on " + p.name
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        var content = UIListContentConfiguration.valueCell()
        cell.accessoryView = nil
        cell.accessoryType = .none
        switch sections[indexPath.section].1[indexPath.row] {
        case .providers:
            content.text = "Providers"
            let count = FCCore.providers().count
            content.secondaryText = count == 0 ? "None" : "\(count)"
            cell.accessoryType = .disclosureIndicator
        case .defaultModel:
            content = UIListContentConfiguration.subtitleCell()
            content.text = "Default model"
            content.secondaryText = defaultModelText()
            cell.accessoryType = .disclosureIndicator
        case .instructions:
            content = UIListContentConfiguration.subtitleCell()
            content.text = "Instructions for every chat"
            let prompt = FCCore.chatSystemPrompt
            content.secondaryText = prompt.isEmpty ? "None" : prompt
            content.secondaryTextProperties.numberOfLines = 2
            cell.accessoryType = .disclosureIndicator
        case .sounds:
            content.text = "Sounds"
            content.secondaryText = FCCore.soundsEnabled ? (FCCore.soundPack.isEmpty ? "Built-in tones" : FCCore.soundPack) : "Off"
            cell.accessoryType = .disclosureIndicator
        case .speech:
            content.text = "Speech"
            content.secondaryText = !FCCore.speechEnabled ? "Off"
                : (FCCore.speechEngine == "system" ? "System voices" : "VoiceOver")
            cell.accessoryType = .disclosureIndicator
        case .events:
            content.text = "Events"
            cell.accessoryType = .disclosureIndicator
        case let .toggle(title, get, set):
            content = UIListContentConfiguration.cell()
            content.text = title
            content.textProperties.numberOfLines = 0
            let toggle = UISwitch()
            toggle.isOn = get()
            toggle.addAction(UIAction { action in
                set((action.sender as? UISwitch)?.isOn ?? false)
            }, for: .valueChanged)
            cell.accessoryView = toggle
            cell.selectionStyle = .none
            // VoiceOver reads the row as the switch.
            toggle.accessibilityLabel = title
        case .about:
            content.text = "FastChat"
            content.secondaryText = "Version " + FCCore.version()
            cell.selectionStyle = .none
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].1[indexPath.row] {
        case .providers:
            navigationController?.pushViewController(ProvidersViewController(), animated: true)
        case .defaultModel:
            if FCCore.providers().isEmpty {
                showMessage("Add a provider first.")
                return
            }
            let picker = ModelPickerViewController(allowDefault: false,
                                                   selectedProvider: FCCore.defaultProviderIdentifier() ?? "",
                                                   selectedModel: FCCore.defaultModel()) { provider, model in
                FCCore.setDefaultProvider(provider, model: model)
            }
            navigationController?.pushViewController(picker, animated: true)
        case .sounds:
            navigationController?.pushViewController(SoundSettingsViewController(), animated: true)
        case .speech:
            navigationController?.pushViewController(SpeechSettingsViewController(), animated: true)
        case .events:
            navigationController?.pushViewController(EventsViewController(), animated: true)
        case .instructions:
            let editor = PromptEditorViewController(
                title: "Instructions",
                explanation: "What the model is told at the start of every chat, unless a chat has instructions of its own.",
                text: FCCore.chatSystemPrompt, resetTitle: nil) { text, _ in
                FCCore.chatSystemPrompt = text
            }
            navigationController?.pushViewController(editor, animated: true)
        default:
            break
        }
    }
}
