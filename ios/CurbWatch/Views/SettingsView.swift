import SwiftUI

struct SettingsView: View {
    let model: RiskModel
    let profile: ProfileStore
    @State private var showingBugReport = false
    @Binding var appearance: MapAppearance
    private var preferred: PreviewPlan? { model.preferredPlan }
    @Binding var visible: Bool
    let onSignOut: () -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    private var transitionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .smooth(duration: 0.36)
    }

    var body: some View {
        NavigationStack {
            List {
                #if CW_SUBSCRIPTION_PREVIEW
                Section {
                    NavigationLink {
                        SubscriptionPlans(preferred: Binding(get: { preferred }, set: { model.changePlan($0) }))
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("CurbWatch", systemImage: "parkingsign.square.fill")
                                .font(.subheadline.bold())
                                .padding(.bottom, 16)
                            Text("Subscription plans")
                                .font(.title2.bold())
                            if let preferred {
                                Text("\(preferred.title) selected · Preview")
                            } else {
                                Text("Preview three plans")
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.2), radius: 2)
                        .padding(.vertical, 14)
                    }
                    .listRowBackground(ParkingPassArt(plan: preferred ?? .plus, banner: true))
                    .environment(\.colorScheme, .dark)
                }
                #endif

                Section {
                    if AccountSession.shared.signedIn {
                        NavigationLink {
                            MonitoringView(vehicles: model.garage.vehicles)
                        } label: {
                            Label("Ticket monitoring", systemImage: "car")
                        }
                        Toggle("Nearby streets", isOn: Binding(get: { model.online }, set: { model.useNearby($0) }))
                    }
                } footer: {
                    Text("Browse Bethesda, Buffalo, Syracuse, New York City and Washington, DC on the map. Nearby streets sends your approximate location to CurbWatch to refresh blocks within 1 km. Panning the map doesn’t send coordinates to CurbWatch.")
                }
                AccountPushSettings()

                if AccountSession.shared.user != nil {
                    Section {
                        Button("Reload account") { Task { await model.reloadAccount() } }
                        if let error = model.accountError { Text(error).foregroundStyle(.red) }
                    } footer: {
                        Text("Your account stores your vehicles, profile, settings and parking history. Saving requires a connection.")
                    }
                }

                Section {
                    NavigationLink {
                        ProfileEditor(store: profile)
                    } label: {
                        HStack(spacing: 12) {
                            ProfileAvatar(avatar: profile.current.avatar, size: 42)
                                .background(.blue.opacity(0.1), in: .circle)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Profile").font(.headline)
                                Group {
                                    if profile.current.name.isEmpty {
                                        Text("Name, email and photo")
                                    } else {
                                        Text(verbatim: profile.current.name).lineLimit(1)
                                    }
                                }
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    Button {
                        showingBugReport = true
                    } label: {
                        Label {
                            Text("Report a bug")
                        } icon: {
                            Image(systemName: "ladybug.fill")
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(.gray.gradient, in: .rect(cornerRadius: 7))
                        }
                    }
                }

                Section {
                    Picker(selection: $appearance) {
                        Text("CurbWatch").tag(MapAppearance.curbWatch)
                        Text("Classic").tag(MapAppearance.classic)
                    } label: {
                        Label("Map style", systemImage: "map.fill")
                    }
                } header: {
                    Text("Map")
                }

                NotificationSettingsSection(model: model)

                AccountSettingsSection(onSignOut: onSignOut)

                Section {
                    NavigationLink {
                        DataDetails(city: model.city)
                    } label: {
                        Label("Data & privacy", systemImage: "hand.raised.fill")
                    }
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: {
                        HStack {
                            Label("App permissions", systemImage: "gearshape.fill")
                            Spacer()
                            Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text("CurbWatch \(version)")
                    }
                }
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .navigationTitle("Settings")
            .sheet(isPresented: $showingBugReport) { BugReportView() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    // A native toolbar item shares the Duo's status-column slot
                    // and the system's back-to-close symbol transition.
                    Button("Close settings", systemImage: "xmark", action: close)
                }
            }
            // Start once the list is mounted, outside the cover's nonanimated
            // presentation transaction. Popping a detail must not replay it.
            .task {
                guard !visible else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(transitionAnimation) { visible = true }
            }
        }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }

    private func close() {
        guard visible else { return }
        withAnimation(transitionAnimation, completionCriteria: .removed) {
            visible = false
        } completion: {
            onClose()
        }
    }
}

private struct NotificationSettingsSection: View {
    let model: RiskModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var requestID: UUID?
    @State private var testFailed = false
    @State private var permissionFailed = false
    @State private var backgroundAvailable = true

    var body: some View {
        let garage = model.garage
        let parking = model.parking
        Section {
            Toggle(isOn: Binding(get: { parking.remindersOn }, set: { model.setParkingReminders($0) })) {
                Label("Parking reminders", systemImage: "bell.fill")
            }
            Toggle(isOn: Binding(get: { garage.ticketAlertsEnabled }, set: setTicketAlerts)) {
                Label("On-device ticket alerts", systemImage: "ticket.fill")
            }
            .disabled(requestID != nil && !permissionFailed)
            .task(id: requestID) {
                guard let id = requestID else { return }
                // If the system service stalls, leave the user a working Settings link.
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, requestID == id else { return }
                permissionFailed = true
            }

            if parking.alerts == .denied || permissionFailed {
                Button("Allow notifications in Settings", action: openNotificationSettings)
            } else if garage.ticketAlertsEnabled, parking.alerts == .allowed {
                if !parking.bannersEnabled {
                    Button("Enable banners in Settings", action: openNotificationSettings)
                }
                Button(action: sendTest) {
                    Label("Preview local alert", systemImage: "paperplane")
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Parking reminders let you know when time is running out or ticket activity picks up.")
                Text("On-device alerts come from refreshing your saved Syracuse history. If you also turn on push alerts, you may hear about the same ticket twice.")
                if garage.ticketAlertsEnabled {
                    if garage.vehicles.isEmpty {
                        Text("Save a plate in Vehicles to start tracking tickets.")
                    } else if !backgroundAvailable {
                        Text("Background App Refresh is unavailable. Checks run while CurbWatch is open.")
                    } else {
                        Text("Alerts arrive when a check finds a change. iOS schedules background checks.")
                    }
                }
                if testFailed {
                    Text("Couldn’t send the test alert. Check your notification settings and try again.")
                        .foregroundStyle(.red)
                }
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            backgroundAvailable = UIApplication.shared.backgroundRefreshStatus == .available
            await model.refreshParkingAlerts()
            if parking.alerts == .allowed {
                permissionFailed = false
                if requestID != nil {
                    requestID = nil
                    garage.setTicketAlerts(true)
                }
            }
        }
    }

    private func setTicketAlerts(_ enabled: Bool) {
        testFailed = false
        guard enabled else {
            requestID = nil
            permissionFailed = false
            model.garage.setTicketAlerts(false)
            return
        }
        if model.parking.alerts == .denied || permissionFailed {
            openNotificationSettings()
            return
        }
        let id = UUID()
        requestID = id
        Task {
            await model.parking.requestAlertAccess()
            guard requestID == id else { return }
            requestID = nil
            permissionFailed = model.parking.alerts == .unknown
            model.garage.setTicketAlerts(model.parking.alerts == .allowed)
        }
    }

    private func sendTest() {
        testFailed = false
        Task {
            do { try await TicketAlert.sendTest() }
            catch { testFailed = true }
        }
    }

    private func openNotificationSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
    }
}

private struct DataDetails: View {
    let city: CityRiskMap?

    var body: some View {
        List {
            Section("Parking risk") {
                if let city {
                    Text(city.attribution).font(.headline)
                    Text("\(city.coverageStart.formatted(.dateTime.month(.wide).year())) – \(city.coverageEnd.formatted(.dateTime.month(.wide).year()))")
                }
                Text("CurbWatch uses past parking tickets to estimate risk. Check posted signs for current restrictions.")
            }
            Section("Location") {
                Text("Nearby mode sends rounded coordinates to CurbWatch. Offline mode finds your block on this phone. You can also tap a street to explore it.")
            }
            Section("Account") {
                Text("CurbWatch uses your name and email for your account. Your account stores your editable profile, parking timer and saved vehicles.")
            }
            Section("Parking history") {
                Text("CurbWatch saves the GPS pin or block midpoint, start time and planned duration to your account. I’ve Left records your departure and clears the pin. If a connection drops, CurbWatch can retry while the app stays open. Saved stays have no automatic deletion date.")
            }
            Section("Vehicles") {
                Text("Additional Maryland issuers require separate enrollment. The selected service, Baltimore City Open Data or the issuing agency’s Passport portal, receives your plate and registration state for hourly checks.")
                Text("Saving a vehicle authorizes recurring checks in supported cities. CurbWatch sends your plate to the Syracuse ticket portal. BuffaloNYBillPay receives your plate and state for Buffalo checks. Montgomery County receives your plate and registration state when county monitoring is enabled. For NYC monitoring, CurbWatch stores your plate, state and license type and sends them to NYC Open Data to find matching tickets.")
            }
            LegalLinks()
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .navigationTitle("Data & privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
