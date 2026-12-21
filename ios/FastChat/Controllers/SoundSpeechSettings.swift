import UIKit
import UniformTypeIdentifiers

/// A settings table built from rows that each say what they show and do.
class SettingsTable: UITableViewController {
    struct Row {
        var title: String
        var value: () -> String? = { nil }
        var toggle: (get: () -> Bool, set: (Bool) -> Void)?
        var action: (() -> Void)?
        var isButton = false
    }

    var sections: [(header: String?, footer: String?, rows: [Row])] = []

    init(title: String) {
        super.init(style: .insetGrouped)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].header }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        var content = row.value() == nil ? UIListContentConfiguration.cell() : UIListContentConfiguration.valueCell()
        content.text = row.title
        content.textProperties.numberOfLines = 0
        content.secondaryText = row.value()
        if row.isButton { content.textProperties.color = .tintColor }
        cell.contentConfiguration = content
        if let toggle = row.toggle {
            let control = UISwitch()
            control.isOn = toggle.get()
            control.accessibilityLabel = row.title
            control.addAction(UIAction { [weak self] action in
                toggle.set((action.sender as? UISwitch)?.isOn ?? false)
                self?.tableView.reloadData()
            }, for: .valueChanged)
            cell.accessoryView = control
            cell.selectionStyle = .none
        } else if row.action != nil {
            cell.accessoryType = row.isButton ? .none : .disclosureIndicator
            if row.isButton { cell.accessibilityTraits = .button }
        } else {
            cell.selectionStyle = .none
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sections[indexPath.section].rows[indexPath.row].action?()
    }

    func push(_ vc: UIViewController) {
        navigationController?.pushViewController(vc, animated: true)
    }

    /// A 0-100 setting, in steps of ten.
    func percentChoice(_ title: String, _ value: Int, set: @escaping (Int) -> Void) {
        let steps = Array(stride(from: 0, through: 100, by: 10))
        let selected = steps.firstIndex(of: (value + 5) / 10 * 10) ?? 0
        push(ChoiceViewController(title: title, options: steps.map { "\($0)" }, selected: selected) { set(steps[$0]) })
    }
}

/// Sounds: on or off, how loud, and which pack (or the built-in tones).
final class SoundSettingsViewController: SettingsTable, UIDocumentPickerDelegate {
    init() {
        super.init(title: "Sounds")
        sections = [
            (nil, "Each event's sound can be turned off in Events.", [
                Row(title: "Sounds", toggle: ({ FCCore.soundsEnabled }, { FCCore.soundsEnabled = $0 })),
                Row(title: "Volume", value: { "\(FCCore.soundVolume)" }, action: { [unowned self] in
                    percentChoice("Volume", FCCore.soundVolume) { FCCore.soundVolume = $0 }
                }),
                Row(title: "Sound pack", value: { FCCore.soundPack.isEmpty ? "Built-in tones" : FCCore.soundPack }, action: {
                    [unowned self] in choosePack()
                }),
            ]),
            (nil, "A sound pack is a zip of sound files (WAV, MP3, OGG or FLAC) named after the events, such as response_complete.wav.", [
                Row(title: "Import a sound pack", action: { [unowned self] in importPack() }, isButton: true),
            ]),
        ]
    }

    required init?(coder: NSCoder) { fatalError() }

    private func choosePack() {
        let packs = FCCore.soundPacks()
        let current = FCCore.soundPack
        push(ChoiceViewController(title: "Sound pack", options: ["Built-in tones"] + packs,
                                  selected: current.isEmpty ? 0 : (packs.firstIndex(of: current).map { $0 + 1 } ?? 0)) { i in
            FCCore.soundPack = i == 0 ? "" : packs[i - 1]
        })
    }

    private func importPack() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.zip], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        var problem: NSString?
        if let name = FCCore.importSoundPack(url.path, error: &problem) {
            FCCore.soundPack = name
            tableView.reloadData()
            announce("Imported \(name). It is the sound pack now.")
        } else {
            showMessage((problem as String?) ?? "That zip could not be imported.")
        }
    }
}

/// Speech: what is spoken (responses, thinking), and by VoiceOver or the
/// system's voices.
final class SpeechSettingsViewController: SettingsTable {
    init() {
        super.init(title: "Speech")
        sections = [
            (nil, "Responses and events are spoken by VoiceOver, after what it is saying, or by the system's voices, which speak even without VoiceOver.", [
                Row(title: "Speech", toggle: ({ FCCore.speechEnabled }, { FCCore.speechEnabled = $0 })),
                Row(title: "Speak with", value: { FCCore.speechEngine == "system" ? "System voices" : "VoiceOver" }, action: {
                    [unowned self] in
                    push(ChoiceViewController(title: "Speak with", options: ["VoiceOver", "System voices"],
                                              selected: FCCore.speechEngine == "system" ? 1 : 0) { i in
                        FCCore.speechEngine = i == 1 ? "system" : "prism"
                    })
                }),
                Row(title: "Read responses", value: { SettingNames.speakModes[FCCore.speakResponsesMode] }, action: {
                    [unowned self] in
                    push(ChoiceViewController(title: "Read responses", options: SettingNames.speakModes,
                                              selected: FCCore.speakResponsesMode) { FCCore.speakResponsesMode = $0 })
                }),
                Row(title: "Read the model's thinking too", toggle: ({ FCCore.speakReasoning }, { FCCore.speakReasoning = $0 })),
                Row(title: "New speech interrupts", toggle: ({ FCCore.speechInterrupts }, { FCCore.speechInterrupts = $0 })),
            ]),
            ("System voices", nil, [
                Row(title: "Voice", value: { FCCore.speechVoice.isEmpty ? "Default" : FCCore.speechVoice }, action: {
                    [unowned self] in chooseVoice()
                }),
                Row(title: "Rate", value: { "\(FCCore.speechRate)" }, action: { [unowned self] in
                    percentChoice("Rate", FCCore.speechRate) { FCCore.speechRate = $0 }
                }),
                Row(title: "Try it", action: { FCCore.speakSample() }, isButton: true),
            ]),
        ]
    }

    required init?(coder: NSCoder) { fatalError() }

    private func chooseVoice() {
        let voices = FCCore.systemVoices()
        push(ChoiceViewController(title: "Voice", options: ["Default"] + voices,
                                  selected: voices.firstIndex(of: FCCore.speechVoice).map { $0 + 1 } ?? 0) { i in
            FCCore.speechVoice = i == 0 ? "" : voices[i - 1]
        })
    }
}

/// Each event: its sound, and words spoken, on or off.
final class EventsViewController: UITableViewController {
    private let keys = FCCore.eventKeys()

    init() {
        super.init(style: .insetGrouped)
        title = "Events"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { keys.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "What each event does: its sound, and words it speaks."
    }

    private func state(_ key: String) -> String {
        var parts: [String] = []
        if FCCore.eventSound(key) { parts.append("sound") }
        if FCCore.eventSpeaks(key) { parts.append("speaks \"\(FCCore.eventSpeechText(key))\"") }
        return parts.isEmpty ? "Nothing" : parts.joined(separator: ", ").prefix(1).uppercased() + parts.joined(separator: ", ").dropFirst()
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let key = keys[indexPath.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = FCCore.eventLabel(key)
        content.secondaryText = state(key)
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityCustomActions = [voiceOverAction("Play its sound") { FCCore.previewEventSound(key) }]
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        navigationController?.pushViewController(EventViewController(key: keys[indexPath.row]), animated: true)
    }
}

/// One event's sound and speech.
final class EventViewController: SettingsTable {
    init(key: String) {
        super.init(title: FCCore.eventLabel(key))
        func save(sound: Bool? = nil, speaks: Bool? = nil, text: String? = nil) {
            FCCore.setEvent(key, sound: sound ?? FCCore.eventSound(key), speaks: speaks ?? FCCore.eventSpeaks(key),
                            text: text ?? FCCore.eventSpeechText(key))
        }
        sections = [
            (nil, nil, [
                Row(title: "Sound", toggle: ({ FCCore.eventSound(key) }, { save(sound: $0) })),
                Row(title: "Play it", action: { FCCore.previewEventSound(key) }, isButton: true),
                Row(title: "Speak", toggle: ({ FCCore.eventSpeaks(key) }, { save(speaks: $0) })),
                Row(title: "Words", value: { FCCore.eventSpeechText(key) }, action: { [unowned self] in
                    askText("Words", message: "What is spoken. {model}, {conversation}, {error} and the like are filled in.",
                            initial: FCCore.eventSpeechText(key), done: "Save") { [weak self] text in
                        save(text: text)
                        self?.tableView.reloadData()
                    }
                }),
            ]),
        ]
    }

    required init?(coder: NSCoder) { fatalError() }
}
