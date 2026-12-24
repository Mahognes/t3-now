// Reads thread state from T3 Code's local database. Read-only: nothing is ever written to it.
import AppKit
import SQLite3

/// Picks the English or Norwegian text. Override with: defaults write <bundle id> language en|nb
let norwegian: Bool = {
    let l = UserDefaults.standard.string(forKey: "language") ?? Locale.preferredLanguages.first ?? "en"
    return ["nb", "nn", "no"].contains(String(l.prefix(2)))
}()
func tr(_ en: String, _ nb: String) -> String { norwegian ? nb : en }

let t3BundleID = "com.t3tools.t3code"

/// T3 Code's data folder, normally ~/.t3/userdata. Override with T3CODE_HOME, or: defaults write <bundle id> t3Home <path>
let userdata: URL = {
    let custom = ProcessInfo.processInfo.environment["T3CODE_HOME"] ?? UserDefaults.standard.string(forKey: "t3Home")
    let home = custom.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3")
    return home.appendingPathComponent("userdata")
}()

/// A thread with a live run.
struct Row: Identifiable, Equatable {
    enum State: Int { case needsYou = 0, working, background, queued }
    let id: String
    let title: String
    let detail: String
    let since: Date?
    let helpers: Int
    let state: State
}

/// A thread that is not running: it ended with a question, or you wrote in it recently.
struct Talk: Identifiable, Equatable {
    let id: String
    let title: String
    let place: String
    let text: String   // the question, or your last message
    let at: Date?
    let key: String    // id of the message holding the question, so it can be hidden
}

enum Snapshot: Equatable { case rows([Row]), closed, failed(String) }

private let liveSQL = """
WITH live AS (
  SELECT thread_id, status, coalesce(json_extract(payload_json,'$.startedAt'), requested_at) AS since
  FROM orchestration_v2_projection_runs
  WHERE status IN ('queued','preparing','starting','running','waiting')
  UNION ALL
  SELECT p.thread_id, CASE WHEN instr(p.payload_json,'"needsUserAction":true') > 0 THEN 'user' ELSE 'background' END, p.updated_at
  FROM orchestration_v2_projection_provider_threads p
  WHERE p.thread_id IS NOT NULL AND instr(p.payload_json,'"awaited":true') > 0
    AND EXISTS (SELECT 1 FROM json_each(p.payload_json,'$.pendingBackgroundTasks') j
                WHERE json_extract(j.value,'$.awaited') = 1)
), asks AS (
  SELECT thread_id, count(*) n FROM orchestration_v2_projection_runtime_requests
  WHERE status = 'pending' GROUP BY thread_id
), subs AS (
  SELECT thread_id, count(*) n FROM orchestration_v2_projection_subagents
  WHERE status = 'running' GROUP BY thread_id
)
SELECT t.thread_id, t.title,
       coalesce(json_extract(t.payload_json,'$.group.name'), ''),
       coalesce(pr.title, ''), coalesce(parent.title, ''),
       live.status, live.since, coalesce(asks.n,0), coalesce(subs.n,0)
FROM live
JOIN orchestration_v2_projection_threads t ON t.thread_id = live.thread_id
LEFT JOIN projection_projects pr ON pr.project_id = t.project_id
LEFT JOIN orchestration_v2_projection_threads parent
  ON parent.thread_id = json_extract(t.payload_json,'$.lineage.parentThreadId')
LEFT JOIN asks ON asks.thread_id = t.thread_id
LEFT JOIN subs ON subs.thread_id = t.thread_id
WHERE t.deleted_at IS NULL AND t.archived_at IS NULL
"""

// Open threads whose last message is a finished agent reply.
private let questionSQL = """
SELECT t.thread_id, t.title, coalesce(json_extract(t.payload_json,'$.group.name'), pr.title, ''),
       json_extract(m.payload_json,'$.text'), m.created_at, m.message_id
FROM orchestration_v2_projection_threads t
JOIN orchestration_v2_projection_messages m ON m.message_id =
  (SELECT message_id FROM orchestration_v2_projection_messages
   WHERE thread_id = t.thread_id ORDER BY created_at DESC, message_id DESC LIMIT 1)
LEFT JOIN projection_projects pr ON pr.project_id = t.project_id
WHERE t.deleted_at IS NULL AND t.archived_at IS NULL AND m.role = 'assistant' AND m.streaming = 0
  AND t.updated_at > strftime('%Y-%m-%dT%H:%M:%fZ','now','-14 days')
  AND coalesce(json_extract(t.payload_json,'$.settledOverride'),'') <> 'settled'
  AND coalesce(json_extract(t.payload_json,'$.snoozedUntil'),'') < strftime('%Y-%m-%dT%H:%M:%fZ','now')
  AND coalesce(json_extract(t.payload_json,'$.lineage.relationshipToParent'),'') <> 'subagent'
ORDER BY m.created_at DESC
"""

// Only messages the person typed. Messages agents send between threads do not count.
private let recentSQL = """
WITH mine AS (
  SELECT thread_id, max(created_at) AS at FROM orchestration_v2_projection_messages
  WHERE role = 'user' AND created_at > strftime('%Y-%m-%dT%H:%M:%fZ','now','-30 days')
    AND json_extract(payload_json,'$.createdBy') = 'user' GROUP BY thread_id
)
SELECT t.thread_id, t.title, coalesce(json_extract(t.payload_json,'$.group.name'), pr.title, ''),
       (SELECT json_extract(m.payload_json,'$.text') FROM orchestration_v2_projection_messages m
        WHERE m.thread_id = t.thread_id AND m.created_at = mine.at AND m.role = 'user' LIMIT 1), mine.at, ''
FROM mine JOIN orchestration_v2_projection_threads t ON t.thread_id = mine.thread_id
LEFT JOIN projection_projects pr ON pr.project_id = t.project_id
WHERE t.deleted_at IS NULL AND t.archived_at IS NULL
ORDER BY mine.at DESC LIMIT 60
"""

// Open threads that have stopped by themselves. Ones a person stopped (cancelled, interrupted) are left alone.
private let idleSQL = """
SELECT t.thread_id, t.title, coalesce(json_extract(t.payload_json,'$.modelSelection.instanceId'), ''), r.status,
       coalesce((SELECT substr(json_extract(payload_json,'$.text'),1,1200) FROM orchestration_v2_projection_messages
                 WHERE thread_id = t.thread_id AND role = 'user' ORDER BY created_at, message_id LIMIT 1), ''),
       coalesce((SELECT substr(json_extract(payload_json,'$.text'),1,700) FROM orchestration_v2_projection_messages
                 WHERE thread_id = t.thread_id AND role = 'user' ORDER BY created_at DESC, message_id DESC LIMIT 1), ''),
       substr(json_extract(m.payload_json,'$.text'),-1800), m.created_at, m.message_id
FROM orchestration_v2_projection_threads t
JOIN orchestration_v2_projection_runs r ON r.rowid =
  (SELECT rowid FROM orchestration_v2_projection_runs WHERE thread_id = t.thread_id ORDER BY requested_at DESC LIMIT 1)
JOIN orchestration_v2_projection_messages m ON m.message_id =
  (SELECT message_id FROM orchestration_v2_projection_messages
   WHERE thread_id = t.thread_id AND role = 'assistant' ORDER BY created_at DESC, message_id DESC LIMIT 1)
WHERE t.deleted_at IS NULL AND t.archived_at IS NULL AND r.status IN ('completed','failed') AND m.streaming = 0
  AND m.created_at > strftime('%Y-%m-%dT%H:%M:%fZ','now','-7 days')
  AND coalesce(json_extract(t.payload_json,'$.settledOverride'),'') <> 'settled'
  AND coalesce(json_extract(t.payload_json,'$.snoozedUntil'),'') < strftime('%Y-%m-%dT%H:%M:%fZ','now')
  AND coalesce(json_extract(t.payload_json,'$.lineage.relationshipToParent'),'') <> 'subagent'
ORDER BY m.created_at DESC
"""

// Open threads with a question open in T3 Code, one row per question. Threads that also wait for an approval are left out.
private let askingSQL = """
SELECT t.thread_id, t.title, coalesce(json_extract(t.payload_json,'$.modelSelection.instanceId'), ''), 'asking',
       coalesce((SELECT substr(json_extract(payload_json,'$.text'),1,1200) FROM orchestration_v2_projection_messages
                 WHERE thread_id = t.thread_id AND role = 'user' ORDER BY created_at, message_id LIMIT 1), ''),
       coalesce((SELECT substr(json_extract(payload_json,'$.text'),1,700) FROM orchestration_v2_projection_messages
                 WHERE thread_id = t.thread_id AND role = 'user' ORDER BY created_at DESC, message_id DESC LIMIT 1), ''),
       (SELECT group_concat(json_extract(q.value,'$.question') || coalesce((SELECT group_concat(char(10) || '- ' ||
                 json_extract(o.value,'$.label'), '') FROM json_each(q.value,'$.options') o), ''), char(10))
        FROM orchestration_v2_projection_turn_items i, json_each(i.payload_json,'$.questions') q
        WHERE i.node_id = r.node_id AND i.type = 'user_input_request'), r.created_at, r.runtime_request_id
FROM orchestration_v2_projection_runtime_requests r
JOIN orchestration_v2_projection_threads t ON t.thread_id = r.thread_id
WHERE r.status = 'pending' AND r.kind = 'user_input' AND t.deleted_at IS NULL AND t.archived_at IS NULL
  AND NOT EXISTS (SELECT 1 FROM orchestration_v2_projection_runtime_requests x
                  WHERE x.thread_id = r.thread_id AND x.status = 'pending' AND x.kind <> 'user_input')
  AND coalesce(json_extract(t.payload_json,'$.settledOverride'),'') <> 'settled'
  AND coalesce(json_extract(t.payload_json,'$.snoozedUntil'),'') < strftime('%Y-%m-%dT%H:%M:%fZ','now')
  AND coalesce(json_extract(t.payload_json,'$.lineage.relationshipToParent'),'') <> 'subagent'
ORDER BY r.created_at DESC
"""

private let iso: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

private let markdown: [(NSRegularExpression, String)] = [
    ("(?s)```.*?```", " "), ("(?m)^#+ .*$", ""), (#"\]\((<[^>]*>|[^)]*)\)"#, ""), (#"https?://\S+"#, ""), (#"[\[*`]"#, "")
].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
private let question = try! NSRegularExpression(pattern: #"[^.!?\n]*\?(?=[\s»”")]|$)"#)

func plain(_ t: String) -> String {
    var s = t
    for (re, with) in markdown {
        s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
    }
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The question a reply ends with, or nil. Looks at the end only, so questions answered along the way do not count.
func closingQuestion(_ t: String) -> String? {
    guard t.contains("?") else { return nil }
    let tail = String(plain(t).suffix(350))
    guard let m = question.matches(in: tail, range: NSRange(tail.startIndex..., in: tail)).last,
          let r = Range(m.range, in: tail) else { return nil }
    let q = tail[r].trimmingCharacters(in: CharacterSet(charactersIn: " -–»«“”\"").union(.whitespacesAndNewlines))
    return q.count > 3 ? q : nil
}

func t3IsRunning() -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: t3BundleID).isEmpty
}

/// Called when a thread is opened, so the list can get out of the way.
var threadOpened: () -> Void = {}

func openThread(_ id: String) {
    defer { threadOpened() }
    let env = (try? String(contentsOf: userdata.appendingPathComponent("environment-id"), encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")
    guard let tid = id.addingPercentEncoding(withAllowedCharacters: safe),
          let url = URL(string: "t3code://threads/\(env)/\(tid)"),
          let app = NSRunningApplication.runningApplications(withBundleIdentifier: t3BundleID).first?.bundleURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: t3BundleID)
    else { return }
    // macOS only lets the active app bring another one forward, and the list never activates us. So take focus, then pass it on.
    NSApp.activate(ignoringOtherApps: true)
    NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { t3, _ in
        DispatchQueue.main.async {
            guard let t3 else { return }
            if t3.isHidden { t3.unhide() }
            NSApp.yieldActivation(to: t3)
            t3.activate(from: .current, options: [.activateAllWindows])
        }
    }
}

/// Keeps one read-only connection and its prepared statements. Use from a single queue.
final class Store {
    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private var file: (UInt64, UInt64)?
    private let path = userdata.appendingPathComponent("statev2.sqlite").path

    deinit { close() }

    func close() {
        statements.values.forEach { sqlite3_finalize($0) }
        statements = [:]
        sqlite3_close(db)
        db = nil; file = nil
    }

    /// Opens the database, and reopens it if T3 Code has replaced the file.
    func open() -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path),
              let node = a[.systemFileNumber] as? UInt64, let dev = a[.systemNumber] as? UInt64 else { close(); return false }
        if db != nil, let file, file == (node, dev) { return true }
        close()
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { close(); return false }
        sqlite3_busy_timeout(db, 500)
        file = (node, dev)
        return true
    }

    /// Changes when T3 Code has written something since the last call.
    func version() -> Int32? {
        var v: Int32?
        _ = query("PRAGMA data_version") { v = sqlite3_column_int($0, 0) }
        return v
    }

    private func query(_ sql: String, _ each: (OpaquePointer) -> Void) -> Int32 {
        if statements[sql] == nil {
            var st: OpaquePointer?
            let rc = sqlite3_prepare_v2(db, sql, -1, &st, nil)
            guard rc == SQLITE_OK, let st else { return rc }
            statements[sql] = st
        }
        let st = statements[sql]!
        defer { sqlite3_reset(st) }   // releases the read lock
        var rc = sqlite3_step(st)
        while rc == SQLITE_ROW { each(st); rc = sqlite3_step(st) }
        return rc
    }

    private func text(_ st: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
    }

    func live() -> Snapshot {
        var found: [String: Row] = [:]
        let rc = query(liveSQL) { st in
            let status = text(st, 5), parent = text(st, 4), group = text(st, 2)
            let state: Row.State = sqlite3_column_int(st, 7) > 0 || status == "user" ? .needsYou
                : status == "queued" ? .queued : status == "background" ? .background : .working
            let row = Row(id: text(st, 0), title: text(st, 1),
                          detail: !parent.isEmpty ? tr("Helper for \(parent)", "Hjelper for \(parent)") : !group.isEmpty ? group : text(st, 3),
                          since: iso.date(from: text(st, 6)), helpers: Int(sqlite3_column_int(st, 8)), state: state)
            if let old = found[row.id], old.state.rawValue <= row.state.rawValue { return }
            found[row.id] = row
        }
        if rc == SQLITE_ERROR {
            return .failed(tr("T3 Code changed its data format. This app needs an update.", "T3 Code har endret formatet. Appen må oppdateres."))
        }
        guard rc == SQLITE_DONE else { return .failed(tr("Can't read the threads right now", "Får ikke lest trådene akkurat nå")) }
        return .rows(found.values.sorted {
            ($0.state.rawValue, $0.since ?? .distantPast, $0.id) < ($1.state.rawValue, $1.since ?? .distantPast, $1.id)
        })
    }

    private func talks(_ sql: String, _ body: (String) -> String?) -> [Talk]? {
        var out: [Talk] = []
        let rc = query(sql) { st in
            guard let t = body(text(st, 3)) else { return }
            out.append(Talk(id: text(st, 0), title: text(st, 1), place: text(st, 2), text: t, at: iso.date(from: text(st, 4)), key: text(st, 5)))
        }
        return rc == SQLITE_DONE ? out : nil
    }

    /// Threads that are not running and not waiting for an approval.
    func idle() -> [Idle]? {
        guard case .rows(let live) = live() else { return nil }
        let busy = Set(live.map(\.id))
        return stopped(idleSQL, except: busy)
    }

    /// Threads with a question open, waiting for the person to answer it.
    func asking() -> [Idle]? { stopped(askingSQL, except: []) }

    private func stopped(_ sql: String, except busy: Set<String>) -> [Idle]? {
        var out: [Idle] = [], seen = busy
        let rc = query(sql) { st in
            let id = text(st, 0), reply = text(st, 6)
            guard !reply.isEmpty, seen.insert(id).inserted else { return }
            out.append(Idle(id: id, title: text(st, 1), provider: text(st, 2), status: text(st, 3), task: text(st, 4),
                            asked: text(st, 5), reply: reply, at: iso.date(from: text(st, 7)), key: text(st, 8)))
        }
        return rc == SQLITE_DONE ? out : nil
    }

    func questions() -> [Talk]? { talks(questionSQL, closingQuestion) }

    func recent() -> [Talk]? {
        talks(recentSQL) { String(plain(String($0.prefix(2000))).replacingOccurrences(of: "\n", with: " ").prefix(160)) }
    }
}
