import UIKit

/// The models of every provider (or of one), to choose one. Search filters
/// them; Refresh asks the providers again.
final class ModelPickerViewController: UITableViewController, UISearchResultsUpdating {
    typealias Chosen = (_ provider: String, _ model: String) -> Void

    private struct Section {
        let provider: FCProvider
        var models: [FCModel]
        var error: String?
        var loading = true
    }

    private let allowDefault: Bool
    private let only: String?
    private let selectedProvider: String
    private let selectedModel: String
    private let chosen: Chosen
    private var sections: [Section] = []
    private var filter = ""
    private let search = UISearchController(searchResultsController: nil)

    /// Models of all providers; `allowDefault` adds "the default model" first.
    init(allowDefault: Bool, selectedProvider: String, selectedModel: String, chosen: @escaping Chosen) {
        self.allowDefault = allowDefault
        self.only = nil
        self.selectedProvider = selectedProvider
        self.selectedModel = selectedModel
        self.chosen = chosen
        super.init(style: .insetGrouped)
        title = "Choose a model"
    }

    /// One provider's models.
    init(onlyProvider: String, selectedModel: String, chosen: @escaping Chosen) {
        self.allowDefault = false
        self.only = onlyProvider
        self.selectedProvider = onlyProvider
        self.selectedModel = selectedModel
        self.chosen = chosen
        super.init(style: .insetGrouped)
        title = "Default model"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Search models"
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"), style: .plain, target: self, action: #selector(refresh))
        navigationItem.rightBarButtonItem?.accessibilityLabel = "Refresh the lists"
        let providers = FCCore.providers().filter { $0.enabled && (only == nil || $0.identifier == only) }
        sections = providers.map { Section(provider: $0, models: []) }
        load(refresh: false)
    }

    @objc private func refresh() {
        load(refresh: true)
        announce("Refreshing")
    }

    private func load(refresh: Bool) {
        for i in sections.indices {
            sections[i].loading = true
            let id = sections[i].provider.identifier
            FCCore.models(forProvider: id, refresh: refresh) { [weak self] models, error in
                guard let self, let at = self.sections.firstIndex(where: { $0.provider.identifier == id }) else { return }
                self.sections[at].models = models
                self.sections[at].error = error
                self.sections[at].loading = false
                self.tableView.reloadData()
            }
        }
        tableView.reloadData()
    }

    func updateSearchResults(for searchController: UISearchController) {
        filter = searchController.searchBar.text?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        tableView.reloadData()
    }

    private func visible(_ s: Section) -> [FCModel] {
        guard !filter.isEmpty else { return s.models }
        return s.models.filter { $0.name.lowercased().contains(filter) || $0.identifier.lowercased().contains(filter) }
    }

    // MARK: Rows: the default (if allowed), then each provider's models

    private var offset: Int { allowDefault ? 1 : 0 }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count + offset }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section < offset { return nil }
        return sections[section - offset].provider.name
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section < offset { return 1 }
        let s = sections[section - offset]
        if s.loading || s.error != nil { return 1 }
        // A provider can be used with its own default model, listed or not.
        return visible(s).count + (only != nil ? 1 : 0)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = .secondaryLabel
        if indexPath.section < offset {
            content.text = "The default model"
            content.secondaryText = "Whatever is chosen in Settings"
            if selectedProvider.isEmpty { cell.accessoryType = .checkmark }
            cell.contentConfiguration = content
            return cell
        }
        let s = sections[indexPath.section - offset]
        if s.loading {
            content.text = "Loading the models"
            cell.selectionStyle = .none
        } else if let error = s.error {
            content.text = "The models could not be listed"
            content.secondaryText = error
            content.secondaryTextProperties.numberOfLines = 0
            cell.selectionStyle = .none
        } else if only != nil && indexPath.row == 0 {
            content.text = "The service's own"
            if selectedModel.isEmpty { cell.accessoryType = .checkmark }
        } else {
            let m = visible(s)[indexPath.row - (only != nil ? 1 : 0)]
            content.text = m.name
            content.secondaryText = m.summary.isEmpty ? m.identifier : m.summary
            content.secondaryTextProperties.numberOfLines = 0
            if s.provider.identifier == selectedProvider && m.identifier == selectedModel {
                cell.accessoryType = .checkmark
            }
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section < offset {
            chosen("", "")
        } else {
            let s = sections[indexPath.section - offset]
            if s.loading || s.error != nil { return }
            if only != nil && indexPath.row == 0 {
                chosen(s.provider.identifier, "")
            } else {
                let m = visible(s)[indexPath.row - (only != nil ? 1 : 0)]
                chosen(s.provider.identifier, m.identifier)
            }
        }
        navigationController?.popViewController(animated: true)
    }
}
