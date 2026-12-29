import SwiftUI

/// The language of the menus and buttons. macOS reads it when the app starts.
enum MocaLanguage: String, CaseIterable {
    case system, english = "en", portuguese = "pt-BR"
    static let key = "MocaLanguage"
    static let atStart = UserDefaults.standard.string(forKey: key).flatMap(MocaLanguage.init) ?? .system

    var name: Text {
        switch self {
        case .system: return Text("Same as the Mac")
        case .english: return Text(verbatim: "English")
        case .portuguese: return Text(verbatim: "Português (Brasil)")
        }
    }

    func apply() {
        if self == .system { UserDefaults.standard.removeObject(forKey: "AppleLanguages") } else { UserDefaults.standard.set([rawValue], forKey: "AppleLanguages") }
    }
}

/// The mark of a music service or of a chat, in its own colour. A DJ program shows the icon of its app, also where it is not installed.
struct MocaBrand: View {
    let name, fallback: String
    var size: CGFloat = 22

    var body: some View {
        Group {
            if let color = Self.colors[name] {
                Image("Brand\(name.replacingOccurrences(of: " ", with: ""))").resizable().scaledToFit().foregroundStyle(color)
            } else if name == "Deezer", let heart = DeezerMark.image {
                Image(nsImage: heart).resizable().interpolation(.high).scaledToFit()
            } else if DJProgram.allCases.contains(where: { $0.name == name }) {
                Image("Brand\(name.replacingOccurrences(of: " ", with: ""))").resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: fallback).foregroundStyle(MocaTheme.suggested)
            }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }

    private static let colors: [String: Color] = [
        "Beatport": .look(dark: Color(red: 0.004, green: 1, blue: 0.584), light: .black),
        "Spotify": Color(red: 0.118, green: 0.843, blue: 0.376), "SoundCloud": Color(red: 1, green: 0.333, blue: 0),
        "Bandcamp": Color(red: 0.114, green: 0.627, blue: 0.765), "Apple Music": Color(red: 0.98, green: 0.141, blue: 0.235), "TIDAL": .ink,
        "Claude": Color(red: 0.851, green: 0.467, blue: 0.341), "ChatGPT": .ink,
    ]
}

/// One of the DJ programs to pick from.
private struct DJProgramTile: View {
    let program: DJProgram
    let on: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 7) {
                MocaBrand(name: program.name, fallback: "", size: 34)
                Text(verbatim: program.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).frame(height: 80).contentShape(Rectangle())
            .background(on ? Color.accentColor.opacity(0.14) : .ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Color.accentColor.opacity(0.6) : .clear))
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Announced, not there yet.
struct MocaSoon: View {
    var body: some View {
        Text("Coming soon").font(.system(size: 10, weight: .semibold)).foregroundStyle(MocaTheme.suggested)
            .padding(.horizontal, 7).frame(height: 18).background(MocaTheme.suggested.opacity(0.14), in: Capsule()).fixedSize()
    }
}

/// Settings over the window, with everything behind dimmed. One sheet of glass: pages on the left, grouped rows on the right.
struct DJSettings: View {
    @ObservedObject var signals: DJSignalQueue
    @Binding var page: Page?

    enum Page: String, CaseIterable, Sendable {
        case general, ai, rekordbox, storage, accounts, status, about
        var title: LocalizedStringKey {
            switch self {
            case .general: return "General"
            case .ai: return "AI"
            case .rekordbox: return "DJ Program"
            case .storage: return "Cloud"
            case .accounts: return "Accounts"
            case .status: return "Status"
            case .about: return "About"
            }
        }
        var icon: String {
            switch self {
            case .general: return "slider.horizontal.3"
            case .ai: return "sparkles"
            case .rekordbox: return "square.and.arrow.up"
            case .storage: return "icloud"
            case .accounts: return "person.crop.circle"
            case .status: return "checkmark.circle"
            case .about: return "info.circle"
            }
        }
    }
    private struct Listener { let id, name: String; let how: LocalizedStringKey }
    private struct Account { let name, icon: String; let what: LocalizedStringKey }

    private static let accounts = [
        Account(name: "Beatport", icon: "cart", what: "Find and buy the tracks a set is missing"),
        Account(name: "Spotify", icon: "heart", what: "Your taste, from what you listen to"),
        Account(name: "SoundCloud", icon: "cloud", what: "Your likes, reposts and playlists"),
        Account(name: "Bandcamp", icon: "bag", what: "The music you bought there"),
        Account(name: "Apple Music", icon: "music.note", what: "Your library and playlists"),
        Account(name: "TIDAL", icon: "music.note.list", what: "Your favourites and playlists"),
        Account(name: "rekordbox", icon: "clock.arrow.circlepath", what: "What you played, from your history"),
    ]

    private static let listeners = [
        Listener(id: "chatgpt", name: "GPT-6.3 Astra", how: "Hears each track from start to end. The audio goes to OpenAI and uses your ChatGPT plan, with no charge per track."),
        Listener(id: "opus", name: "Claude Opus 5.6", how: "Reads what this Mac measured in the sound. The audio stays here. Uses your Claude plan."),
        Listener(id: "sonnet", name: "Claude Sonnet 5.6", how: "Reads what this Mac measured in the sound. The audio stays here. Lighter on your Claude plan."),
        Listener(id: "haiku", name: "Claude Haiku 5.5", how: "Reads what this Mac measured in the sound. The audio stays here. The lightest, with simpler descriptions."),
    ]

    @AppStorage(MocaLook.key) private var look = MocaLook.dark
    @AppStorage(MocaLanguage.key) private var language = MocaLanguage.system
    @AppStorage(KeyNotation.key) private var notation = KeyNotation.camelot
    @AppStorage(WaveLook.key) private var wave = WaveLook.bands
    @AppStorage(DJSignalQueue.freelyKey) private var freely = 200
    @AppStorage(DJCloudCopy.key) private var cloudOn = false
    @ObservedObject private var cloud = DJCloudCopy.shared
    @State private var email = ""
    @State private var password = ""
    @State private var entering = false
    @State var joining = false
    @State private var username = ""
    @State private var invitation = ""
    @State private var invite: String?
    @AppStorage(DJTimedSetExport.Cues.key) private var cues = DJTimedSetExport.Cues.all
    @ObservedObject private var programs = DJProgramChoice.shared
    @ObservedObject private var traktor = DJTraktorFolder.shared
    @State private var folderProblem: String?
    @State private var state: DJSetAgent.State?
    /// What the ChatGPT plan has left. nil while it is being asked.
    @State private var plan: DJSetAgent.ChatPlan?
    @State private var looked = false
    @State private var key = ""
    @State private var working = false
    @State private var problem: String?
    @FocusState private var typing: Bool

    private static let setup = MocaFolder.here("zsh scripts/setup-moca.zsh")
    @State private var waking = false
    @State private var copied = false
    @State private var advanced = false

    private func close() { page = nil }

    var body: some View {
        ZStack {
            Color.black.opacity(0.36).contentShape(Rectangle()).onTapGesture(perform: close).accessibilityHidden(true)
            HStack(spacing: 0) {
                sidebar
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Text((page ?? .general).title).font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
                        switch page {
                        case .ai: ai
                        case .rekordbox: rekordbox
                        case .storage: storage
                        case .accounts: connections
                        case .status: status
                        case .about: about
                        default: general
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 18).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: 13))
            .frame(maxWidth: 680, maxHeight: 460)
            .mocaGlass(radius: 24)
            .shadow(color: .black.opacity(0.45), radius: 40, y: 18)
            .padding(24)
        }
        .onExitCommand(perform: close)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        .task {
            // Started or changed outside while this is open: it shows on its own.
            while !Task.isCancelled {
                if !working { state = await DJSetAgent.state(); looked = true }
                if page == .storage { await cloud.look() }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    /// A second pane that floats on the first one.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 26, height: 26)
                    .background(Color.ink.opacity(0.10), in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
            .tip("Close settings").accessibilityLabel("Close settings")
            .padding(.bottom, 10)
            ForEach(Page.allCases, id: \.self, content: tab)
            Spacer(minLength: 0)
        }
        .padding(10).frame(width: 164)
        .overlay(alignment: .trailing) { Color.ink.opacity(0.09).frame(width: 1) }
    }

    private func tab(_ item: Page) -> some View {
        Button { page = item } label: {
            HStack(spacing: 8) {
                Image(systemName: item.icon).font(.system(size: 13)).frame(width: 18)
                Text(item.title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).frame(height: 32)
            .background(Color.ink.opacity(page == item ? 0.15 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(page == item ? Color.primary : .secondary)
        .accessibilityAddTraits(page == item ? .isSelected : [])
    }

    // MARK: Pages

    @ViewBuilder private var general: some View {
        section {
            row("Language") {
                chooser(language.name, label: "Language") {
                    ForEach(MocaLanguage.allCases, id: \.self) { item in
                        pick(item.name, on: item == language) { language = item; item.apply() }
                    }
                }
            }
            if language != MocaLanguage.atStart { warning("Close Mocawave and open it again to change the language.") }
        }
        section {
            row("Theme") {
                chooser(look == .dark ? Text("Dark mode") : Text("Light mode"), label: "Theme") {
                    pick(Text("Dark mode"), on: look == .dark) { look = .dark }
                    pick(Text("Light mode"), on: look == .light) { look = .light }
                }
            }
        }
        section {
            row("Waveform") {
                chooser(wave.name, label: "Waveform") {
                    ForEach(WaveLook.allCases, id: \.self) { item in pick(item.name, on: item == wave) { wave = item } }
                }
            }
            if wave == .bands { note("Blue is the lows, orange the mids and the light center the highs, like on the club players.") }
        }
        section {
            row("Key Notation") {
                chooser(Self.name(notation), label: "Key notation") {
                    ForEach(KeyNotation.allCases, id: \.self) { item in pick(Self.name(item), on: item == notation) { notation = item } }
                }
            }
        }
    }

    /// The program first, and under it only what applies to it.
    @ViewBuilder private var rekordbox: some View {
        let program = programs.program
        section {
            HStack(spacing: 8) {
                ForEach(DJProgram.allCases) { item in
                    DJProgramTile(program: item, on: item == program) { folderProblem = nil; programs.choose(item) }
                }
            }
            .accessibilityElement(children: .contain).accessibilityLabel("DJ Program")
            note("Its playlists show in the left menu, and Export goes straight to it.")
        }
        if program == .traktor {
            section("Collection") {
                row("Folder") {
                    HStack(spacing: 8) {
                        if let folder = traktor.url { Text(verbatim: folder.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).tip(Text(verbatim: folder.path)) }
                        flat(traktor.url == nil ? "Choose Folder…" : "Change…") {
                            do { if try traktor.ask() { folderProblem = nil } } catch { folderProblem = error.localizedDescription }
                        }
                    }
                }
                if let folderProblem { warning("\(folderProblem)") }
                else if traktor.url == nil { note("Choose Native Instruments, in Documents, once. Mocawave only reads it.") }
            }
        }
        if program == .serato {
            section("Export") {
                note("Each export is a new crate inside Mocawave, with the order. Close Serato DJ before exporting. Cues stay out: Serato DJ keeps them inside the music files, which Mocawave never changes.")
            }
        } else {
            cuePoints(program)
        }
        if program == .rekordbox { importedLibrary }
    }

    private func cuePoints(_ program: DJProgram) -> some View {
        section {
            row("Cue Points") {
                chooser(Self.name(cues), label: "Cue points in the export") {
                    ForEach(DJTimedSetExport.Cues.allCases, id: \.self) { item in pick(Self.name(item), on: item == cues) { cues = item } }
                }
            }
            switch cues {
            case .all where program == .rekordbox: note("Where to bring each track in and out, the countdown to the big moment, and intro, drop and break. At most 10 a track, the limit in rekordbox.")
            case .all: note("Where to bring each track in and out, the countdown to the big moment, and intro, drop and break.")
            case .mix: note("Where to bring each track in and out, and the countdown to the big moment.")
            case .none: note("Only the order, without cues.")
            }
        }
    }

    private var importedLibrary: some View {
        section("File") {
            row("Imported Library") {
                HStack(spacing: 6) {
                    flat("Copy Path") { if let file = Self.library { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(file.path, forType: .string) } }
                    flat("Show in Finder") { if let file = Self.library { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
                        .disabled(Self.library.map { !FileManager.default.fileExists(atPath: $0.path) } ?? true)
                }
            }
            note("Once, in rekordbox: turn on rekordbox xml in Preferences › View › Layout, and choose this file in Advanced › Database › rekordbox xml. Every export updates it.")
        }
    }

    @ViewBuilder private var storage: some View {
        section {
            row("Your Library") {
                chooser(cloudOn ? Text("This Mac and the cloud") : Text("Only on this Mac"), label: "Where your library is kept") {
                    pick(Text("Only on this Mac"), on: !cloudOn) { cloudOn = false }
                    pick(Text("This Mac and the cloud"), on: cloudOn) { cloudOn = true; Task { await cloud.copy(now: true) } }
                }
            }
            if cloudOn { note("This Mac keeps everything and works offline. A copy of your sets, tags, analyses, stems and MIDI goes to the cloud on its own. Your music files are never sent.") }
            else { note("Sets, tags, analyses, stems and MIDI stay on this Mac. A copy sent before stays in the cloud.") }
        }
        if cloudOn {
            if looked, state == nil { offline }
            else if let now = cloud.state, !now.ready { warning("This copy of Mocawave does not know its cloud yet.") }
            else if let now = cloud.state {
                section("Account") {
                    if let email = now.email {
                        row("Signed In") {
                            HStack(spacing: 8) {
                                Text(verbatim: now.name ?? email).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled).tip(Text(verbatim: email))
                                flat("Sign Out") { invite = nil; Task { await cloud.leave() } }.disabled(cloud.working)
                            }
                        }
                        if now.host == true {
                            row("Invite Friends") {
                                HStack(spacing: 8) {
                                    if let invite { Text(verbatim: invite).font(.system(size: 13, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled) }
                                    flat(invite == nil ? "Copy an Invitation" : "Copied", press: makeInvite).disabled(entering || invite != nil)
                                }
                            }
                            if invite != nil { note("It works for 10 people, for 30 days. Send it only to who you want in.") }
                        }
                    } else {
                        if joining {
                            row("Invitation") { field { TextField("ABCDE-23456", text: $invitation).disableAutocorrection(true) }.accessibilityLabel("Invitation") }
                            row("Username") { field { TextField("your.name", text: $username).disableAutocorrection(true) }.accessibilityLabel("Username") }
                        }
                        row("Email") { field { TextField("you@example.com", text: $email).textContentType(.username).disableAutocorrection(true) }.accessibilityLabel("Email") }
                        row("Password") {
                            field { SecureField(joining ? "8 characters or more" : "Password", text: $password).textContentType(.password).onSubmit(enter) }.accessibilityLabel("Password")
                        }
                        HStack(spacing: 8) {
                            Spacer()
                            Button(joining ? "I Have an Account" : "Create Account") { joining.toggle(); password = ""; cloud.forget() }
                                .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 8).frame(height: 28).disabled(entering)
                            if joining { flat(entering ? "Creating…" : "Create Account", press: enter).disabled(!filled) }
                            else { flat(entering ? "Signing in…" : "Sign In", press: enter).disabled(!filled) }
                        }
                        if let problem = cloud.problem { warning("\(problem)") }
                        if joining {
                            note("Your sets, tags, comments and playlists are only yours. Titles, analyses, stems and MIDI of your tracks are shared with who uses this cloud, so nobody analyses the same song twice.")
                            note("Keep the password somewhere safe: there is no way to recover it by email yet.")
                        } else { note("The password is used once to sign in and is not kept on this Mac.") }
                    }
                    if now.email != nil, let problem = cloud.problem { warning("\(problem)") }
                }
                if now.email != nil {
                    section("Backup") {
                        row("Last Copy") {
                            HStack(spacing: 8) {
                                if cloud.working {
                                    ProgressView().controlSize(.small)
                                    Text(now.busy && now.total > 0 ? "\(now.done) of \(now.total)" : "Checking…").foregroundStyle(.secondary).monospacedDigit()
                                } else {
                                    Text(now.last.map { Self.when.localizedString(for: Date(timeIntervalSince1970: min($0, Date().timeIntervalSince1970 - 1)), relativeTo: Date()) } ?? "—")
                                        .foregroundStyle(.secondary)
                                    flat("Back Up Now") { Task { await cloud.copy(now: true) } }
                                }
                            }
                        }
                        if !cloud.working, let problem = now.message { warning("\(problem)") }
                    }
                }
            }
        }
    }

    private static let when: RelativeDateTimeFormatter = {
        let format = RelativeDateTimeFormatter()
        format.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return format
    }()

    private func field<Input: View>(@ViewBuilder _ input: () -> Input) -> some View {
        input().textFieldStyle(.plain).padding(.horizontal, 12).frame(width: 220, height: 28)
            .background(Color.paper.opacity(0.22), in: Capsule()).overlay(Capsule().strokeBorder(Color.ink.opacity(0.14)))
    }

    private func enter() {
        guard filled else { return }
        entering = true
        Task {
            if joining { await cloud.join(email: email, name: username, password: password, invite: invitation) }
            else { await cloud.enter(email: email, password: password) }
            entering = false
            guard cloud.state?.email != nil else {
                if !joining { password = "" }   // a new account keeps what was typed, so one wrong field is one fix
                return
            }
            password = ""; invitation = ""; joining = false
            await cloud.copy(now: true)
        }
    }

    private var filled: Bool {
        !entering && !email.isEmpty && !password.isEmpty && (!joining || !username.isEmpty && !invitation.isEmpty)
    }

    private func makeInvite() {
        guard !entering else { return }
        entering = true
        Task {
            if let code = await cloud.invite() {
                invite = code
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
            }
            entering = false
        }
    }

    @ViewBuilder private var connections: some View {
        section {
            note("Bring in your music and your taste, so Moca can suggest tracks you do not have yet.")
            ForEach(Self.accounts, id: \.name) { account in
                HStack(spacing: 10) {
                    MocaBrand(name: account.name, fallback: account.icon)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: account.name)
                        Text(account.what).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    MocaSoon()
                }
                .frame(minHeight: 32).accessibilityElement(children: .combine)
            }
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "Mocawave").font(.system(size: 18, weight: .bold))
                    Text("Version \(Self.version)").foregroundStyle(.secondary).textSelection(.enabled)
                    Link(destination: URL(string: "https://instagram.com/perezdjj")!) { Text(verbatim: "@PEREZDJJ") }
                }
            }
            section("Help") {
                row("Something is wrong?") {
                    Link("Tell us on GitHub", destination: URL(string: "https://github.com/hPerezz/mocawave/issues")!)
                }
                note("Mocawave never changes your audio files. Tags, notes and sets are kept in its own folder.")
            }
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        var version = info?["CFBundleShortVersionString"] as? String ?? ""
        #if MOCA_LIVE_DEV
        version += " DEV"
        #endif
        return version + ((info?["CFBundleVersion"] as? String).map { " (\($0))" } ?? "")
    }

    private static var library: URL? {
        FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first.map { DJTimedSetExport.libraryFile(musicRoot: $0.resolvingSymlinksInPath()) }
    }

    private static func name(_ notation: KeyNotation) -> Text {
        notation == .camelot ? Text("Camelot (8A)") : Text("Notes (Am)")
    }

    private static func name(_ cues: DJTimedSetExport.Cues) -> Text {
        switch cues {
        case .all: return Text("Mix and sections")
        case .mix: return Text("Only for the mix")
        case .none: return Text("None")
        }
    }

    /// The chats that use Mocawave and the one that describes the tracks: the same two accounts, so the same page.
    @ViewBuilder private var ai: some View {
        if looked, state == nil { offline }
        section("Chats") {
            if let link = state?.chats {
                connect("Claude", "claude", link.claude)
                connect("ChatGPT", "chatgpt", link.chatgpt)
                row("Another Chat") {
                    flat(copied ? "Copied" : "Copy Instructions") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.request(link.command), forType: .string)
                        copied = true
                    }
                    .tip("Paste it as a message. The chat connects itself, or says where it goes.")
                }
                note(link.claude == .on || link.chatgpt == .on
                     ? "Keep Mocawave open and start a new conversation. If Claude for Mac was open, open it again."
                     : "Build sets, split stems and find tracks from the chat you already use. It sees titles and notes, not your audio.")
            } else if state != nil {
                warning("\(MocaFolder.here(String(localized: "This Moca is from before chats could connect. In Terminal: zsh scripts/setup-moca.zsh")))")
            }
            if let problem, !advanced { warning("\(problem)") }
        }
        section("Track Analysis") { analysis }
        section {
            Button { withAnimation(.easeOut(duration: 0.15)) { advanced.toggle() } } label: {
                HStack(spacing: 5) {
                    Text("Advanced")
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(advanced ? 90 : 0))
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).frame(height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityValue(advanced ? Text("Expanded") : Text("Collapsed"))
            if advanced { apiKey }
        }
    }

    @ViewBuilder private var analysis: some View {
        // Astra is one choice here. Whether it listens on the plan or on a key is in Advanced.
        let onKey = state?.listener == "astra"
        let chosen = Self.listeners.first { $0.id == (onKey ? "chatgpt" : state?.listener) }
        row("Model") {
            HStack(spacing: 8) {
                if let chosen { MocaBrand(name: chosen.id == "chatgpt" ? "ChatGPT" : "Claude", fallback: "sparkles", size: 16) }
                chooser(Text(verbatim: chosen?.name ?? "—"), label: "Model that describes your tracks") {
                    ForEach(Self.listeners, id: \.id) { item in
                        pick(Text(verbatim: item.name), on: item.id == chosen?.id) { if item.id != chosen?.id { change(listener: item.id) } }
                    }
                }
                .disabled(state == nil || working)
            }
        }
        if let state, onKey {
            row(state.key ? "On your API key, about US$ 0.08 a track" : "Astra still has no account to listen with") {
                flat("Use My ChatGPT Plan") { change(listener: "chatgpt") }.disabled(working)
            }
            .foregroundStyle(.secondary)
        } else if let chosen { note(chosen.how) }
        if let state, state.onPlan { planLeft(state) }
        if let state, state.onPlan, let directs = state.director {
            row("New Music in Discover") {
                chooser(directs ? Text("Astra, the sets and the web") : Text("Only the sets"), label: "Who looks for new music") {
                    pick(Text("Astra, the sets and the web"), on: directs) { change(director: true) }
                    pick(Text("Only the sets"), on: !directs) { change(director: false) }
                }
                .disabled(working)
            }
            if directs { note("Astra gets the name of the list and of its published tracks, with their notes, stars and comments, and searches the web. Titles nobody has published stay here.") }
        }
        if let state, state.astra, !state.ffmpeg { warning("Astra needs ffmpeg to receive your tracks. In Terminal: brew install ffmpeg") }
        if let state, !state.astra, !state.ears {
            warning("\(MocaFolder.here(String(localized: "The listening models are not on this Mac. In Terminal: zsh scripts/setup-ears.zsh")))")
        }
        row("Listen on Its Own") {
            chooser(freely == 0 ? Text("Always ask") : Text("Up to \(freely) new tracks"), label: "How many new tracks are heard without asking") {
                ForEach([0, 25, 200], id: \.self) { count in
                    pick(count == 0 ? Text("Always ask") : Text("Up to \(count) new tracks"), on: count == freely) { freely = count; signals.checkEars() }
                }
            }
            .disabled(state?.astra != true)
        }
        if freely == 0 { EmptyView() }
        else if state?.onPlan == true { note("Above this, Astra waits for your click in the sidebar.") }
        else if state?.astra == true { note("Above this, Astra waits for your click in the sidebar and shows the price first.") }
    }

    /// For who prefers to pay OpenAI by the track. The plan needs none of this.
    @ViewBuilder private var apiKey: some View {
        row("OpenAI API Key") {
            HStack(spacing: 6) {
                if state?.key == true {
                    Text("Saved").foregroundStyle(.secondary).padding(.horizontal, 12).frame(width: 150, height: 28, alignment: .leading)
                        .background(Color.ink.opacity(0.06), in: Capsule())
                    flat("Remove") { change(listener: state?.listener == "astra" ? "chatgpt" : nil, key: "") }
                } else {
                    SecureField("Paste your key", text: $key).textFieldStyle(.plain).focused($typing).onSubmit(saveKey)
                        .padding(.horizontal, 12).frame(width: 190, height: 28)
                        .background(Color.paper.opacity(0.22), in: Capsule()).overlay(Capsule().strokeBorder(typing ? Color.accentColor : Color.ink.opacity(0.14)))
                        .accessibilityLabel("OpenAI API key")
                    flat(working ? "Checking…" : "Save", press: saveKey).disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .disabled(state == nil || working)
        }
        if let state, state.key, state.listener == "astra" || state.onPlan {
            let always = state.listener == "astra"
            row("Use the Key") {
                chooser(always ? Text("Always") : state.spare == true ? Text("When the plan runs out") : Text("Never"), label: "When Astra uses the API key") {
                    pick(Text("Never"), on: !always && state.spare != true) { change(listener: "chatgpt", spare: false) }
                    pick(Text("When the plan runs out"), on: !always && state.spare == true) { change(listener: "chatgpt", spare: true) }
                    pick(Text("Always"), on: always) { change(listener: "astra") }
                }
                .disabled(working)
            }
        }
        if let problem { warning("\(problem)") }
        note("Create one at platform.openai.com/api-keys. It is kept in a file on this Mac that only your user can read, and used only with OpenAI.")
    }

    @ViewBuilder private func planLeft(_ state: DJSetAgent.State) -> some View {
        row("Your ChatGPT Plan") {
            if let plan {
                HStack(spacing: 8) {
                    Circle().fill(plan.problem == nil ? Color.green : .orange).frame(width: 7, height: 7)
                    if plan.problem?.isPlanLimit == true { Text("Limit reached") }
                    else if plan.problem != nil { Text("Not ready") }
                    else if let used = plan.used { Text("\(max(0, 100 - used))% left") }
                    else { Text("Ready") }
                    flat("Check") { look(at: state) }
                }
                .foregroundStyle(.secondary)
            } else { ProgressView().controlSize(.small).frame(height: 28) }
        }
        .task { if plan == nil { look(at: state) } }
        if let problem = plan?.problem {
            if problem.isPlanLimit { if let until = problem.until { note("It comes back \(DJListenProblem.moment(until)), and Moca goes on by itself.") } }
            else { warning("\(problem.message)") }
        }
    }

    private func look(at state: DJSetAgent.State) {
        plan = nil
        Task {
            do { plan = try await DJSetAgent.planLeft() }
            catch { plan = .init(status: "failed", message: (error as? DJSetAgent.Problem)?.message ?? "Moca could not answer. Try again.") }
            // Solved from here: what was stopped may go on.
            if plan?.problem == nil { signals.changed(to: state) }
        }
    }

    private func connect(_ name: String, _ chat: String, _ link: DJSetAgent.Chats.Link) -> some View {
        HStack {
            MocaBrand(name: name, fallback: "bubble.left", size: 18).frame(width: 22)
            Text(verbatim: name)
            Spacer(minLength: 12)
            switch link {
            case .missing: Text("Not installed").foregroundStyle(.secondary)
            case .off: flat("Connect") { connect(chat, true) }.disabled(working)
            case .on:
                HStack(spacing: 8) {
                    Circle().fill(Color.green).frame(width: 8, height: 8).accessibilityLabel("Connected")
                    flat("Disconnect") { connect(chat, false) }.disabled(working)
                }
            }
        }
        .frame(minHeight: 28).accessibilityElement(children: .contain).accessibilityLabel(Text(verbatim: name))
    }

    private func connect(_ chat: String, _ on: Bool) {
        guard !working else { return }
        working = true
        problem = nil
        Task {
            do { state?.chats = try await DJSetAgent.connect(chat, on) }
            catch { problem = (error as? DJSetAgent.Problem)?.message ?? String(localized: "Moca could not save this. Try again.") }
            working = false
        }
    }

    nonisolated static func request(_ command: [String]) -> String {
        let line = command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        return String(localized: "Connect yourself to Mocawave, my DJ app on this Mac. It is a local MCP server that talks over standard input and output (stdio). Name: mocawave. Command: \(line). Add it to your own MCP settings, or tell me where it goes, and then use its tool mocawave_status to check that it works.")
    }

    @ViewBuilder private var status: some View {
        if looked, state == nil { offline }
        section("On This Mac") {
            check("Moca", state != nil, "Running", "Off")
            check("Claude Code", state?.claude, "Installed", "Install it from claude.com/claude-code and sign in")
            check("ffmpeg", state?.ffmpeg, "Installed", "Only for Astra: brew install ffmpeg")
            check("Listening models", state?.ears, "Installed", "\(MocaFolder.here(String(localized: "Optional: zsh scripts/setup-ears.zsh")))")
        }
        section("Without Any of These") {
            note("BPM, key, energy, sections, file quality, sets by hand and the export to \(programs.program.name) work on their own.")
        }
    }

    private var offline: some View {
        VStack(alignment: .leading, spacing: 6) {
            if DJMocaStarter.isInstalled {
                warning("Moca is off, so these cannot be changed now.")
                if waking {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Turning Moca on…") }.frame(height: 28)
                } else {
                    flat("Turn On Moca") {
                        waking = true
                        Task {
                            if await DJMocaStarter.start(again: true) { state = await DJSetAgent.look() }
                            waking = false
                        }
                    }
                }
            } else {
                if MocaFolder.isPassing {
                    warning("Move Mocawave to the Applications folder and open it from there, to turn Moca on.")
                } else {
                    warning(MocaFolder.inside == nil ? "Moca needs a one-time setup. In Terminal, in the Mocawave folder:" : "Moca needs a one-time setup. Paste this in Terminal:")
                    HStack(spacing: 6) {
                        Text(Self.setup).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        flat("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Self.setup, forType: .string) }
                    }
                    note("After that Moca turns on by itself whenever Mocawave needs it.")
                }
            }
        }
    }

    // MARK: Pieces

    private func chooser<Items: View>(_ value: Text, label: LocalizedStringKey, @ViewBuilder _ items: () -> Items) -> some View {
        Menu(content: items) { value }
            .menuStyle(.borderlessButton).padding(.horizontal, 12).frame(width: 220, height: 28)
            .background(Color.ink.opacity(0.10), in: Capsule()).overlay(Capsule().strokeBorder(Color.ink.opacity(0.10)))
            .accessibilityLabel(label)
    }

    private func pick(_ name: Text, on: Bool, _ choose: @escaping () -> Void) -> some View {
        Button(action: choose) { if on { Label { name } icon: { Image(systemName: "checkmark") } } else { name } }
    }

    private func section<Content: View>(_ title: LocalizedStringKey? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader) }
            VStack(alignment: .leading, spacing: 10, content: content)
        }
    }

    private func row<Content: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        HStack { Text(title); Spacer(minLength: 12); content() }.frame(minHeight: 28)
    }

    private func check(_ title: LocalizedStringKey, _ value: Bool?, _ yes: LocalizedStringKey, _ no: LocalizedStringKey) -> some View {
        row(title) {
            HStack(spacing: 6) {
                Text(value.map { $0 ? yes : no } ?? "—").foregroundStyle(.secondary)
                Circle().fill(value == true ? Color.green : Color.tone(0.45)).frame(width: 8, height: 8)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .font(.system(size: 11)).foregroundStyle(.orange)
    }

    private func flat(_ title: LocalizedStringKey, press: @escaping () -> Void) -> some View {
        Button(action: press) {
            Text(title).font(.system(size: 11, weight: .medium)).padding(.horizontal, 12).frame(height: 28)
                .background(Color.ink.opacity(0.14), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Changes

    private func saveKey() {
        let words = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // Someone who brings a key wants to be heard by Astra.
        if !words.isEmpty { change(listener: state?.onPlan == true ? nil : "astra", key: words) }
    }

    private func change(listener: String? = nil, key new: String? = nil, spare: Bool? = nil, director: Bool? = nil) {
        guard !working else { return }
        working = true
        problem = nil
        Task {
            do {
                let now = try await DJSetAgent.change(listener: listener, key: new, spare: spare, director: director)
                state = now
                key = ""
                signals.changed(to: now)
            } catch { problem = (error as? DJSetAgent.Problem)?.message ?? String(localized: "Moca could not save this. Try again.") }
            working = false
        }
    }
}
