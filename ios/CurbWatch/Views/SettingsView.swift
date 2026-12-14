import SwiftUI

struct SettingsView: View {
    let model: RiskModel
    let profile: ProfileStore
    @Binding var appearance: MapAppearance
    @AppStorage("preferredPreviewPlan") private var preferred: PreviewPlan?
    @Binding var visible: Bool
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    private var transitionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .smooth(duration: 0.36)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        SubscriptionPlans(preferred: $preferred)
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

                Section {
                    NavigationLink {
                        AccountView()
                    } label: {
                        Label("Account", systemImage: "person.crop.circle")
                    }
                    if MobileAccount.shared.signedIn {
                        NavigationLink {
                            MonitoringView(vehicles: model.garage.vehicles)
                        } label: {
                            Label("Ticket monitoring", systemImage: "car")
                        }
                        Toggle("Nearby streets", isOn: Binding(get: { model.online }, set: { model.useNearby($0) }))
                    }
                } footer: {
                    Text("Turn on Nearby streets for New York City and Washington, DC. This sends your approximate location to CurbWatch to load streets within 1 km. Turn it off to use the offline Syracuse map.")
                }
                .onChange(of: MobileAccount.shared.signedIn) { _, signedIn in
                    if signedIn { model.useNearby(UserDefaults.standard.bool(forKey: "onlineStreets")) }
                }

                if MobileAccount.shared.user != nil {
                    Section {
                        Toggle("Save parking to my account", isOn: Binding(
                            get: { MobileAccount.shared.saveParking },
                            set: { MobileAccount.shared.enableParking($0) }
                        ))
                        if model.parking.syncFailed && MobileAccount.shared.saveParking {
                            Button("Retry parking upload") { model.parking.syncIfNeeded() }
                        }
                    } footer: {
                        Text("When you save a new spot, CurbWatch stores the GPS pin or block midpoint, start, duration and any recorded departure on your account indefinitely. Turning this off stops uploads and keeps existing records.")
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
                }

                Section {
                    Picker(selection: $appearance) {
                        Text("CurbWatch").tag(MapAppearance.curbWatch)
                        Text("Classic").tag(MapAppearance.classic)
                    } label: {
                        Label("Map style", systemImage: "map.fill")
                    }
                    Toggle(isOn: Binding(get: { model.parking.remindersOn }, set: { model.setParkingReminders($0) })) {
                        Label("Parking reminders", systemImage: "bell.fill")
                    }
                    if model.parking.remindersOn, model.parking.alerts == .denied {
                        Button("Allow notifications in Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                        }
                    }
                } header: {
                    Text("Map & parking")
                } footer: {
                    Text("Get a reminder 15 minutes before your time runs out and before ticket activity usually picks up.")
                }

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
            Section("Parking history") {
                Text("When you save a spot, CurbWatch keeps the GPS pin or block midpoint, start time and planned duration on this iPhone. Tapping I’ve Left records when you tapped and clears the pin. With account saving enabled, new stays also go to CurbWatch. Saved stays have no automatic deletion date.")
            }
            Section("Vehicles") {
                Text("Saving a vehicle while signed in starts account monitoring. Signed-out saves stay on this device. The Syracuse garage sends your plate to the Syracuse ticket portal when you check or refresh tickets. For NYC monitoring, CurbWatch stores your plate, state and license type and sends them to NYC Open Data to find matching tickets.")
            }
            LegalLinks()
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .navigationTitle("Data & privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
