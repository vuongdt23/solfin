import SwiftUI
import JellyfinKit
import PlaybackEngine

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState

    private struct LanguageOption {
        let code: String
        let name: String
    }

    // Jellyfin stores these as ISO 639-3 codes (for example, "eng" and
    // "vie"). Keeping the catalog here makes the picker native and avoids
    // depending on Jellyfin Web's bundled JavaScript.
    private static let languageOptions: [LanguageOption] = [
        ("ara", "Arabic"), ("ben", "Bengali"), ("bul", "Bulgarian"),
        ("cat", "Catalan"), ("ces", "Czech"), ("dan", "Danish"),
        ("deu", "German"), ("ell", "Greek"), ("eng", "English"),
        ("est", "Estonian"), ("fas", "Persian"), ("fin", "Finnish"),
        ("fra", "French"), ("heb", "Hebrew"), ("hin", "Hindi"),
        ("hrv", "Croatian"), ("hun", "Hungarian"), ("ind", "Indonesian"),
        ("isl", "Icelandic"), ("ita", "Italian"), ("jpn", "Japanese"),
        ("kan", "Kannada"), ("kat", "Georgian"), ("khm", "Khmer"),
        ("kor", "Korean"), ("lao", "Lao"), ("lav", "Latvian"),
        ("lit", "Lithuanian"), ("msa", "Malay"), ("nld", "Dutch"),
        ("nor", "Norwegian"), ("pol", "Polish"), ("por", "Portuguese"),
        ("ron", "Romanian"), ("rus", "Russian"), ("slk", "Slovak"),
        ("slv", "Slovenian"), ("spa", "Spanish"), ("srp", "Serbian"),
        ("swe", "Swedish"), ("tam", "Tamil"), ("tel", "Telugu"),
        ("tha", "Thai"), ("tur", "Turkish"), ("ukr", "Ukrainian"),
        ("urd", "Urdu"), ("vie", "Vietnamese"), ("zho", "Chinese"),
        ("yue", "Chinese (Cantonese)"), ("fil", "Filipino"),
        ("swa", "Swahili"), ("amh", "Amharic"), ("aze", "Azerbaijani"),
        ("bel", "Belarusian"), ("bos", "Bosnian"), ("glg", "Galician"),
        ("guj", "Gujarati"), ("hat", "Haitian Creole"), ("kaz", "Kazakh"),
        ("mac", "Macedonian"), ("mar", "Marathi"), ("mon", "Mongolian"),
        ("nep", "Nepali"), ("pus", "Pashto"), ("sin", "Sinhala"),
        ("uzb", "Uzbek"), ("yid", "Yiddish")
    ].map { LanguageOption(code: $0.0, name: $0.1) }
    @Environment(\.dismiss) private var dismiss
    @AppStorage("solfin.autoplayNext") private var autoplayNext = true
    @AppStorage("solfin.featuredAutoAdvance") private var featuredAutoAdvance = true
    @AppStorage("solfin.homeLayout") private var homeLayoutRaw = HomeLayout.cinematic.rawValue
    @AppStorage("solfin.homeHeroStyle") private var homeHeroStyleRaw = HomeHeroStyle.full.rawValue
    @AppStorage("solfin.homeLibraryArtworkStyle") private var libraryArtworkStyleRaw = HomeLibraryArtworkStyle.fan.rawValue
    @AppStorage(SolfinLog.levelKey) private var logLevelRaw = SolfinLogLevel.info.rawValue
    @AppStorage(SolfinLog.directoryKey) private var logDirectory = ""
    @StateObject private var configStore = MPVConfigurationStore()
    @State private var validationMessage: String?
    @State private var cacheStats = MediaAssetCache.Statistics(assetCount: 0, variantCount: 0, sourceBytes: 0, variantBytes: 0, location: "")
    @AppStorage("solfin.cacheMaxEntries") private var cacheMaxEntries = 500
    @AppStorage("solfin.cacheMaxMB") private var cacheMaxMB = 500
    @State private var cacheMessage: String?
    @State private var confirmLocalCredentials = false

    var body: some View {
        TabView {
            Form {
                Section("Home") {
                    Picker("Home layout", selection: $homeLayoutRaw) {
                        ForEach(HomeLayout.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    if HomeLayout.saved(homeLayoutRaw) == .cinematic {
                        Picker("Hero presentation", selection: $homeHeroStyleRaw) {
                            ForEach(HomeHeroStyle.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        Toggle("Automatically advance featured media", isOn: $featuredAutoAdvance)
                    }
                    if HomeLayout.saved(homeLayoutRaw) == .library {
                        Picker("Library artwork", selection: $libraryArtworkStyleRaw) {
                            ForEach(HomeLibraryArtworkStyle.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                    }
                    Text(HomeLayout.saved(homeLayoutRaw).summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("You can also switch layouts using the Home Layout menu on the homepage.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Episodes") {
                    Toggle("Automatically play the next episode", isOn: $autoplayNext)
                }
                Section("Home cards") {
                    Picker("Card type", selection: homeCardTypeBinding) {
                        ForEach(LibraryCardType.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Card size", selection: homeCardSizeBinding) {
                        ForEach(LibraryCardSize.allCases) { Text($0.title).tag($0) }
                    }
                    Text("Continue Watching and Next Up always use their dedicated wide card style.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped).padding(12)
            .tabItem { Label("General", systemImage: "switch.2") }

            playbackSettings
                .tabItem { Label("Playback", systemImage: "play.rectangle") }

            cacheSettings
                .tabItem { Label("Cache", systemImage: "externaldrive") }

            MPVConfigurationView(store: configStore)
                .tabItem { Label("mpv Config", systemImage: "doc.text") }

            loggingSettings
                .tabItem { Label("Logging", systemImage: "doc.badge.gearshape") }

            Form {
                Section("Credential storage") {
                    Picker("Save access tokens", selection: credentialStorageBinding) {
                        ForEach(CredentialStorage.allCases) { Text($0.title).tag($0) }
                    }
                    .disabled(appState.isAuthenticating)
                    Text("Keychain protects tokens with macOS access controls. Local file avoids prompts but stores reusable account tokens in plaintext, readable by other apps running as your user and potentially included in backups.")
                        .font(.caption).foregroundStyle(.secondary)
                    if appState.credentialStorage == .localFile {
                        Text(appState.localCredentialFileURL.path)
                            .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        Text("Owner-only permissions: folder 0700, file 0600. Old Keychain copies are left untouched to avoid more prompts; you can remove them in Keychain Access.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = appState.credentialStorageError {
                        Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                }
                Section("Active Server") {
                    LabeledContent("Server", value: appState.session?.serverURL.absoluteString ?? "Not connected")
                    LabeledContent("User", value: appState.session?.userName ?? "—")
                    if appState.savedSessions.count > 1 {
                        Picker("Switch server", selection: activeServerBinding) {
                            ForEach(appState.savedSessions) { session in
                                Text("\(session.serverURL.host ?? session.serverURL.absoluteString) · \(session.userName)")
                                    .tag(session.id)
                            }
                        }
                        .disabled(appState.isAuthenticating)
                    }
                    if let error = appState.serverSwitchError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(error).foregroundStyle(.red).font(.caption).textSelection(.enabled)
                            if let retry = appState.serverToReauthenticate {
                                Button("Sign In Again…") {
                                    appState.beginReauthenticating(retry)
                                    dismiss()
                                }
                            }
                        }
                    }
                }
                Section("Saved Servers") {
                    ForEach(appState.savedSessions) { session in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.serverURL.host ?? session.serverURL.absoluteString)
                                Text("\(session.userName) · \(session.serverURL.absoluteString)")
                                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            if session.id == appState.session?.id { Text("Active").font(.caption).foregroundStyle(.secondary) }
                            else {
                                Button("Switch") {
                                    Task { await appState.switchServer(to: session) }
                                }
                                .disabled(appState.isAuthenticating)
                            }
                            Button("Forget", role: .destructive) { appState.removeServer(session) }
                        }
                    }
                    Button("Add Server…") {
                        dismiss()
                        DispatchQueue.main.async { appState.beginAddingServer() }
                    }
                    if appState.session != nil {
                        Button("Sign Out of This Server", role: .destructive) {
                            appState.signOut()
                            dismiss()
                        }
                    }
                }
            }
            .formStyle(.grouped).padding(12)
            .tabItem { Label("Account", systemImage: "person.crop.circle") }
        }
        .frame(minWidth: 820, idealWidth: 960, minHeight: 560, idealHeight: 680)
        .confirmationDialog("Store access tokens in a local plaintext file?", isPresented: $confirmLocalCredentials,
                            titleVisibility: .visible) {
            Button("Use Local File") { appState.changeCredentialStorage(to: .localFile) }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This avoids Keychain prompts. Other apps running as your macOS user can read the tokens. Existing loaded sessions will be copied; your password is not saved.")
        }
        .onAppear {
            configStore.load(bundledConfigDir: appState.mpvConfigDir)

        }
    }

    private var credentialStorageBinding: Binding<CredentialStorage> {
        Binding(get: { appState.credentialStorage }, set: { target in
            guard target != appState.credentialStorage else { return }
            if target == .localFile { confirmLocalCredentials = true }
            else { appState.changeCredentialStorage(to: target) }
        })
    }

    private var activeServerBinding: Binding<String> {
        Binding(get: { appState.session?.id ?? "" }, set: { id in
            guard let server = appState.savedSessions.first(where: { $0.id == id }) else { return }
            Task { await appState.switchServer(to: server) }
        })
    }

    @AppStorage("solfin.homeCardSize") private var homeCardSizeRaw = LibraryCardSize.small.rawValue
    @AppStorage("solfin.homeCardType") private var homeCardTypeRaw = LibraryCardType.poster.rawValue

    private var homeCardSizeBinding: Binding<LibraryCardSize> {
        Binding(get: { LibraryCardSize(rawValue: homeCardSizeRaw) ?? .small },
                set: { homeCardSizeRaw = $0.rawValue })
    }
    private var homeCardTypeBinding: Binding<LibraryCardType> {
        Binding(get: { LibraryCardType(rawValue: homeCardTypeRaw) ?? .poster },
                set: { homeCardTypeRaw = $0.rawValue })
    }

    private var cacheSettings: some View {
        Form {
            Section("Overview") {
                LabeledContent("Cached images", value: "\(cacheStats.assetCount)")
                LabeledContent("BGRA variants", value: "\(cacheStats.variantCount)")
                LabeledContent("Source data", value: ByteCountFormatter.string(fromByteCount: cacheStats.sourceBytes, countStyle: .file))
                LabeledContent("BGRA data", value: ByteCountFormatter.string(fromByteCount: cacheStats.variantBytes, countStyle: .file))
                LabeledContent("Total", value: ByteCountFormatter.string(fromByteCount: cacheStats.totalBytes, countStyle: .file))
            }
            Section("Limits") {
                Picker("Maximum entries", selection: $cacheMaxEntries) {
                    Text("50").tag(50)
                    Text("100").tag(100)
                    Text("250").tag(250)
                    Text("500").tag(500)
                    Text("1,000").tag(1_000)
                    Text("2,500").tag(2_500)
                    Text("5,000").tag(5_000)
                    Text("10,000").tag(10_000)
                    Text("Unlimited").tag(0)
                }
                .pickerStyle(.menu)
                Picker("Maximum size", selection: $cacheMaxMB) {
                    Text("50 MB").tag(50)
                    Text("100 MB").tag(100)
                    Text("250 MB").tag(250)
                    Text("500 MB").tag(500)
                    Text("1 GB").tag(1_000)
                    Text("2 GB").tag(2_000)
                    Text("5 GB").tag(5_000)
                    Text("Unlimited").tag(0)
                }
                .pickerStyle(.menu)
                Button("Run Cleanup") { runCacheCleanup() }
            }
            Section("Storage") {
                LabeledContent("Location", value: cacheStats.location).textSelection(.enabled)
                HStack {
                    Button("Refresh") { refreshCache() }
                    Button("Reveal in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: cacheStats.location)) }
                    Button("Clear Cache", role: .destructive) { clearCache() }
                }
                if let cacheMessage { Text(cacheMessage).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped).padding(12)
        .task { refreshCache() }
    }

    private func refreshCache() {
        Task { cacheStats = await MediaAssetCache.shared.statistics() }
    }

    private func runCacheCleanup() {
        Task {
            let maxBytes = cacheMaxMB == 0 ? Int64.max : Int64(cacheMaxMB) * 1_024 * 1_024
            let maxEntries = cacheMaxEntries == 0 ? Int.max : cacheMaxEntries
            await MediaAssetCache.shared.cleanup(maxEntries: maxEntries, maxBytes: maxBytes)
            cacheMessage = "Cleanup completed."
            cacheStats = await MediaAssetCache.shared.statistics()
        }
    }

    private func clearCache() {
        Task {
            await MediaAssetCache.shared.clear()
            cacheMessage = "Cache cleared."
            cacheStats = await MediaAssetCache.shared.statistics()
        }
    }

    private var playbackSettings: some View {
        Form {
            Section("mpv Executable") {
                TextField("Automatic detection", text: $appState.mpvPathOverride)
                HStack {
                    Button("Choose…", action: chooseMPV)
                    Button("Validate", action: validateMPV)
                    Button("Reset to Automatic") {
                        appState.mpvPathOverride = ""
                        validationMessage = nil
                    }
                }
                if let validationMessage {
                    Label(validationMessage, systemImage: validationMessage.hasPrefix("Ready")
                          ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(validationMessage.hasPrefix("Ready") ? .green : .red)
                }
            }
            Section("Preferred languages") {
                Picker("Audio language", selection: $appState.preferredAudioLanguage) {
                    Text("Server default").tag("")
                    ForEach(Self.languageOptions, id: \.code) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                .onChange(of: appState.preferredAudioLanguage) { _, _ in }

                Picker("Audio fallback language", selection: $appState.preferredAudioFallbackLanguage) {
                    Text("Server default").tag("")
                    ForEach(Self.languageOptions, id: \.code) { language in
                        Text(language.name).tag(language.code)
                    }
                }

                Picker("Subtitle language", selection: $appState.preferredSubtitleLanguage) {
                    Text("Server default").tag("")
                    ForEach(Self.languageOptions, id: \.code) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                .onChange(of: appState.preferredSubtitleLanguage) { _, _ in }

                Picker("Subtitle fallback language", selection: $appState.preferredSubtitleFallbackLanguage) {
                    Text("Server default").tag("")
                    ForEach(Self.languageOptions, id: \.code) { language in
                        Text(language.name).tag(language.code)
                    }
                }

                Text("These preferences are stored only on this Mac and apply to new playback sessions.")
                    .font(.caption).foregroundStyle(.secondary)

            }
            Section("Playback Model") {
                LabeledContent("Streaming", value: "Original file · Direct play")
                LabeledContent("Configuration", value: configStore.overrideConfiguration
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Bundled defaults" : "Bundled defaults + custom overrides")
                Text("Configuration changes apply to the next playback session. An mpv process already running is not restarted.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).padding(12)
    }

    private func chooseMPV() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose mpv"
        if panel.runModal() == .OK, let path = panel.url?.path {
            appState.mpvPathOverride = path
            validateMPV()
        }
    }

    private var loggingSettings: some View {
        Form {
            Section("Diagnostics") {
                Picker("Log level", selection: $logLevelRaw) {
                    ForEach(SolfinLogLevel.allCases) { level in
                        Text(level.displayName).tag(level.rawValue)
                    }
                }
                .pickerStyle(.menu)

                LabeledContent("Current file", value: SolfinLog.directoryURL.appendingPathComponent("solfin.log").path)
                    .textSelection(.enabled)

                Text("Logs include app, API latency, cache/logo latency, playback startup milestones, and mpv logs when enabled. Sensitive URL tokens are redacted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Location") {
                TextField(SolfinLog.defaultDirectoryPath, text: $logDirectory)
                    .textSelection(.enabled)
                HStack {
                    Button("Choose…", action: chooseLogDirectory)
                    Button("Reveal Logs", action: revealLogs)
                    Button("Reset to Default") { logDirectory = "" }
                }
                Text("Leave blank to use the default location: \(SolfinLog.defaultDirectoryPath)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("mpv") {
                LabeledContent("mpv log folder", value: SolfinLog.directoryURL.appendingPathComponent("mpv", isDirectory: true).path)
                    .textSelection(.enabled)
                Text("mpv receives --log-file and --msg-level matching the selected level for new playback sessions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).padding(12)
    }

    private func chooseLogDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use for Logs"
        if panel.runModal() == .OK, let path = panel.url?.path {
            logDirectory = path
        }
    }

    private func revealLogs() {
        let url = SolfinLog.directoryURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func validateMPV() {
        if let path = MPVProcess.locateBinary(override: appState.mpvPathOverride.isEmpty ? nil : appState.mpvPathOverride) {
            validationMessage = "Ready: \(path)"
        } else {
            validationMessage = "mpv was not found. Install it with Homebrew or choose the executable."
        }
    }
}

private struct MPVConfigurationView: View {
    @ObservedObject var store: MPVConfigurationStore
    @AppStorage("solfin.mpvShowBundledConfiguration") private var showBundled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if showBundled {
                HSplitView {
                    editorPane(title: "Bundled configuration", subtitle: "Read-only · shipped with Solfin",
                               text: .constant(store.bundledConfiguration), editable: false)
                    editorPane(title: "Your overrides", subtitle: "Loaded after bundled defaults",
                               text: $store.overrideConfiguration, editable: true)
                }
            } else {
                editorPane(title: "Your overrides", subtitle: "Loaded after bundled defaults",
                           text: $store.overrideConfiguration, editable: true)
            }
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("mpv Configuration").font(.title2.weight(.semibold))
                Text("Keep Solfin's tuned defaults and override only the options you want to change.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Show Bundled", isOn: $showBundled).toggleStyle(.switch)
        }.padding(20)
    }

    private func editorPane(title: String, subtitle: String, text: Binding<String>, editable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).font(.headline)
                    if !editable {
                        Text("READ ONLY").font(.caption2.weight(.bold)).tracking(0.8)
                            .foregroundStyle(.secondary).padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.secondary.opacity(0.1), in: Capsule())
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            if editable {
                configEditor(text: text, editable: true)
            } else {
                // A disabled SwiftUI TextEditor also disables scrolling and selection.
                // Use an AppKit text view in read-only mode so bundled configuration
                // remains scrollable, selectable, and copyable.
                ReadOnlyConfigTextView(text: text.wrappedValue)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.72),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.7)) }
            }
        }
        .padding(16).frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func configEditor(text: Binding<String>, editable: Bool) -> some View {
        TextEditor(text: text)
            .font(.system(.body, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.72),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.7)) }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            status
            Spacer()
            Button("Reveal File") { store.revealInFinder() }
            Button("Clear") { store.clear() }.disabled(store.overrideConfiguration.isEmpty)
            Button("Revert") { store.revert() }.disabled(!store.hasUnsavedChanges)
            Button("Save Overrides") { store.save() }
                .buttonStyle(.borderedProminent)
                .disabled(!store.hasUnsavedChanges)
        }.padding(16)
    }

    @ViewBuilder private var status: some View {
        switch store.saveState {
        case .clean:
            Label("No unsaved changes", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case .unsaved:
            Label("Unsaved changes", systemImage: "circle.fill").foregroundStyle(.orange)
        case .saved:
            Label("Saved · applies to new playback", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }
}
