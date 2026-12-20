import SwiftUI

struct SettingsView: View {
    let model: RiskModel
    let profile: ProfileStore
    @State private var showingBugReport = false
    @State private var introducingTour = false
    @Binding var appearance: MapAppearance
    private var preferred: PreviewPlan? { model.preferredPlan }
    @Binding var visible: Bool
    let onSignOut: () -> Void
    let onReplayTour: () -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var transitionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .smooth(duration: 0.36)
    }

    var body: some View {
        NavigationStack {
            List {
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
                        withAnimation(transitionAnimation) { introducingTour = true }
                    } label: {
                        Label("Take the CurbWatch tour", systemImage: "sparkles")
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
                    Picker(selection: $appearance) {
                        Text("CurbWatch").tag(MapAppearance.curbWatch)
                        Text("Classic").tag(MapAppearance.classic)
                    } label: {
                        Label("Map style", systemImage: "map.fill")
                    }
                    if AccountSession.shared.signedIn {
                        NavigationLink {
                            OfflineMapsPage(maps: model.maps)
                        } label: {
                            Label("Offline maps", systemImage: "arrow.down.circle")
                        }
                        Toggle("Nearby streets", isOn: Binding(get: { model.online }, set: { model.useNearby($0) }))
                    }
                } header: {
                    Text("Map")
                } footer: {
                    if AccountSession.shared.signedIn {
                        let places = model.mappedPlaces
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Nearby streets uses your approximate location to find blocks within 1 km. Browsing the map can download streets in view.")
                            if places.count > 5 {
                                Text("See all \(places.count) covered areas in Offline maps.")
                            } else if !places.isEmpty {
                                Text("Browse \(places.formatted(.list(type: .and))).")
                            }
                        }
                    }
                }

                AccountSettingsSection(model: model, onSignOut: onSignOut)

                NotificationSettingsSection(model: model)
                AccountPushSettings(model: model)

                Section {
                    LegalLinks()
                    Text("Manage CurbWatch permissions in iPhone Settings.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: {
                    Text("Privacy & permissions")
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
        .accessibilityHidden(introducingTour)
        .overlay {
            if introducingTour {
                WelcomeScreen {
                    onReplayTour()
                    close()
                } onSkip: {
                    withAnimation(transitionAnimation) { introducingTour = false }
                }
                .transition(.opacity)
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
            .disabled(!garage.ticketAlertsEnabled && (requestID != nil || parking.alerts == .denied))
            .task(id: requestID) {
                guard let id = requestID else { return }
                // Show permission guidance if the system service stalls.
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, requestID == id else { return }
                permissionFailed = true
            }

            if parking.alerts == .denied || permissionFailed {
                Text("Allow notifications for CurbWatch in iPhone Settings.")
            } else if garage.ticketAlertsEnabled, parking.alerts == .allowed {
                if !parking.bannersEnabled {
                    Text("Enable banners for CurbWatch in iPhone Settings.")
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
        permissionFailed = false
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
}
