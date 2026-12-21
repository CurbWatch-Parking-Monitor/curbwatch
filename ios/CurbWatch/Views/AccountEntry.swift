import SwiftUI
import SentrySwift

/// The account gate is the root of the window, beneath the existing launch animation.
struct AccountRoot: View {
    let model: RiskModel
    @Environment(AccountSession.self) private var account
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var signingIn = false
    @State private var reveal = AccountReveal()

    var body: some View {
        let home = account.user != nil && !signingIn
        ZStack {
            if account.needsRestore {
                VStack(spacing: 16) {
                    if let message = account.message {
                        Text(message)
                        Button("Try again") { Task { await resumeAccount() } }
                    } else {
                        ProgressView("Opening CurbWatch")
                    }
                }
            } else if home {
                if model.readyOwner != account.user?.id {
                    VStack(spacing: 18) {
                        if let error = model.accountError {
                            Text(error)
                            Button("Retry") { Task { await model.reloadAccount() } }
                            Button("Sign out", action: signOut)
                        } else {
                            ProgressView("Loading your account")
                        }
                    }
                    .padding()
                    .onAppear { reveal.ready(.home) }
                } else if account.shouldWelcome(seenTips: model.seenTips) {
                    WelcomeScreen(onStart: { enterHome(startTour: true) }, onSkip: { enterHome(startTour: false) })
                        .onAppear { reveal.ready(.home) }
                } else {
                    RiskHomeView(model: model, reveal: reveal, onSignOut: signOut)
                }
            } else {
                AccountEntry(authenticate: signIn)
                    .sentryReplayMask()
                    .disabled(signingIn)
                    .onAppear { reveal.ready(.login) }
            }
        }
        .background {
            WindowReader(onDetach: { reveal.window = nil }) { reveal.window = $0 }
        }
        // Swap the native panel and Settings under the blur, without a second slide.
        .transaction(value: home) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .task(id: phase) {
            if phase == .active {
                Analytics.shared.foreground()
                await resumeAccount()
            } else if phase == .background {
                Analytics.shared.background()
            }
        }
        .task(id: phase == .active ? account.user?.id : nil) {
            if phase == .active && !account.needsRestore { await BuddyReminders.refresh() }
        }
        .task(id: account.expiresAt) {
            guard let expiry = account.expiresAt else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                account.expireIfNeeded()
            } catch { return }
        }
        .onChange(of: account.user?.id) { _, id in
            if id == nil {
                model.clearAccount()
                Task { try? await BuddyReminders.replace([], api: nil) }
            }
        }
    }

    // Reading the Keychain makes user.id observable before /me has finished.
    // Keep validation and the initial snapshot on one foreground path.
    private func resumeAccount() async {
        await account.resume()
        guard !Task.isCancelled, account.user != nil, !signingIn else { return }
        await model.reloadAccount()
    }

    private func signIn(_ form: AccountForm) async {
        guard !signingIn else { return }
        reveal.window?.endEditing(true)
        signingIn = true
        await account.authenticate(form)
        guard account.user != nil, phase == .active else {
            signingIn = false
            return
        }
        model.location.refreshAuthorization()
        if model.location.authorization == .allowed { model.location.start() }
        reveal.transition(to: .home, blur: !reduceMotion && !reduceTransparency) {
            signingIn = false
        }
        await model.reloadAccount()
    }

    private func enterHome(startTour: Bool) {
        reveal.transition(to: .home, blur: !reduceMotion && !reduceTransparency) {
            account.respondToWelcome(startTour: startTour)
            if !startTour {
                model.rememberTips(FirstRunTour.accountTips)
            }
        }
    }

    private func signOut() {
        guard !account.busy else { return }
        reveal.transition(to: .login, blur: !reduceMotion && !reduceTransparency) {
            Task {
                await account.signOut()
                // Keychain failure leaves Settings in place with an error.
                if account.user != nil { reveal.ready(.login) }
            }
        }
    }
}

/// The native sheet and floating controls appear above the SwiftUI root.
/// Fade the whole window together, without taking a picture of the credentials.
@MainActor
final class AccountReveal {
    enum Destination { case home, login }
    weak var window: UIWindow?
    private var cover: (UIVisualEffectView, AccountWash)?
    private var destination: Destination?
    private(set) var enteringHome = false
    private var fallback: Task<Void, Never>?
    private var displayLink: CADisplayLink?
    private var framesRemaining = 0
    private var blur = true

    func transition(to target: Destination, blur: Bool, swap: @escaping @MainActor () -> Void) {
        guard cover == nil else { return }
        guard let window, window.windowScene?.activationState == .foregroundActive else { swap(); return }
        self.blur = blur
        let veil = UIVisualEffectView(effect: nil)
        veil.frame = window.bounds
        veil.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        veil.layer.zPosition = 1
        window.addSubview(veil)
        // A live blur alone lets the sudden change in brightness show through.
        // Blend in the login palette only as the blur reaches its peak.
        let wash = AccountWash(frame: veil.bounds)
        wash.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        wash.alpha = 0
        veil.contentView.addSubview(wash)
        cover = (veil, wash)
        if blur { wash.drift(reverse: target == .login) }
        let duration = blur ? (target == .home ? 0.30 : 0.45) : 0.14
        if blur {
            UIView.animate(withDuration: duration, delay: 0, options: .curveEaseInOut) {
                veil.effect = UIBlurEffect(style: .systemThickMaterial)
            }
        }
        UIView.animate(withDuration: duration * 0.72, delay: duration * 0.28, options: .curveEaseInOut) {
            wash.alpha = 1
        } completion: { [self] _ in
            window.endEditing(true)
            destination = target
            enteringHome = target == .home
            // Never block access if a scene is interrupted or the map can't load.
            fallback = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
                self?.ready(target)
            }
            swap()
        }
    }

    func ready(_ target: Destination) {
        guard destination == target else { return }
        destination = nil
        fallback?.cancel()
        fallback = nil
        guard target == .home, let scene = window?.windowScene else {
            uncover()
            return
        }
        // MapKit and the floating rail commit after SwiftUI's first layout.
        // A fixed animation delay can expire while that first frame is still busy.
        framesRemaining = 10
        if #available(iOS 27, *) {
            displayLink = scene.displayLink(target: self, selector: #selector(framePresented))
        } else {
            displayLink = scene.screen.displayLink(withTarget: self, selector: #selector(framePresented))
        }
        guard let displayLink else { uncover(); return }
        displayLink.add(to: .main, forMode: .common)
        fallback = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
            self?.uncover()
        }
    }

    @objc private func framePresented() {
        framesRemaining -= 1
        if framesRemaining == 0 { uncover() }
    }

    private func uncover() {
        displayLink?.invalidate()
        displayLink = nil
        fallback?.cancel()
        fallback = nil
        guard let (veil, wash) = cover else { return }
        let duration = blur ? (enteringHome ? 0.56 : 0.36) : 0.2
        let settle = enteringHome ? 0.0 : 0.05
        if blur {
            UIView.animate(withDuration: duration, delay: settle + duration * 0.2, options: .curveEaseInOut) {
                veil.effect = nil
            }
        }
        UIView.animate(withDuration: duration * 1.2, delay: settle, options: .curveEaseInOut) {
            wash.alpha = 0
        } completion: { _ in
            veil.removeFromSuperview()
            self.enteringHome = false
            self.cover = nil
        }
    }
}

private final class AccountWash: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    func drift(reverse: Bool) {
        let movement = CABasicAnimation(keyPath: "startPoint")
        movement.fromValue = CGPoint.zero
        movement.toValue = CGPoint(x: 0.88, y: 0.25)
        movement.duration = 1.5
        movement.autoreverses = true
        movement.repeatCount = .infinity
        movement.timeOffset = reverse ? movement.duration : 0
        movement.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(movement, forKey: "accountWash")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let gradient = layer as? CAGradientLayer else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        gradient.startPoint = .zero
        gradient.endPoint = CGPoint(x: 1, y: 1)
        gradient.colors = dark
            ? [UIColor(red: 0.08, green: 0.13, blue: 0.19, alpha: 1).cgColor,
               UIColor(red: 0.09, green: 0.07, blue: 0.16, alpha: 1).cgColor]
            : [UIColor(red: 0.88, green: 0.93, blue: 1, alpha: 1).cgColor,
               UIColor(red: 0.96, green: 0.94, blue: 1, alpha: 1).cgColor]
    }
}

struct AccountEntry: View {
    let authenticate: (AccountForm) async -> Void
    @Environment(AccountSession.self) private var account
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type
    @State private var form = AccountForm()
    @State private var codeSentTo: String?
    @State private var resendDate = Date.distantPast
    @State private var verifying = false
    @State private var recovering = false
    @State private var reading: AccountDocument?
    @State private var readerOriginHeight: CGFloat?
    @State private var submittingHeight: CGFloat?
    @FocusState private var focus: AccountFields.Field?
    @State private var credentials = CredentialFocus()

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 720 && !type.isAccessibilitySize
            // Secure entry can briefly change the AutoFill bar height. Keep the same
            // compact canvas for both login fields, with a live scrollable viewport.
            let available = submittingHeight ?? readerOriginHeight ?? geometry.size.height
            // The 18 Pro can leave just over 510 points for email and under 400
            // for secure entry. Keep both in the same layout as the keyboard changes.
            let compactHeight: CGFloat = form.registering ? 395 : 366
            let height = available < 580 ? min(available, compactHeight) : available
            let short = height < 510
            let reserved: CGFloat = verifying ? 380 : (form.registering ? (short ? 435 : 552) : (short ? 366 : 492))
            let logoSpace = height - reserved
            let logo = wide ? min(200, height * 0.42) : (logoSpace < 48 ? 0 : min(144, logoSpace))
            let layout = wide ? AnyLayout(HStackLayout(spacing: 36)) : AnyLayout(VStackLayout(spacing: 0))
            ScrollView {
                layout {
                    AccountLogo()
                        .frame(width: logo, height: logo)
                        .opacity(min(1, logo / 50))
                        .padding(.bottom, wide ? 0 : min(24, logo * 0.18))
                        .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: short ? 4 : 12) {
                        if verifying {
                            SignupVerification(form: $form, resendDate: $resendDate, short: short,
                                               submit: { submit(height: height) }, edit: editRegistration)
                                .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.98)))
                        } else {
                            fields(short: short, height: height, compact: geometry.size.width < 360)
                        }
                    }
                    .disabled(account.busy || submittingHeight != nil)
                }
                .frame(maxWidth: wide ? 880 : 410)
                .padding(.horizontal, wide ? 34 : 24)
                .padding(.vertical, short ? 6 : 18)
                .frame(maxWidth: .infinity, minHeight: height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .background { AccountBackdrop().ignoresSafeArea() }
        .alert("Account deleted", isPresented: Binding(
            get: { account.deletionConfirmed },
            set: { account.deletionConfirmed = $0 }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your CurbWatch account and its server data have been deleted. You’re signed out on all devices.")
        }
        .sheet(isPresented: $recovering) {
            PasswordRecovery(email: $form.email)
                .sentryReplayMask()
        }
        .sheet(item: $reading, onDismiss: { readerOriginHeight = nil }) { document in
            LegalReader(document: document)
                .task {
                    // Let the form return to its resting height behind the open reader.
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    readerOriginHeight = nil
                }
        }
    }

    private func read(_ document: AccountDocument, height: CGFloat) {
        // Keep the tapped link with its row while the keyboard and sheet trade places.
        readerOriginHeight = height
        credentials.dismiss()
        focus = nil
        reading = document
    }

    @ViewBuilder
    private func fields(short: Bool, height: CGFloat, compact: Bool) -> some View {
        let header = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
        header {
            Text(form.registering ? "Create account" : "Sign in")
                .font(short ? .title2.bold() : .largeTitle.bold())
                .fontDesign(.rounded)
                .accessibilityAddTraits(.isHeader)
                .contentTransition(.opacity)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !form.registering {
                Button("Forgot password?") {
                    credentials.dismiss()
                    focus = nil
                    form.password = ""
                    account.message = nil
                    recovering = true
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .accessibilityIdentifier("account.forgot")
            }
        }
        AccountFields(form: $form, focus: $focus, credentials: credentials, compact: compact, short: short) {
            submit(height: height)
        }
        VStack(alignment: .leading, spacing: 0) {
            AgreementRow(document: .privacy, accepted: $form.acceptedPrivacy) { read(.privacy, height: height) }
            AgreementRow(document: .terms, accepted: $form.acceptedTerms) { read(.terms, height: height) }
        }
        if let message = account.message {
            Text(verbatim: message)
                .font(.subheadline)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .onAppear { AccessibilityNotification.Announcement(message).post() }
        }
        let pressed = submittingHeight != nil
        // Handle activation on the capsule itself. A native button's release
        // animation can carry it along with the departing keyboard.
        HStack(spacing: 10) {
            Text(form.registering ? "Send verification code" : "Sign in")
            Image(systemName: "arrow.right").accessibilityHidden(true)
        }
        .accountAction(short: short)
        .contentShape(Capsule())
        .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
        .brightness(pressed ? -0.08 : 0)
        .animation(.easeOut(duration: pressed ? 0.12 : 0.18), value: pressed)
        .onTapGesture { submit(height: height) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { submit(height: height) }
        .disabled(!form.hasAgreed)
        .opacity(form.hasAgreed ? 1 : 0.52)
        .accessibilityIdentifier("account.submit")
        Button(action: switchMode) {
            Text(form.registering ? "Already have an account? **Sign in**" : "New to CurbWatch? **Create account**")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("account.switch")
    }

    private func editRegistration() {
        account.message = nil
        form.verificationCode = ""
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
            verifying = false
        }
    }

    private func switchMode() {
        credentials.dismiss()
        focus = nil
        form.password = ""
        account.message = nil
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
            form.registering.toggle()
        }
    }

    private func submit(height: CGFloat) {
        guard form.hasAgreed, !account.busy, submittingHeight == nil else { return }
        // Hold the logo and fields still as the keyboard leaves under the blur.
        submittingHeight = height
        credentials.dismiss()
        focus = nil
        let request = form
        Task { @MainActor in
            await Task.yield()
            if request.registering && !verifying {
                let address = request.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if address != codeSentTo || resendDate <= .now {
                    guard await account.sendSignupCode(request) else {
                        submittingHeight = nil
                        return
                    }
                    codeSentTo = address
                    resendDate = Date.now.addingTimeInterval(60)
                }
                account.message = nil
                submittingHeight = nil
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) {
                    verifying = true
                }
            } else {
                await authenticate(request)
                if account.user == nil { submittingHeight = nil }
            }
        }
    }
}

private struct AccountFields: View {
    enum Field { case first, last }
    @Binding var form: AccountForm
    @FocusState.Binding var focus: Field?
    let credentials: CredentialFocus
    let compact: Bool
    let short: Bool
    let submit: () -> Void
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(spacing: short ? 6 : 12) {
            if form.registering {
                let names = type.isAccessibilitySize || compact
                    ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                names {
                    TextField("First name", text: $form.first, prompt: Text("First name").foregroundStyle(Color(uiColor: .secondaryLabel)))
                        .textContentType(.givenName)
                        .focused($focus, equals: .first)
                        .onSubmit { focus = .last }
                        .accountField(short: short, active: focus == .first)
                    TextField("Last name", text: $form.last, prompt: Text("Last name").foregroundStyle(Color(uiColor: .secondaryLabel)))
                        .textContentType(.familyName)
                        .focused($focus, equals: .last)
                        .onSubmit { credentials.email?.becomeFirstResponder() }
                        .accountField(short: short, active: focus == .last)
                }
                .textInputAutocapitalization(.words)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            CredentialField(text: $form.email, kind: .email, focus: credentials, registering: form.registering, submit: submit)
                .fixedSize(horizontal: false, vertical: true)
                .accountField(short: short, active: credentials.active == .email, icon: "envelope")
            // Give AutoFill separate fields for creating and entering a password.
            // Reusing the same UITextField can leave the strong password prompt on sign-in.
            CredentialField(text: $form.password, kind: .password, focus: credentials, registering: form.registering, submit: submit)
                .id(form.registering)
                .fixedSize(horizontal: false, vertical: true)
                .accountField(short: short, active: credentials.active == .password, icon: "lock")
            if form.registering {
                Text("Use at least 8 characters.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .autocorrectionDisabled()
        .submitLabel(.next)
    }
}

/// Move directly between the two responders so Next never closes the keyboard.
@MainActor @Observable
private final class CredentialFocus {
    enum Kind { case email, password }
    @ObservationIgnored weak var email: UITextField?
    @ObservationIgnored weak var password: UITextField?
    var active: Kind?

    func dismiss() {
        email?.resignFirstResponder()
        password?.resignFirstResponder()
    }
}

private struct CredentialField: UIViewRepresentable {
    @Binding var text: String
    let kind: CredentialFocus.Kind
    let focus: CredentialFocus
    let registering: Bool
    let submit: () -> Void
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        if kind == .email {
            focus.email = field
            field.placeholder = String(localized: "Email")
            field.keyboardType = .emailAddress
            field.returnKeyType = .next
        } else {
            focus.password = field
            field.placeholder = String(localized: "Password")
            field.isSecureTextEntry = true
            field.returnKeyType = .go
        }
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        return CGSize(width: proposal.width ?? size.width, height: max(44, size.height))
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        field.isEnabled = enabled
        let content: UITextContentType = kind == .email ? .username : (registering ? .newPassword : .password)
        if field.textContentType != content { field.textContentType = content }
        if field.text != text { field.text = text }
    }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: CredentialField
        init(_ parent: CredentialField) { self.parent = parent }
        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }
        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.focus.active = parent.kind
        }
        func textFieldDidEndEditing(_ textField: UITextField) {
            if parent.focus.active == parent.kind { parent.focus.active = nil }
        }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if parent.kind == .email {
                parent.focus.password?.becomeFirstResponder()
            } else {
                parent.submit()
            }
            return false
        }
    }
}

extension View {
    func accountAction(short: Bool) -> some View {
        font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: short ? 48 : 54)
            .background(
                LinearGradient(colors: [Color(red: 0.09, green: 0.37, blue: 0.87),
                                        Color(red: 0.36, green: 0.22, blue: 0.86)],
                               startPoint: .leading, endPoint: .trailing),
                in: Capsule()
            )
    }

    func accountField(short: Bool, active: Bool, icon: String? = nil) -> some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon)
                    .frame(width: 20)
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
            }
            self.frame(minHeight: short ? 46 : 54)
        }
        .padding(.horizontal, 16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(active ? Color.accentColor : .primary.opacity(0.07), lineWidth: active ? 1.5 : 1)
                .allowsHitTesting(false)
        }
    }
}

/// A self-paced introduction before the map and its sheet appear.
struct WelcomeScreen: View {
    let onStart: () -> Void
    let onSkip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var appeared = false

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > 680 && !typeSize.isAccessibilitySize
            // The Duo's status column ends beside the logo. Let the content
            // below it center on the display, keeping scrolling text clear of it.
            let centerOnDisplay = geometry.size.height >= 550 && geometry.size.width < geometry.size.height
                && typeSize < .xxLarge
            let size = wide ? min(196, geometry.size.height * 0.44)
                            : min(128, geometry.size.height * 0.19)
            let layout = wide ? AnyLayout(HStackLayout(spacing: 56)) : AnyLayout(VStackLayout(spacing: 30))
            ScrollView {
                layout {
                    AccountLogo()
                        .frame(width: size, height: size)
                        .background {
                            Circle().fill(.blue.opacity(0.12)).blur(radius: 32)
                            Circle().strokeBorder(.blue.opacity(0.15)).padding(-10)
                            Circle().strokeBorder(.blue.opacity(0.08)).padding(-21)
                        }
                        .scaleEffect(appeared || reduceMotion ? 1 : 0.88)
                        .accessibilityHidden(true)
                    VStack(spacing: 16) {
                        VStack(spacing: 1) {
                            Text("Welcome to")
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text("CurbWatch")
                                .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Welcome to CurbWatch")
                        .accessibilityAddTraits(.isHeader)
                        Text("Compare parking ticket activity by block and hour. Save your spot and get a reminder before it’s time to move.")
                            .font(.body)
                            .lineSpacing(3)
                            .foregroundStyle(.primary.opacity(0.82))
                            .fixedSize(horizontal: false, vertical: true)
                        VStack(spacing: 6) {
                            Button(action: onStart) {
                                HStack(spacing: 10) {
                                    Text("Start the tour")
                                    Image(systemName: "arrow.forward").accessibilityHidden(true)
                                }
                                .accountAction(short: false)
                                .contentShape(.capsule)
                            }
                            .buttonStyle(PosterPress())
                            .accessibilityIdentifier("welcome.start")
                            Button(action: onSkip) {
                                Text("Skip tour")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(minHeight: 44)
                                    .contentShape(.rect)
                            }
                            .accessibilityIdentifier("welcome.skip")
                        }
                        .padding(.top, 10)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 355)
                    .offset(y: appeared || reduceMotion ? 0 : 10)
                }
                .padding(.horizontal, 28)
                .padding(.top, 42)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .ignoresSafeArea(.container, edges: centerOnDisplay ? .horizontal : [])
        }
        .background { AccountBackdrop().ignoresSafeArea() }
        .onAppear {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.55)) { appeared = true }
        }
    }
}

private struct AccountLogo: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            typealias Mark = CurbWatchMark
            let scale = min(size.width, size.height) / 736
            guard scale > 0 else { return }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -144, y: -144)
            if scheme == .dark {
                context.fill(Mark.ring, with: Mark.ringGradient, in: Mark.ringBox)
                context.fill(Mark.w, with: .color(.white))
                context.fill(Mark.car, with: .color(.white), style: FillStyle(eoFill: true))
            } else {
                context.fill(Mark.ring, with: .color(Mark.ink.color()))
                context.fill(Mark.w, with: Mark.wAndCarGradient, in: Mark.wAndCarBox)
                context.fill(Mark.car, with: Mark.wAndCarGradient, in: Mark.wAndCarBox, eoFill: true)
            }
        }
        .accessibilityLabel("CurbWatch")
    }
}

struct AccountBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            dark ? Color(red: 0.042, green: 0.046, blue: 0.084) : Color(red: 0.96, green: 0.97, blue: 1)
            EllipticalGradient(colors: [.indigo.opacity(dark ? 0.29 : 0.16), .clear],
                               center: .topTrailing, endRadiusFraction: 0.88)
            EllipticalGradient(colors: [.cyan.opacity(dark ? 0.12 : 0.13), .clear],
                               center: .topLeading, endRadiusFraction: 0.75)
            EllipticalGradient(colors: [.purple.opacity(dark ? 0.13 : 0.08), .clear],
                               center: .bottomLeading, endRadiusFraction: 0.72)
        }
    }
}

struct AccountSettingsSection: View {
    let model: RiskModel
    let onSignOut: () -> Void
    @Environment(AccountSession.self) private var account
    @State private var confirming = false

    var body: some View {
        if let user = account.user {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(user.firstName) \(user.lastName)").font(.headline)
                    Text(verbatim: user.email).font(.subheadline).foregroundStyle(.secondary)
                }
                if let message = account.message {
                    Text(verbatim: message).foregroundStyle(.red)
                }
                Button {
                    Task { await model.reloadAccount() }
                } label: {
                    Label("Reload account", systemImage: "arrow.clockwise")
                }
                .disabled(model.loadingAccount)
                if let error = model.accountError { Text(error).foregroundStyle(.red) }
                Button("Sign out", role: .destructive) { confirming = true }
                    .disabled(account.busy)
                    .confirmationDialog("Sign out of CurbWatch?", isPresented: $confirming, titleVisibility: .visible) {
                        Button("Sign out", role: .destructive, action: onSignOut)
                    } message: {
                        Text("Your profile, vehicles and parking history stay in your account. Sign back in to access them.")
                    }
                NavigationLink {
                    DeleteAccountView(email: user.email)
                        .sentryReplayMask()
                } label: {
                    Text("Delete account").foregroundStyle(.red)
                }
                .disabled(account.busy)
                .accessibilityIdentifier("account.delete.open")
            } header: {
                Text("Account")
            } footer: {
                Text("Your vehicles, profile, settings and parking history are saved to your account. Saving requires a connection.")
            }
        }
    }
}
