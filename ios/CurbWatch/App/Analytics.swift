import Foundation

/// First-party observations only. The account scopes local storage and credentials.
/// Never put model objects, form values, localized descriptions or URLs in a payload.
@MainActor
final class Analytics {
    static let shared = Analytics()
    enum Delivery {
        case accepted, unauthorized, invalid(Int?), retry(TimeInterval?)
    }
    typealias Sender = @MainActor (Data) async -> Delivery
    private let defaults: UserDefaults
    private var send: Sender?
    private var owner: Int?
    private var pad = false
    private var storageKey: String { "clientEvents.v1.\(owner ?? 0)" }
    private var queue: [[String: Any]] = []
    private var generation = 0
    private var timer: Task<Void, Never>?
    private var sending = false
    private var failures = 0
    private var retryAt = Date.distantPast
    private var session: String?
    private var sequence = 0
    private var start = Date.distantPast
    private var last = Date.distantPast
    private var active = true
    private var alertAt = Date.distantPast
    private var reminderAt = Date.distantPast
    // These comparison keys never leave memory.
    private var first: (plan: String, key: String, level: String)?
    private var seen = Set<String>()

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func bind(owner: Int, pad: Bool = false, send: @escaping Sender) {
        self.pad = pad
        if self.owner != owner {
            clear()
            self.owner = owner
            if let data = defaults.data(forKey: storageKey),
               let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                queue = Array(events.suffix(249))
                trim()
            }
        }
        self.send = send
        if active && session == nil { begin("launch") }
    }

    func clear() {
        if owner != nil { defaults.removeObject(forKey: storageKey) }
        generation += 1
        owner = nil
        send = nil
        session = nil
        timer?.cancel()
        timer = nil
        sending = false
        retryAt = .distantPast
        failures = 0
        queue.removeAll()
        first = nil
        seen.removeAll()
        alertAt = .distantPast
        reminderAt = .distantPast
    }

    func discardParking() {
        first = nil
        seen.removeAll()
        reminderAt = .distantPast
        queue.removeAll { item in
            guard let name = item["event_name"] as? String else { return true }
            let data = item["event_data"] as? [String: Any]
            return ["parking_choice", "reminder_follow_up", "reminder_observed"].contains(name)
                || data?["operation"] as? String == "parking_sync"
                || data?["preference"] as? String == "reminders"
        }
        persist()
    }

    func foreground() {
        active = true
        guard owner != nil, session == nil else { return }
        begin("resume")
        schedule(after: 0)
    }

    func background() {
        active = false
        guard session != nil else { return }
        append("session_ended", ["foreground_minutes": max(0, min(240, Int(-start.timeIntervalSinceNow / 60)))])
        session = nil
        schedule(after: 0)
    }

    private func begin(_ entry: String) {
        session = UUID().uuidString.lowercased()
        sequence = 0
        start = .now
        first = nil
        seen.removeAll()
        var version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        if version.range(of: #"^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$"#, options: .regularExpression) == nil {
            version = "unknown"
        }
        append("session_started", [
            "entry": entry, "app_version": version, "browser": "native", "browser_major": 0,
            "os": pad ? "ipados" : "ios", "device": pad ? "ipad" : "iphone",
            "os_major": min(99, ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
            "display": pad ? "medium" : "compact"
        ])
    }

    func record(_ name: String, _ fields: [String: Any]) {
        guard owner != nil, active else { return }
        if session == nil || last.timeIntervalSinceNow <= -1800 || start.timeIntervalSinceNow <= -14400 || sequence >= 65534 {
            begin("resume")
        }
        append(name, fields)
    }

    private func append(_ name: String, _ fields: [String: Any]) {
        guard let session else { return }
        last = .now
        sequence += 1
        let minute = Date(timeIntervalSince1970: floor(last.timeIntervalSince1970 / 60) * 60)
        queue.append([
            "event_name": name, "event_data": fields, "surface": "ios", "event_version": 1,
            "event_id": UUID().uuidString.lowercased(), "session_id": session, "sequence": sequence,
            "occurred_at": minute.ISO8601Format()
        ])
        if queue.count > 250 {
            queue.remove(at: queue.firstIndex { $0["event_name"] as? String == "operation_finished" } ?? 0)
        }
        persist()
        schedule(after: queue.count >= 10 ? 0 : 30)
    }

    private func trim() {
        let cutoff = Date.now.addingTimeInterval(-7 * 86400).ISO8601Format()
        queue.removeAll { ($0["occurred_at"] as? String ?? "") < cutoff }
    }

    private func persist() {
        guard owner != nil else { return }
        defaults.set(try? JSONSerialization.data(withJSONObject: queue), forKey: storageKey)
    }

    private func schedule(after delay: TimeInterval) {
        guard !sending, !queue.isEmpty, delay == 0 || timer == nil else { return }
        timer?.cancel()
        let wait = max(delay, retryAt.timeIntervalSinceNow)
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            self?.timer = nil
            await self?.flush()
        }
    }

    func flush() async {
        guard let send, !sending, retryAt <= .now else { return }
        trim()
        let batch = Array(queue.prefix(25))
        guard !batch.isEmpty,
              let body = try? JSONSerialization.data(withJSONObject: ["events": batch]) else { return }
        sending = true
        let expected = generation
        let result = await send(body)
        guard generation == expected else { return }
        sending = false
        var drop = batch
        switch result {
        case .accepted:
            retryAt = .distantPast
            failures = 0
        case .unauthorized:
            clear()
            return
        case .invalid(let index):
            if let index, batch.indices.contains(index) { drop = [batch[index]] }
        case .retry(let seconds):
            failures = min(9, failures + 1)
            let delay = seconds ?? min(300, Double(1 << failures))
            retryAt = .now.addingTimeInterval(delay + .random(in: 0...1))
            drop = []
        }
        let ids = Set(drop.compactMap { $0["event_id"] as? String })
        queue.removeAll { ids.contains($0["event_id"] as? String ?? "") }
        persist()
        schedule(after: 0)
    }

    static func city(_ code: String?) -> String {
        guard let code, ["us-ny-syracuse", "us-ny-buffalo", "us-ny-new-york-city",
                         "us-dc-washington", "us-md-montgomery-county", "us-co-denver",
                         "us-co-boulder", "us-co-colorado-springs"].contains(code) else { return "undisclosed" }
        return code
    }

    static func count(_ n: Int) -> String {
        switch n {
        case 0: "zero"
        case 1: "one"
        case 2: "two"
        case 3...5: "three_to_five"
        default: "six_plus"
        }
    }

    func view(city: String, hours: Int, key: String, level: String, online: Bool) {
        guard owner != nil, active else { return }
        record("activity_viewed", ["city": city, "level": level, "source": online ? "network" : "bundled"])
        let plan = "\(city)/\(hours)"
        if first?.plan != plan {
            first = (plan, key, level)
            seen.removeAll()
        }
        seen.insert(key)
    }

    func choice(city: String, hours: Int, key: String, level: String, restart: Bool) {
        var comparison = "unknown"
        var alternatives = 0
        if let first, first.plan == "\(city)/\(hours)", last.timeIntervalSinceNow > -1800 {
            alternatives = seen.subtracting([key]).count
            if first.level != "high" { comparison = "other" }
            else if level == "high" { comparison = "high_to_high" }
            else if key != first.key && ["low", "moderate"].contains(level) { comparison = "high_to_lower" }
        }
        record("parking_choice", ["level": level, "action": restart ? "restart" : "start",
                                   "comparison": comparison, "alternatives": Self.count(alternatives)])
        first = nil
        seen.removeAll()
        reminderAt = .distantPast
    }

    func reminder(_ identifier: String, phase: String) {
        guard owner != nil, ["parking.rise", "parking.ending", "parking.ended"].contains(identifier) else { return }
        if phase == "opened" { reminderAt = .now }
        record("reminder_observed", ["channel": "local", "kind": String(identifier.dropFirst(8)), "phase": phase])
    }

    func followUp(_ action: String) {
        if reminderAt.timeIntervalSinceNow >= -1800 { record("reminder_follow_up", ["action": action]) }
        reminderAt = .distantPast
    }

    func alert() {
        guard owner != nil else { return }
        alertAt = .now
        record("alert_opened", ["channel": "ios_push", "delay": "unknown"])
    }

    func ticket(fromAlert: Bool = false) {
        let seconds = -alertAt.timeIntervalSinceNow
        let delay = seconds < 300 ? "under_5m" : seconds < 1800 ? "5_to_29m" :
            seconds < 3600 ? "30_to_59m" : seconds < 86400 ? "1_to_23h" : "24h_plus"
        record("ticket_opened", ["entry": fromAlert ? "push" : "history", "since_alert": alertAt == .distantPast ? "unknown" : delay])
    }

    func preference(_ key: String, _ on: Bool) {
        record("preference_changed", ["preference": key, "value": on ? "on" : "off",
                                      "after_alert": max(alertAt, reminderAt).timeIntervalSinceNow >= -1800])
    }

    func operation(_ name: String, since: Date, result: String) {
        let seconds = -since.timeIntervalSinceNow
        let latency = seconds < 0.25 ? "under_250ms" : seconds < 1 ? "250_to_999ms" :
            seconds < 3 ? "1_to_2s" : seconds < 10 ? "3_to_9s" : "10s_plus"
        record("operation_finished", ["operation": name, "result": result, "latency": latency])
    }
}
