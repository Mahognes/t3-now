import Foundation

final class Model: ObservableObject {
    @Published var snap: Snapshot = .rows([])
    @Published var allQuestions: [Talk] = []
    @Published var allRecent: [Talk] = []
    @Published var showMore = false
    @Published var hidden = UserDefaults.standard.stringArray(forKey: "hiddenQuestions") ?? []
    @Published var folded = UserDefaults.standard.bool(forKey: "recentFolded") {
        didSet { UserDefaults.standard.set(folded, forKey: "recentFolded") }
    }
    @Published var wake: [Nudge: WakeState] = [:]
    /// One check at a time, so the two buttons never message the same thread at once.
    var checking: Bool { wake.values.contains(.checking) }
    var changed: () -> Void = {}

    // Used on `queue` only.
    private let queue = DispatchQueue(label: "t3now.read", qos: .utility)
    private let store = Store()
    private var timer: DispatchSourceTimer?
    private var visible = false
    private var version: Int32?
    private var lastLive: Snapshot?
    private var readAt = Date.distantPast, questionsAt = Date.distantPast, recentAt = Date.distantPast

    var live: [Row] { if case .rows(let r) = snap { r } else { [] } }
    var asking: [Row] { live.filter { $0.state == .needsYou } }
    var working: [Row] { live.filter { $0.state != .needsYou } }
    var questions: [Talk] {
        let busy = Set(live.map(\.id))
        return allQuestions.filter { !busy.contains($0.id) && !hidden.contains($0.key) }
    }
    var recent: [Talk] {
        let above = Set(live.map(\.id) + questions.map(\.id))
        return allRecent.filter { !above.contains($0.id) }
    }

    func hide(_ t: Talk) {
        hidden = (hidden + [t.key]).suffix(200)
        UserDefaults.standard.set(hidden, forKey: "hiddenQuestions")
        changed()
    }

    /// The "why aren't you working?" and "you have a mandate" buttons. Runs off the main thread; takes up to a minute.
    func nudge(_ kind: Nudge) {
        guard !checking, !demo else { return }
        wake[kind] = .checking
        let hidden = Set(hidden)
        DispatchQueue.global(qos: .userInitiated).async {
            let result: WakeState
            do { result = try Wake.go(kind, hidden: hidden, send: true) } catch { result = .failed((error as? WakeError)?.text ?? "\(error)") }
            DispatchQueue.main.async {
                self.wake[kind] = result
                self.queue.async { self.readAt = .distantPast; self.tick() }
                // The answer stays for a while, then the button is plain again.
                DispatchQueue.main.asyncAfter(deadline: .now() + 600) { if self.wake[kind] == result { self.wake[kind] = .idle } }
            }
        }
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    /// The list opens at once with what is already known. This refreshes it, and keeps the recent list fresh while it is open.
    func appear() {
        queue.async {
            self.visible = true; self.recentAt = .distantPast; self.readAt = .distantPast
            self.tick()
        }
    }
    func disappear() { queue.async { self.visible = false } }

    private func tick() {
        let now = Date()
        var snap: Snapshot = .closed
        var questions: [Talk]?, recent: [Talk]?
        if !t3IsRunning() {
            store.close(); version = nil
        } else if !store.open() {
            snap = .failed(tr("Can't find T3 Code's threads", "Finner ikke trådene til T3 Code"))
        } else {
            // Nothing written since last time: skip the queries, but look again now and then.
            let v = store.version()
            if v != nil, v == version, now.timeIntervalSince(readAt) < 30 { return }
            version = v; readAt = now
            snap = store.live()
            if case .failed = snap { version = nil }   // try again on the next tick
            // A question can only appear when a thread stops, so follow the live list.
            if snap != lastLive || now.timeIntervalSince(questionsAt) > 30 { questions = store.questions(); questionsAt = now }
            if visible || recentAt == .distantPast, now.timeIntervalSince(recentAt) > 10 { recent = store.recent(); recentAt = now }
        }
        let first = lastLive == nil
        lastLive = snap
        DispatchQueue.main.async {
            var new = first
            if self.snap != snap { self.snap = snap; new = true }
            if let questions, self.allQuestions != questions { self.allQuestions = questions; new = true }
            if let recent, self.allRecent != recent { self.allRecent = recent }
            if new { self.changed() }
        }
    }

    /// Made-up threads for screenshots.
    func loadDemo() {
        func ago(_ m: Double) -> Date { Date(timeIntervalSinceNow: -m * 60) }
        snap = .rows([
            Row(id: "1", title: "Migrate billing to webhooks", detail: "acme-shop", since: ago(3), helpers: 0, state: .needsYou),
            Row(id: "2", title: "Fix flaky checkout tests", detail: "acme-shop", since: ago(24), helpers: 2, state: .working),
            Row(id: "3", title: "Dark mode for settings", detail: "Design polish", since: ago(6), helpers: 0, state: .working),
            Row(id: "4", title: "Nightly benchmark", detail: "render-engine", since: ago(41), helpers: 0, state: .background)])
        allQuestions = [Talk(id: "5", title: "Choose a date library", place: "acme-shop",
                             text: "Should I remove Moment in the same pull request?", at: ago(12), key: "q")]
        allRecent = [
            Talk(id: "6", title: "Search results are slow", place: "acme-shop", text: "Great, ship it", at: ago(55), key: ""),
            Talk(id: "7", title: "Upgrade to the new SDK", place: "mobile", text: "Can you also update the README?", at: ago(180), key: ""),
            Talk(id: "8", title: "Release notes for 2.4", place: "acme-shop", text: "Shorter, please", at: ago(1500), key: "")]
    }
}
