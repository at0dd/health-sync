import AuthenticationServices
import StravaClient
import SwiftUI

/// Settings › Strava: the user's own Strava API app, then signing in with Strava.
struct StravaSettingsView: View {
    @Environment(StravaConnection.self) private var strava
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.openURL) private var openURL
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var isWorking = false
    @State private var isTesting = false
    @State private var testSucceeded = false
    @State private var errorMessage: String?
    @State private var confirmingDisconnect = false
    @State private var confirmingRemove = false
    @FocusState private var focusedField: Field?

    private enum Field { case clientID, clientSecret }

    /// Strava's brand orange, for the connect button.
    static let stravaOrange = Color(red: 252 / 255, green: 76 / 255, blue: 2 / 255)

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                switch strava.status {
                case .notConfigured:
                    apiAppSetup
                case .notConnected, .revoked:
                    if strava.status == .revoked {
                        Section {
                            Label("Strava no longer allows HealthSync access. Connect again to continue.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                        }
                    }
                    connectSection
                    apiAppSummary
                case .connected(let athlete, let missingScopes):
                    connectedSection(athlete: athlete, missingScopes: missingScopes)
                }
            }
            .onChange(of: focusedField) { _, field in
                guard field != nil else { return }
                // Wait for the keyboard to finish appearing, then bring both fields and Save above it.
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    withAnimation { proxy.scrollTo(Self.saveButtonID, anchor: .center) }
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if focusedField == .clientID {
                    Button("Next") { focusedField = .clientSecret }
                }
                Spacer()
                Button("Done") { focusedField = nil }
            }
        }
        .navigationTitle("Strava")
        .alert("Connected", isPresented: $testSucceeded) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your Strava sign-in works.")
        }
        .alert("Couldn't Connect to Strava", isPresented: Binding(
            get: { errorMessage != nil || strava.signInError != nil },
            set: { if !$0 { errorMessage = nil; strava.signInError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? strava.signInError ?? "")
        }
    }

    // MARK: - API app

    private var apiAppSetup: some View {
        Group {
            Section {
                Text("HealthSync connects to Strava through your own Strava API app, so its secret stays with you.")
                VStack(alignment: .leading, spacing: 6) {
                    step(1, "Open Strava's API settings and create an app. Any name and website will do.")
                    step(2, "Set **Authorization Callback Domain** to **\(StravaAuthorization.callbackDomain)**.")
                    step(3, "Copy the **Client ID** and **Client Secret** below.")
                }
                .font(.subheadline)
                Button("Open Strava API Settings", systemImage: "safari") {
                    openURL(URL(string: "https://www.strava.com/settings/api")!)
                }
            } header: {
                Text("Your Strava API App")
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Client ID", text: $clientID)
                        .keyboardType(.numberPad)
                        .focused($focusedField, equals: .clientID)
                        .textContentType(.username)
                    if let problem = clientIDProblem {
                        fieldProblem(problem)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    SecureField("Client Secret", text: $clientSecret)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focusedField, equals: .clientSecret)
                        .submitLabel(.done)
                        .onSubmit { if enteredCredentials.looksValid { save() } }
                    if let problem = clientSecretProblem {
                        fieldProblem(problem)
                    }
                }
            } footer: {
                Text("The Client Secret is kept in your iPhone's Keychain and only sent to Strava.")
            }
            Section {
                Button { save() } label: {
                    Text("Save").fontWeight(.semibold).frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .disabled(!enteredCredentials.looksValid)
                .id(Self.saveButtonID)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
        }
    }

    private static let saveButtonID = "save"

    private var enteredCredentials: StravaCredentials {
        StravaCredentials(clientID: clientID, clientSecret: clientSecret)
    }

    /// Shown only once something has been typed, so an empty form isn't covered in warnings.
    private var clientIDProblem: LocalizedStringKey? {
        let credentials = enteredCredentials
        guard !credentials.clientID.isEmpty, !credentials.clientIDLooksValid else { return nil }
        return "The Client ID is a number, like 12345."
    }

    private var clientSecretProblem: LocalizedStringKey? {
        let credentials = enteredCredentials
        guard !credentials.clientSecret.isEmpty, !credentials.clientSecretLooksValid else { return nil }
        let count = credentials.clientSecret.count
        if !credentials.clientSecret.allSatisfy(\.isHexDigit) {
            return "The Client Secret only has the letters a–f and numbers. Copy it again from Strava."
        }
        return "The Client Secret is 40 characters; this has \(count). Copy it again from Strava."
    }

    private func fieldProblem(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.circle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
            Text(text)
        }
    }

    private var apiAppSummary: some View {
        Section {
            LabeledContent("Client ID", value: strava.credentials?.clientID ?? "")
            Button("Use a Different API App", role: .destructive) { confirmingRemove = true }
                .confirmationDialog("Use a different API app?", isPresented: $confirmingRemove, titleVisibility: .visible) {
                    Button("Disconnect and Remove", role: .destructive) { Task { await strava.removeCredentials() } }
                } message: {
                    Text("HealthSync disconnects from Strava and forgets this Client ID and Secret.")
                }
        } header: {
            Text("Strava API App")
        }
    }

    private func save() {
        do {
            focusedField = nil
            try strava.saveCredentials(StravaCredentials(clientID: clientID, clientSecret: clientSecret))
            clientSecret = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Connection

    private var connectSection: some View {
        Section {
            Button {
                Task { await connect() }
            } label: {
                HStack {
                    Spacer()
                    if isWorking || strava.isFinishingSignIn { ProgressView().tint(.white) } else { Text("Connect with Strava").fontWeight(.semibold) }
                    Spacer()
                }
                .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .tint(Self.stravaOrange)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .disabled(isWorking || strava.isFinishingSignIn)
        } footer: {
            Text("Strava asks you to allow HealthSync to read all your activities, including private ones, and to upload activities. Uploading arrives in a later update.")
        }
    }

    private func connectedSection(athlete: String, missingScopes: [StravaScope]) -> some View {
        Group {
            Section {
                LabeledContent("Connected as", value: athlete.isEmpty ? "Strava athlete" : athlete)
                LabeledContent("Client ID", value: strava.credentials?.clientID ?? "")
                Button {
                    Task { await test() }
                } label: {
                    HStack {
                        Text("Test Connection")
                        if isTesting { Spacer(); ProgressView() }
                    }
                }
                .disabled(isWorking || isTesting)
                Button("Disconnect Strava", role: .destructive) { confirmingDisconnect = true }
                    .confirmationDialog("Disconnect Strava?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
                        Button("Disconnect", role: .destructive) { Task { await strava.removeCredentials() } }
                    } message: {
                        Text("HealthSync stops reading from Strava and removes your API app's Client ID and Secret from this iPhone. Nothing is deleted from Strava or Apple Health.")
                    }
            } header: {
                Text("Connection")
            }
            if !missingScopes.isEmpty {
                Section {
                    Label("You didn't allow \(missingScopes.map(\.explanation).formatted(.list(type: .and))). Some features won't work.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Connect Again") { Task { await connect() } }
                }
            }
        }
    }

    private func connect() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await strava.connect(using: webAuthenticationSession, openURL: openURL)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
        } catch StravaError.accessDenied {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func test() async {
        isTesting = true
        defer { isTesting = false }
        do {
            try await strava.testConnection()
            testSucceeded = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
