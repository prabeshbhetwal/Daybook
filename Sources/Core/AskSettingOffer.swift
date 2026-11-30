import Foundation

/// A validated, read-only proposal produced by Ask Daybook for changing a
/// Daybook setting (or opening the right Settings section for system, privacy,
/// or complex settings). Nothing is mutated until the user clicks Apply.
struct AskSettingOffer: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Safe, reversible setting change with canonical serialized values so
        /// Apply and Undo are exact and idempotent.
        case change(key: String, proposedRaw: String, previousRaw: String)
        /// Sensitive, system-permission, or multi-field setting: opens the
        /// exact Settings section rather than mutating directly from chat.
        case openSettings(section: String)
    }

    enum Status: Equatable {
        case pending
        case applied
        case undone
        case dismissed
    }

    let id: UUID
    let title: String
    let currentLabel: String
    let proposedLabel: String
    /// `SettingsSection.rawValue` so Core remains independent of App-layer navigation types.
    let section: String
    let sectionTitle: String
    let kind: Kind
    var status: Status = .pending
    var error: String? = nil

    init(id: UUID = UUID(), title: String, currentLabel: String, proposedLabel: String,
         section: String, sectionTitle: String, kind: Kind,
         status: Status = .pending, error: String? = nil) {
        self.id = id
        self.title = title
        self.currentLabel = currentLabel
        self.proposedLabel = proposedLabel
        self.section = section
        self.sectionTitle = sectionTitle
        self.kind = kind
        self.status = status
        self.error = error
    }
}
