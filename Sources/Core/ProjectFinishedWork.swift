import Foundation

/// A single presentation list over the two types already in the archive.
enum ProjectFinishedWork: Equatable, Identifiable {
    case work(ProjectHistoryWorkItem)
    case accomplishment(ProjectHistoryAccomplishment)

    var id: String {
        switch self {
        case .work(let item): return "work-\(item.id)"
        case .accomplishment(let item): return "accomplishment-\(item.id)"
        }
    }

    var date: Date {
        switch self {
        case .work(let item): return item.date
        case .accomplishment(let item): return item.date
        }
    }

    var title: String {
        switch self {
        case .work(let item): return item.title
        case .accomplishment(let item): return item.title
        }
    }

    static func ordered(work: [ProjectHistoryWorkItem],
                        accomplishments: [ProjectHistoryAccomplishment]) -> [Self] {
        (work.map(Self.work) + accomplishments.map(Self.accomplishment))
            .sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }
}
