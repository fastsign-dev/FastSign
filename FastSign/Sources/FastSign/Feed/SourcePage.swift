// What a source's page shows. Worked out beforehand, because there can be tens of thousands of apps.

import Foundation

/// The order of the apps on a source's page.
enum SourceOrder: String, CaseIterable, Sendable {
    case newest, name

    static let storageKey = "sources.order"
}

final class SourcePage: Sendable {
    /// The source's apps by name, one for each app and tweak. If two would show the same build, there's only
    /// one row.
    let apps: [CatalogueBuild]
    /// The same apps by the date the source gives, newest first. The ones without a date come last. A shelf on
    /// Discover shows the first few.
    let newest: [CatalogueBuild]
    /// The newest build's date, "" without one.
    let newestDay: String

    /// What it was made from, to tell whether a new one would be any different.
    private let rows: [CatalogueBuild]
    private let shown: [(id: String, name: String)]

    static let empty = SourcePage(rows: [], groups: [:])

    /// `rows` come from SourceParse.rows. `last` is the page from before, and you get it back if nothing's changed.
    static func make(rows: [CatalogueBuild], groups: [String: AppGroup], last: SourcePage?) -> SourcePage {
        let shown = Self.shown(rows, groups)
        if let last, last.rows == rows, last.shown.elementsEqual(shown, by: ==) { return last }
        return SourcePage(rows, shown)
    }

    /// Whether it lists these rows.
    func isMade(of rows: [CatalogueBuild]?) -> Bool { rows == self.rows }

    convenience init(rows: [CatalogueBuild], groups: [String: AppGroup]) { self.init(rows, Self.shown(rows, groups)) }

    private init(_ rows: [CatalogueBuild], _ shown: [(id: String, name: String)]) {
        self.rows = rows
        self.shown = shown
        var seen = Set<String>(minimumCapacity: rows.count)
        apps = zip(rows, shown).filter { seen.insert($0.1.id).inserted }.map { (build: $0.0, name: $0.1.name) }
            .parallelSorted { a, b in
                let order = a.name.localizedStandardCompare(b.name)
                if order != .orderedSame { return order == .orderedAscending }
                return a.build.rawName.localizedStandardCompare(b.build.rawName) == .orderedAscending
            }.map(\.build)
        newestDay = rows.map(\.date).max() ?? ""
        // Dates are yyyy-MM-dd, so they compare as text. Apps from the same day stay in order of name.
        newest = apps.parallelSorted { $0.date > $1.date }
    }

    func apps(in order: SourceOrder) -> [CatalogueBuild] { order == .newest ? newest : apps }

    /// For each row, the build it stands for in the whole catalogue and its app's name there.
    private static func shown(_ rows: [CatalogueBuild], _ groups: [String: AppGroup]) -> [(id: String, name: String)] {
        rows.parallelMap { build in
            guard let group = groups[build.groupKey] else { return (build.id, build.rawName) }
            return (group.freshest(like: build).id, group.name)
        }
    }

    /// `apps`, ready to search.
    func searchRows(_ groups: [String: AppGroup]) -> [SourceSearch.Row] {
        apps.parallelMap { upload in
            let group = groups[upload.groupKey]
            return SourceSearch.Row(build: upload, name: group?.name ?? NameCleaner.base(upload.rawName),
                                    others: [upload.rawName, group?.freshest(like: upload).rawName ?? "", upload.developer, upload.bundleID])
        }
    }
}
