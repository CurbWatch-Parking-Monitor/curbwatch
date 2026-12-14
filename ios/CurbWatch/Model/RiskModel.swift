import CoreLocation
import Foundation
import Observation

/// Everything the Risk screen shows: which block you're on and how likely a ticket is.
@MainActor
@Observable
final class RiskModel {
    enum Phase: Equatable {
        case loading
        case failed
        case needsPermission
        case denied
        case locating
        /// Location works, but no covered block is nearby.
        case outside
        /// Several blocks are about equally close; ask which one.
        case choosing([BlockCandidate])
        case result(StreetBlock)
    }

    struct HourRisk: Identifiable {
        let hour: Int
        /// The record for this one hour on today's weekday.
        let result: RiskResult
        let isInStay: Bool
        var chance: Double { result.chance }
        var level: RiskLevel { result.level }
        var id: Int { hour }
    }

    struct BetterTime {
        let start: Date
        let result: RiskResult
    }

    /// What the ticket record says about your parking session.
    struct ParkingOutlook {
        let session: ParkingSession
        let block: StreetBlock
        /// The hours the stay covers.
        let window: HourWindow
        /// Chance of a ticket over the whole stay.
        let stay: RiskResult?
        /// The hour you're in, while the stay is running.
        let current: RiskResult?
        /// The first hour still ahead when ticketing clearly picks up.
        let rise: RiskRise?
    }

    struct MapSegment: Identifiable {
        let id: String
        let coordinates: [CLLocationCoordinate2D]
        let level: RiskLevel
        let hasHistory: Bool
        let isFocused: Bool
        /// Part of the street open in the panel.
        let isOnStreet: Bool
        /// Where the ticket open in the panel was written.
        let isTicketPlace: Bool
    }

    static let stayOptions = [1, 2, 4, 8, 12]
    /// GPS fixes worse than this are never trusted to pick a block on their own.
    static let maxTrustedAccuracy = 60.0

    let location = LocationService()
    let parking = ParkingStore()
    let profile = ProfileStore()
    var mapAppearance = MapAppearance.curbWatch
    var preferredPlan: PreviewPlan?
    private(set) var readyOwner: Int?
    private(set) var loadingAccount = false
    private(set) var savingPreferences = false
    var accountError: String?
    var review: LegacyImport?
    @ObservationIgnored private var generation = UUID()

    func clearAccount() {
        generation = UUID()
        readyOwner = nil
        loadingAccount = false
        savingPreferences = false
        review = nil
        accountError = nil
        location.stop()
        suspendNearby()
        manualBlockID = nil
        manualAnchor = nil
        nearby = []
        stayHours = 2
        profile.restore(DriverProfile())
        mapAppearance = .curbWatch
        preferredPlan = nil
        garage.restore([], alerts: false, reset: true)
        parking.restore(nil, preferences: DriverPreferences())
    }

    func reloadAccount() async {
        guard let owner = AccountSession.shared.user?.id, !loadingAccount, review?.importing != true else { return }
        let initial = readyOwner != owner
        // An old session can still be finishing a portal request at account switch.
        // Never leave the new account stuck behind the loading screen.
        if !initial && (savingPreferences || parking.writing || garage.writing || garage.isBusy) {
            accountError = "A save or check is in progress. Reload once it finishes."
            return
        }
        let token = generation
        let parkingRevision = parking.revision
        accountError = nil
        loadingAccount = true
        defer { if generation == token { loadingAccount = false } }
        do {
            let data = try await AccountStorage.load()
            guard generation == token, AccountSession.shared.user?.id == owner else { return }
            let prefs = data.profile
            garage.restore(data.cars, alerts: prefs.ticketAlerts ?? false, reset: initial)
            profile.restore(prefs.contact)
            mapAppearance = prefs.classic == true ? .classic : .curbWatch
            preferredPlan = prefs.plan.flatMap { PreviewPlan(rawValue: $0.lowercased()) }
            if initial || (!parking.writing && parkingRevision == parking.revision) {
                parking.restore(data.current, preferences: prefs, owner: owner)
                if parking.alerts == .allowed { scheduleParkingReminders() }
            }
            useNearby(prefs.nearby ?? false, persist: false)
            if initial { reviewLegacy(owner: owner, automatic: true) }
            readyOwner = owner
            await AccountSession.shared.push.restoreRegistration(data.pushRegistered == true)
        } catch {
            if generation == token {
                accountError = "Couldn’t load your account. Check your connection and retry."
            }
        }
    }

    func reviewLegacy(owner: Int, automatic: Bool = false) {
        let candidate = LegacyImport(owner: owner)
        review = candidate.hasData ? candidate : nil
        if !automatic && review == nil { accountError = "No earlier data found on this iPhone." }
    }

    private func savePreferences(_ changes: DriverPreferences, then apply: @escaping @MainActor () -> Void) {
        guard let owner = readyOwner else { return }
        guard !savingPreferences, !loadingAccount else {
            accountError = "Your account is updating. Try this change again in a moment."
            return
        }
        accountError = nil
        let token = generation
        savingPreferences = true
        Task {
            defer { if token == generation { savingPreferences = false } }
            guard token == generation, owner == AccountSession.shared.user?.id else { return }
            do {
                try await changes.save()
                if token == generation { apply() }
            } catch {
                if token == generation { accountError = "Settings weren’t saved. Please try again." }
            }
        }
    }

    func changeAppearance(_ value: MapAppearance) {
        savePreferences(DriverPreferences(classic: value == .classic)) { self.mapAppearance = value }
    }

    func changePlan(_ value: PreviewPlan?) {
        savePreferences(DriverPreferences(plan: value?.rawValue.capitalized ?? "")) { self.preferredPlan = value }
    }
    #if DEBUG
    /// Saved vehicles and their tickets (sample ones with `-CWVehiclesDemo`; see `VehiclesDemo`).
    let garage = VehiclesDemo.store() ?? VehicleStore()
    #else
    /// Saved vehicles and their tickets.
    let garage = VehicleStore()
    #endif
    var stayHours = 2
    var now = Date.now
    private(set) var city: CityRiskMap?
    /// City-wide patterns for the search page, built with the city.
    private(set) var insights: CityInsights?
    /// Places ticket locations on the city's streets; built with the city.
    private(set) var ticketLocator: TicketLocator?
    private(set) var didFailToLoad = false
    private(set) var nearby: [BlockCandidate] = []
    private(set) var manualBlockID: Int?
    /// Where the person was when they picked a block by hand. Walking well away
    /// from it hands control back to GPS.
    @ObservationIgnored private var manualAnchor: CLLocation?

    init() {
        location.onUpdate = { [weak self] location in self?.locationChanged(location) }
    }

    private(set) var online = false
    private(set) var mapRevision = 0
    private(set) var truncated = false
    private var noCoverage = false
    private var cityCode: String?
    var isWashingtonDC: Bool { cityCode == DCTicketServices.code }
    var isNewYorkCity: Bool { cityCode == NYCTicketServices.code }
    var ticketCity: String? { cityCode }
    var shouldRefreshSyracuseVehicles: Bool { !online || (city != nil && cityCode == "us-ny-syracuse") }
    @ObservationIgnored private var queryCenter: CLLocation?
    @ObservationIgnored private var queriedAt = Date.distantPast
    @ObservationIgnored private var download: Task<Void, Never>?

    func suspendNearby() {
        guard online else { return }
        online = false
        download?.cancel()
        queryCenter = nil
        replaceMap(nil)
    }

    func useNearby(_ enabled: Bool, persist: Bool = true) {
        guard online != enabled else { return }
        if persist {
            savePreferences(DriverPreferences(nearby: enabled)) { self.useNearby(enabled, persist: false) }
            return
        }
        online = enabled
        download?.cancel()
        queryCenter = nil
        replaceMap(nil)
        Task { await load() }
    }

    private func replaceMap(_ map: CityRiskMap?, code: String? = nil) {
        mapRevision += 1
        city = map
        cityCode = code
        ticketLocator = nil
        insights = nil
        nearby = []
        manualBlockID = nil
        manualAnchor = nil
        didFailToLoad = false
        noCoverage = false
        truncated = false
    }

    func retryNearby() {
        queryCenter = nil
        if let fix = location.location { locationChanged(fix) }
    }

    private func fetchNearby(_ fix: CLLocation) {
        guard online, location.authorization == .allowed, fix.horizontalAccuracy >= 0 else { return }
        if let queryCenter, queryCenter.distance(from: fix) < 400,
           Date.now.timeIntervalSince(queriedAt) < (didFailToLoad ? 30 : 900) { return }
        queryCenter = fix
        queriedAt = .now
        download?.cancel()
        // Keep the previous ticket jurisdiction while loading a new map.
        if city != nil || noCoverage || didFailToLoad { replaceMap(nil, code: cityCode) }
        let point = MobileAPI.Radius(fix.coordinate.latitude, fix.coordinate.longitude)
        download = Task {
            do {
                let (map, code, clipped) = try await MobileAPI.shared.nearby(point)
                guard !Task.isCancelled, online, location.authorization == .allowed else { return }
                replaceMap(map, code: code)
                noCoverage = map == nil
                truncated = clipped
                if let map, code == "us-ny-syracuse" { ticketLocator = TicketLocator(city: map) }
                if let current = location.location {
                    nearby = map?.candidates(near: current.coordinate, within: 250) ?? []
                }
                if parkedBlock != nil { await parking.refreshAlerts { self.parkingReminders() } }
            } catch {
                if !Task.isCancelled { didFailToLoad = true }
            }
        }
    }

    // MARK: - Loading

    @ObservationIgnored private var cityLoad: Task<(CityRiskMap, TicketLocator, CityInsights), Error>?

    /// Warm just the bundled street data while the account form is on screen.
    /// A fast sign-in and the map share the same read.
    func prepareCity() async {
        guard city == nil else { return }
        guard !online else { return }
        let generation = mapRevision
        let load = cityLoad ?? Task.detached(priority: .userInitiated) {
            let city = try CityRiskMap.loadBundled()
            return (city, TicketLocator(city: city), CityInsights(city: city))
        }
        cityLoad = load
        defer { cityLoad = nil }
        do {
            let (city, locator, insights) = try await load.value
            guard self.city == nil, !online, mapRevision == generation else { return }
            self.city = city
            cityCode = "us-ny-syracuse"
            self.insights = insights
            ticketLocator = locator
            didFailToLoad = false
        } catch {
            didFailToLoad = true
        }
    }

    func load() async {
        if online {
            await resumeParking()
            return
        }
        await prepareCity()
        guard !Task.isCancelled, city != nil else { return }
        if let current = location.location { locationChanged(current) }
        await resumeParking()
    }

    func resumeParking() async {
        parking.retryPending()
        parking.dismissOldPin()
        location.resumeIfAuthorized()
        if location.authorization != .allowed {
            nearby = []
            if online {
                download?.cancel()
                queryCenter = nil
                replaceMap(nil)
            }
        } else if online, let fix = location.location {
            locationChanged(fix)
        }
        guard city != nil, parking.session == nil || parkedBlock != nil else { return }
        await refreshParkingAlerts()
    }

    func refreshParkingAlerts() async {
        await parking.refreshAlerts { self.parkingReminders() }
    }

    // MARK: - What to show

    var phase: Phase {
        if !online && city == nil { return didFailToLoad ? .failed : .loading }
        if let city, let manualBlockID { return .result(city.blocks[manualBlockID]) }
        switch location.authorization {
        case .denied: return .denied
        case .notDetermined: return location.isRequesting ? .locating : .needsPermission
        case .allowed: break
        }
        guard let current = location.location else { return .locating }
        if city == nil { return didFailToLoad ? .failed : (noCoverage ? .outside : .loading) }
        let radius = Self.matchRadius(for: current)
        let close = nearby.filter { $0.distance <= radius }
        guard let best = close.first else { return .outside }
        if Self.isConfident(close, accuracy: current.horizontalAccuracy) { return .result(best.block) }
        return .choosing(Array(close.prefix(4)))
    }

    var isFollowingLocation: Bool { manualBlockID == nil }

    /// True when the block shown is where you are: found by GPS, or picked from
    /// the blocks right around you (rather than looked up somewhere else).
    var isShowingYourBlock: Bool {
        guard let manualBlockID else { return location.authorization == .allowed }
        return nearby.contains { $0.block.id == manualBlockID && $0.distance <= 120 }
    }

    var focusedBlock: StreetBlock? {
        if case .result(let block) = phase { block } else { nil }
    }

    var clock: CityClock? { city.map { CityClock(timeZone: $0.timeZone) } }

    var stayWindow: HourWindow? { clock?.window(startingAt: now, hours: stayHours) }

    func risk(for block: StreetBlock) -> RiskResult? {
        guard let city, let stayWindow else { return nil }
        return city.activity(for: block, in: stayWindow)
    }

    /// Other blocks close to you, for a quick "not this one?" switch.
    var alternatives: [BlockCandidate] {
        guard isFollowingLocation, let focused = focusedBlock else { return [] }
        return Array(nearby.filter { $0.block.id != focused.id && $0.distance <= 120 }.prefix(3))
    }

    /// One-hour risk for every hour of today, highlighting the hours of `window`,
    /// or of the stay you're planning.
    func hourlyRisk(for block: StreetBlock, highlighting window: HourWindow? = nil) -> [HourRisk] {
        guard let city, let clock, let stayWindow = window ?? stayWindow else { return [] }
        let today = clock.weekday(of: now)
        return (0..<24).map { hour in
            let result = city.risk(for: block, in: HourWindow(weekday: today, startHour: hour, hourCount: 1))
            let offset = (hour - stayWindow.startHour + 24) % 24
            let inStay = stayWindow.weekday == today && hour >= stayWindow.startHour
                && offset < stayWindow.hourCount
            return HourRisk(hour: hour, result: result, isInStay: inStay)
        }
    }

    /// A start time in the next 8 hours that makes the same stay clearly safer.
    func betterTime(for block: StreetBlock) -> BetterTime? {
        guard let city, let clock, let current = risk(for: block) else { return nil }
        let hourStart = clock.calendar.dateInterval(of: .hour, for: now)?.start ?? now
        var best: BetterTime?
        for hoursLater in 1...8 {
            guard let start = clock.calendar.date(byAdding: .hour, value: hoursLater, to: hourStart) else { continue }
            let result = city.risk(for: block, in: clock.window(startingAt: start, hours: stayHours))
            if result.chance < (best?.result.chance ?? current.chance) {
                best = BetterTime(start: start, result: result)
            }
        }
        guard let best, current.chance - best.result.chance >= 0.1 else { return nil }
        return best
    }

    /// The most blocks the map draws at once, the ones nearest the middle of the
    /// view first. Every line is its own map overlay, and MapKit slows down and
    /// balloons in memory with many more than this.
    static let maxMapBlocks = 200
    /// Zoomed out wider than this (in degrees of longitude), streets are too small
    /// to read, so the map shows only your block. Syracuse is about 0.12° across.
    static let maxStreetMapSpan = 0.3

    /// Map lines for the blocks in `area`, or, before the map has reported what it
    /// shows, for the blocks around you, coloured by their risk for this stay. Your
    /// block, every block of `street` and the blocks of `ticket`'s place are always
    /// included. Only blocks the data covers are drawn.
    func mapSegments(in area: MapArea?, street: StreetEntry? = nil, ticket: TicketPlace? = nil) -> [MapSegment] {
        guard let city, let stayWindow else { return [] }
        var blocks: [StreetBlock] = []
        if let area {
            blocks = area.longitudeSpan > Self.maxStreetMapSpan ? [] : city.blocks(in: area, limit: Self.maxMapBlocks)
        } else if let center = focusedBlock?.center ?? location.location?.coordinate {
            blocks = city.candidates(near: center, within: 450).map(\.block)
        }
        let focusedID = focusedBlock?.id
        let streetIDs = Set(street?.blockIDs ?? [])
        let ticketIDs = ticket?.highlightedBlockIDs ?? []
        var shown = Set(blocks.map(\.id))
        for id in (street?.blockIDs ?? []) + ticketIDs + [focusedID].compactMap(\.self) where city.blocks.indices.contains(id) && shown.insert(id).inserted {
            blocks.append(city.blocks[id])
        }
        let ticketSet = Set(ticketIDs)
        return blocks.flatMap { block in
            let activity = city.activity(for: block, in: stayWindow)
            return block.lines.enumerated().map { index, line in
                MapSegment(
                    id: "\(mapRevision)-\(block.id)-\(index)", coordinates: line, level: activity?.level ?? .low,
                    hasHistory: activity != nil, isFocused: block.id == focusedID,
                    isOnStreet: streetIDs.contains(block.id), isTicketPlace: ticketSet.contains(block.id)
                )
            }
        }
    }

    // MARK: - Vehicles

    /// Where a saved ticket was written, on the city's streets.
    func place(for ticket: SavedTicket) -> TicketPlace {
        ticketLocator?.place(for: ticket.locationName) ?? .unplaced
    }

    // MARK: - Parking

    /// The block you parked on.
    var parkedBlock: StreetBlock? {
        guard let city, let session = parking.session else { return nil }
        if let key = session.blockKey { return city.blocks.first { $0.key == key } }
        guard !online, city.blocks.indices.contains(session.blockID) else { return nil }
        return city.blocks[session.blockID]
    }

    var parkingOutlook: ParkingOutlook? {
        guard let city, let clock, let session = parking.session, let block = parkedBlock else { return nil }
        let window = clock.window(startingAt: session.start, hours: session.hours)
        let isRunning = (session.start..<session.end).contains(now)
        return ParkingOutlook(
            session: session,
            block: block,
            window: window,
            stay: city.activity(for: block, in: window),
            current: isRunning ? city.activity(for: block, in: clock.currentHour(at: now)) : nil,
            rise: city.riskRise(for: block, from: max(now, session.start), to: session.end, clock: clock)
        )
    }

    /// Starts a session on the block shown, for the stay picked. The car's pin goes
    /// where you are when GPS puts you on that block, otherwise mid-block.
    func parkHere() {
        guard let block = focusedBlock else { return }
        var spot = block.center
        var source = ParkingSession.Source.blockCenter
        if let here = location.location, here.horizontalAccuracy >= 0, here.horizontalAccuracy <= Self.maxTrustedAccuracy,
           nearby.contains(where: { $0.block.id == block.id && $0.distance <= 75 }) {
            spot = here.coordinate
            source = .gps
        }
        now = .now
        startParking(ParkingSession(
            blockID: block.id, start: now, hours: stayHours, latitude: spot.latitude, longitude: spot.longitude,
            source: source, blockKey: block.key
        ))
    }

    /// Starts the same stay again from now, in the same spot.
    func restartParking() {
        guard var session = parking.session else { return }
        now = .now
        session.start = now
        startParking(session)
    }

    func extendParking() {
        guard var stay = parking.active else { return }
        stay.hours = min(stay.hours + 1, ParkingSession.maxHours)
        parking.submit(stay) { [weak self] in self?.scheduleParkingReminders() }
    }

    func leaveParking() {
        guard var stay = parking.active else { return }
        stay.current = false
        stay.left_at = Date.now.ISO8601Format()
        parking.submit(stay)
    }

    func setParkingReminders(_ on: Bool, lead: ParkingReminders.Lead? = nil) {
        savePreferences(DriverPreferences(remind: on, lead: lead?.rawValue)) {
            self.parking.setRemindersOn(on, lead: lead)
            if on { self.scheduleParkingReminders() }
        }
    }

    private func startParking(_ session: ParkingSession) {
        let city = parking.active?.city ?? cityCode ?? "us-ny-syracuse"
        var stay = AccountStay(session, city: city, street: parkedBlock?.streetName ?? focusedBlock?.streetName)
        stay.replaces = parking.active?.client_id
        parking.submit(stay) { [weak self] in self?.scheduleParkingReminders() }
    }

    private func scheduleParkingReminders() {
        parking.schedule(parkingReminders())
    }

    private func parkingReminders() -> [ParkingReminder] {
        guard let city, let clock, let session = parking.session, let block = parkedBlock else { return [] }
        return ParkingReminders.make(
            for: session, block: block, city: city, clock: clock, now: .now, lead: parking.reminderLead
        )
    }

    // MARK: - Actions

    func requestLocation() {
        location.start()
    }

    func select(_ block: StreetBlock) {
        guard let city, city.blocks.indices.contains(block.id), city.blocks[block.id] == block else { return }
        manualBlockID = block.id
        manualAnchor = location.location
    }

    /// Tapping the map checks the block under your finger.
    func selectBlock(near coordinate: CLLocationCoordinate2D) -> Int? {
        guard let candidate = city?.candidates(near: coordinate, within: 40).first else { return nil }
        select(candidate.block)
        return candidate.block.id
    }

    func followLocation() {
        manualBlockID = nil
        manualAnchor = nil
        if location.authorization != .denied { location.start() }
    }

    func exploreBusiestBlock() {
        guard let block = city?.busiestBlock else { return }
        manualBlockID = block.id
        manualAnchor = nil
    }

    private func locationChanged(_ current: CLLocation) {
        if online { fetchNearby(current) }
        guard let city else { return }
        nearby = city.candidates(near: current.coordinate, within: 250)
        if let manualAnchor, current.distance(from: manualAnchor) > 250 {
            manualBlockID = nil
            self.manualAnchor = nil
        }
    }

    static func matchRadius(for location: CLLocation) -> Double {
        location.horizontalAccuracy <= maxTrustedAccuracy ? 75 : min(200, location.horizontalAccuracy * 1.5)
    }

    /// Confident when the fix is precise and the runner-up block is clearly farther.
    static func isConfident(_ candidates: [BlockCandidate], accuracy: Double) -> Bool {
        guard accuracy >= 0, accuracy <= maxTrustedAccuracy, let first = candidates.first else { return false }
        guard candidates.count > 1 else { return true }
        return candidates[1].distance - first.distance > max(12, accuracy / 2)
    }
}
