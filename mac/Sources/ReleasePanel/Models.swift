import Foundation

// Mirrors GET /api/state of the release-agent server (snake_case keys, converted on decode).

struct AppState: Decodable {
    var version: Int
    var polledAt: Double?
    var errors: [String: String]?
    var apps: [String]?
    var tasks: [RTask]
}

struct RTask: Decodable, Identifiable {
    var identifier: String
    var title: String
    var url: String
    var linearState: String?
    var createdAt: String?
    var status: String          // active | finished | needs_input | done | outdated | not_release
    var rollback: Bool
    var visible: Bool
    var extraction: Extraction
    var isOverride: Bool
    var items: [Item]
    var plan: Plan
    var busy: String?
    var error: String?

    var id: String { identifier }

    enum CodingKeys: String, CodingKey {
        case identifier, title, url, linearState, createdAt, status, rollback, visible, extraction, items, plan, busy, error
        case isOverride = "override"
    }
}

struct Extraction: Decodable {
    var model: String?
    var seconds: Double?
    var notes: String?
    var ignored: [String]?
    var problems: [String]?
    var isRelease: Bool?
}

struct Item: Decodable, Identifiable {
    var app: String
    var tag: String
    var evidence: String?
    var evidenceOk: Bool?
    var gitTag: String?
    var liveTags: [String]
    var state: String           // planned | pushed | syncing | done | older
    var argo: ArgoInfo?
    var diff: DiffEntry?
    var sync: SyncInfo?
    var busy: String?
    var error: String?
    var image: ImageCheck?
    var planId: String?         // planned items: approval id of just this app's edits (push it ahead of the rest)

    var id: String { app }
    var imageMissing: Bool { image?.status == "missing" }
}

/// Does every image this app's tag drives exist in the registry? ok | missing | unknown | pending
struct ImageCheck: Decodable {
    var status: String
    var missing: [String]
    var unknown: [String]
    var detail: String?
}

struct ArgoInfo: Decodable {
    var phase: String?
    var message: String?
    var health: String?
    var sync: String?
    var workloads: [String: Int]?
}

struct DiffEntry: Decodable {
    var rev: String
    var diff: Diff
    var at: Double?
}

struct Diff: Decodable {
    var id: String
    var resources: [Res]
    var unexpected: Int?
}

struct OldNew: Decodable {
    var old: [String]
    var new: [String]
}

struct Res: Decodable, Identifiable {
    var group: String?
    var kind: String
    var namespace: String?
    var name: String
    var action: String
    var flag: String?
    var lines: [String]
    var images: OldNew
    var replicas: OldNew
    var unexpected: [String]?

    var id: String { "\(kind)/\(namespace ?? "")/\(name)" }
}

struct SyncInfo: Decodable {
    var startedAt: Double?
    var done: Bool?
    var result: String?
    var progress: Progress?
    var tag: String?
}

struct Progress: Decodable {
    var phase: String?
    var message: String?
    var health: String?
    var workloads: [String: Int]?
    var liveTags: [String]?
    var error: String?
}

struct Plan: Decodable {
    var edits: [Edit]
    var id: String?
    var error: String?
}

struct Edit: Decodable, Identifiable {
    var app: String
    var repo: String
    var file: String
    var line: Int
    var oldTag: String
    var newTag: String
    var oldLine: String
    var newLine: String

    var id: String { "\(repo)/\(file):\(line)" }
}

/// One line of the cat's speech bubble: an app whose image just became ready, and its Linear issue.
struct ReadyImage: Hashable, Identifiable {
    var app: String
    var tag: String
    var issue: String
    var url: String

    var id: String { "\(issue)/\(app)/\(tag)" }
}

extension String {
    /// "registry/repo:tag" -> "tag"
    var imageTag: String { components(separatedBy: ":").last ?? self }
}
