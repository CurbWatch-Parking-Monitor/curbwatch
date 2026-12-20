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
        case address(SearchAddress)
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

    static let stayOptions = [1, 2, 4, 8, 12]
    /// GPS fixes worse than this are never trusted to pick a block on their own.
    static let maxTrustedAccuracy = 60.0

    private(set) var maps: OfflineMaps
    let location = LocationService()
    let parking = ParkingStore()
    let profile = ProfileStore()
    var mapAppearance = MapAppearance.curbWatch
    var preferredPlan: PreviewPlan?
    private(set) var readyOwner: Int?
    private(set) var seenTips: Set<FirstRunTour.Step> = []
    private(set) var loadingAccount = false
    private(set) var savingPreferences = false
    var accountError: String?
    @ObservationIgnored private var generation = UUID()

    @ObservationIgnored private var snapshotTask: Task<AccountStorage, Error>?

    func clearAccount() {
        checkingCoverage = false
        selectingGPS = false
        snapshotTask?.cancel()
        snapshotTask = nil
        generation = UUID()
        readyOwner = nil
        seenTips.removeAll()
        loadingAccount = false
        savingPreferences = false
        accountError = nil
        location.stop()
        inspection = nil
        searchedAddress = nil
        blockMemory = nil
        rememberedBlock = nil
        cachedStay = nil
        suspendNearby()
        maps = OfflineMaps()
        replaceMap(nil)
        loadedRevision = nil
        manualBlockID = nil
        manualAnchor = nil
        localCandidates = []
        stayHours = 2
        profile.restore(DriverProfile())
        mapAppearance = .curbWatch
        preferredPlan = nil
        garage.restore([], alerts: false, reset: true)
        parking.restore(nil, preferences: DriverPreferences())
    }

    func reloadAccount() async {
        guard let owner = AccountSession.shared.user?.id, !loadingAccount else { return }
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
        // A scene becoming inactive cancels its SwiftUI task. Let the account
        // own the read until it finishes or the driver signs out.
        let request = Task { try await AccountSession.shared.snapshot(initial: initial) }
        snapshotTask = request
        defer {
            if generation == token {
                snapshotTask = nil
                loadingAccount = false
            }
        }
        do {
            let data = try await request.value
            guard generation == token, AccountSession.shared.user?.id == owner else { return }
            let prefs = data.profile
            let tips = Set((prefs.tourTips ?? []).compactMap(FirstRunTour.Step.init(rawValue:)))
            seenTips = initial ? tips : seenTips.union(tips)
            garage.restore(data.cars, alerts: prefs.ticketAlerts ?? false, reset: initial)
            profile.restore(prefs.contact)
            mapAppearance = prefs.classic == true ? .classic : .curbWatch
            preferredPlan = prefs.plan.flatMap { PreviewPlan(rawValue: $0.lowercased()) }
            if initial || (!parking.writing && parkingRevision == parking.revision) {
                parking.restore(data.current, preferences: prefs, owner: owner)
                if parking.alerts == .allowed { scheduleParkingReminders() }
            }
            useNearby(prefs.nearby ?? false, persist: false)
            readyOwner = owner
            await AccountSession.shared.push.restoreRegistration(data.pushRegistered == true)
        } catch {
            guard generation == token, AccountSession.shared.user?.id == owner else { return }
            // Only an unexpired Keychain session with completed downloads can
            // open a saved map when the initial account request is unavailable.
            if initial, AccountSession.isTemporary(error), let disk = AccountSession.shared.mapStorage {
                await maps.restore(disk)
                guard generation == token, AccountSession.shared.user?.id == owner else { return }
                if !maps.installed.isEmpty {
                    readyOwner = owner
                    return
                }
            }
            if error is DecodingError {
                accountError = "CurbWatch couldn’t read the account update. Try again later."
            } else if (error as? MobileAPI.Failure)?.status == 429 {
                accountError = "Too many requests. Please wait a minute and try again."
            } else {
                accountError = "Couldn’t connect to CurbWatch. Check your connection and retry."
            }
        }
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

    /// Tips are additive. Keep them out of the visible settings save cycle
    /// so a tip can never delay a parking action or a manual preference change.
    func rememberTips(_ tips: Set<FirstRunTour.Step>) {
        guard let owner = readyOwner, !tips.isSubset(of: seenTips) else { return }
        seenTips.formUnion(tips)
        let snapshot = seenTips.map(\.rawValue).sorted()
        let token = generation
        Task {
            guard token == generation, AccountSession.shared.user?.id == owner else { return }
            // A future visit can retry a failed write. Never store account data on disk.
            try? await DriverPreferences(tourTips: snapshot).save()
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
    /// A street tapped outside the GPS data has its own local IDs. Never use
    /// them to index the driver's current city or a saved ticket.
    private var inspection: (code: String, map: CityRiskMap)?
    private(set) var locationMap: CityRiskMap?
    var city: CityRiskMap? { inspection?.map ?? locationMap }
    var displayedCityCode: String? { inspection?.code ?? cityCode }

    /// Use the live location, even while inspecting a street in another city.
    /// The default Syracuse map and a previous city's cached map alone are
    /// never evidence that the driver is there.
    var spotlightCityCode: String? {
        guard location.authorization == .allowed, let fix = location.location else { return nil }
        return spotlightCity(near: fix, hasNearbyBlocks: !localCandidates.isEmpty)
    }

    func spotlightCity(near fix: CLLocation, hasNearbyBlocks: Bool = false) -> String? {
        // Use the same area as Nearby. A city report doesn't require a match
        // to the exact block, for example when walking through a park.
        let radius = 1_000.0
        guard (0...radius).contains(fix.horizontalAccuracy), let cityCode, let locationMap else { return nil }
        if hasNearbyBlocks { return cityCode }
        return locationMap.candidates(near: fix.coordinate, within: radius).isEmpty ? nil : cityCode
    }

    var inspectingMap: Bool { inspection != nil }
    /// City-wide patterns for the search page, built with the city.
    private var locationInsights: CityInsights?
    var insights: CityInsights? { inspectingMap ? nil : locationInsights }
    /// Places ticket locations on the city's streets; built with the city.
    private(set) var ticketLocator: TicketLocator?
    private(set) var didFailToLoad = false
    private(set) var localCandidates: [BlockCandidate] = []
    var nearby: [BlockCandidate] { inspectingMap ? [] : localCandidates }
    private(set) var manualBlockID: Int?
    private(set) var searchedAddress: SearchAddress?
    @ObservationIgnored private var blockMemory: BlockMemory?
    private var rememberedBlock: StreetBlock?
    /// Where the person was when they picked a block by hand. Walking well away
    /// from it hands control back to GPS.
    @ObservationIgnored private var manualAnchor: CLLocation?

    init(maps: OfflineMaps = OfflineMaps()) {
        self.maps = maps
        location.onUpdate = { [weak self] location in self?.locationChanged(location) }
    }

    private(set) var online = false
    var mappedPlaces: [String] {
        guard let index = maps.index else { return [] }
        return index.releases.values.map { city in
            if city.code == MontgomeryTicketServices.code { return "Bethesda" }
            if city.code == DCTicketServices.code { return "Washington, DC" }
            let name = city.header.city
            return name.components(separatedBy: ",").first ?? name
        }.sorted()
    }

    private(set) var mapRevision = 0
    private(set) var truncated = false
    private var noCoverage = false
    private var cityCode: String?
    var isColorado: Bool { displayedCityCode?.hasPrefix("us-co-") == true }
    var isDenver: Bool { displayedCityCode == ColoradoParking.denver }
    var isMontgomery: Bool { cityCode == MontgomeryTicketServices.code }
    var isBuffalo: Bool { cityCode == BuffaloTicketServices.code }
    var isWashingtonDC: Bool { cityCode == DCTicketServices.code }
    var isNewYorkCity: Bool { cityCode == NYCTicketServices.code }
    var ticketCity: String? { cityCode }
    var shouldRefreshSyracuseVehicles: Bool { !online || (city != nil && cityCode == "us-ny-syracuse") }
    @ObservationIgnored private var queryCenter: CLLocation?
    @ObservationIgnored private var queriedAt = Date.distantPast
    @ObservationIgnored private var download: Task<Void, Never>?

    @ObservationIgnored private var checkingCoverage = false
    @ObservationIgnored private var selectingGPS = false
    var observedCity: String { Analytics.city(online || inspectingMap ? displayedCityCode : nil) }

    private func coverage(_ result: String) {
        guard checkingCoverage else { return }
        checkingCoverage = false
        let city = result == "covered" ? observedCity : "undisclosed"
        Analytics.shared.record("coverage_checked", ["city": city, "result": result])
    }

    private func level(_ block: StreetBlock, hours: Int) -> String {
        guard let city, let clock,
              let result = city.activity(for: block, in: clock.window(startingAt: now, hours: hours))
        else { return block.weekdays == nil ? "insufficient_data" : "weekday" }
        switch result.level {
        case .low: return "low"
        case .moderate: return "moderate"
        case .high: return "high"
        }
    }

    func viewed(_ block: StreetBlock) {
        guard focusedBlock?.id == block.id else { return }
        if selectingGPS && isFollowingLocation {
            selectingGPS = false
            Analytics.shared.record("street_selected", ["city": observedCity, "method": "gps"])
        }
        Analytics.shared.view(city: observedCity, hours: stayHours, key: block.key ?? String(block.id),
                              level: level(block, hours: stayHours), online: online && !inspectingMap)
    }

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
            savePreferences(DriverPreferences(nearby: enabled)) {
                self.checkingCoverage = enabled
                self.selectingGPS = enabled
                self.useNearby(enabled, persist: false)
            }
            return
        }
        inspection = nil
        searchedAddress = nil
        online = enabled
        download?.cancel()
        queryCenter = nil
        replaceMap(nil)
        Task { await load() }
    }

    private func replaceMap(_ map: CityRiskMap?, code: String? = nil) {
        mapRevision += 1
        if map == nil || code != cityCode { blockMemory = nil }
        locationMap = map
        rememberedBlock = map.flatMap { blockMemory?.match(in: $0) }
        cityCode = code
        ticketLocator = nil
        locationInsights = nil
        localCandidates = []
        if !inspectingMap {
            manualBlockID = nil
            manualAnchor = nil
        }
        didFailToLoad = false
        noCoverage = false
        truncated = false
    }

    func retryNearby() {
        checkingCoverage = true
        queryCenter = nil
        Task { await load() }
    }

    private func fetchNearby(_ fix: CLLocation) {
        guard online, location.authorization == .allowed, fix.horizontalAccuracy >= 0 else { return }
        if let queryCenter, queryCenter.distance(from: fix) < 400,
           Date.now.timeIntervalSince(queriedAt) < (didFailToLoad ? 30 : 900) {
            if city != nil { coverage("covered") }
            else if noCoverage { coverage("unsupported") }
            return
        }
        queryCenter = fix
        queriedAt = .now
        download?.cancel()
        // Keep the last snapshot usable during refresh. Replace and rematch
        // atomically, so the panel never flashes a block prompt between responses.
        let point = MobileAPI.Radius(fix.coordinate.latitude, fix.coordinate.longitude)
        download = Task {
            let started = Date.now
            do {
                let result: (CityRiskMap?, String?, Bool)
                do {
                    result = try await MobileAPI.shared.nearby(point)
                } catch {
                    guard AccountSession.isTemporary(error), let index = maps.index else { throw error }
                    let coordinate = fix.coordinate
                    let local = try await Task.detached {
                        try index.neighborhood(at: coordinate, radius: 1000)
                    }.value
                    guard let local, maps.installed[local.0] != nil else { throw error }
                    result = (local.1, local.0, false)
                }
                let (map, code, clipped) = result
                guard !Task.isCancelled, online, location.authorization == .allowed else { return }
                replaceMap(map, code: code)
                noCoverage = map == nil
                if checkingCoverage { Analytics.shared.operation("map_load", since: started, result: "success") }
                coverage(noCoverage ? "unsupported" : "covered")
                truncated = clipped
                if let map, code == "us-ny-syracuse" { ticketLocator = TicketLocator(city: map) }
                if let current = location.location {
                    updateCandidates(current)
                }
                if parkedBlock != nil { await parking.refreshAlerts { self.parkingReminders() } }
            } catch {
                if !Task.isCancelled {
                    didFailToLoad = true
                    let offline = (error as? URLError)?.code == .notConnectedToInternet
                    if checkingCoverage { Analytics.shared.operation("map_load", since: started, result: offline ? "offline" : "failed") }
                    coverage(offline ? "offline" : "unavailable")
                }
            }
        }
    }

    // MARK: - Loading

    private var loadedRevision: String?

    func prepareCity(storedOnly: Bool = false) async {
        guard !online else { return }
        let token = generation
        let code = OfflineMaps.syracuse
        do {
            if !storedOnly { try await maps.open() }
            guard let index = maps.index, let revision = index.releases[code]?.revision else {
                throw CityRiskMap.LoadError.missing
            }
            if cityCode == code, locationMap != nil, loadedRevision == revision { return }
            if !storedOnly { try await maps.prepare(code: code) }
            let (city, locator, insights) = try await Task.detached(priority: .userInitiated) {
                guard let city = try index.readMap(code: code) else { throw CityRiskMap.LoadError.missing }
                return (city, TicketLocator(city: city), CityInsights(city: city))
            }.value
            guard generation == token, !online, maps.index === index else { return }
            let key = inspectingMap || manualBlockID == nil ? nil : focusedBlock?.key
            replaceMap(city, code: code)
            if let key { manualBlockID = city.blocks.first(where: { $0.key == key })?.id }
            loadedRevision = revision
            locationInsights = insights
            ticketLocator = locator
            if let fix = location.location { locationChanged(fix) }
        } catch {
            if generation == token && !online { didFailToLoad = true }
        }
    }

    func load() async {
        let token = generation
        if online {
            do { try await maps.open() }
            catch {
                guard generation == token else { return }
                didFailToLoad = true
            }
        } else {
            await prepareCity()
        }
        guard generation == token else { return }
        await resumeParking()
        await maps.sync()
    }

    func resumeParking() async {
        parking.retryPending()
        parking.dismissOldPin()
        location.resumeIfAuthorized()
        if location.authorization != .allowed {
            localCandidates = []
            blockMemory = nil
            rememberedBlock = nil
            if online {
                download?.cancel()
                queryCenter = nil
                replaceMap(nil)
            }
        } else if let fix = location.location {
            locationChanged(fix)
        }
        if let session = parking.session, let key = session.blockKey, parkedBlock == nil {
            try? await maps.prepare(around: session.coordinate, radius: 150)
            guard !Task.isCancelled, parking.session?.blockKey == key else { return }
            cachedStay = nil
            parkingDataRevision &+= 1
        }
        guard city != nil, parking.session == nil || parkedBlock != nil else { return }
        await refreshParkingAlerts()
    }

    func refreshParkingAlerts() async {
        await parking.refreshAlerts { self.parkingReminders() }
    }

    // MARK: - What to show

    enum LocationGap { case uncertain, betweenBlocks, noLocalHistory }

    /// A successful fix with no matches says nothing about the ticket risk.
    /// Keep poor GPS and nearby-but-out-of-range streets distinct from missing history.
    static func locationGap(accuracy: Double, hasNearbyBlocks: Bool) -> LocationGap {
        guard (0...maxTrustedAccuracy).contains(accuracy) else { return .uncertain }
        return hasNearbyBlocks ? .betweenBlocks : .noLocalHistory
    }

    var locationGap: LocationGap {
        Self.locationGap(accuracy: location.location?.horizontalAccuracy ?? -1, hasNearbyBlocks: !localCandidates.isEmpty)
    }

    var phase: Phase {
        if let searchedAddress, manualBlockID == nil { return .address(searchedAddress) }
        if !online && city == nil { return didFailToLoad ? .failed : .loading }
        if let city, let manualBlockID { return .result(city.blocks[manualBlockID]) }
        switch location.authorization {
        case .denied: return .denied
        case .notDetermined: return location.isRequesting ? .locating : .needsPermission
        case .allowed: break
        }
        guard let current = location.location else { return .locating }
        if city == nil { return didFailToLoad ? .failed : (noCoverage ? .outside : .loading) }
        if let rememberedBlock { return .result(rememberedBlock) }
        let radius = Self.matchRadius(for: current)
        let close = nearby.filter { $0.distance <= radius }
        guard let best = close.first else { return .outside }
        if Self.isConfident(close, accuracy: current.horizontalAccuracy) { return .result(best.block) }
        return .choosing(Array(close.prefix(4)))
    }

    var isFollowingLocation: Bool { manualBlockID == nil && searchedAddress == nil }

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
        guard let city = window == nil ? city : parkingMap, city.weeks >= 4,
              let stayWindow = window ?? stayWindow else { return [] }
        let today = CityClock(timeZone: city.timeZone).weekday(of: now)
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

    // MARK: - Vehicles

    /// Where a saved ticket was written, on the city's streets.
    func place(for ticket: SavedTicket) -> TicketPlace {
        ticketLocator?.place(for: ticket.locationName) ?? .unplaced
    }

    // MARK: - Parking

    private var parkingDataRevision = 0
    @ObservationIgnored private var cachedStay: (key: String, map: CityRiskMap?)?

    /// Keep the timer and reminder calculations tied to the parked block while
    /// another city's streets are being inspected.
    var parkingMap: CityRiskMap? {
        guard let session = parking.session else { return locationMap }
        // Legacy Syracuse timers used positions in a specific snapshot. Never
        // apply an array offset from that snapshot to another city's blocks.
        guard let key = session.blockKey else {
            guard let active = parking.active, active.city == "us-ny-syracuse" else { return nil }
            if cityCode == active.city, !online { return locationMap }
            if cachedStay?.key != active.client_id.uuidString {
                cachedStay = (active.client_id.uuidString, try? maps.index?.readMap(code: OfflineMaps.syracuse))
            }
            return cachedStay?.map
        }
        if locationMap?.blocks.contains(where: { $0.key == key }) == true { return locationMap }
        _ = parkingDataRevision
        if cachedStay?.key != key {
            cachedStay = (key, try? maps.index?.neighborhood(at: session.coordinate, radius: 150)?.1)
        }
        return cachedStay?.map
    }

    var parkingClock: CityClock? {
        parkingMap.map { CityClock(timeZone: $0.timeZone) }
    }

    var parkedBlock: StreetBlock? {
        guard let city = parkingMap, let session = parking.session else { return nil }
        if let key = session.blockKey { return city.blocks.first { $0.key == key } }
        guard !online else { return nil }
        if let keys = maps.index?.releases[OfflineMaps.syracuse]?.header.legacyKeys {
            guard keys.indices.contains(session.blockID) else { return nil }
            return city.blocks.first { $0.key == keys[session.blockID] }
        }
        guard city.blocks.indices.contains(session.blockID) else { return nil }
        return city.blocks[session.blockID]
    }

    var parkingOutlook: ParkingOutlook? {
        guard let city = parkingMap, let session = parking.session, let block = parkedBlock else { return nil }
        let clock = CityClock(timeZone: city.timeZone)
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
           nearby.contains(where: { $0.block == block && $0.distance <= 75 }) {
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
        startParking(session, restart: true)
    }

    func extendParking() {
        guard var stay = parking.active else { return }
        stay.hours = min(stay.hours + 1, ParkingSession.maxHours)
        parking.submit(stay) { [weak self] in
            Analytics.shared.followUp("extend")
            self?.scheduleParkingReminders()
        }
    }

    func leaveParking() {
        guard var stay = parking.active else { return }
        stay.current = false
        stay.left_at = Date.now.ISO8601Format()
        parking.submit(stay) { Analytics.shared.followUp("depart") }
    }

    func setParkingReminders(_ on: Bool, lead: ParkingReminders.Lead? = nil) {
        savePreferences(DriverPreferences(remind: on, lead: lead?.rawValue)) {
            if self.parking.remindersOn != on { Analytics.shared.preference("reminders", on) }
            self.parking.setRemindersOn(on, lead: lead)
            if on { self.scheduleParkingReminders() }
        }
    }

    private func startParking(_ session: ParkingSession, restart: Bool = false) {
        let city = parking.active?.city ?? displayedCityCode ?? "us-ny-syracuse"
        var stay = AccountStay(session, city: city, street: parkedBlock?.streetName ?? focusedBlock?.streetName)
        stay.replaces = parking.active?.client_id
        let rating = (restart ? parkedBlock : focusedBlock).map { level($0, hours: session.hours) } ?? "unknown"
        let origin = observedCity
        parking.submit(stay) { [weak self] in
            Analytics.shared.choice(city: origin, hours: session.hours, key: session.blockKey ?? String(session.blockID),
                                    level: rating, restart: restart)
            self?.scheduleParkingReminders()
        }
    }

    private func scheduleParkingReminders() {
        parking.schedule(parkingReminders())
    }

    private func parkingReminders() -> [ParkingReminder] {
        guard let city = parkingMap, let session = parking.session, let block = parkedBlock else { return [] }
        let clock = CityClock(timeZone: city.timeZone)
        return ParkingReminders.make(
            for: session, block: block, city: city, clock: clock, now: .now, lead: parking.reminderLead
        )
    }

    // MARK: - Actions

    func requestLocation() {
        checkingCoverage = true
        selectingGPS = true
        location.start()
    }

    func selectNearby(_ block: StreetBlock) {
        guard locationMap?.blocks.indices.contains(block.id) == true,
              locationMap?.blocks[block.id] == block else { return }
        inspection = nil
        select(block)
    }

    func select(_ block: StreetBlock, method: String = "map") {
        guard let city, city.blocks.indices.contains(block.id), city.blocks[block.id] == block else { return }
        selectingGPS = false
        Analytics.shared.record("street_selected", ["city": observedCity, "method": method])
        searchedAddress = nil
        if !inspectingMap, localCandidates.contains(where: { $0.block == block && $0.distance <= 120 }) {
            blockMemory = BlockMemory(block, confirmed: true)
            rememberedBlock = block
            manualBlockID = nil
            manualAnchor = nil
        } else {
            manualBlockID = block.id
            manualAnchor = location.location
        }
    }

    func select(_ block: StreetBlock, from preview: StreetPreview) {
        if preview.code == cityCode, let local = locationMap?.blocks.first(where: {
            if let key = $0.key { return key == block.key }
            return $0.streetName == block.streetName && $0.number == block.number
        }) {
            inspection = nil
            select(local, method: "search")
        } else {
            inspection = (preview.code, preview.map)
            select(block, method: "search")
        }
    }

    func showAddress(_ address: SearchAddress) {
        inspection = nil
        manualAnchor = nil
        manualBlockID = nil
        searchedAddress = address
        guard let (code, map) = try? maps.index?.neighborhood(at: address.coordinate),
              let candidate = map.candidates(near: address.coordinate, within: 60).first(where: {
                  address.matches($0.block.streetName)
              }) else { return }
        inspection = (code, map)
        Analytics.shared.record("street_selected", ["city": observedCity, "method": "search"])
        manualBlockID = candidate.block.id
    }

    /// Tapping the map checks the block under your finger.
    func selectBlock(near coordinate: CLLocationCoordinate2D) -> Int? {
        if let match = locationMap?.candidates(near: coordinate, within: 40).first {
            inspection = nil
            select(match.block)
            return match.block.id
        }
        guard let (code, map) = try? maps.index?.neighborhood(at: coordinate),
              let match = map.candidates(near: coordinate, within: 40).first else { return nil }
        inspection = (code, map)
        select(match.block)
        return match.block.id
    }

    func followLocation() {
        searchedAddress = nil
        inspection = nil
        manualBlockID = nil
        manualAnchor = nil
        if location.authorization != .denied { requestLocation() }
    }

    func exploreBusiestBlock() {
        guard let block = city?.busiestBlock else { return }
        searchedAddress = nil
        manualBlockID = block.id
        manualAnchor = nil
    }

    /// Nearby is optional. With it off, match the fix against already stored
    /// streets only. This path must never fetch tiles or transmit a location.
    private func matchLocally(_ fix: CLLocation) {
        guard locationMap != nil, location.authorization == .allowed,
              (0...Self.maxTrustedAccuracy).contains(fix.horizontalAccuracy) else { return }
        guard manualBlockID == nil || inspectingMap else { return }
        if let queryCenter, queryCenter.distance(from: fix) < 350 { return }
        queryCenter = fix
        download?.cancel()
        guard let index = maps.index else { return }
        let area = index.visible(in: StreetIndex.region(at: fix.coordinate, radius: 250))
        guard area?.code != "us-ny-syracuse" || cityCode != "us-ny-syracuse" else { return }
        guard area != nil || cityCode != "us-ny-syracuse" else { return }
        download = Task {
            let local = await Task.detached(priority: .userInitiated) {
                Self.storedNeighborhood(at: fix.coordinate, index: index)
            }.value
            guard !Task.isCancelled, !online, maps.index === index, location.authorization == .allowed,
                  manualBlockID == nil || inspectingMap else { return }
            if let (code, map) = local, code != "us-ny-syracuse" {
                replaceMap(map, code: code)
            } else if cityCode != "us-ny-syracuse" {
                await prepareCity(storedOnly: true)
            }
            guard !Task.isCancelled, let current = location.location else { return }
            updateCandidates(current)
            coverage(localCandidates.isEmpty ? "unsupported" : "covered")
        }
    }

    nonisolated static func storedNeighborhood(at coordinate: CLLocationCoordinate2D, index: StreetIndex) -> (String, CityRiskMap)? {
        guard let (code, map) = try? index.neighborhood(at: coordinate, radius: 750),
              !map.candidates(near: coordinate, within: 250).isEmpty else { return nil }
        return (code, map)
    }

    private func locationChanged(_ current: CLLocation) {
        if online, locationMap == nil || current.horizontalAccuracy <= Self.maxTrustedAccuracy {
            fetchNearby(current)
        } else if !online {
            matchLocally(current)
        }
        updateCandidates(current)
        if !online && locationMap != nil { coverage(localCandidates.isEmpty ? "unsupported" : "covered") }
        if let manualAnchor, (0...Self.maxTrustedAccuracy).contains(current.horizontalAccuracy),
           current.distance(from: manualAnchor) > 250 + current.horizontalAccuracy {
            inspection = nil
            manualBlockID = nil
            self.manualAnchor = nil
        }
    }

    private func updateCandidates(_ current: CLLocation) {
        guard let city = locationMap else { return }
        localCandidates = city.candidates(near: current.coordinate, within: 250)
        if var memory = blockMemory {
            let distance = localCandidates.first { $0.block == rememberedBlock }?.distance ?? .infinity
            let left = memory.hasLeft(distance: distance, accuracy: current.horizontalAccuracy, at: current.timestamp)
            blockMemory = left ? nil : memory
            if left { rememberedBlock = nil }
        }
        guard blockMemory == nil else { return }
        let close = localCandidates.filter { $0.distance <= Self.matchRadius(for: current) }
        if let best = close.first, Self.isConfident(close, accuracy: current.horizontalAccuracy) {
            rememberedBlock = best.block
            blockMemory = BlockMemory(best.block, confirmed: false)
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
