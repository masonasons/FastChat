import UIKit

/// A list of choices, one checked; choosing one goes back.
final class ChoiceViewController: UITableViewController {
    private let choices: [(title: String, detail: String?)]
    private let selected: Int
    private let footer: String?
    private let chosen: (Int) -> Void

    init(title: String, choices: [(title: String, detail: String?)], selected: Int, footer: String? = nil,
         chosen: @escaping (Int) -> Void) {
        self.choices = choices
        self.selected = selected
        self.footer = footer
        self.chosen = chosen
        super.init(style: .insetGrouped)
        self.title = title
    }

    convenience init(title: String, options: [String], selected: Int, footer: String? = nil, chosen: @escaping (Int) -> Void) {
        self.init(title: title, choices: options.map { ($0, nil) }, selected: selected, footer: footer, chosen: chosen)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { choices.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = choices[indexPath.row].title
        content.secondaryText = choices[indexPath.row].detail
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        if indexPath.row == selected {
            cell.accessoryType = .checkmark
            cell.accessibilityTraits.insert(.selected)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        chosen(indexPath.row)
        navigationController?.popViewController(animated: true)
    }
}

/// Names of things settings choose from.
enum SettingNames {
    static let efforts: [String: String] = [
        "none": "None (no thinking)", "low": "Low", "medium": "Medium", "high": "High", "xhigh": "Extra high", "max": "Maximum",
    ]
    static let speakModes = ["Off", "When complete", "While streaming"]

    static func onOff(_ value: NSNumber?, general: Bool) -> String {
        guard let value else { return "Default (\(general ? "on" : "off"))" }
        return value.boolValue ? "On" : "Off"
    }
}

/// One conversation's own settings: each follows the general setting
/// ("Default") unless set here.
final class ConversationSettingsViewController: UITableViewController {
    private let session: FCChatSession

    private enum Row {
        case model, instructions, effort, temperature, maxTokens, webTools, sounds, soundPack, speech, speakResponses
    }

    private let sections: [(String?, [Row])] = [
        ("Model", [.model, .instructions, .effort, .temperature, .maxTokens]),
        ("Tools", [.webTools]),
        ("Sounds and speech", [.sounds, .soundPack, .speech, .speakResponses]),
    ]

    init(session: FCChatSession) {
        self.session = session
        super.init(style: .insetGrouped)
        title = "Conversation settings"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].0 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].1.count }

    private func text(for row: Row) -> (String, String) {
        switch row {
        case .model:
            return ("Model", session.providerIdentifier.isEmpty ? "Default (\(session.modelName))" : session.modelName)
        case .instructions:
            let own = session.systemPrompt
            return ("Instructions", own == nil ? "Default" : (own!.isEmpty ? "None" : own!))
        case .effort:
            let e = session.reasoningEffort
            return ("Reasoning effort", e.isEmpty ? "Default" : SettingNames.efforts[e] ?? e)
        case .temperature:
            return ("Temperature", session.temperature.map { String(format: "%.2g", $0.doubleValue) } ?? "Default")
        case .maxTokens:
            return ("Longest response (tokens)", session.maxTokens.map { "\($0.intValue)" } ?? "Default")
        case .webTools:
            return ("Search the web and read pages", SettingNames.onOff(session.webTools, general: FCCore.webTools))
        case .sounds:
            return ("Sounds", SettingNames.onOff(session.soundsEnabled, general: FCCore.soundsEnabled))
        case .soundPack:
            guard let pack = session.soundPack else { return ("Sound pack", "Default") }
            return ("Sound pack", pack.isEmpty ? "Built-in tones" : pack)
        case .speech:
            return ("Speech", SettingNames.onOff(session.speechEnabled, general: FCCore.speechEnabled))
        case .speakResponses:
            guard let mode = session.speakResponsesMode else {
                return ("Read responses", "Default (\(SettingNames.speakModes[FCCore.speakResponsesMode].lowercased()))")
            }
            return ("Read responses", SettingNames.speakModes[min(2, max(0, mode.intValue))])
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let (title, value) = text(for: sections[indexPath.section].1[indexPath.row])
        var content = UIListContentConfiguration.subtitleCell()
        content.text = title
        content.secondaryText = value
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 2
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    /// Default, On, Off for an optional switch.
    private func triChoice(_ title: String, _ value: NSNumber?, general: Bool, set: @escaping (NSNumber?) -> Void) {
        let selected = value == nil ? 0 : (value!.boolValue ? 1 : 2)
        let picker = ChoiceViewController(title: title, options: ["Default (\(general ? "on" : "off"))", "On", "Off"],
                                          selected: selected) { i in
            set(i == 0 ? nil : NSNumber(value: i == 1))
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func number(_ title: String, _ value: NSNumber?, hint: String, parse: @escaping (String) -> NSNumber?,
                        set: @escaping (NSNumber?) -> Void) {
        let alert = UIAlertController(title: title, message: hint, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = value?.stringValue ?? ""
            field.keyboardType = .decimalPad
            field.placeholder = "Default"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Default", style: .default) { [weak self] _ in
            set(nil)
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "Set", style: .default) { [weak self] _ in
            let typed = (alert.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespaces)
            if typed.isEmpty {
                set(nil)
            } else if let n = parse(typed) {
                set(n)
            } else {
                self?.showMessage("That is not a number FastChat can use here.")
            }
            self?.tableView.reloadData()
        })
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let session = self.session
        switch sections[indexPath.section].1[indexPath.row] {
        case .model:
            let picker = ModelPickerViewController(allowDefault: true, selectedProvider: session.providerIdentifier,
                                                   selectedModel: session.modelIdentifier) { provider, model in
                session.setProvider(provider, model: model)
            }
            navigationController?.pushViewController(picker, animated: true)
        case .instructions:
            let editor = PromptEditorViewController(
                title: "Instructions",
                explanation: "What the model is told before this conversation.",
                text: session.systemPrompt ?? FCCore.chatSystemPrompt,
                resetTitle: "Use the general instructions") { text, reset in
                session.systemPrompt = reset ? nil : text
            }
            navigationController?.pushViewController(editor, animated: true)
        case .effort:
            let keys = [""] + session.effortChoices
            if keys.count == 1 {
                showMessage("This conversation's model takes no reasoning effort setting.")
                return
            }
            let picker = ChoiceViewController(
                title: "Reasoning effort", options: keys.map { $0.isEmpty ? "Default" : SettingNames.efforts[$0] ?? $0 },
                selected: keys.firstIndex(of: session.reasoningEffort) ?? 0,
                footer: "How long the model thinks before answering, for models that think.") { i in
                session.reasoningEffort = keys[i]
            }
            navigationController?.pushViewController(picker, animated: true)
        case .temperature:
            number("Temperature", session.temperature, hint: "From 0 (focused) to 2 (varied). Empty for the default.",
                   parse: { Double($0.replacingOccurrences(of: ",", with: ".")).flatMap { (0...2).contains($0) ? NSNumber(value: $0) : nil } },
                   set: { session.temperature = $0 })
        case .maxTokens:
            number("Longest response", session.maxTokens, hint: "The most tokens a response may have. Empty for the default.",
                   parse: { Int($0).flatMap { $0 > 0 ? NSNumber(value: $0) : nil } },
                   set: { session.maxTokens = $0 })
        case .webTools:
            triChoice("Search the web", session.webTools, general: FCCore.webTools) { session.webTools = $0 }
        case .sounds:
            triChoice("Sounds", session.soundsEnabled, general: FCCore.soundsEnabled) { session.soundsEnabled = $0 }
        case .soundPack:
            let packs = FCCore.soundPacks()
            let options = ["Default", "Built-in tones"] + packs
            let selected = session.soundPack == nil ? 0 : (session.soundPack!.isEmpty ? 1 : (packs.firstIndex(of: session.soundPack!).map { $0 + 2 } ?? 0))
            let picker = ChoiceViewController(title: "Sound pack", options: options, selected: selected) { i in
                session.soundPack = i == 0 ? nil : (i == 1 ? "" : packs[i - 2])
            }
            navigationController?.pushViewController(picker, animated: true)
        case .speech:
            triChoice("Speech", session.speechEnabled, general: FCCore.speechEnabled) { session.speechEnabled = $0 }
        case .speakResponses:
            let options = ["Default (\(SettingNames.speakModes[FCCore.speakResponsesMode].lowercased()))"] + SettingNames.speakModes
            let selected = session.speakResponsesMode.map { $0.intValue + 1 } ?? 0
            let picker = ChoiceViewController(title: "Read responses", options: options, selected: selected) { i in
                session.speakResponsesMode = i == 0 ? nil : NSNumber(value: i - 1)
            }
            navigationController?.pushViewController(picker, animated: true)
        }
    }
}
