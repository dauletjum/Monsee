import AppKit
import ApplicationServices
import AVFoundation
import Combine
import FreefallClient
import FreefallCore
import Security

/// One executed line and its six clocks (ms), for the popover and History.
struct Step: Identifiable, Codable, Equatable {
    enum Status: String, Codable { case done, active, waiting, todo, failed }
    var id: String  // cmd_id
    var line: String
    var text: String  // plain words: "Typed \"Jev\""
    var status: Status
    var ok = true
    var via = ""
    var see: Double?, send: Double?, think: Double?, act: Double?, app: Double?, check: Double?
    var waitedMs: Double?  // confirmation wait inside Act
    var totalMs: Double { [see, send, think, act, app, check].compactMap { $0 }.reduce(0, +) }
}

struct TaskRecord: Identifiable, Codable, Equatable {
    /// A UUID the app assigns when it first sees the task. Older history.json
    /// records kept the brain's task id here; they still load.
    var id: String
    /// "<brain session>/<task id>": the brain numbers tasks from 1 in every
    /// session, so the raw task id is not unique. Nil in older records.
    var run: String?
    var title: String
    var state: String  // active | queued | done | stopped
    var started: Date
    var ended: Date?
    var mode: String
    var notes: [String] = []
    var steps: [Step] = []
    var duration: Double { (ended ?? Date()).timeIntervalSince(started) }
    var landed: Bool { state == "done" }
}

/// A request waiting for the brain. A string literal is a typed request.
struct PendingText: Equatable, ExpressibleByStringLiteral {
    var text: String
    var replay = false
    init(text: String, replay: Bool = false) {
        self.text = text
        self.replay = replay
    }
    init(stringLiteral value: String) { self.init(text: value) }
}

/// History bookkeeping: brain events land on the record of their own run.
enum TaskBook {
    static func run(session: String?, task: String) -> String { "\(session ?? "")/\(task)" }

    /// Applies a task update; a task first seen gets a new record (fresh
    /// UUID, start time and mode) even when an older run had the same task id.
    static func update(_ t: TaskUpdated, session: String?, mode: String, in tasks: inout [TaskRecord], now: Date = Date()) {
        let key = run(session: session, task: t.task_id)
        if let i = tasks.firstIndex(where: { $0.run == key }) {
            tasks[i].state = t.state
            tasks[i].title = t.title
            if let n = t.notes { tasks[i].notes = n }
            if t.state == "done" || t.state == "stopped" { tasks[i].ended = tasks[i].ended ?? now }
        } else {
            let ended: Date? = t.state == "done" || t.state == "stopped" ? now : nil
            tasks.insert(TaskRecord(id: UUID().uuidString, run: key, title: t.title, state: t.state, started: now, ended: ended,
                                    mode: mode, notes: t.notes ?? []), at: 0)
        }
        tasks = retainingHistory(tasks, session: session)
    }

    /// Keep the newest 200 finished records and this session's unfinished
    /// runs. An unfinished record of an earlier session (the app or the brain
    /// quit mid-task) never finishes, so it counts toward the 200 like a
    /// finished one instead of staying forever.
    static func retainingHistory(_ tasks: [TaskRecord], session: String?) -> [TaskRecord] {
        let prefix = run(session: session, task: "")
        var kept = 0
        return tasks.filter { task in
            if task.state == "active" || task.state == "queued", task.run?.hasPrefix(prefix) ?? false { return true }
            kept += 1
            return kept <= 200
        }
    }

    /// The active task of this session (never a stale record from history).
    static func activeIndex(session: String?, in tasks: [TaskRecord]) -> Int? {
        let prefix = run(session: session, task: "")
        return tasks.firstIndex { $0.state == "active" && ($0.run?.hasPrefix(prefix) ?? false) }
    }

    /// Records a finished command as a step of the active task, matching
    /// command ids within that record only.
    static func record(_ step: Step, session: String?, in tasks: inout [TaskRecord]) {
        guard let i = activeIndex(session: session, in: tasks) else { return }
        if let j = tasks[i].steps.firstIndex(where: { $0.id == step.id }) { tasks[i].steps[j] = step } else { tasks[i].steps.append(step) }
    }

    /// The step a clock report belongs to: command ids restart with each
    /// brain session, so only this session's records are searched.
    static func stepIndex(cmd: String, session: String?, in tasks: [TaskRecord]) -> (Int, Int)? {
        let prefix = run(session: session, task: "")
        for i in tasks.indices where tasks[i].run?.hasPrefix(prefix) ?? false {
            if let j = tasks[i].steps.firstIndex(where: { $0.id == cmd }) { return (i, j) }
        }
        return nil
    }
}

enum ConnectionStatus: Equatable { case off, connecting, connected, unreachable(String) }

/// The brain uses Listening between tasks even when the client microphone is closed.
struct MenuBarActivity {
    let label: BuddyState
    let microphoneOpen: Bool

    var displayLabel: BuddyState {
        guard label == .idle || label == .listening else { return label }
        return microphoneOpen ? .listening : .idle
    }

    var isActive: Bool {
        microphoneOpen || label == .thinking || label == .working || label == .waiting
    }
}

/// App-wide state. Settings persist in UserDefaults, history in Application
/// Support, API keys in the Keychain (never in files).
final class AppState: ObservableObject {
    /// Where settings persist. `--self-test` swaps in a throwaway suite before
    /// `shared` is first touched, so a test never changes the user's settings.
    /// Only the app's entry points set it. Tests pass their own store to
    /// `init(store:)` instead: tests run in parallel, and one that swapped this
    /// global changed the settings another test's AppState read.
    static var store = UserDefaults.standard
    /// Where task memory lives; `--self-test` points it at its own folder.
    static var memoryDirectory = MemoryStore.defaultDirectory
    static let shared = AppState(memory: MemoryStore(directory: memoryDirectory))
    let localOnly: Bool

    @Published var mode: InputMode {
        didSet {
            defaults.set(mode.rawValue, forKey: "mode")
            if mode != oldValue, let active = session {
                active.close()
                session = nil
                status = .off
                cancelFirstLook("Stopped: the mode changed.")
                // Live sends no request that would reconnect: without a new
                // session its open mic would stream to nothing.
                if live { connect() }
            }
        }
    }
    @Published var brainURL: String { didSet { defaults.set(brainURL, forKey: "brainURL") } }
    @Published var provider: String {
        didSet {
            defaults.set(provider, forKey: "provider")
            if !pickingFirstModel { providerPickedForMe = false }  // the user chose: never picked again
        }
    }
    @Published var model: String {
        didSet {
            defaults.set(model, forKey: "model")
            if !pickingFirstModel { providerPickedForMe = false }  // a typed model is kept at the next launch too
        }
    }
    /// The provider came from `ModelChoice.firstWorking`, not from the user,
    /// so a better one found later (a Codex sign-in, a pulled Ollama model)
    /// may replace it. Any choice the user makes clears it.
    var providerPickedForMe: Bool {
        get { defaults.object(forKey: "providerPickedForMe") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "providerPickedForMe") }
    }
    var pickingFirstModel = false
    @Published var driveConsent: Bool { didSet { defaults.set(driveConsent, forKey: "driveConsent"); if !driveConsent && mode == .drive { mode = .background } } }
    /// Ask before sending, deleting, paying or entering credentials (default
    /// on). Off: Freefall asks only before quitting an app or closing a window
    /// or tab. Sent to the brain in session.create.
    @Published var confirmRisky: Bool { didSet { defaults.set(confirmRisky, forKey: "confirmRisky"); captureChanged(oldValue != confirmRisky) } }
    @Published var countdown: Int {
        didSet {
            let clamped = min(confirmationLimit, max(1, countdown))
            if clamped != countdown {
                countdown = clamped
                return
            }
            defaults.set(countdown, forKey: "countdown")
            session?.confirmCountdown = Double(countdown)
        }
    }
    var confirmationLimit: Int { localOnly ? 30 : 10 }
    @Published var showBuddy: Bool { didSet { defaults.set(showBuddy, forKey: "showBuddy"); overlay.model.visible = showBuddy } }
    @Published var followCursor: Bool { didSet { defaults.set(followCursor, forKey: "followCursor"); overlay.model.followPointer = followCursor } }
    @Published var speed: Double { didSet { defaults.set(speed, forKey: "speed") } }
    @Published var letModelSeeFreefall: Bool { didSet { defaults.set(letModelSeeFreefall, forKey: "seeFreefall") } }
    /// Drawings (Settings > General): the model may draw on screen, sees its
    /// own drawings in the frames (on by default, so it can check them), and
    /// the companion glides at this speed.
    @Published var drawingOn: Bool {
        didSet { defaults.set(drawingOn, forKey: "drawingOn"); overlay.drawing.store.setPaused(!drawingOn) }
    }
    @Published var drawingsVisible: Bool {
        didSet {
            defaults.set(drawingsVisible, forKey: "drawingsVisible")
            overlay.drawing.setVisibleToModel(drawingsVisible)
            captureChanged(oldValue != drawingsVisible)
        }
    }
    @Published var cursorSpeed: Theme.Buddy.Speed {
        didSet { defaults.set(cursorSpeed.rawValue, forKey: "cursorSpeed"); Theme.Buddy.speed = cursorSpeed }
    }
    @Published var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }
    /// `screen` (default): the whole display goes to the model. `app`: Private
    /// mode, only `privateApp`'s windows.
    @Published var captureMode: CaptureMode { didSet { defaults.set(captureMode.rawValue, forKey: "captureMode"); captureChanged(oldValue != captureMode) } }
    @Published var privateApp: String { didSet { defaults.set(privateApp, forKey: "privateApp"); captureChanged(oldValue != privateApp && captureMode == .app) } }
    /// The companies the user accepted in the disclosure (what Freefall
    /// sends, and to whom). Stored as a set, so turning Live on or switching
    /// the model to a company not in it asks again before any frame or audio
    /// goes there.
    @Published var consent: Disclosure.Consent {
        didSet { defaults.set(consent.stored, forKey: "disclosureRecipients") }
    }
    /// Live was asked for, but its company is not accepted yet: the
    /// disclosure names it, and accepting turns Live on.
    @Published var wantsLive = false
    /// Who receives data right now (with the Live model while Live is on or asked for).
    var shownRecipients: [String] { recipients(includeLive: live || wantsLive) }
    /// Accepted, and the acceptance covers everyone who would receive data now.
    /// No frame is sent before this (connect() waits for it).
    var disclosureAccepted: Bool { consent.covers(shownRecipients) }
    /// Set when something wanted to connect before the disclosure was accepted.
    @Published var needsDisclosure = false
    /// Shows the disclosure window (set by the app delegate).
    var showDisclosure: () -> Void = {}

    @Published var autoStartBrain: Bool { didSet { defaults.set(autoStartBrain, forKey: "autoStartBrain") } }
    /// Settings > Startup: check GitHub for a signed newer release once a day.
    /// Off by default: until it is on, or the user clicks "Check for Updates...",
    /// Freefall makes no update request. It only tells; it never downloads by itself.
    @Published var updateDaily: Bool { didSet { defaults.set(updateDaily, forKey: "updateDailyCheck") } }
    /// Set by the update controller: one line in the popover when the daily check found a release.
    @Published var updateNote: String?
    /// Told after each brain start (updates: two failures in a row offer the previous version).
    var brainHealth: (Bool) -> Void = { _ in }
    /// The popover's "Download…" on the update note (set by the app delegate).
    var openUpdate: () -> Void = {}
    /// "Voice stays on this Mac": speech-to-text on a local Whisper server (README: Voice that stays on your Mac).
    @Published var voiceLocal: Bool { didSet { defaults.set(voiceLocal, forKey: "voiceLocal") } }
    /// Spoken language, ISO 639-1 ("" = detect).
    @Published var voiceLanguage: String { didSet { defaults.set(voiceLanguage, forKey: "voiceLanguage") } }
    /// How much pointer motion counts as "you took control" in Drive and Dry-run.
    @Published var pointerTolerance: PointerTolerance {
        didSet {
            defaults.set(pointerTolerance.rawValue, forKey: "pointerTolerance")
            if pointerTolerance != oldValue, session != nil { connect() }  // the input tap reads it at session start
        }
    }

    // Spoken replies (Settings > Voice). Applied to the next session.
    @Published var voiceOn: Bool { didSet { defaults.set(voiceOn, forKey: "voiceOn"); speechChanged() } }
    @Published var voiceEngine: SpeechSettings.Engine { didSet { defaults.set(voiceEngine.rawValue, forKey: "voiceEngine"); speechChanged() } }
    @Published var voiceName: String { didSet { defaults.set(voiceName, forKey: "voiceName"); speechChanged() } }
    @Published var voiceRate: Double { didSet { defaults.set(voiceRate, forKey: "voiceRate"); speechChanged() } }
    @Published var voiceVolume: Double { didSet { defaults.set(voiceVolume, forKey: "voiceVolume"); speechChanged() } }
    @Published var modelReady: Bool?
    @Published var hardwareStatus: HardwareController.Status = .disconnected

    /// The Live model's voice plays only with Speak replies on (opt-in, off by
    /// default) and never in a quiet session.
    var liveVoice: Bool { voiceOn && !quietSessions }

    var speechSettings: SpeechSettings {
        SpeechSettings(enabled: voiceOn, engine: localOnly ? (PiperSpeech.available ? .piper : .system) : voiceEngine,
                       voice: voiceName.isEmpty ? nil : voiceName, rate: voiceRate, volume: voiceVolume)
    }

    /// The running session keeps its engine; swap it for the new settings.
    func speechChanged() {
        session?.speakLive = liveVoice
        session?.setSpeech(localOnly ? nil : speechSettings, key: { KeychainStore.read(account: "OPENAI_API_KEY") })
        testVoice?.stop()
        testVoice = nil
    }

    func refreshModelStatus() {
        AppState.pulledOllamaModels(baseURL: localBaseURL) { [weak self] models in
            DispatchQueue.main.async { self?.modelReady = models.contains(MonseeApp.model) }
        }
    }

    func cue(_ name: String) {
        NSSound(named: name)?.play()
    }

    func repeatLastAnswer() {
        let last = answer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !last.isEmpty else {
            speakNow(spoken("Пока нечего повторять.", "There is nothing to repeat yet."))
            return
        }
        speakNow(last)
    }

    /// "Play a test reply" (onboarding and Settings > Voice): one fixed line in
    /// the picked voice. No microphone, no brain. The cloud voice sends only
    /// this line to OpenAI, and only with its key saved; otherwise it plays on this Mac.
    static let testReplyText = "Hi, I'm \(MonseeApp.name). Hold the talk keys and tell me what to do."
    var testVoice: SpeechEngine?

    func playTestReply(_ text: String = AppState.testReplyText) {
        testVoice?.stop()
        var s = speechSettings
        s.enabled = true
        testVoice = Speech.make(s, openAIKey: { KeychainStore.read(account: "OPENAI_API_KEY") })
        testVoice?.speak(text)
    }

    /// Speaks immediately on this Mac. Used for status, errors and answers so a
    /// blind user is not left with silent on-screen text.
    func speakNow(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard voiceOn, !t.isEmpty else { return }
        session?.stopSpeaking()
        if testVoice == nil {
            var s = speechSettings
            s.enabled = true
            testVoice = Speech.make(s, openAIKey: { nil })
        }
        testVoice?.stop()
        testVoice?.speak(t)
    }

    /// Adds the next sentence to the current voice. Does not cut off what is already speaking.
    func speakContinue(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard voiceOn, !t.isEmpty else { return }
        if testVoice == nil {
            var s = speechSettings
            s.enabled = true
            testVoice = Speech.make(s, openAIKey: { nil })
        }
        testVoice?.speak(t)
    }

    /// Guide answers land on the overlay card; spoken `say` lines land in `answer`.
    var spokenAnswer: String? {
        if let answer, !answer.isEmpty { return answer }
        return overlay.drawing.store.items.last(where: { $0.spec.shape == .answer })?.spec.text
    }

    /// Opens onboarding again (Settings > General). Set by the app delegate.
    var runOnboarding: () -> Void = {}
    var showMonseePanel: () -> Void = {}
    var showMonseeSettings: () -> Void = {}
    var closeMonseeSettings: () -> Void = {}

    @Published var proactiveSuggestions: Bool {
        didSet {
            defaults.set(proactiveSuggestions, forKey: "proactiveSuggestions")
            if !proactiveSuggestions {
                replyDraft = nil
                if let id = initiativeConfirmationID, overlay.model.confirm?.id == id {
                    overlay.model.answerConfirm(false)
                }
            }
        }
    }

    @Published var rememberInterfaceRoutes: Bool {
        didSet { defaults.set(rememberInterfaceRoutes, forKey: "rememberInterfaceRoutes") }
    }

    @Published var observationEnabled: Bool {
        didSet {
            defaults.set(observationEnabled, forKey: "observationEnabled")
            if observationEnabled { startObservation() } else { stopObservation() }
        }
    }

    /// Shortcuts, microphone and memory (one JSON value in UserDefaults).
    @Published var companion: CompanionSettings {
        didSet {
            companion.save(to: defaults)
            if companion.talk != oldValue.talk || companion.stop != oldValue.stop || companion.open != oldValue.open {
                shortcutsChanged?()
            }
            if companion.memoryEnabled != oldValue.memoryEnabled { sendMemory() }
        }
    }
    /// Set by the app delegate: re-register the global shortcuts.
    var shortcutsChanged: (() -> Void)?
    /// A shortcut another app or macOS already holds, in plain words.
    @Published var shortcutNote: String?
    /// Why the open shortcut does not work on this Mac (set when shortcuts
    /// are registered); nil when it works. Settings and onboarding show it.
    @Published var openShortcutNote: String?
    /// The open shortcut, only when it works on this Mac.
    var workingOpenShortcut: Shortcut? { openShortcutNote == nil ? companion.open : nil }
    /// Set on the launch where a saved ⌃Space was changed to ⌃⇧Space.
    @Published var talkMovedNote: String?
    /// The latest answer Freefall gave in words (Copy / Insert).
    @Published var answer: String?
    /// Last native describe summary latency, milliseconds.
    var lastNativeSummaryMs: Double = 0
    /// One-shot screen description in flight. The agent loop is not used.
    @Published var describing = false
    private let foreground = MonseeSession()
    private let advisor = PremiumAdvice()
    private var adviceTopic = AdviceTopic.navigation
    @Published private(set) var requestingAdvice = false
    @Published private(set) var automaticPlanning: Bool
    @Published private(set) var planningStatus: String?
    private var activeRequest: MonseeRequest?
    private var hybridInFlight: Bool { activeRequest?.hybrid == true && activeRequest?.finished == false }

    func setAutomaticPlanning(_ allowed: Bool) {
        automaticPlanning = localOnly && premiumEnabled && allowed
        defaults.set(automaticPlanning, forKey: "automaticPlanningV2")
        if !automaticPlanning {
            if hybridInFlight { stop() }
            planningStatus = nil
        }
    }

    @Published var premiumEnabled: Bool {
        didSet {
            defaults.set(premiumEnabled, forKey: "premiumEnabled")
            if !premiumEnabled {
                setAutomaticPlanning(false)
                advisor.cancel()
                if requestingAdvice {
                    foreground.cancel()
                    testVoice?.stop()
                    overlay.model.answerConfirm(false)
                    requestingAdvice = false
                    label = .listening
                }
            }
        }
    }
    @Published var answerNote: String?
    /// The card holds what went wrong (an error, a lost connection), not an
    /// answer: it says so and offers no Insert.
    @Published var answerIsProblem = false
    /// Tries the brain again by itself after the connection drops.
    let reconnectPolicy = ReconnectPolicy()
    /// The try in progress after a drop; 0 when connected or not recovering.
    private(set) var reconnectAttempt = 0
    private var reconnectWork: DispatchWorkItem?
    let memory: MemoryStore
    let loginItem: LaunchAtLogin
    let microphones: AudioInputListing
    var pasteboard: PasteboardWriting = SystemPasteboard()

    @Published var status: ConnectionStatus = .off
    @Published var label: BuddyState = .idle
    @Published var tasks: [TaskRecord] = []
    @Published var draft = ""
    @Published private(set) var recognizedSpeech: String?
    @Published private(set) var speechPreview: String?
    @Published var listening = false
    private var talkReleaseModifiers: Set<Shortcut.Modifier> = []
    @Published var live = false
    @Published var liveDetail: String?
    /// The model that transcribes on this Mac (LocalSpeechModel id); "" = in the cloud.
    @Published var speechModel: String {
        didSet {
            guard speechModel != oldValue else { return }
            defaults.set(speechModel, forKey: "speechModel")
            if !speechModel.isEmpty && live { endLive(notify: true) }
            brainSettingsChanged()
        }
    }
    @Published var liveProvider: String { didSet { defaults.set(liveProvider, forKey: "liveProvider") } }
    /// One line about the brain: who runs it, or what went wrong, in plain words.
    @Published var brainNote: String?
    /// "Use my ChatGPT plan": is the user's Codex CLI there and signed in (category only).
    @Published var chatgptSignIn: ChatGPTPlan.SignIn = .unchecked
    /// Onboarding's "Signed in on this Mac": each agent CLI's own status check (category only).
    @Published var agentAccounts: [AgentCLI: AgentAccount] = [:]
    /// The onboarding page a first run left off on (`OnboardingStep.key`), so a
    /// relaunch (macOS asks to quit and reopen after Screen Recording) resumes there.
    var onboardingResumeStep: String? {
        get { defaults.string(forKey: "onboardingStep") }
        set { defaults.set(newValue, forKey: "onboardingStep") }
    }
    /// The first-run dry run: nil = not run, else what happened.
    @Published var demo: DemoState = .idle
    /// The first look (onboarding's agent page): running now. While it is,
    /// sessions capture nothing and the brain runs the Demo model with no key.
    var firstLook = false
    /// What the first look did, for the agent page.
    @Published var firstLookState: DemoState = .idle
    /// Milliseconds from the button to the task's end, shown on the agent page.
    @Published var firstLookMS: Int?
    var firstLookTaskID: String?
    var firstLookStarted: TimeInterval?

    enum DemoState: Equatable { case idle, running, done(planned: Int, said: String), failed(String) }

    let defaults: UserDefaults
    let overlay = OverlayController()
    let brain = BrainProcess()
    /// Keychain read for the brain we start; `--self-test` reads nothing.
    var brainKeys: ([String]) -> [String: String] = { KeychainStore.keys(for: $0) }
    /// The account names saved in the Keychain (no values); `--self-test` lists none.
    var savedKeyAccounts: () -> [String] = { KeychainStore.accounts() }
    /// Is a key saved for this account (existence only); `--shot` answers without the Keychain.
    var keyIsSaved: (String) -> Bool = { AppState.keyPresence.has($0) }
    /// Remembered for a few seconds: the popover's model card asks on every redraw.
    static let keyPresence = KeyPresence(lookup: { KeychainStore.has(account: $0) })
    /// This app's own grants, read without prompting; replaced in tests.
    var readPermissions: () -> InputReadiness.Permissions = { PermissionsModel.current }
    /// Models Ollama has pulled on this Mac (loopback only, no proxy); replaced in tests.
    lazy var listOllamaModels: (@escaping ([String]) -> Void) -> Void = { [unowned self] done in
        AppState.pulledOllamaModels(baseURL: self.localBaseURL, done: done)
    }
    /// `codex login status` into `chatgptSignIn`; replaced in tests (no process runs).
    lazy var checkCodexSignIn: (@escaping () -> Void) -> Void = { [unowned self] done in
        self.checkChatGPTPlan(then: done)
    }
    /// "Sign in with ChatGPT": where `codex login` stands.
    @Published var chatgptSigningIn: ChatGPTPlan.SignInProgress = .idle
    var cancelChatGPTSignIn: (() -> Void)?
    /// Runs `codex login`; replaced in tests (no process, no browser). Calls
    /// `page` with a sign-in link it printed and `done(exit code, timed out)`
    /// on the main queue; returns a cancel action.
    lazy var runCodexLogin: (CodexLaunch, @escaping (URL) -> Void, @escaping (Int32?, Bool) -> Void) -> () -> Void
        = { launch, page, done in AppState.codexLogin(launch, page: page, done: done) }
    /// Where `codex` is and what it runs with; nil when it is not installed. Replaced in tests.
    lazy var findCodex: () -> CodexLaunch? = { AppState.codexLaunch() }
    /// Restart our brain so its Codex app-server reads a new sign-in; replaced in tests.
    lazy var restartBrainForNewSignIn: () -> Void = { [unowned self] in
        DispatchQueue.global().async { [self] in
            brain.stop()
            DispatchQueue.main.async { self.connect() }  // connect() still waits for the disclosure
        }
    }
    /// Writes what the app found for `freefall-client doctor`; replaced in tests so no file is written.
    var recordReadiness: (InputReadiness.Status) -> Void = { InputReadiness.write($0) }
    /// `--self-test` sessions: no screen capture (plain gray frames instead),
    /// no input tap, no Drop flight and no voice, so its dry run asks for no
    /// permission, records nothing, draws nothing on screen and stays silent.
    var quietSessions = false
    var pendingText: [PendingText] = []
    var forcedMode: InputMode?
    var session: ClientSession?
    let mic: any MicrophoneStreaming
    var audioSeq: UInt32 = 0
    /// Monotonic clock for the microphone arrival watchdog; replaced in tests.
    var audioClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Runs repeated audio arrival checks while capture is active; returns a
    /// cancel function. Replaced in tests so no timer runs.
    var startAudioWatch: (@escaping () -> Void) -> () -> Void = { tick in
        let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in tick() }
        return { timer.invalidate() }
    }
    private var audioWatch = MicrophoneAudioWatch()
    private let audioWatchLock = NSLock()
    private var stopAudioWatch: (() -> Void)?
    private var audioGeneration = 0
    private var audioWarningShowing = false
    static let noAudioWarning = "No microphone audio"
    var confirmStarted: [String: Date] = [:]
    /// The brain session task and command ids belong to (set on connect).
    var brainSession: String?

    /// `store`: where settings persist (default: `AppState.store`, read once here).
    init(store: UserDefaults = AppState.store, memory: MemoryStore = MemoryStore(), localOnly: Bool = MonseeApp.active,
         loginItem: LaunchAtLogin = LaunchAtLogin(), microphones: AudioInputListing = CoreAudioInputs(),
         mic: any MicrophoneStreaming = MicStreamer()) {
        self.defaults = store
        let premium = store.object(forKey: "premiumEnabled") as? Bool ?? true
        self.premiumEnabled = premium
        self.automaticPlanning = localOnly && premium && store.bool(forKey: "automaticPlanningV2")
        self.memory = memory
        self.proactiveSuggestions = localOnly && (store.object(forKey: "proactiveSuggestions") as? Bool ?? true)
        self.rememberInterfaceRoutes = localOnly && store.bool(forKey: "rememberInterfaceRoutes")
        self.observationEnabled = localOnly && store.bool(forKey: "observationEnabled")
        self.localOnly = localOnly
        self.loginItem = loginItem
        self.microphones = microphones
        self.mic = mic
        let d = store
        // Not ⌃Space on a Mac where macOS switches the input source on it: the
        // default, and a saved ⌃Space once (the popover says so). Sample and
        // self-test settings keep the plain default.
        var talkMoved = false
        var companionSettings: CompanionSettings
        if d === UserDefaults.standard {
            let loaded = CompanionSettings.load(from: d, symbolicHotKeys: AppState.symbolicHotKeys,
                                                keyboardSources: AppState.keyboardSources)
            companionSettings = loaded.settings
            talkMoved = loaded.moved
        } else {
            companionSettings = CompanionSettings.load(from: d)
        }
        if localOnly, d.data(forKey: CompanionSettings.defaultsKey) == nil {
            companionSettings.memoryEnabled = false
        }
        companion = companionSettings
        // Drive is Monsee's default; a saved choice or revoked consent wins.
        mode = InputMode(rawValue: d.string(forKey: "mode") ?? "") ?? (localOnly ? .drive : .background)
        brainURL = localOnly ? MonseeApp.brainURL : (d.string(forKey: "brainURL") ?? Freefall.defaultBrainURL)
        if localOnly {
            provider = "Local"
            model = MonseeApp.model
        } else if let saved = d.string(forKey: "provider") {
            provider = saved
            model = d.string(forKey: "model") ?? BrainLaunch.provider(named: saved).defaultModel
        } else if Self.existingInstall(d) {
            // An install from before the first-model pick saved the provider
            // only when it changed: its implicit choice was OpenAI. Keep it
            // (and save it), so the consent it gave names the same company.
            let kept = d.string(forKey: "model") ?? "gpt-6-luna"
            provider = "OpenAI"
            model = kept
            d.set("OpenAI", forKey: "provider")
            d.set(kept, forKey: "model")
        } else {
            // Never chosen: the first model that works with what is already on
            // this Mac (saved keys now; the Codex and Ollama checks refine it
            // in pickFirstModel). Nothing is sent before the disclosure names
            // this provider's company.
            let first = ModelChoice.firstWorking(keySaved: { AppState.keyPresence.has($0) }, chatgpt: .unchecked,
                                                 ollamaModels: [])
            provider = first.provider
            model = first.model
            // didSet does not run in init: save the pick, or the next launch
            // would see an existing install and fall back to OpenAI.
            d.set(first.provider, forKey: "provider")
            d.set(first.model, forKey: "model")
            d.set(true, forKey: "providerPickedForMe")
        }
        driveConsent = d.object(forKey: "driveConsent") as? Bool ?? localOnly
        confirmRisky = localOnly || (d.object(forKey: "confirmRisky") as? Bool ?? true)
        let storedCountdown = d.object(forKey: "countdown") as? Int ?? (localOnly ? 20 : 3)
        countdown = min(localOnly ? 30 : 10, max(1, storedCountdown))
        showBuddy = d.object(forKey: "showBuddy") as? Bool ?? !localOnly
        followCursor = d.object(forKey: "followCursor") as? Bool ?? !localOnly
        speed = d.object(forKey: "speed") as? Double ?? 0.5
        letModelSeeFreefall = d.bool(forKey: "seeFreefall")
        drawingOn = d.object(forKey: "drawingOn") as? Bool ?? !localOnly
        drawingsVisible = d.object(forKey: "drawingsVisible") as? Bool ?? !localOnly
        cursorSpeed = Theme.Buddy.Speed(rawValue: d.string(forKey: "cursorSpeed") ?? "") ?? .normal
        onboarded = d.bool(forKey: "onboarded")
        captureMode = CaptureMode(rawValue: d.string(forKey: "captureMode") ?? "") ?? .defaultMode
        privateApp = d.string(forKey: "privateApp") ?? ""
        consent = Disclosure.Consent()
        let savedSpeech = d.string(forKey: "speechModel")
        // Parakeet was the previous default. Monsee now starts on TinyASR.
        speechModel = savedSpeech == "parakeet:v3" || savedSpeech == nil
            ? (localOnly ? LocalSpeechModel.defaultID : (LocalSpeechModel.named(savedSpeech)?.id ?? ""))
            : (LocalSpeechModel.named(savedSpeech)?.id ?? "")
        liveProvider = LiveProviders.forApp(d.string(forKey: "liveProvider"))
        autoStartBrain = localOnly || (d.object(forKey: "autoStartBrain") as? Bool ?? true)
        updateDaily = d.bool(forKey: "updateDailyCheck")  // off unless turned on
        voiceLocal = localOnly || d.bool(forKey: "voiceLocal")
        voiceLanguage = d.string(forKey: "voiceLanguage") ?? ""
        // Freefall keeps spoken replies opt-in. Monsee speaks by default:
        // the user may not see the answer card.
        // Monsee speaks unless the user turned speech off on the home window.
        voiceOn = d.object(forKey: "voiceOn") as? Bool ?? localOnly
        voiceEngine = localOnly
            ? (PiperSpeech.available ? .piper : .system)
            : (SpeechSettings.Engine(rawValue: d.string(forKey: "voiceEngine") ?? "") ?? .system)
        voiceName = d.string(forKey: "voiceName") ?? ""
        voiceRate = d.object(forKey: "voiceRate") as? Double ?? 0.5
        voiceVolume = d.object(forKey: "voiceVolume") as? Double ?? 1
        pointerTolerance = PointerTolerance(rawValue: d.string(forKey: "pointerTolerance") ?? "") ?? .standard
        tasks = HistoryStore.load()
        if localOnly {
            brain.allowExistingBrain = false
            brain.baseEnvironment = MonseeApp.brainEnvironment
        }
        // Before the set existed a plain flag was stored. An old `true`
        // counts as accepted for the current recipients (Live off): turning
        // Live on, or a new company, asks again.
        consent = Disclosure.Consent.load(stored: d.stringArray(forKey: "disclosureRecipients"),
                                          legacyAccepted: d.bool(forKey: "disclosureAccepted"),
                                          legacyRecipients: { self.recipients(includeLive: false) })
        if d.object(forKey: "disclosureAccepted") != nil {
            d.set(consent.stored, forKey: "disclosureRecipients")
            d.removeObject(forKey: "disclosureAccepted")
        }
        if talkMoved { talkMovedNote = SystemShortcuts.movedNote() }
        Theme.Buddy.speed = cursorSpeed  // didSet does not run in init
        overlay.drawing.setVisibleToModel(drawingsVisible)
        if !drawingOn { overlay.drawing.store.setPaused(true) }
        // Earlier checks left Monsee sharing only FixtureApp. That window is
        // gone in normal use, so the session sent no frames and clicks failed.
        if localOnly, privateApp == "FixtureApp" {
            captureMode = .screen
            privateApp = ""
        }
        // Monsee answers in the language the user is speaking. An empty setting
        // left the brain without a language, and spoken answers came back in English.
        if localOnly, voiceLanguage.isEmpty, Locale.preferredLanguages.first?.hasPrefix("ru") == true {
            voiceLanguage = "ru"
        }
        if observationEnabled { startObservation() }
    }

    /// macOS's own shortcut table and enabled keyboards (read-only preferences).
    static var symbolicHotKeys: [String: Any]? {
        UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
    }
    static var keyboardSources: Int {
        SystemShortcuts.keyboardSources(
            UserDefaults(suiteName: "com.apple.HIToolbox")?.array(forKey: "AppleEnabledInputSources") as? [[String: Any]])
    }

    var providerSpec: String { localOnly ? "ollama:\(MonseeApp.model)" : BrainLaunch.spec(provider: provider, model: model) }

    /// Voice flags for the brain we start (a brain someone else runs keeps its own).
    /// The voice is set to stay on this Mac: the Whisper server or a speech
    /// model downloaded in Settings > Voice. Live, which streams the mic, stays off.
    var voiceKeptLocal: Bool { localOnly || voiceLocal || !speechModel.isEmpty }
    var brainArguments: [String] {
        // Monsee keeps voice on this Mac. Whisper-local needs a separate
        // server; the default on-device model is TinyASR.
        let localModel = speechModel.isEmpty && localOnly ? LocalSpeechModel.defaultID : speechModel
        let voice = BrainLaunch.Voice(local: localOnly || voiceLocal, language: voiceLanguage, model: localModel).serveArguments
        guard localOnly else { return voice }
        return voice + ["--config", MonseeApp.configFile.path, "--provider", brainProviderSpec, "--decider", "local"]
    }

    /// What the connected brain says about its speech-to-text
    /// (`session.created.voice_local`); nil before it says so or for an older brain.
    @Published var brainReportsVoiceLocal: Bool?
    /// The planner, safety check and speech-to-text the connected brain
    /// reported (`session.created`; speech-to-text only when it leaves the
    /// Mac). A brain the app did not start can use other companies than the
    /// settings say, so the disclosure names these too (public #1250).
    @Published var brainReportsSpecs: [String] = []

    /// True only when the connected brain reported that the voice stays on
    /// this Mac: what the disclosure says, and what drops the Live model's
    /// company from the recipients. The setting alone never counts.
    var voiceStaysLocal: Bool { BrainLaunch.Voice.staysLocal(brainReported: brainReportsVoiceLocal) }

    /// "Voice stays on this Mac" turned on or off: Live streams the microphone
    /// to its model, so turning it on ends Live; then restart our brain.
    func setVoiceLocal(_ on: Bool) {
        voiceLocal = on
        if on && live { endLive(notify: true) }
        brainSettingsChanged()
    }

    // MARK: - What leaves the Mac

    /// Who receives data: the model's company, the Live model's (only while
    /// Live is on), OpenAI when its key is saved (speech-to-text and the
    /// safety check), and whoever the connected brain reported it uses.
    func recipients(includeLive: Bool) -> [String] {
        if localOnly { return [] }
        return Disclosure.recipients(provider: provider, model: model, liveProvider: includeLive ? LiveProviders.forApp(liveProvider) : nil,
                              openAIKey: KeychainStore.has(account: "OPENAI_API_KEY"), localBaseURL: localBaseURL,
                              voiceLocal: voiceStaysLocal, decider: deciderSpec,
                              brainSpecs: brainReportsSpecs,
                              baseURL: { self.brainBaseURL(vendor: $0) })
    }

    /// Where the Local (Ollama) model runs, as the brain will read it.
    var localBaseURL: String? { localOnly ? MonseeApp.ollamaURL : brainBaseURL(vendor: "ollama") }

    /// What the connected brain says its safety checker is
    /// (`session.created.decider`); nil before it says so.
    @Published var brainReportsDecider: String?

    /// The safety checker: what the connected brain reported, else what the
    /// brain the app starts will read (environment, then its config file).
    var deciderSpec: String? {
        if let reported = brainReportsDecider { return reported }
        return Disclosure.deciderSpec(env: ProcessInfo.processInfo.environment, configText: brainConfigText)
    }

    var brainConfigText: String? {
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/freefall/config.toml")
        return try? String(contentsOf: config, encoding: .utf8)
    }

    /// A vendor's custom base URL as the brain will read it (environment, then
    /// its config file); nil for the company's own API. The onboarding key
    /// check sends the key there, as the brain will.
    func brainBaseURL(vendor: String) -> String? {
        Disclosure.baseURL(vendor: vendor, env: ProcessInfo.processInfo.environment, configText: brainConfigText)
    }

    /// Who receives per-app notes (the planner only), named like the disclosure.
    var notesRecipient: String? {
        Disclosure.notesRecipient(provider: provider, model: model, localBaseURL: localBaseURL)
    }

    var disclosureText: String {
        Disclosure.firstRun(recipients: shownRecipients, voiceLocal: voiceStaysLocal, memoryOn: companion.memoryEnabled)
    }

    /// The app Private mode shares, nil when none is picked.
    var sharedApp: String? { privateApp.isEmpty ? nil : privateApp }
    /// The app the current Monsee session is reading, if Screen Context follows it.
    private var followedScreenApp: String?
    private var activeAppObserver: NSObjectProtocol?
    private var followActiveAppWhenIdle = false

    /// Frontmost regular app that is not Monsee, else the last such app, else the topmost other app window.
    static func activeScreenApp() -> String? {
        guard let target = activeScreenApplication() else { return nil }
        return target.app.localizedName ?? target.app.bundleIdentifier ?? String(target.pid)
    }

    /// Last regular app the user actually brought forward. Monsee itself becoming
    /// front must not retarget the next command to whichever window happens to sit
    /// highest in the window list.
    private static var lastExternalPID: pid_t?

    private static func usableScreenApp(_ app: NSRunningApplication, pid: pid_t) -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        return pid > 0 && pid != own && app.bundleIdentifier != ownBundle && !app.isTerminated
            && app.activationPolicy == .regular
    }

    private static func rememberExternalApp(_ app: NSRunningApplication, pid: pid_t) {
        guard usableScreenApp(app, pid: pid) else { return }
        lastExternalPID = pid
    }

    private static func appHasOnScreenWindow(_ pid: pid_t) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return windows.contains {
            ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? pid_t) == pid
        }
    }

    private static func activeScreenApplication() -> (app: NSRunningApplication, pid: pid_t)? {
        if let front = Apps.frontmost, let pid = Apps.frontmostPID, usableScreenApp(front, pid: pid) {
            rememberExternalApp(front, pid: pid)
            return (front, pid)
        }
        if let pid = lastExternalPID, let app = NSRunningApplication(processIdentifier: pid),
           usableScreenApp(app, pid: pid), appHasOnScreenWindow(pid) {
            return (app, pid)
        }
        if let menu = NSWorkspace.shared.menuBarOwningApplication {
            let pid = menu.processIdentifier
            if usableScreenApp(menu, pid: pid), appHasOnScreenWindow(pid) {
                rememberExternalApp(menu, pid: pid)
                return (menu, pid)
            }
        }
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for window in windows {
            guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let app = NSRunningApplication(processIdentifier: pid), usableScreenApp(app, pid: pid) else { continue }
            rememberExternalApp(app, pid: pid)
            return (app, pid)
        }
        return nil
    }

    private func watchActiveScreenApp() {
        guard localOnly, activeAppObserver == nil else { return }
        if let front = Apps.frontmost, let pid = Apps.frontmostPID {
            Self.rememberExternalApp(front, pid: pid)
        } else if let menu = NSWorkspace.shared.menuBarOwningApplication {
            Self.rememberExternalApp(menu, pid: menu.processIdentifier)
        }
        activeAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                Self.rememberExternalApp(app, pid: app.processIdentifier)
            }
            self?.activeScreenAppChanged()
        }
    }

    private func activeScreenAppChanged() {
        if let front = Apps.frontmost, let pid = Apps.frontmostPID {
            Self.rememberExternalApp(front, pid: pid)
        }
        // Whole-screen capture already sees the app the user switched to.
        guard localOnly, captureMode == .app, session != nil else { return }
        let next = Self.activeScreenApp()
        guard next != followedScreenApp else { return }
        if label == .idle || label == .listening {
            connect()
        } else {
            followActiveAppWhenIdle = true
        }
    }

    var menuBarActivity: MenuBarActivity {
        MenuBarActivity(label: status == .connected ? label : .idle, microphoneOpen: listening || live)
    }

    /// The streaming indicator line, while connected.
    var sendingText: String {
        Disclosure.indicator(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: live),
                             active: menuBarActivity.isActive, voiceLocal: voiceStaysLocal)
    }

    /// Apps Private mode can share: running apps with a Dock icon, not Freefall.
    static func shareableApps() -> [String] {
        let own = ProcessInfo.processInfo.processIdentifier
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .compactMap(\.localizedName)
        return Array(Set(names)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// A capture change takes effect on a fresh session.
    func captureChanged(_ changed: Bool) {
        guard changed, session != nil else { return }
        connect()
    }

    func acceptDisclosure() {
        let wanted = needsDisclosure  // something tried to connect before
        let liveWanted = wantsLive
        consent.accept(shownRecipients)
        needsDisclosure = false
        wantsLive = false
        if liveWanted {
            setLive(true)  // connects too when needed
        } else if wanted || !pendingText.isEmpty || demo == .running {
            connect()
        }
    }

    /// Shown under the disclosure when it comes back: the companies added
    /// since the user last agreed (nil on the first run).
    var disclosureNewLine: String? {
        consent.accepted == nil ? nil : Disclosure.newRecipientsLine(consent.unaccepted(shownRecipients))
    }

    var menuBarTitle: String {
        Disclosure.menuBarTitle(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: live),
                                active: menuBarActivity.isActive)
    }

    /// What the session gets: Demo forces dry run whatever the mode switch says.
    var effectiveMode: InputMode {
        BrainLaunch.effectiveMode(requested: forcedMode ?? mode, provider: provider, driveConsent: driveConsent)
    }

    /// Keychain accounts handed to the brain we start, as environment variables
    /// of that process only: the selected provider's, the Live model's, and
    /// OpenAI's (speech-to-text, safety checker). Read only for our own brain.
    var keyAccountsForBrain: [String] {
        BrainLaunch.brainKeyAccounts(provider: provider, liveProvider: LiveProviders.forApp(liveProvider))
    }

    /// What to say when the app uses a brain it did not start.
    var externalBrainNote: String {
        let account = BrainLaunch.provider(named: provider).keyAccount
        return BrainLaunch.externalBrainNote(brainURL: brainURL, provider: provider,
                                             keySaved: account.map { KeychainStore.has(account: $0) } ?? false)
    }

    /// Checks this app's own permissions for a request, records what it found
    /// for `freefall-client doctor`, and returns the problem that stops the request.
    /// `--self-test` sessions use gray frames and ask for nothing, so nothing stops them.
    func checkReadiness(for input: InputReadiness.Input) -> InputReadiness.Problem? {
        let permissions = currentPermissions()
        recordStatus(permissions)
        guard !quietSessions else { return nil }
        return InputReadiness.blocking(permissions, for: input)
    }

    /// The grants macOS reports, plus whether this session's capture just
    /// delivered a real frame: the Screen Recording preflight can say no
    /// while capture works, and a frame is the better evidence.
    func currentPermissions(now: Date = Date()) -> InputReadiness.Permissions {
        var p = readPermissions()
        p.screenFramesSeen = InputReadiness.framesSeen(lastFrame: session?.lastScreenFrameAt, now: now)
        return p
    }

    /// Writes the status file `freefall-client doctor` reads (no keys, no text).
    func recordStatus(_ permissions: InputReadiness.Permissions? = nil) {
        let account = BrainLaunch.provider(named: provider).keyAccount
        let key = account.map { keyIsSaved($0) ? "saved" : "missing" } ?? "not-needed"
        recordReadiness(InputReadiness.Status(checkedAt: Date(), appPath: Bundle.main.bundlePath,
                                              permissions: permissions ?? currentPermissions(), provider: provider,
                                              modelKey: key, talkShortcutProblem: shortcutNote))
    }

    /// Plain-words check before a real run: does the picked provider have a key?
    var missingKey: String? {
        let p = BrainLaunch.provider(named: provider)
        guard let account = p.keyAccount, !KeychainStore.has(account: account) else { return nil }
        return "\(p.name) needs a key. Paste it in Settings > Models."
    }

    var current: TaskRecord? { tasks.first { $0.state == "active" } }
    var recent: [TaskRecord] { Array(tasks.filter { $0.state != "active" }.prefix(3)) }

    // MARK: - Session

    private var connectionAttempt = UUID()

    /// Start the local brain if needed (and allowed), then open the session.
    func connect() {
        reconnectWork?.cancel()  // a connect now replaces a scheduled retry
        reconnectWork = nil
        let attempt = UUID()
        connectionAttempt = attempt
        fileMoveUndo = nil
        navigationUndo = nil
        lastBrowserQuery = nil
        browserChoice = nil
        browserOffers.removeAll()
        offeredMessages.removeAll()
        replyDraft = nil
        if let id = initiativeConfirmationID, overlay.model.confirm?.id == id {
            overlay.model.answerConfirm(false)
        }
        listedPreferences = nil
        scenarioDraft = nil
        contactClarification = nil
        recentContact = nil
        lastScreenChange = nil
        session?.close()
        session = nil
        brainReportsVoiceLocal = nil  // the next brain says for itself
        brainReportsSpecs = []
        brainReportsDecider = nil
        // Nothing is captured or sent before the user accepted the disclosure.
        // The first look is the one exception: it captures nothing, its brain
        // runs the Demo model with no keys on this Mac (OnboardingFlow.firstLookAllowed).
        guard disclosureAccepted || firstLook else {
            status = .off
            needsDisclosure = true
            showDisclosure()
            return
        }
        let address = localOnly && !quietSessions ? MonseeApp.brainURL : brainURL
        guard let url = BrainLaunch.sessionURL(address) else {
            let why = "Enter a valid ws:// or wss:// address in Settings > Brain."
            status = .unreachable(why)
            brainNote = why
            failPending(why)
            endLiveWithoutSession()
            return
        }
        if firstLook, !OnboardingFlow.firstLookAllowed(autoStartBrain: autoStartBrain, brainURL: url.absoluteString,
                                                       sessionOpen: false) {
            status = .off
            failPending("The first look needs \(MonseeApp.name) to start its own brain on this Mac (Settings > Brain).")
            return
        }
        status = .connecting
        guard (localOnly || autoStartBrain), BrainLaunch.localEndpoint(url.absoluteString) != nil else {
            brainNote = brain.running ? nil : externalBrainNote  // keys are never pushed to a brain we did not start
            openSession(at: url)
            return
        }
        brainNote = brain.running ? nil : "Starting the brain"
        ensureBrain(url.absoluteString) { [weak self] outcome in
            // A newer connect() owns the session now; this completion is stale.
            guard let self, self.connectionAttempt == attempt else { return }
            if case .failed = outcome { self.brainHealth(false) } else if outcome == .started { self.brainHealth(true) }
            switch outcome {
            case .started:
                self.brainNote = self.brain.movedNote  // nil unless another program held the port
                self.openSession(at: url)
            case .alreadyRunning where !self.brain.running:
                // Something this app did not start holds the brain's port: it
                // could be another user's process or a sandboxed app, so it
                // gets no session. A brain the user runs
                // on purpose works with "Start the brain automatically" off.
                let why = BrainLaunch.foreignListenerNote(url: url.absoluteString)
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
                self.endLiveWithoutSession()
            case .alreadyRunning:
                self.brainNote = nil
                self.openSession(at: url)
            case .failed(let why):
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
                self.endLiveWithoutSession()
                if self.reconnectAttempt > 0 { self.recover(after: why) }  // a retry that failed: the next one
            }
        }
    }

    /// Starts the brain we own (or finds one running), then calls `done` on
    /// the main queue; replaced in tests so no real brain starts.
    lazy var ensureBrain: (String, @escaping (BrainProcess.Outcome) -> Void) -> Void = { [unowned self] url, done in
        let accounts = self.brainAccounts
        let read = self.brainKeys
        self.brain.ensure(brainURL: url, providerSpec: self.brainProviderSpec, arguments: self.brainArguments,
                          keys: { read(accounts) }, done: done)
    }

    /// No session can open (the brain did not start, for example after a
    /// mode change reconnected Live): Live turns off and closes the mic
    /// instead of showing Listening with audio going nowhere.
    private func endLiveWithoutSession() {
        guard live else { return }
        endLive(notify: false)
        overlay.model.showError("No brain to talk to: Live is off")
    }

    /// A key or the model changed: restart the brain we started so it picks them up.
    func brainSettingsChanged() {
        // Before the consent (a brain left from the first look), never connect:
        // connect() would ask for the disclosure, and accepting it would start
        // a capturing session before the permissions page. Stop the brain; the
        // first connect after the consent starts it with the chosen model.
        if !disclosureAccepted && !firstLook {
            if brainIsRunning() { stopOwnBrain() }
            return
        }
        switch BrainLaunch.settingsChange(brainRunning: brainIsRunning(), sessionOpen: session != nil) {
        case .nothing:
            return
        case .reconnect:
            connect()  // re-apply the effective mode (Demo = dry run)
        case .restart:
            DispatchQueue.global().async { [self] in
                brain.stop()
                DispatchQueue.main.async { self.connect() }
            }
        }
    }

    /// Is the brain this app started running; replaced in tests.
    lazy var brainIsRunning: () -> Bool = { [unowned self] in self.brain.running }
    /// Stops the brain this app started, off the main thread; replaced in tests.
    lazy var stopOwnBrain: () -> Void = { [unowned self] in
        DispatchQueue.global().async { self.brain.stop() }
    }

    /// Applies a provider or model change; replaced in tests to count calls.
    lazy var applyBrainSettings: () -> Void = { [unowned self] in self.brainSettingsChanged() }

    /// Onboarding's model cards. On Run onboarding again while connected, the
    /// running brain and session switch to the new model at once, so frames
    /// never keep going to the old company while the menu bar names the new
    /// one; on a first run nothing is connected yet and nothing else happens.
    /// ChatGPT plan restarts through `setUseChatGPTPlan`.
    func chooseModel(_ name: String) {
        providerPickedForMe = false  // the user chose, even the card the app had picked
        if name == ChatGPTPlan.providerName { setUseChatGPTPlan(true); return }
        guard provider != name else { return }
        if name == "Demo" {
            useDemoModel()
        } else {
            provider = name
            model = ModelChoice.preselectedModel(provider: name)
        }
        applyBrainSettings()
    }

    func failPending(_ why: String) {
        pendingText.removeAll()
        if firstLook {
            firstLookState = .failed(why)
            endFirstLook()
            return
        }
        if demo == .running {
            demo = .failed(why)
            forcedMode = nil  // the next session uses the mode the user picked
        }
    }

    func openSession(at url: URL) {
        session?.close()
        session = nil
        var cfg = SessionConfig()
        if let own = brain.ownerConnection(for: url) {
            // Only the brain this app started, at the address it bound.
            cfg.brainURL = own.url
            cfg.ownerToken = own.token
        } else if localOnly || (autoStartBrain && BrainLaunch.localEndpoint(url.absoluteString) != nil) {
            // Auto-start on and a local address, but no brain of ours to prove
            // itself (it exited, or never started): never fall back to a
            // session without the proof.
            let why = BrainLaunch.ownBrainMissingNote
            brainNote = why
            status = .unreachable(why)
            failPending(why)
            endLiveWithoutSession()
            if reconnectAttempt > 0 { recover(after: why) }
            return
        } else {
            cfg.brainURL = url
        }
        cfg.mode = effectiveMode
        cfg.driveConsent = driveConsent
        // Monsee acts on the whole screen, the same picture Describe uses.
        // Private mode stays available for a real app the user picked.
        let shareOneApp = captureMode == .app && privateApp != "FixtureApp" && !privateApp.isEmpty
        if localOnly, !shareOneApp {
            cfg.captureMode = .screen
            cfg.targetApp = nil
            followedScreenApp = nil
        } else {
            cfg.captureMode = captureMode
            cfg.targetApp = captureMode == .app ? sharedApp : nil  // Private mode: input and capture stay in that app
            followedScreenApp = cfg.targetApp
        }
        cfg.confirmations = localOnly || confirmRisky
        cfg.confirmCountdown = Double(countdown)
        cfg.captureEnabled = disclosureAccepted
        cfg.pointerTolerance = pointerTolerance
        cfg.capture.includeOwnWindows = letModelSeeFreefall
        overlay.setVisibleToCapture(letModelSeeFreefall)
        cfg.drawingsVisible = drawingsVisible
        overlay.drawing.setVisibleToModel(drawingsVisible)
        cfg.speakLive = liveVoice
        cfg.speech = localOnly ? nil : speechSettings
        // Read only when the cloud voice is picked; it stays in this process.
        cfg.speechKey = { KeychainStore.read(account: "OPENAI_API_KEY") }
        // Push to talk's last path: Apple's speech, on this Mac only.
        cfg.onDeviceSpeech = AppleOnDeviceSpeech()
        cfg.speechLocale = SpeechFallback.locale(voiceLanguage: voiceLanguage)
        if quietSessions || firstLook {
            cfg = Self.withoutCapture(cfg, drawOnScreen: !quietSessions)
        }
        // Whole-screen Monsee still needs OCR. Otherwise the agent only sees a
        // shrunk picture and misreads the text on every app, not just YouTube.
        cfg.screenContext = localOnly && cfg.captureEnabled
        watchActiveScreenApp()
        if observationEnabled { startObservation() }
        let s = ClientSession(config: cfg, overlay: overlay)
        wire(s)
        status = .connecting
        session = s
        s.start()
    }

    /// What the app does with a session's events. Separate from opening it,
    /// so tests can drive a session that never connects anywhere.
    func wire(_ s: ClientSession) {
        s.events.connected = { [weak self, weak s] created in
            guard let self, let s, self.session === s else { return }
            self.status = .connected
            self.brainSession = created.session
            self.brainReportsVoiceLocal = created.voice_local
            self.brainReportsDecider = created.decider
            // An older brain reports its planner and checker but not `stt`:
            // its speech-to-text is named as unknown unless the voice stays here.
            let reportsJobs = created.provider != nil || created.decider != nil
            let stt = created.voice_local == true
                ? nil : created.stt ?? (reportsJobs ? Disclosure.unknownSpeechSpec : nil)
            self.brainReportsSpecs = [created.provider, created.decider, stt].compactMap { $0 }
            // The brain sends screen, text or audio to a company the user
            // has not accepted (a hand-started brain with a key in its shell,
            // or a safety checker set outside the config file the app reads):
            // close before anything is sent, and ask with that company named.
            // Queued requests wait for the answer.
            guard self.disclosureAccepted else {
                s.close()
                self.session = nil
                self.status = .off
                if self.live { self.endLive(notify: false) }
                self.needsDisclosure = true
                self.showDisclosure()
                return
            }
            self.rememberedTaskIDs.removeAll()
            if !self.firstLook { self.sendMemory() }  // before any queued request, so its plan gets it
            let queued = self.pendingText
            self.pendingText.removeAll()
            queued.forEach { self.session?.sendText($0.text, replay: $0.replay) }
            if self.reconnectAttempt > 0 {  // back after a drop: say so
                self.reconnectAttempt = 0
                self.notify(.reconnected, state: .done)
            }
            // A reconnect keeps Live on, unless the voice now stays on this Mac.
            if self.live && !self.voiceKeptLocal && !self.voiceStaysLocal {
                s.startLive(provider: LiveProviders.forApp(self.liveProvider))
            } else if self.live {
                self.endLive(notify: false)
            }
        }
        s.events.disconnected = { [weak self, weak s] why in
            // A session we closed on purpose (reconnect, demo) reports late; ignore it.
            guard let self, let s, self.session === s else { return }
            // Only a connection that was up, or a retry, recovers by itself:
            // a session refused before it opened (Drive without Input
            // Monitoring) would only fail again.
            let lost = self.status == .connected || self.reconnectAttempt > 0
            if self.activeRequest != nil { self.cancelLocalRequest() }
            self.status = .unreachable(why)
            self.failPending(why)
            if self.live { self.endLive(notify: false) }
            if lost { self.recover(after: why) }
        }
        s.events.liveState = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.liveDetail = l.error ?? l.provider.map { "\($0.split(separator: ":").last ?? "") · \(Int((l.fps ?? 1).rounded())) fps" }
            if !l.on && self.live { self.endLive(notify: false) }
        }
        s.events.say = { [weak self, weak s] text in
            guard let s, self?.session === s else { return }
            guard self?.session?.stopped != true, self?.describing != true, self?.requestingAdvice != true else { return }
            self?.demoSaid = text
            self?.showAnswer(text)
        }
        if localOnly {
            s.events.speechPreview = { [weak self, weak s] text in
                guard let self, let s, self.session === s, self.listening else { return }
                self.speechPreview = text
            }
            s.events.transcribed = { [weak self, weak s] text, stop in
                guard let self, let s, self.session === s else { return }
                guard !self.listening || stop || SpokenTask.isStop(text) else { return }
                self.speechPreview = nil
                self.recognizedSpeech = text
                if stop || SpokenTask.isStop(text) { self.stop() }
                else { self.runRecognizedCommand(text) }
            }
        }
        s.events.speechInterrupted = { [weak self, weak s] in
            guard let self, let s, self.session === s else { return }
            self.testVoice?.stop()
        }
        s.events.emergencyStop = { [weak self] in self?.stop(clientAlreadyStopped: true) }
        s.events.confirmation = { [weak self, weak s] summary in
            guard let s, self?.session === s else { return }
            guard let self, self.localOnly else { return }
            self.speakNow(self.spoken("Нужно подтверждение: \(summary). Скажите «подтверждаю» или «отмена».",
                                      "Confirmation needed: \(summary). Say confirm or cancel."))
        }
        s.events.label = { [weak self, weak s] l in
            guard let s, self?.session === s else { return }
            guard let self, self.describing != true, !self.requestingAdvice else { return }
            // Stop leaves the brain on Paused. The next Describe or Talk
            // resumes the session; a late Paused label must not trap the UI.
            if l.label == "Paused", self.session?.stopped != true {
                self.label = .listening
                self.overlay.model.set(state: .listening, text: "")
                return
            }
            if self.hybridInFlight {
                switch l.detail {
                case "monsee.gpt": self.planningStatus = self.spoken("GPT составляет план", "GPT is planning")
                case "monsee.applied": self.planningStatus = self.spoken("Monsee выполняет шаги GPT", "Monsee is carrying out GPT’s steps")
                case "monsee.fallback": self.planningStatus = self.spoken("Продолжаю локально", "Continuing locally")
                default: self.planningStatus = nil
                }
                if let message = self.planningStatus {
                    Announcer.shared.announce(message, high: true)
                }
            }
            self.label = BuddyState(label: l.label)
            if self.followActiveAppWhenIdle == true, self.label == .idle || self.label == .listening {
                self.followActiveAppWhenIdle = false
                self.activeScreenAppChanged()
            }
        }
        // The companion shows the brain's resting Listening only while the
        // mic is open; the stall stop (`checkMicrophoneAudio`) closes it too.
        s.microphoneOpen = { [weak self] in self.map { $0.listening || $0.live } ?? false }
        s.events.task = { [weak self, weak s] t in
            guard let s, self?.session === s else { return }
            self?.taskUpdated(t)
        }
        s.events.commandDone = { [weak self, weak s] c, out in
            guard let s, self?.session === s else { return }
            if c.line.hasPrefix("type ") { self?.insertFinished(ok: out.ok, dryRun: c.mode == InputMode.dryRun.rawValue) }
            if self?.localCommands.contains(c.line) == true, !out.ok { self?.instantFailureHint = out.localNote }
            self?.commandDone(c, out)
        }
        s.events.error = { [weak self, weak s] e in
            guard let s, self?.session === s else { return }
            if let self, self.localOnly, ["audio", "audio_empty", "audio_busy"].contains(e.code) {
                guard !self.listening else { return }
                self.speechPreview = nil
                if e.code == "audio_empty" || e.message == "No speech heard" {
                    self.showProblem(self.spoken("Я не расслышал команду. Удерживайте кнопку до конца фразы.",
                                                 "I did not hear a command. Hold the button until you finish speaking."))
                    return
                }
                if e.code == "audio_busy" {
                    self.showProblem(self.spoken("Предыдущая запись ещё распознаётся.", "The previous recording is still being transcribed."))
                    return
                }
            }
            if e.code == "insert" || e.code == "bad_event" { self?.insertFinished(ok: false, dryRun: false) }
            // The overlay shows the short line (ClientSession); when that
            // line could not say it all, the card has the whole reason.
            let n = CompanionNotice.error(code: e.code, message: e.message)
            // Monsee speaks the outcome itself, in the user's language, when the task ends.
            if self?.localOnly == true, ["stopped", "stuck", "timeout", "max_turns", "error", "unverified"].contains(e.code) {
                return
            }
            if e.code == "capture_start" || n.full != n.short { self?.showProblem(n.full) }
        }
        s.events.clock = { [weak self] c in self?.clock(c) }
        s.events.log = { NSLog("%@: %@", MonseeApp.name, $0) }
    }

    /// `replay`: History's "Replay in Dry-run". The title may have been written
    /// by the model or the Live model, so the brain starts it as a model task
    /// (origin "model") and it never becomes a remembered task or preference.
    func ask(_ text: String, replay: Bool = false, fromSpeech: Bool = false) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if !replay, SpokenTask.isStop(t) { stop(); draft = ""; return }
        if !replay, localOnly, ["больше не предлагай", "stop suggesting", "do not suggest again"].contains(SpokenTask.bare(t)) {
            proactiveSuggestions = false
            draft = ""
            publishControlReply(spoken("Инициативные подсказки выключены.", "Proactive suggestions are off."))
            return
        }
        if !replay, overlay.model.confirm != nil {
            if SpokenTask.confirms(t) || SpokenTask.refuses(t) {
                overlay.model.answerConfirm(SpokenTask.confirms(t))
                draft = ""
                return
            }
            overlay.model.answerConfirm(false)
        }
        if !replay, localOnly, handleReplyDraft(t) {
            draft = ""
            return
        }
        if !replay, localOnly, handleScenarioInput(t) {
            draft = ""
            return
        }
        if !replay, localOnly, MemoryStore.statedPreference(in: t) != nil {
            draft = ""
            rememberStatedPreference(t)
            return
        }
        if !replay, localOnly, ["совет gpt", "совет джипити", "ask gpt"].contains(SpokenTask.bare(t)) {
            draft = ""
            if premiumEnabled { offerAdvice() }
            else { showProblem(spoken("Premium выключен. Включите его в настройках модели.", "Premium is off. Enable it in model settings.")) }
            return
        }
        if !replay, SpokenTask.direct(t) == .repeatAnswer { repeatLastAnswer(); draft = ""; return }
        if !replay, localOnly, let control = MonseeControl.resolve(t) {
            draft = ""
            applyMonseeControl(control)
            return
        }
        if !replay, localOnly, ScreenWatch.wantsObservation(t) {
            draft = ""
            observationEnabled = true
            publishControlReply(spoken("Скажу, когда загрузка закончится.", "I will tell you when the download finishes."))
            return
        }
        if !disclosureAccepted {
            needsDisclosure = true
            showDisclosure()
            return  // keep what the user typed, without sharing it before consent
        }
        if !replay, canOpenBrowserDirectly, let browser = SpokenTask.browser(t) {
            switch browser {
            case .openBrowser, .openNamedBrowser:
                draft = ""
                beginLocalRequest { await $0.runBrowser(browser) }
                return
            default: break
            }
        }
        // Name a missing permission now, instead of sending a request no frame can follow.
        if let problem = checkReadiness(for: .typed) {
            notify(CompanionNotice(short: problem.short, full: problem.full), state: .error)
            return  // the draft stays, so the request can be sent again once it is fixed
        }
        draft = ""
        if !replay, let clarification = contactClarification {
            let reply = SpokenTask.namedContact(t) ?? t
            let requested = SpokenTask.labelKey(reply)
            let withoutPunctuation = SpokenTask.labelKey(reply.trimmingCharacters(in: CharacterSet(charactersIn: ".!?")))
            if let name = clarification.names.first(where: { [requested, withoutPunctuation].contains(SpokenTask.labelKey($0)) }) {
                contactClarification = nil
                beginLocalRequest { await $0.runNamedContactReply(name, clarification: clarification) }
                return
            }
            if SpokenTask.confirms(t) {
                beginLocalRequest {
                    await $0.speakTaskOutcome(lead: $0.spoken("Назовите точное имя контакта.", "Say the exact contact name."),
                                              problem: false)
                }
                return
            }
            contactClarification = nil
            if SpokenTask.refuses(t) {
                beginLocalRequest {
                    await $0.speakTaskOutcome(lead: $0.spoken("Выбор контакта отменён.", "Contact selection cancelled."),
                                              problem: false)
                }
                return
            }
        }
        adviceTopic = .classify(t)
        if !replay, localOnly, SpokenTask.mayEditPageSearch(t) || SpokenTask.pageSearchEntry(t) != nil {
            let target = Self.activeScreenApplication().flatMap { ProcessIdentity.of($0.pid) }
            let frontmost = Apps.frontmostPID
            beginLocalRequest { await $0.enterCurrentPageSearch(t, target: target, frontmost: frontmost) }
            return
        }
        switch MonseeRoute.resolve(t, replay: replay) {
        case .action: startSpokenAction(t, fromSpeech: fromSpeech); return
        case .describe: startScreenDescribe(t); return
        case .listClick: startListClick(t); return
        case .planner: break
        }
        let interrupt = hybridInFlight || describing || label == .thinking || label == .working || label == .waiting
        cancelLocalRequest()
        if interrupt { cancelPlanner() }
        foreground.start { [weak self] in
            await self?.sendWhenScreenReady(t, replay: replay, spokenInput: fromSpeech, planner: true)
        }
    }

    private var listedPreferences: [MemoryStore.Entry]?

    private func applyMonseeControl(_ control: MonseeControl) {
        let reply: String
        switch control {
        case .openPanel:
            showMonseePanel()
            reply = spoken("Окно Monsee открыто.", "Monsee is open.")
        case .openSettings:
            showMonseeSettings()
            reply = spoken("Настройки Monsee открыты.", "Monsee settings are open.")
        case .closeSettings:
            closeMonseeSettings()
            reply = spoken("Настройки закрыты.", "Settings are closed.")
        case .speechOn:
            voiceOn = true
            reply = spoken("Озвучивание включено.", "Spoken answers are on.")
        case .speechOff:
            voiceOn = false
            reply = spoken("Озвучивание выключено.", "Spoken answers are off.")
        case .resume:
            resumeFromStop()
            reply = spoken("Готов к новой команде.", "Ready for your next command.")
        case .observationOn:
            observationEnabled = true
            reply = spoken("Наблюдение включено. Скажу один раз о загрузке, ошибке или новом сообщении.",
                           "Observation is on. I will mention a finished download, an error, or a new message once.")
        case .observationOff:
            observationEnabled = false
            reply = spoken("Наблюдение выключено.", "Observation is off.")
        case .forgetConversation:
            if hybridInFlight || describing || session?.inputUnfinished == true || label == .thinking || label == .working {
                stop()
                resumeFromStop()
            } else {
                pendingText.removeAll()
                cancelLocalRequest()
            }
            lastBrowserQuery = nil
            browserChoice = nil
            offeredMessages.removeAll()
            replyDraft = nil
            listedPreferences = nil
            scenarioDraft = nil
            recentContact = nil
            contactClarification = nil
            lastScreenChange = nil
            session?.setMemory(memoryContext, forgetConversation: true)
            reply = spoken("Контекст разговора очищен.", "Conversation context cleared.")
        case .listPreferences:
            let entries = memory.contents.preferences
            listedPreferences = companion.memoryEnabled ? entries : nil
            if !companion.memoryEnabled {
                reply = spoken("Память предпочтений выключена.", "Preference memory is turned off.")
            } else if entries.isEmpty {
                reply = spoken("Сохранённых предпочтений пока нет.", "There are no saved preferences yet.")
            } else {
                let list = entries.enumerated().map { "\($0.offset + 1). \($0.element.text)" }
                reply = list.joined(separator: "\n")
            }
        case .changePreference(let number, let replacement):
            guard companion.memoryEnabled else {
                showProblem(spoken("Память предпочтений выключена.", "Preference memory is turned off."))
                return
            }
            guard let entries = listedPreferences, entries == memory.contents.preferences,
                  number > 0, number <= entries.count else {
                showProblem(spoken("Сначала скажите «Покажи сохранённые предпочтения» и проверьте номер.",
                                   "First say List saved preferences and check the number."))
                return
            }
            let entry = entries[number - 1]
            if let replacement {
                guard MemoryStore.validPreferenceText(replacement) else {
                    showProblem(spoken("Не могу сохранить этот текст как предпочтение.", "That text cannot be saved as a preference."))
                    return
                }
            }
            let prompt = replacement.map {
                spoken("Заменить «\(entry.text)» на «\($0)»?", "Replace “\(entry.text)” with “\($0)”?")
            } ?? spoken("Удалить предпочтение «\(entry.text)»?", "Delete the preference “\(entry.text)”?")
            confirmMemoryChange(prompt) { state in
                guard state.companion.memoryEnabled else { throw MemoryError.preferenceChanged }
                try state.memory.updatePreference(entry, replacement: replacement)
            }
            return
        case .resetMemory:
            guard !memory.contents.isEmpty else {
                publishControlReply(spoken("Долговременная память уже пуста.", "Long-term memory is already empty."))
                return
            }
            confirmMemoryChange(spoken("Очистить долговременную память Monsee, включая сценарии и маршруты панели?", "Clear Monsee’s long-term memory, including saved routines and toolbar routes?")) { state in
                try state.memory.clear()
            }
            return
        case .help:
            reply = spoken(
                "Скажите «Покажи окно», «Открой настройки», «Закрой настройки», «Включи озвучивание», «Выключи озвучивание», «Стоп», «Продолжи» или «Покажи сохранённые предпочтения».",
                "Say Show window, Open settings, Close settings, Turn speech on, Turn speech off, Stop, Resume, or List saved preferences."
            )
        }
        publishControlReply(reply)
    }

    private func publishControlReply(_ reply: String) {
        answer = reply
        answerNote = nil
        answerIsProblem = false
        speakNow(reply)
    }

    private func confirmMemoryChange(_ prompt: String, change: @escaping (AppState) throws -> Void) {
        let interrupt = hybridInFlight || describing || label == .thinking || label == .working || label == .waiting
        cancelLocalRequest()
        if interrupt { cancelPlanner() }
        resumeFromStop()
        let snapshot = memory.contents
        label = .waiting
        overlay.model.requestConfirm(id: UUID().uuidString, summary: prompt, countdown: 30) { [weak self] approved in
            guard let self else { return }
            self.label = .listening
            self.overlay.model.set(state: .listening)
            guard approved else {
                self.publishControlReply(self.spoken("Память не изменена.", "Memory was not changed."))
                return
            }
            self.listedPreferences = nil
            guard self.memory.contents == snapshot else {
                self.showProblem(self.spoken("Память изменилась. Повторите команду.", "Memory changed. Repeat the command."))
                return
            }
            do {
                try change(self)
                self.sendMemory()
                self.publishControlReply(self.spoken("Память обновлена.", "Memory updated."))
            } catch MemoryError.duplicatePreference {
                self.showProblem(self.spoken("Такое предпочтение уже сохранено.", "That preference is already saved."))
            } catch {
                self.showProblem(self.spoken("Не удалось изменить память.", "Could not change memory."))
            }
        }
        publishControlReply(prompt + " " + spoken("Скажите «подтверждаю» или «отмена».", "Say confirm or cancel."))
    }

    private struct ScenarioDraft {
        let name: String
        let previous: MemoryStore.Scenario?
        var steps: [MemoryStore.Scenario.Step] = []
    }

    private var scenarioDraft: ScenarioDraft?

    private func handleScenarioInput(_ text: String) -> Bool {
        let request = ScenarioRequest.parse(text)
        if let recording = scenarioDraft {
            if ["очисти шаги", "clear steps"].contains(SpokenTask.bare(text)) {
                scenarioDraft?.steps.removeAll()
                publishControlReply(spoken("Шаги черновика очищены.", "Draft steps cleared."))
                return true
            }
            if MonseeControl.resolve(text) == .forgetConversation { return false }
            if SpokenTask.refuses(text) {
                scenarioDraft = nil
                publishControlReply(spoken("Запись отменена.", "Recording cancelled."))
            } else if ["прочитай шаги", "read steps", "повтори шаги"].contains(SpokenTask.bare(text)) {
                let lines = recording.steps.map(scenarioStepName).enumerated().map { "\($0.offset + 1). \($0.element)" }
                publishControlReply(lines.isEmpty ? spoken("Шагов пока нет.", "No steps yet.") : lines.joined(separator: "\n"))
            } else if ["убери последний шаг", "удали последний шаг", "remove last step", "undo last step"].contains(SpokenTask.bare(text)) {
                if let step = scenarioDraft?.steps.popLast() {
                    publishControlReply(spoken("Убран шаг ", "Removed step ") + scenarioStepName(step))
                } else {
                    publishControlReply(spoken("Шагов пока нет.", "No steps yet."))
                }
            } else if request == .finish {
                guard !recording.steps.isEmpty else {
                    publishControlReply(spoken("Запись продолжается. Добавьте хотя бы один шаг.", "Recording continues. Add at least one step."))
                    return true
                }
                scenarioDraft = nil
                let scenario = MemoryStore.Scenario(name: recording.name, steps: recording.steps)
                let steps = recording.steps.map(scenarioStepName).enumerated()
                    .map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
                let prompt = spoken("Сохранить сценарий «\(recording.name)»?", "Save the routine “\(recording.name)”?")
                confirmMemoryChange(prompt + "\n" + steps) { state in
                    try state.memory.changeScenario(scenario, replacing: recording.previous)
                }
            } else if recording.steps.count >= MemoryStore.Scenario.maxSteps {
                publishControlReply(spoken("Записано 12 шагов. Скажите «Сохрани сценарий» или «Стоп».",
                                           "Twelve steps recorded. Say Save routine or Stop."))
            } else if let step = ScenarioRequest.step(text) {
                scenarioDraft?.steps.append(step)
                publishControlReply(spoken("Записан шаг \(recording.steps.count + 1): \(scenarioStepName(step)).",
                                           "Recorded step \(recording.steps.count + 1): \(scenarioStepName(step))."))
            } else {
                publishControlReply(spoken("Запись продолжается. Скажите «Открой приложение», «Открой Загрузки» или «Закрой окно приложения» и назовите приложение, если нужно.",
                                           "Recording continues. Say Open app, Open Downloads, or Close window of followed by the app’s name."))
            }
            return true
        }

        let saved = memory.contents.scenarios ?? []
        // Exact names can be spoken on their own. Built-in controls retain priority.
        guard let request = request ?? saved.first(where: { $0.key == MemoryStore.Scenario.key(text) }).map({ .run($0.name) }) else {
            return false
        }
        switch request {
        case .list:
            let text = saved.isEmpty ? spoken("Сохранённых сценариев нет.", "There are no saved routines.")
                : saved.map(\.name).joined(separator: "\n")
            publishControlReply(text)
        case .record(let name), .edit(let name):
            let previous = saved.first { $0.key == MemoryStore.Scenario.key(name) }
            if case .record = request {
                guard previous == nil else {
                    showProblem(spoken("Такое имя уже занято. Скажите «Измени сценарий» и назовите его.",
                                       "That name is already used. Say Edit routine followed by its name."))
                    return true
                }
                guard (1...60).contains(name.count), MemoryStore.validPreferenceText(name),
                      MonseeControl.resolve(name) == nil, MonseeRoute.resolve(name, replay: false) == .planner,
                      !SpokenTask.isStop(name), !SpokenTask.confirms(name), !SpokenTask.refuses(name),
                      name.contains(where: { $0.isLetter }), ScenarioRequest.parse(name) == nil else {
                    showProblem(spoken("Выберите короткое имя сценария, отличное от команды Monsee.",
                                       "Choose a short routine name distinct from a Monsee command."))
                    return true
                }
            } else if previous == nil {
                showProblem(spoken("Такой сценарий не найден.", "That routine was not found."))
                return true
            }
            stop()
            resumeFromStop()
            scenarioDraft = ScenarioDraft(name: previous?.name ?? name, previous: previous, steps: previous?.steps ?? [])
            if let previous {
                let steps = previous.steps.map(scenarioStepName).enumerated().map { "\($0.offset + 1). \($0.element)" }
                publishControlReply(steps.joined(separator: "\n") + spoken(
                    "\nДобавьте шаг, скажите «Убери последний шаг», «Очисти шаги» или «Сохрани сценарий».",
                    "\nAdd a step, say Remove last step, Clear steps, or Save routine."))
                return true
            }
            publishControlReply(spoken("Записываю «\(name)». Диктуйте шаги по одному. В конце скажите «Сохрани сценарий».",
                                       "Recording “\(name)”. Dictate steps one at a time. Say Save routine when finished."))
        case .remove(let name):
            guard let item = saved.first(where: { $0.key == MemoryStore.Scenario.key(name) }) else {
                showProblem(spoken("Такой сценарий не найден.", "That routine was not found."))
                return true
            }
            confirmMemoryChange(spoken("Удалить сценарий «\(item.name)»?", "Delete the routine “\(item.name)”?")) { state in
                try state.memory.changeScenario(nil, replacing: item)
            }
        case .run(let name), .review(let name):
            guard let item = saved.first(where: { $0.key == MemoryStore.Scenario.key(name) }) else {
                showProblem(spoken("Такой сценарий не найден.", "That routine was not found."))
                return true
            }
            if case .review = request {
                let steps = item.steps.map(scenarioStepName).enumerated().map { "\($0.offset + 1). \($0.element)" }
                publishControlReply(([item.name] + steps).joined(separator: "\n"))
            } else {
                beginLocalRequest { await $0.runScenario(item) }
            }
        case .finish:
            showProblem(spoken("Запись сценария не начата.", "No routine recording is active."))
        }
        return true
    }

    private func scenarioStepName(_ step: MemoryStore.Scenario.Step) -> String {
        switch step {
        case .openDownloads:
            return spoken("Открыть Загрузки", "Open Downloads")
        case .openApp(let bundleID):
            let name = scenarioApplicationName(bundleID)
            return spoken("Открыть \(name)", "Open \(name)")
        case .closeWindow(let bundleID):
            let name = scenarioApplicationName(bundleID)
            return spoken("Закрыть окно \(name). Нужно отдельное подтверждение при каждом запуске.",
                          "Close a \(name) window. Requires confirmation every time.")
        }
    }

    private func scenarioApplicationName(_ bundleID: String) -> String {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        return url.map { FileManager.default.displayName(atPath: $0.path) } ?? bundleID
    }

    private var mayRunScenario: Bool {
        disclosureAccepted && effectiveMode == .drive && captureMode == .screen
    }

    private func runScenario(_ scenario: MemoryStore.Scenario) async {
        for (offset, step) in scenario.steps.enumerated() {
            guard !Task.isCancelled else { return }
            guard mayRunScenario else {
                await speakTaskOutcome(lead: spoken("Для запуска сценария нужен режим управления всем экраном.",
                                                    "Running a routine requires whole-screen Drive mode."), problem: true)
                return
            }
            let succeeded: Bool
            switch step {
            case .openDownloads:
                let requested = await runInstant("open \"Downloads\"")
                succeeded = requested ? await verifyFolder("Downloads") : false
            case .openApp(let bundleID):
                succeeded = await openLocalApplication(bundleID)
            case .closeWindow(let bundleID):
                switch await closeScenarioWindow(bundleID) {
                case .closed: succeeded = true
                case .failed: succeeded = false
                case .declined:
                    await speakTaskOutcome(lead: spoken("Шаг не подтверждён. Сценарий остановлен.",
                                                        "The step was not confirmed. The routine stopped."),
                                           problem: false)
                    return
                }
            }
            guard !Task.isCancelled else { return }
            guard succeeded else {
                await speakTaskOutcome(lead: spoken("Сценарий «\(scenario.name)» остановлен на шаге \(offset + 1). \(scenarioStepName(step)).",
                                                    "Routine “\(scenario.name)” stopped at step \(offset + 1). \(scenarioStepName(step))."),
                                       problem: true)
                return
            }
            if offset + 1 < scenario.steps.count {
                publishControlReply(spoken("Выполнен шаг \(offset + 1) из \(scenario.steps.count).",
                                           "Completed step \(offset + 1) of \(scenario.steps.count)."))
                await Task.yield()
            }
        }
        await speakTaskOutcome(lead: spoken("Сценарий «\(scenario.name)» завершён.",
                                            "Routine “\(scenario.name)” completed."),
                               problem: false)
    }

    private func openLocalApplication(_ bundleID: String) async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              Bundle(url: url)?.bundleIdentifier == bundleID else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        guard !Task.isCancelled,
              let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: config),
              app.bundleIdentifier == bundleID else { return false }
        return await waitUntil(timeout: 3) { Apps.frontmost?.bundleIdentifier == bundleID }
    }

    private enum ScenarioCloseResult { case closed, declined, failed }

    private func closeScenarioWindow(_ bundleID: String) async -> ScenarioCloseResult {
        guard let app = Self.activeScreenApplication(), app.app.bundleIdentifier == bundleID,
              let target = ScenarioWindow.capture(app.pid) else { return .failed }

        let prompt = spoken("Закрыть окно «\(target.title)» приложения \(scenarioApplicationName(bundleID))?",
                            "Close “\(target.title)” in \(scenarioApplicationName(bundleID))?")
        let confirmationID = UUID().uuidString
        let deadline = ContinuousClock.now + .seconds(30)
        var approved: Bool?
        label = .waiting
        overlay.model.requestConfirm(id: confirmationID, summary: prompt, countdown: 30) {
            approved = $0 && ContinuousClock.now < deadline
        }
        publishControlReply(prompt + " " + spoken("Скажите «подтверждаю» или «отмена».", "Say confirm or cancel."))
        _ = await waitUntil(timeout: 30) {
            approved != nil || !self.mayRunScenario || !target.isCurrent(activePID: Self.activeScreenApplication()?.pid)
        }
        if overlay.model.confirm?.id == confirmationID { overlay.model.answerConfirm(false) }
        guard !Task.isCancelled, approved == true else { return .declined }
        guard mayRunScenario, target.closeIfCurrent(activePID: Self.activeScreenApplication()?.pid) else { return .failed }
        label = .working
        let closed = await waitUntil(timeout: 2) { target.isClosed() }
        return closed ? .closed : .failed
    }

    func offerAdvice() {
        guard localOnly, premiumEnabled, !requestingAdvice, !describing, !listening,
              overlay.model.confirm == nil, label != .paused, label != .working,
              label != .thinking, disclosureAccepted else { return }
        let topic = adviceTopic
        let ru = spoken("да", "no") == "да"
        let prompt = spoken("Передать GPT только этот общий вопрос через Codex? ", "Send only this general question to GPT via Codex? ") + (ru ? topic.russianQuestion : topic.question)
        let ticket = foreground.ticket
        requestingAdvice = true
        overlay.model.requestConfirm(id: UUID().uuidString, summary: prompt, countdown: 30) { [weak self] approved in
            guard let self, self.requestingAdvice else { return }
            guard approved, self.premiumEnabled, self.foreground.ticket == ticket else {
                self.requestingAdvice = false
                return
            }
            self.label = .thinking
            self.foreground.start { [weak self] in
                guard let self, self.premiumEnabled, self.requestingAdvice else { return }
                let reply = await self.advisor.request(topic, russian: ru)
                guard !Task.isCancelled, self.premiumEnabled, self.requestingAdvice else { return }
                self.requestingAdvice = false
                self.label = .listening
                self.overlay.model.set(state: .listening, text: "")
                if let reply {
                    self.answer = nil
                    self.showAnswer(self.spoken("Совет GPT. ", "GPT advice. ") + reply)
                } else {
                    self.showProblem(self.spoken("GPT недоступен. Продолжаю локально.", "GPT unavailable. Continuing locally."))
                }
            }
        }
        speakNow(prompt)
    }

    /// The brain refuses an action until a frame newer than the last stop arrives.
    @discardableResult
    private func sendWhenScreenReady(_ text: String, replay: Bool, spokenInput: Bool = false,
                                     clickTarget: ProcessIdentity? = nil, clickValidator: (@Sendable () -> Bool)? = nil, planner: Bool = false, planOpen: Bool = false,
                                     requestID: UUID = UUID()) async -> Bool {
        let ready = await waitForFreshFrame()
        guard !Task.isCancelled else { return false }
        guard ready, let session, status == .connected, disclosureAccepted else {
            if !ready { showProblem(spoken("Экран сейчас не передаётся. Проверьте доступ и повторите команду.",
                                           "No screen is being shared. Check access and try again.")) }
            return false
        }
        resumeFromStop()
        let hybrid = planner && localOnly && premiumEnabled && automaticPlanning && !replay
            && !quietSessions && effectiveMode == .drive
        activeRequest = MonseeRequest(id: requestID, session: brainSession, hybrid: hybrid)
        let wireID = localOnly ? requestID : nil
        if spokenInput { session.sendTranscript(text, requestID: wireID, hybrid: hybrid, cloudContext: hybrid, planOpen: planOpen) }
        else { session.sendText(text, replay: replay, clickTarget: clickTarget, clickValidator: clickValidator, requestID: wireID, hybrid: hybrid, cloudContext: hybrid, planOpen: planOpen) }
        return true
    }

    private func waitForFreshFrame() async -> Bool {
        func recent() -> Bool {
            guard let at = session?.lastScreenFrameAt else { return false }
            return at > freshFrameAfter && Date().timeIntervalSince(at) < 1.5
        }
        if status == .connected, recent() { return true }
        if status != .connected, status != .connecting { connect() }
        return await waitUntil(timeout: 8) { self.status == .connected && recent() }
    }

    private func cancelLocalRequest() {
        foreground.cancel()
        activeRequest = nil
        localCommands.removeAll()
        planningStatus = nil
        if requestingAdvice {
            requestingAdvice = false
            overlay.model.answerConfirm(false)
            advisor.cancel()
        }
        describing = false
        instantFailureHint = nil
    }

    private func beginLocalRequest(_ run: @escaping @MainActor (AppState) async -> Void) {
        let interrupt = hybridInFlight || describing || label == .thinking || label == .working || label == .waiting
        cancelLocalRequest()
        if interrupt { cancelPlanner() }
        resumeFromStop()
        session?.stopSpeaking()
        testVoice?.stop()
        describing = true
        answer = nil
        answerNote = nil
        answerIsProblem = false
        label = .thinking
        overlay.model.set(state: .thinking, text: spoken("Смотрю", "Looking"))
        foreground.start { [weak self] in
            guard let self else { return }
            await run(self)
        }
    }

    /// Describe the current screen with one vision call and speak the full answer.
    func startScreenDescribe(_ request: String) {
        beginLocalRequest { await $0.runScreenDescribe(request) }
    }

    /// Click the Nth repeating row. The small model does not have to guess the point.
    func startListClick(_ request: String) {
        beginLocalRequest { await $0.runListClick(request) }
    }

    private func runListClick(_ request: String) async {
        guard let index = ScreenDescribe.listClickIndex(request) else {
            describing = false
            await sendWhenScreenReady(request, replay: false)
            return
        }
        // Use the guarded frame and its own click mapping, not a second capture.
        guard let jpeg = await sharpFrame(), let mapping = session?.screenMapping else {
            await speakTaskOutcome(lead: spoken("Экран сейчас недоступен.", "The screen is not available yet."), problem: true)
            return
        }
        guard let app = Self.activeScreenApplication(), session?.permitsScreenTarget(pid: app.pid) == true,
              let clickTarget = ProcessIdentity.of(app.pid) else {
            await speakTaskOutcome(lead: spoken("Не удалось определить активное приложение.", "Could not identify the active application."), problem: true)
            return
        }
        let size = ScreenDescribe.imageSize(jpeg)
        let resolved = await Task.detached(priority: .userInitiated) { () -> (ScreenLayout.Target, CGRect, FocusedWindow)? in
            guard let window = Self.focusedActionWindow(pid: app.pid), let bounds = window.frame else { return nil }
            let web = window.first(maxNodes: 350) { $0.role == "AXWebArea" && $0.frame?.isEmpty == false }
            let content = web?.frame.map { $0.intersection(bounds) } ?? bounds
            guard !content.isEmpty, !content.isNull else { return nil }
            let lines = ScreenDescribe.readLines(jpeg, minimumConfidence: 0.30, minimumTextHeight: 0.008)
            let scoped: [(line: ScreenText, center: CGPoint)] = lines.compactMap { line in
                guard line.rect.count == 4 else { return nil }
                let center = ScreenLayout.Target(text: line.text, x: line.rect[0] + line.rect[2] / 2,
                                                 y: line.rect[1] + line.rect[3] / 2)
                let point = ScreenLayout.scale(center, fromWidth: size.width, fromHeight: size.height,
                                               toWidth: mapping.shotW, toHeight: mapping.shotH)
                let global = mapping.toGlobal(Double(point.x), Double(point.y))
                let location = CGPoint(x: global.x, y: global.y)
                return content.contains(location) ? (line, location) : nil
            }
            if ScreenDescribe.wantsNames(request),
               let rows = Self.accessibleContactRows(in: web ?? window, content: content, request: request) {
                let offset = index == -1 ? rows.count - 1 : index - 1
                guard rows.indices.contains(offset) else { return nil }
                func groundedLabel(_ row: (CGRect, String)) -> ScreenText? {
                    let (frame, accessibleLabel) = row
                    let label = SpokenTask.bare(accessibleLabel)
                    let candidates = scoped.filter { line, center in
                        guard frame.contains(center), ScreenDescribe.isShortLabel(line.text) else { return false }
                        let recognized = SpokenTask.bare(line.text)
                        return !recognized.isEmpty && (label == recognized || label.hasPrefix(recognized + " "))
                    }
                    return candidates.count == 1 ? candidates.first?.line : nil
                }
                guard let first = rows.first, groundedLabel(first) != nil,
                      let line = groundedLabel(rows[offset]) else { return nil }
                return (ScreenLayout.Target(text: line.text, x: line.rect[0] + line.rect[2] / 2,
                                            y: line.rect[1] + line.rect[3] / 2), bounds, FocusedWindow(element: window.element))
            }
            return ScreenLayout.listTarget(lines: scoped.map(\.line), request: request, width: size.width,
                                           height: size.height, index: index).map { ($0, bounds, FocusedWindow(element: window.element)) }
        }.value
        guard !Task.isCancelled else { return }
        guard let (found, bounds, originalWindow) = resolved else {
            await speakTaskOutcome(lead: spoken(
                "Не удалось однозначно определить строку. Покажите начало списка или назовите нужную строку.",
                "I could not identify the row. Show the start of the list or name the row."
            ), problem: true)
            return
        }
        let pid = app.pid
        guard Self.activeScreenApplication()?.pid == pid, let session, session.screenMapping == mapping,
              session.permitsScreenTarget(pid: pid) else {
            await speakTaskOutcome(lead: spoken("Активное окно изменилось. Повторите команду.", "The active window changed. Try again."), problem: true)
            return
        }
        let validate = session.validateFrame(mapping) { current in
            guard let window = Self.focusedActionWindow(pid: pid), originalWindow.matches(window.element),
                  window.frame == bounds else { return false }
            return current == jpeg || ScreenDescribe.sameRow(in: current, as: jpeg, target: found)
        }
        let point = ScreenLayout.scale(found, fromWidth: size.width, fromHeight: size.height,
                                       toWidth: mapping.shotW, toHeight: mapping.shotH)
        let ok = await runInstant("click \(point.x) \(point.y)", clickTarget: clickTarget, clickValidator: validate)
        await speakTaskOutcome(
            lead: ok
                ? spoken("Нажал: \(found.text).", "Clicked \(found.text).")
                : spoken("Не получилось нажать: \(found.text).", "Could not click \(found.text)."),
            problem: !ok
        )
    }

    /// Only repeated, aligned accessibility controls provide row boundaries.
    /// The selected control still needs a unique matching OCR label before clicking.
    private nonisolated static func accessibleContactRows(in root: AXNode, content: CGRect,
                                                          request: String) -> [(CGRect, String)]? {
        var pending = root.children.reversed().map { $0 }
        var visited = Set<AXUIElement>()
        var groups: [[(CGRect, String)]] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 0.45
        while let node = pending.popLast(), visited.count < 700, ProcessInfo.processInfo.systemUptime < deadline {
            guard visited.insert(node.element).inserted else { continue }
            if ["AXButton", "AXRow"].contains(node.role), node.enabled,
               let frame = node.frame, frame.width >= 50, frame.height >= 14, !frame.isEmpty,
               let label = [node.title, node.label, node.value ?? ""].first(where: { !$0.isEmpty }) {
                let sameColumn = groups.firstIndex {
                    guard let first = $0.first?.0 else { return false }
                    return abs(first.minX - frame.minX) <= 7 && abs(first.width - frame.width) <= 14
                }
                if let sameColumn { groups[sameColumn].append((frame, label)) }
                else { groups.append([(frame, label)]) }
            } else {
                pending.append(contentsOf: node.children.reversed())
            }
        }
        guard pending.isEmpty else { return nil }
        let side = ScreenLayout.sideHint(in: request)
        let columns = groups.filter { group in
            guard group.count >= 3, let first = group.first?.0 else { return false }
            if side == .left { return first.midX < content.midX }
            if side == .right { return first.midX >= content.midX }
            return true
        }
        guard columns.count == 1, let column = columns.first else { return nil }
        return column.sorted { $0.0.minY < $1.0.minY }
    }

    /// Open the browser, a link, a search, or the label the user named.
    func startSpokenAction(_ request: String, fromSpeech: Bool = false) {
        beginLocalRequest { await $0.runSpokenAction(request, fromSpeech: fromSpeech) }
    }

    /// Only before dispatching the requested interaction. Never retry a
    /// click or launch that may already have changed the target.
    private func planOpening(_ request: String, fromSpeech: Bool) async {
        guard !Task.isCancelled else { return }
        describing = false
        label = .thinking
        if !(await sendWhenScreenReady(request, replay: false, spokenInput: fromSpeech, planner: true, planOpen: true)),
           !Task.isCancelled {
            label = .error
        }
    }

    private func runSpokenAction(_ request: String, fromSpeech: Bool) async {
        if let command = SpokenTask.toolbarButton(request) {
            await clickToolbarButton(command.label, reuse: command.repeatRoute)
            return
        }
        if SpokenTask.refersToContact(request), let recentContact, let name = recentContact.names.first {
            self.recentContact = nil
            await runNamedContactReply(name, clarification: recentContact)
            return
        }
        if SpokenTask.needsContactName(request) || SpokenTask.refersToContact(request) {
            recentContact = nil
            await speakTaskOutcome(
                lead: spoken("Какой контакт выбрать? Скажите «Выбери контакт» и добавьте полное имя.",
                             "Which contact should I choose? Say Select contact followed by the full name."),
                problem: false
            )
            return
        }
        if let direct = SpokenTask.direct(request) {
            await runDirect(direct)
            return
        }
        if let section = SpokenTask.sectionWithParagraph(request) {
            await openSectionOnPage(section, readFirstParagraph: true)
            return
        }
        if let section = SpokenTask.sectionOnPage(request) {
            await openSectionOnPage(section)
            return
        }
        if let browser = SpokenTask.browser(request) {
            await runBrowser(browser)
            return
        }
        var expectedApp: pid_t?
        if let section = SpokenTask.namedSection(request) {
            let result = await openSpokenApp(section.app)
            if result == .notInstalled { await planOpening(request, fromSpeech: fromSpeech); return }
            guard result == .opened else {
                await speakTaskOutcome(lead: spoken("Не получилось открыть \(section.app).", "Could not open \(section.app)."),
                                       problem: true)
                return
            }
            expectedApp = Self.activeScreenApplication()?.pid
            freshFrameAfter = Date()
            await runNamedAction([section.label], pageLabels: [], openingSection: true, similar: true,
                                 contact: false, expectedApp: expectedApp,
                                 unresolvedOpening: (request, fromSpeech))
            return
        }
        if let app = SpokenTask.appToOpen(request) {
            let result = await openSpokenApp(app)
            guard !Task.isCancelled else { return }
            if result == .opened {
                if SpokenTask.namedClick(request) == nil {
                    await speakTaskOutcome(lead: spoken("Открыл \(app).", "Opened \(app)."), problem: false)
                    return
                }
                expectedApp = Self.activeScreenApplication()?.pid
                freshFrameAfter = Date()
            } else if result == .notInstalled {
                await planOpening(request, fromSpeech: fromSpeech)
                return
            } else {
                await speakTaskOutcome(lead: spoken("Не удалось подтвердить открытие \(app).", "Could not verify opening \(app)."),
                                       problem: true)
                return
            }
        }
        let pageLabels = SpokenTask.nextPageLabels(request)
        let labels = SpokenTask.namedClick(request).map { [$0] } ?? pageLabels
        await runNamedAction(labels, pageLabels: pageLabels, openingSection: false,
                             contact: SpokenTask.namedContact(request) != nil, expectedApp: expectedApp)
    }

    private enum LaunchResult { case opened, notInstalled, unverified }

    private func openSpokenApp(_ name: String) async -> LaunchResult {
        guard !name.isEmpty, !name.contains("\""), !name.contains("/") else { return .unverified }
        let target = await Task.detached(priority: .userInitiated) {
            Apps.find(name)?.bundleURL ?? {
                guard case .app(let path)? = ApplicationNames.openingTarget(name) else { return nil }
                return URL(fileURLWithPath: path)
            }()
        }.value
        guard !Task.isCancelled else { return .unverified }
        guard let target else { return .notInstalled }
        guard let id = Bundle(url: target)?.bundleIdentifier, id != Bundle.main.bundleIdentifier,
              await runInstant("open \"\(name)\"") else { return .unverified }
        let verified = await waitUntil(timeout: 2) {
            guard let front = Self.activeScreenApplication() else { return false }
            return front.app.bundleIdentifier == id && self.session?.permitsScreenTarget(pid: front.pid) == true
        }
        return verified ? .opened : .unverified
    }

    private(set) var toolbarSearch: (visited: Int, reused: Bool, milliseconds: Double)?

    private func clickToolbarButton(_ name: String, reuse: Bool) async {
        toolbarSearch = nil
        guard await sharpFrame() != nil, let mapping = session?.screenMapping,
              let foreground = Self.activeScreenApplication(), session?.permitsScreenTarget(pid: foreground.pid) == true,
              let process = ProcessIdentity.of(foreground.pid) else {
            await speakTaskOutcome(lead: spoken("Не вижу активное окно.", "The active window is unavailable."), problem: true)
            return
        }
        let pid = foreground.pid
        let application = foreground.app.bundleIdentifier ?? ""
        let version = foreground.app.bundleURL.flatMap(Bundle.init(url:))?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let key = ToolbarRoute.controlKey(name)
        let remembered = reuse && rememberInterfaceRoutes ? memory.contents.interfaceRoutes?.first {
            $0.application == application && $0.version == version && $0.control == key
        } : nil
        let resolved = await Task.detached(priority: .userInitiated) { () -> (ToolbarRoute.Target?, FocusedWindow, Double) in
            let started = ProcessInfo.processInfo.systemUptime
            guard let window = Self.focusedActionWindow(pid: pid) else { return (nil, FocusedWindow(element: nil), 0) }
            let target = ToolbarRoute.resolve(window: window, label: name, application: application, version: version, route: remembered)
            return (target, FocusedWindow(element: window.element), (ProcessInfo.processInfo.systemUptime - started) * 1_000)
        }.value
        guard !Task.isCancelled else { return }
        guard let target = resolved.0, let point = mapping.toShot(target.point.x, target.point.y),
              session?.screenMapping == mapping, Self.activeScreenApplication()?.pid == pid else {
            await speakTaskOutcome(lead: spoken("Не нашёл единственную кнопку панели «\(name)».",
                                                "Could not find a unique toolbar button “\(name)”."), problem: true)
            return
        }
        toolbarSearch = (target.searched, target.reused, resolved.2)
        let window = resolved.1
        let ok = await runInstant("click \(point.x) \(point.y)", clickTarget: process, clickValidator: {
            guard let current = Self.focusedActionWindow(pid: pid), window.matches(current.element) else { return false }
            return target.evidence.isCurrent(in: current)
        })
        guard !Task.isCancelled else { return }
        if ok, rememberInterfaceRoutes, !target.reused, !application.isEmpty, !version.isEmpty, let route = target.route {
            try? memory.rememberInterfaceRoute(route)
        }
        await speakTaskOutcome(lead: ok ? spoken("Нажал: \(name).", "Clicked \(name).")
            : spoken("Не получилось нажать кнопку панели «\(name)».", "Could not click toolbar button “\(name)”."),
            problem: !ok)
    }

    private var contactClarification: ContactClarification?
    private var recentContact: ContactClarification?

    private struct ContactClarification {
        let names: [String]
        let target: ProcessIdentity
        let window: FocusedWindow
        let safariPosition: BrowserPosition?
        let requiresSafariPosition: Bool
        let expires: ContinuousClock.Instant

        func matches(target: ProcessIdentity, window: FocusedWindow, current: BrowserPosition?) -> Bool {
            guard ContinuousClock.now < expires, self.target == target,
                  self.window.matches(window.element) else { return false }
            if let safariPosition, let current {
                return safariPosition.sameTab(as: current) && safariPosition.address == current.address
            }
            return !requiresSafariPosition
        }
    }

    private func runNamedContactReply(_ name: String, clarification: ContactClarification) async {
        await runNamedAction([name], pageLabels: [], openingSection: false, contact: true, expectedApp: nil,
                             clarification: clarification)
    }

    private func runNamedAction(_ labels: [String], pageLabels: [String], openingSection: Bool,
                                similar: Bool = false, contact: Bool, expectedApp: pid_t?,
                                clarification: ContactClarification? = nil,
                                unresolvedOpening: (request: String, spoken: Bool)? = nil) async {
        if contact { recentContact = nil }
        guard !labels.isEmpty, let jpeg = await sharpFrame(), let mapping = session?.screenMapping else {
            await speakTaskOutcome(
                lead: spoken("Экран сейчас недоступен.", "The screen is not available yet."),
                problem: true
            )
            return
        }
        let foreground = Self.activeScreenApplication()
        let pid = foreground.flatMap { app in session?.permitsScreenTarget(pid: app.pid) == true ? app.pid : nil }
        guard let pid, let clickTarget = ProcessIdentity.of(pid), expectedApp == nil || pid == expectedApp else {
            await speakTaskOutcome(lead: spoken("Не удалось определить активное приложение.", "Could not identify the active application."), problem: true)
            return
        }
        let safari = foreground?.app.bundleIdentifier == "com.apple.Safari"
        let resolution = await Task.detached(priority: .userInitiated) { () -> (NamedTarget?, FocusedWindow, BrowserPosition?) in
            let window = Self.focusedActionWindow(pid: pid)
            let identity = FocusedWindow(element: window?.element)
            let browser = contact && safari
                ? Self.safariPosition(pid: pid, window: window) : nil
            if !pageLabels.isEmpty, let window,
               let link = ScreenDescribe.nextSearchURL(window: window, labels: pageLabels, jpeg: jpeg) {
                return (.link(link), identity, nil)
            }
            return (Self.namedTarget(labels, window: window, mapping: mapping, jpeg: jpeg,
                                     openingSection: openingSection, similar: similar, contact: contact), identity, browser)
        }.value
        guard !Task.isCancelled else { return }
        guard session?.screenMapping == mapping, Self.activeScreenApplication()?.pid == pid,
              resolution.1.matches(Self.focusedActionWindow(pid: pid)?.element) else {
            await speakTaskOutcome(lead: spoken("Активное окно изменилось. Повторите команду.", "The active window changed. Try again."), problem: true)
            return
        }
        if let clarification, !clarification.matches(target: clickTarget, window: resolution.1, current: resolution.2) {
            await speakTaskOutcome(lead: spoken("Контекст выбора изменился. Повторите команду в нужном окне.",
                                                "The selection context changed. Repeat the command in the intended window."),
                                   problem: false)
            return
        }
        guard let target = resolution.0 else {
            if let goal = unresolvedOpening, expectedApp == pid {
                await planOpening(goal.request, fromSpeech: goal.spoken)
                return
            }
            await speakTaskOutcome(
                lead: spoken("Не нашёл единственную надпись с таким названием.", "I could not find a unique label with that name."),
                problem: true
            )
            return
        }
        if case .clarify(let alternatives, let ambiguous) = target {
            if contact, resolution.1.element != nil {
                contactClarification = ContactClarification(names: Array(alternatives.prefix(3)),
                                                             target: clickTarget, window: resolution.1,
                                                             safariPosition: resolution.2, requiresSafariPosition: safari,
                                                             expires: ContinuousClock.now + .seconds(45))
            }
            let names = alternatives.prefix(3).map { "«\($0)»" }.joined(separator: ", ")
            let reply: String
            if ambiguous {
                reply = names.isEmpty
                    ? spoken("Вижу несколько совпадений. Уточните полное имя или откройте нужный список.",
                             "I found multiple matches. Specify the full name or open the intended list.")
                    : spoken("Какой вариант выбрать? Вижу \(names).", "Which one should I choose? I see \(names).")
            } else {
                reply = spoken("Вы имели в виду \(names)? Назовите точное имя.",
                               "Did you mean \(names)? Say the exact name.")
            }
            await speakTaskOutcome(lead: reply, problem: false)
            return
        }
        if case .link(let link) = target {
            _ = await runInstant("open \"\(link.absoluteString)\"")
            let reached = await verifiedPage(link, pid: pid)
            await speakTaskOutcome(lead: reached
                                   ? spoken("Открыта следующая страница результатов.", "The next results page is open.")
                                   : spoken("Не удалось подтвердить переход на следующую страницу.",
                                            "I could not verify the next results page."),
                                   problem: !reached)
            return
        }
        let accessibility = target.accessibility
        let resolvedWindow = resolution.1
        let resolvedBrowser = resolution.2
        let validateClick: @Sendable () -> Bool = {
            let currentWindow = Self.focusedActionWindow(pid: pid)
            guard resolvedWindow.matches(currentWindow?.element),
                  accessibility?.isCurrent(in: currentWindow) != false else { return false }
            guard let before = resolvedBrowser else { return true }
            guard let now = Self.safariPosition(pid: pid, window: currentWindow) else { return false }
            return before.sameTab(as: now) && before.address == now.address
        }
        if case .browserLink(let point, let address, _) = target {
            await followBrowserLink(point, address: address, target: clickTarget, validateClick: validateClick)
            return
        }
        guard case .point(let found, _) = target else {
            guard let label = labels.first else { return }
            await speakTaskOutcome(lead: spoken("Раздел «\(label)» открыт.", "The “\(label)” section is open."),
                                   problem: false)
            return
        }
        let visual = session?.validateFrame(mapping) { current in
            current == jpeg || ScreenDescribe.sameRow(in: current, as: jpeg, target: found)
        }
        let ok = await runInstant("click \(found.x) \(found.y)", clickTarget: clickTarget, clickValidator: {
            validateClick() && (accessibility != nil || visual?() == true)
        })
        guard !Task.isCancelled else { return }
        if ok, contact, !Task.isCancelled {
            recentContact = ContactClarification(names: [found.text], target: clickTarget, window: resolution.1,
                                                  safariPosition: resolution.2, requiresSafariPosition: safari,
                                                  expires: ContinuousClock.now + .seconds(45))
        }
        await speakTaskOutcome(
            lead: ok
                ? spoken("Нажал: \(found.text).", "Clicked \(found.text).")
                : spoken("Не получилось нажать: \(found.text).", "Could not click \(found.text)."),
            problem: !ok
        )
    }

    private struct FocusedWindow: @unchecked Sendable {
        let element: AXUIElement?

        func matches(_ current: AXUIElement?) -> Bool {
            if let element, let current { return CFEqual(element, current) }
            return element == nil && current == nil
        }
    }

    private enum NamedTarget {
        case clarify([String], ambiguous: Bool)
        case point(ScreenLayout.Target, NamedClickEvidence? = nil)
        case browserLink(ScreenLayout.Target, URL, NamedClickEvidence)
        case openSection
        case link(URL)

        var accessibility: NamedClickEvidence? {
            switch self {
            case .point(_, let evidence): return evidence
            case .browserLink(_, _, let evidence): return evidence
            default: return nil
            }
        }
    }

    // These immutable Accessibility references are compared by element identity.
    private struct BrowserPosition: @unchecked Sendable {
        let window: AXUIElement
        let tab: AXUIElement
        let address: URL

        func sameTab(as other: Self) -> Bool { CFEqual(window, other.window) && CFEqual(tab, other.tab) }
    }

    private struct NavigationUndo {
        let target: ProcessIdentity
        let before: BrowserPosition
        let after: BrowserPosition
    }

    private var navigationUndo: NavigationUndo?

    private nonisolated static func safariPosition(pid: pid_t, window supplied: AXNode? = nil) -> BrowserPosition? {
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.Safari",
              let window = supplied ?? focusedActionWindow(pid: pid), let address = ScreenDescribe.pageURL(window: window),
              ["https", "http", "file"].contains(address.scheme ?? ""),
              address.user == nil, address.password == nil,
              let selectedTab = window.first(maxNodes: 300, where: {
                  $0.subrole == "AXTabButton" && ($0.attr(kAXValueAttribute) as? NSNumber)?.boolValue == true
              }) else { return nil }
        return BrowserPosition(window: window.element, tab: selectedTab.element, address: address)
    }

    private func followBrowserLink(_ point: ScreenLayout.Target, address: URL, target: ProcessIdentity,
                                   validateClick: @escaping @Sendable () -> Bool) async {
        navigationUndo = nil
        let before = await Task.detached(priority: .userInitiated) { Self.safariPosition(pid: target.pid) }.value
        guard !Task.isCancelled, Self.activeScreenApplication()?.pid == target.pid else { return }
        let clicked = await runInstant("click \(point.x) \(point.y)", clickTarget: target, clickValidator: validateClick)
        let reached = clicked ? await verifiedPage(address, pid: target.pid) : false
        if reached, let before, !ScreenDescribe.pageMatches(before.address, address),
           let after = await Task.detached(priority: .userInitiated, operation: { Self.safariPosition(pid: target.pid) }).value,
           before.sameTab(as: after), ScreenDescribe.pageMatches(after.address, address),
           !Task.isCancelled {
            navigationUndo = NavigationUndo(target: target, before: before, after: after)
        }
        await speakTaskOutcome(
            lead: reached ? spoken("Открыл ссылку: \(point.text).", "Opened link: \(point.text).")
                : clicked ? spoken("Нажал ссылку, но не смог подтвердить переход.", "Clicked the link, but could not confirm navigation.")
                : spoken("Не получилось нажать: \(point.text).", "Could not click: \(point.text)."),
            problem: !reached
        )
    }

    private func undoBrowserNavigation() async {
        guard let receipt = navigationUndo else {
            await speakTaskOutcome(lead: spoken("Нет подтверждённого перехода, который можно отменить.",
                                                "There is no verified navigation to undo."), problem: true)
            return
        }
        navigationUndo = nil
        let target = receipt.target
        guard effectiveMode == .drive, session?.permitsScreenTarget(pid: target.pid) == true, !Task.isCancelled else {
            await speakTaskOutcome(lead: spoken("Для отмены перехода нужен режим управления.",
                                                "Undoing navigation requires Drive mode."), problem: true)
            return
        }
        async let pressed = Self.pressSafariBack(target: target, expected: receipt.after)
        guard await pressed, !Task.isCancelled else {
            await speakTaskOutcome(lead: spoken("Не удалось подтвердить ту же вкладку и доступную кнопку «Назад». Переход не отменён.",
                                                "The original tab or its Back button could not be verified. Navigation was not undone."), problem: true)
            return
        }
        let reached = await verifiedPage(receipt.before.address, pid: target.pid)
        let current = reached ? await Task.detached(priority: .userInitiated) {
            Self.safariPosition(pid: target.pid)
        }.value : nil
        let restored = current.map {
            $0.sameTab(as: receipt.before) && ScreenDescribe.pageMatches($0.address, receipt.before.address)
        } == true
        await speakTaskOutcome(lead: restored ? spoken("Вернулся на предыдущую страницу.", "Returned to the previous page.")
            : spoken("Не удалось подтвердить возврат на предыдущую страницу.", "Could not confirm the return to the previous page."),
                               problem: !restored)
    }

    private nonisolated static func pressSafariBack(target: ProcessIdentity, expected: BrowserPosition) async -> Bool {
        guard !Task.isCancelled, Apps.frontmostPID == target.pid, ProcessIdentity.of(target.pid) == target,
              let window = focusedActionWindow(pid: target.pid),
              let current = safariPosition(pid: target.pid, window: window),
              current.sameTab(as: expected), ScreenDescribe.pageMatches(current.address, expected.address),
              let toolbar = window.first(maxNodes: 150, where: { $0.role == "AXToolbar" }),
              let button = toolbar.first(maxNodes: 100, where: {
                  let names = [$0.title, $0.label, $0.string(kAXHelpAttribute) ?? ""].map { $0.lowercased() }
                  return $0.role == "AXButton" && $0.enabled &&
                      names.contains { ["back", "show previous page", "go back", "назад", "показать предыдущую страницу"].contains($0) }
              }),
              let latest = safariPosition(pid: target.pid),
              latest.sameTab(as: expected), ScreenDescribe.pageMatches(latest.address, expected.address),
              Apps.frontmostPID == target.pid, !Task.isCancelled else { return false }
        return button.perform(kAXPressAction)
    }

    private func openSectionOnPage(_ section: String, readFirstParagraph: Bool = false) async {
        guard await sharpFrame() != nil, let app = Self.activeScreenApplication(),
              session?.permitsScreenTarget(pid: app.pid) == true,
              let mapping = session?.screenMapping, let target = ProcessIdentity.of(app.pid) else {
            await speakTaskOutcome(lead: spoken("Не вижу активную страницу.", "The current page is unavailable."),
                                   problem: true)
            return
        }
        let initialPage = await Task.detached(priority: .userInitiated) {
            Self.focusedActionWindow(pid: app.pid).flatMap { ScreenDescribe.pageURL(window: $0) }
        }.value
        guard let initialPage, !Task.isCancelled else {
            if !Task.isCancelled {
                await speakTaskOutcome(lead: spoken("Не вижу активную страницу.", "The current page is unavailable."),
                                       problem: true)
            }
            return
        }
        guard !Task.isCancelled else { return }
        func locateSection() async -> URL? {
            await Task.detached(priority: .userInitiated) {
                Self.focusedActionWindow(pid: app.pid).flatMap { ScreenDescribe.sectionURL(window: $0, title: section) }
            }.value
        }
        var url = await locateSection()
        if url == nil, !Task.isCancelled, Self.activeScreenApplication()?.pid == app.pid {
            let toggle = await Task.detached(priority: .userInitiated) {
                Self.focusedActionWindow(pid: app.pid).flatMap { ScreenDescribe.contentsToggle(in: $0) }
            }.value
            if let toggle, let point = mapping.toShot(toggle.midX, toggle.midY),
               !Task.isCancelled, session?.screenMapping == mapping,
               Self.activeScreenApplication()?.pid == app.pid,
               await runInstant("click \(point.x) \(point.y)", clickTarget: target) {
                freshFrameAfter = Date()
                if await sharpFrame() != nil { url = await locateSection() }
            }
        }
        guard !Task.isCancelled else { return }
        guard let url, await verifiedPage(initialPage, pid: app.pid) else {
            guard !Task.isCancelled else { return }
            await speakTaskOutcome(lead: spoken("Не нашёл ссылку на этот раздел страницы.",
                                                "I could not find a link to this section of the page."), problem: true)
            return
        }
        _ = await runInstant("open \"\(url.absoluteString)\"")
        let reached = await verifiedPage(url, pid: app.pid)
        if reached, readFirstParagraph {
            let opening = spoken("Открыт раздел «\(section)». ", "The “\(section)” section is open. ")
            if let paragraph = await Task.detached(priority: .userInitiated, operation: {
                Self.focusedActionWindow(pid: app.pid).flatMap { ScreenDescribe.visiblePageText(window: $0, limit: 500) }
            }).value {
                await speakTaskOutcome(lead: opening + paragraph, problem: false)
            } else {
                await speakTaskOutcome(
                    lead: opening + spoken("Не могу подтвердить текст первого абзаца.",
                                           "I could not verify the text of the first paragraph."),
                    problem: true)
            }
            return
        }
        await speakTaskOutcome(lead: reached
                               ? spoken("Открыт раздел «\(section)».", "The “\(section)” section is open.")
                               : spoken("Не удалось подтвердить переход к разделу.", "I could not verify the section opened."),
                               problem: !reached)
    }

    private func verifiedPage(_ expected: URL, pid: pid_t) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        repeat {
            guard !Task.isCancelled, Self.activeScreenApplication()?.pid == pid,
                  session?.permitsScreenTarget(pid: pid) == true else { return false }
            let address = await Task.detached(priority: .userInitiated) {
                Self.focusedActionWindow(pid: pid).flatMap { ScreenDescribe.pageURL(window: $0) }
            }.value
            if let address, ScreenDescribe.pageMatches(address, expected) {
                return Self.activeScreenApplication()?.pid == pid && !Task.isCancelled
            }
            try? await Task.sleep(for: .milliseconds(120))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    nonisolated private static func namedTarget(_ labels: [String], window: AXNode?, mapping: Mapping, jpeg: Data,
                                               openingSection: Bool, similar: Bool = false, contact: Bool) -> NamedTarget? {
        if let window {
            let bounds = window.frame
            var pending = [window]
            var visited = Set<AXUIElement>()
            var target: (point: ScreenLayout.Target, enabled: Bool, evidence: NamedClickEvidence)?
            var exactCount = 0
            var openSections = 0
            var prefixes: [String] = []
            var near: [String] = []
            let keys = labels.map(SpokenTask.labelKey)
            let deadline = ProcessInfo.processInfo.systemUptime + 1.2
            let controls = ["AXButton", "AXLink", "AXMenuItem", "AXRow", "AXCheckBox", "AXRadioButton"]
            while visited.count < 5_000, ProcessInfo.processInfo.systemUptime < deadline, let node = pending.popLast() {
                guard visited.insert(node.element).inserted else { continue }
                let role = node.role
                let children = node.children
                pending.append(contentsOf: children.reversed())
                let isSection = openingSection && ["AXList", "AXTabGroup", "AXOutline"].contains(role) && !children.isEmpty
                guard controls.contains(role) || isSection else { continue }
                let names = NamedClickEvidence.names(of: node, role: role)
                let nameKeys = names.map(SpokenTask.labelKey)
                let exact = keys.firstIndex(where: { nameKeys.contains($0) })
                let prefix = !openingSection && contact && keys.count == 1
                    ? nameKeys.firstIndex(where: { $0.hasPrefix(keys[0] + " ") }) : nil
                let similarHit = keys.count == 1 && exact == nil && prefix == nil
                    ? nameKeys.firstIndex(where: {
                        similar || openingSection
                            ? SpokenTask.similarLabel($0, to: keys[0])
                            : SpokenTask.nearbyLabel($0, to: keys[0])
                    }) : nil
                // Geometry is only needed for potential targets, never unrelated controls.
                guard exact != nil || prefix != nil || similarHit != nil,
                      let frame = node.frame, !frame.isEmpty,
                      bounds?.contains(CGPoint(x: frame.midX, y: frame.midY)) != false,
                      let point = mapping.toShot(frame.midX, frame.midY) else { continue }
                if let exact {
                    if isSection {
                        openSections += 1
                    } else {
                        exactCount += 1
                        let evidence = NamedClickEvidence(node: node, role: role, label: labels[exact], frame: frame)
                        target = (ScreenLayout.Target(text: labels[exact], x: point.x, y: point.y), node.enabled, evidence)
                    }
                } else if node.enabled {
                    if let prefix { prefixes.append(names[prefix]) }
                    else if let similarHit { near.append(names[similarHit]) }
                }
            }
            if exactCount > 1 || prefixes.count + exactCount > 1 {
                let options = exactCount == 1 ? prefixes + labels : prefixes
                return .clarify(Array(Set(options)).sorted(), ambiguous: true)
            }
            if openSections != 0 || target != nil || !near.isEmpty || !prefixes.isEmpty || contact {
                guard pending.isEmpty, openSections <= 1 else { return nil }
                if openSections == 1 { return .openSection }
                if let target, target.enabled {
                    if let address = target.evidence.address, ["https", "http", "file"].contains(address.scheme ?? ""),
                       address.user == nil, address.password == nil {
                        return .browserLink(target.point, address, target.evidence)
                    }
                    return .point(target.point, target.evidence)
                }
                guard target == nil else { return nil }
                let suggestions = prefixes.isEmpty ? near : prefixes
                if !suggestions.isEmpty {
                    return .clarify(Array(Set(suggestions)).sorted(), ambiguous: suggestions.count > 1)
                }
                return nil
            }
        }
        guard !contact else { return nil }
        let lines = ScreenDescribe.readLines(jpeg, minimumConfidence: 0.30, minimumTextHeight: 0.008)
        if labels.count == 1, let label = labels.first {
            let found = similar || openingSection
                ? ScreenLayout.similarTarget(lines: lines, label: label, width: mapping.shotW, height: mapping.shotH)
                : ScreenLayout.exactTarget(lines: lines, label: label, width: mapping.shotW, height: mapping.shotH)
            return found.map { NamedTarget.point($0) }
        }
        let matching = lines.filter { line in
            labels.contains { $0.compare(line.text.trimmingCharacters(in: .whitespaces),
                                         options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }
        }
        guard matching.count == 1, let match = matching.first else { return nil }
        return ScreenLayout.exactTarget(lines: matching, label: match.text,
                                        width: mapping.shotW, height: mapping.shotH).map { NamedTarget.point($0) }
    }

    nonisolated private static func focusedActionWindow(pid: pid_t) -> AXNode? {
        ActionEvidence.focused(pid)
    }

    private func scrollCommand(delta: Int) async -> (line: String, target: ProcessIdentity)? {
        guard await sharpFrame() != nil, let mapping = session?.screenMapping,
              let app = Self.activeScreenApplication(), session?.permitsScreenTarget(pid: app.pid) == true,
              let target = ProcessIdentity.of(app.pid) else { return nil }
        let center = await Task.detached(priority: .userInitiated) {
            Self.focusedActionWindow(pid: target.pid)?.frame.flatMap { mapping.toShot($0.midX, $0.midY) }
        }.value
        guard let center, !Task.isCancelled, session?.screenMapping == mapping,
              Self.activeScreenApplication()?.pid == target.pid else { return nil }
        return ("scroll \(center.x) \(center.y) 0 \(delta)", target)
    }

    private func runDirect(_ job: SpokenTask.Direct) async {
        let command: String
        let done: String
        let failed: String
        var target: ProcessIdentity?
        switch job {
        case .scrollDown, .scrollUp:
            failed = spoken("Не получилось прокрутить.", "Could not scroll.")
            let down = job == .scrollDown
            guard let scroll = await scrollCommand(delta: down ? 480 : -480) else {
                await speakTaskOutcome(lead: failed, problem: true)
                return
            }
            command = scroll.line
            target = scroll.target
            done = down ? spoken("Прокрутил вниз.", "Scrolled down.") : spoken("Прокрутил вверх.", "Scrolled up.")
        case .back:
            command = "press cmd+["
            done = spoken("Вернулся назад.", "Went back.")
            failed = spoken("Не получилось вернуться назад.", "Could not go back.")
        case .downloads:
            command = "open \"Downloads\""
            done = spoken("Открыл Загрузки.", "Opened Downloads.")
            failed = spoken(
                "Не удалось подтвердить открытие папки «Загрузки».",
                "I couldn't confirm that Downloads opened."
            )
        case .folder(let name):
            command = "open \"\(name)\""
            let titles = [
                "Documents": ("Документы", "Documents"),
                "Desktop": ("Рабочий стол", "Desktop"),
                "home": ("домашнюю папку", "the home folder"),
                "Pictures": ("Изображения", "Pictures"),
                "Music": ("Музыку", "Music"),
                "Movies": ("Фильмы", "Movies"),
                "Applications": ("Программы", "Applications"),
            ]
            let title = titles[name] ?? (name, name)
            done = spoken("Открыл \(title.0).", "Opened \(title.1).")
            failed = spoken("Не удалось подтвердить открытие папки «\(title.0)».",
                            "I couldn't confirm that \(title.1) opened.")
        case .closeWindow:
            command = "press cmd+w"
            done = spoken("Закрыл окно.", "Closed the window.")
            failed = spoken("Окно не закрыто.", "The window was not closed.")
        case .runningApps:
            let names = Set(NSWorkspace.shared.runningApplications.compactMap { app in
                app.activationPolicy == .regular && !app.isTerminated ? app.localizedName : nil
            }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let response = names.isEmpty
                ? spoken("Не вижу открытых приложений.", "I don't see any open apps.")
                : spoken("Открыты приложения: ", "Open apps: ") + names.joined(separator: ", ") + "."
            await speakTaskOutcome(lead: response, problem: false)
            return
        case .repeatAnswer:
            return
        case .translate:
            await translateSelection()
            return
        case .readSelectedMessage, .readLatestMessage:
            await readMessage(job == .readLatestMessage ? .latestVisible : .selection)
            return
        case .moveToDocuments:
            guard effectiveMode == .drive, captureMode == .screen,
                  let move = await Task.detached(operation: { Self.finderMove() }).value, !Task.isCancelled else {
                await speakTaskOutcome(lead: spoken("Не могу переместить файл. Выберите один обычный файл в Finder и проверьте режим управления.",
                                                    "I cannot move the file. Select one regular file in Finder and check the control mode."), problem: true)
                return
            }
            let summary = spoken("Переместить «\(move.source.lastPathComponent)» в Документы?",
                                 "Move “\(move.source.lastPathComponent)” to Documents?")
            describing = false
            label = .waiting
            overlay.model.requestConfirm(id: UUID().uuidString, summary: summary,
                                         countdown: max(1, move.expires.timeIntervalSinceNow)) { [weak self] approved in
                guard let self else { return }
                if approved {
                    self.beginLocalRequest { await $0.moveSelectedFile(move) }
                } else {
                    self.label = .listening
                    self.speakNow(self.spoken("Файл не перемещён.", "The file was not moved."))
                }
            }
            speakNow(summary + " " + spoken("Скажите «подтверждаю» или «отмена».",
                                             "Say confirm or cancel."))
            return
        case .undoFileMove:
            await undoFileMove()
            return
        case .undoNavigation:
            await undoBrowserNavigation()
            return
        case .undoTextEditInsertion:
            await undoTextEditInsertion()
            return
        case .undoMessageSend:
            await speakTaskOutcome(lead: spoken("Monsee не может отменить уже отправленное сообщение.",
                                                "Monsee cannot undo sending a message."), problem: true)
            return
        case .whatChanged:
            await speakScreenChange()
            return
        case .latestPDF:
            await openLatestPDF()
            return
        case .renameSelected(let name):
            await renameSelectedFile(to: name)
            return
        case .makeFolder(let name):
            await makeFolder(named: name)
            return
        case .readParagraphs(let count):
            await readDocumentParagraphs(count)
            return
        case .readScreenshot:
            await runScreenDescribe("Прочитай текст на скриншоте")
            return
        }
        let folder: String?
        switch job {
        case .downloads: folder = "Downloads"
        case .folder(let name): folder = name
        default: folder = nil
        }
        var before: ActionEvidence?
        if folder == nil {
            guard let pid = Self.activeScreenApplication()?.pid, session?.permitsScreenTarget(pid: pid) == true,
                  target == nil || target?.pid == pid else {
                await speakTaskOutcome(lead: failed, problem: true)
                return
            }
            before = await Task.detached(priority: .userInitiated) { ActionEvidence.capture(pid: pid, job: job) }.value
            guard before != nil, Self.activeScreenApplication()?.pid == pid, !Task.isCancelled else {
                await speakTaskOutcome(lead: failed, problem: true)
                return
            }
        }
        let evidence = before
        let valid: @Sendable () -> Bool = { evidence?.current() == true }
        guard await runInstant(command, clickTarget: target ?? evidence?.process,
                               clickValidator: evidence == nil ? nil : valid) else {
            await speakTaskOutcome(lead: failed, problem: true)
            return
        }
        let verified: Bool
        if let folder {
            verified = await verifyFolder(folder)
        } else if let evidence {
            verified = await Task.detached(priority: .userInitiated) { evidence.confirmed(job) }.value
        } else { verified = false }
        let unverified = spoken("Команда передана, но изменение на экране не подтверждено.",
                               "The command was sent, but I could not verify the change.")
        await speakTaskOutcome(lead: verified ? done : unverified, problem: false)
    }

    private func verifyFolder(_ name: String) async -> Bool {
        guard let path = OpenTarget.folders[name.lowercased()] else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folder = path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path)
        for attempt in 0..<5 {
            if Task.isCancelled { return false }
            if let app = Self.activeScreenApplication(), app.app.bundleIdentifier == "com.apple.finder",
               session?.permitsScreenTarget(pid: app.pid) == true,
               await Task.detached(operation: { FileJobs.visibleDocument(folder, pid: app.pid) }).value,
               Self.activeScreenApplication()?.pid == app.pid { return true }
            if attempt < 4 { try? await Task.sleep(for: .milliseconds(80)) }
        }
        return false
    }

    private func currentWikipediaPage() async -> (pid_t, URL)? {
        guard let app = Self.activeScreenApplication(), session?.permitsScreenTarget(pid: app.pid) == true else { return nil }
        let page = await Task.detached(priority: .userInitiated) {
            Self.focusedActionWindow(pid: app.pid).flatMap { ScreenDescribe.pageURL(window: $0) }
        }.value
        guard let page else { return nil }
        return (app.pid, page)
    }

    private func openWikipediaHistory() async {
        guard let (pid, page) = await currentWikipediaPage(),
              let history = ScreenDescribe.wikipediaHistoryURL(page) ?? {
                  var parts = URLComponents(url: page, resolvingAgainstBaseURL: true)
                  return parts?.queryItems?.contains(where: { $0.name == "action" && $0.value == "history" }) == true ? page : nil
              }() else {
            await speakTaskOutcome(lead: spoken("Откройте статью Википедии, затем попросите историю.",
                                                "Open a Wikipedia article, then ask for its history."), problem: true)
            return
        }
        _ = await runInstant("open \"\(history.absoluteString)\"")
        let reached = await verifiedPage(history, pid: pid)
        await speakTaskOutcome(lead: reached
                               ? spoken("Открыл историю статьи.", "The article history is open.")
                               : spoken("Не удалось подтвердить открытие истории статьи.", "I could not verify that the article history opened."),
                               problem: !reached)
    }

    private func readRecentWikipediaEdits() async {
        guard let (_, page) = await currentWikipediaPage(),
              let result = await ScreenDescribe.publicWikipediaRecentEdits(page) else {
            await speakTaskOutcome(lead: spoken("Не удалось прочитать два последних изменения статьи.",
                                                "I could not read the two latest article edits."), problem: true)
            return
        }
        if ScreenDescribe.wikipediaHistoryURL(page) != nil {
            _ = await runInstant("open \"\(result.0.absoluteString)\"")
        }
        let lead = spoken("Два последних изменения. ", "The two latest edits. ") + result.1.joined(separator: " ")
        await speakTaskOutcome(lead: lead, problem: false)
    }

    private func translateSelection() async {
        let stamp = NSPasteboard.general.changeCount
        let copied = await runInstant("press cmd+c")
        guard !Task.isCancelled else { return }
        let updated = copied ? await waitUntil(timeout: 0.6) { NSPasteboard.general.changeCount != stamp } : false
        let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard updated, !text.isEmpty else {
            await speakTaskOutcome(lead: spoken("Нет выделенного текста.", "There is no selected text."), problem: true)
            return
        }
        do {
            let translated = try await ScreenDescribe.translate(text, russian: spoken("да", "no") == "да")
            await speakTaskOutcome(lead: translated, problem: false)
        } catch {
            await speakTaskOutcome(lead: spoken("Не получилось перевести текст.", "Could not translate the text."), problem: true)
        }
    }

    private func readDocumentParagraphs(_ count: Int) async {
        guard let app = Self.activeScreenApplication(), let session,
              session.permitsScreenTarget(pid: app.pid), session.observationAllowed else {
            await speakTaskOutcome(lead: spoken("Не вижу открытый документ.", "I cannot see an open document."),
                                   problem: true)
            return
        }
        let pid = app.pid
        let read = Task.detached(priority: .userInitiated) {
            Self.focusedActionWindow(pid: pid).flatMap { DocumentReader.paragraphs(in: $0, count: count) }
        }
        let text = await withTaskCancellationHandler(operation: { await read.value }, onCancel: { read.cancel() })
        guard !Task.isCancelled else { return }
        guard self.session === session, session.observationAllowed, session.permitsScreenTarget(pid: pid),
              Self.activeScreenApplication()?.pid == pid else {
            await speakTaskOutcome(lead: spoken("Активное окно изменилось.", "The active window changed."), problem: true)
            return
        }
        guard let text else {
            await runScreenDescribe(spoken("Прочитай первые два абзаца", "Read the first two paragraphs"))
            return
        }
        await speakTaskOutcome(lead: text, problem: false)
    }

    private func selectedFinderFile() async -> URL? {
        guard let app = Self.activeScreenApplication(), app.app.bundleIdentifier == "com.apple.finder",
              session?.permitsScreenTarget(pid: app.pid) == true else { return nil }
        let pid = app.pid
        let url = await Task.detached(priority: .userInitiated) { Self.regularFinderFile(pid) }.value
        guard !Task.isCancelled, Self.activeScreenApplication()?.pid == pid else { return nil }
        return url
    }

    nonisolated private static func regularFinderFile(_ pid: pid_t) -> URL? {
        guard let source = Self.finderSelection(pid), source.isFileURL,
              let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return source
    }

    private func openLatestPDF() async {
        do {
            let result = try await Task.detached(priority: .userInitiated) { try FileJobs.latestPDF() }.value
            try Task.checkCancellation()
            guard let pdf = result else {
                await speakTaskOutcome(lead: spoken("В Загрузках нет PDF.", "There is no PDF in Downloads."), problem: true)
                return
            }
            let app = try await NSWorkspace.shared.open(pdf, configuration: .init())
            let pid = app.processIdentifier
            for _ in 0..<8 {
                try Task.checkCancellation()
                if session?.permitsScreenTarget(pid: pid) == true,
                   await Task.detached(operation: { FileJobs.visibleDocument(pdf, pid: pid) }).value,
                   Self.activeScreenApplication()?.pid == pid {
                    await speakTaskOutcome(lead: spoken("Открыл последний PDF: \(pdf.lastPathComponent).",
                                                        "Opened the latest PDF: \(pdf.lastPathComponent)."), problem: false)
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            await speakTaskOutcome(lead: spoken("Запрос отправлен. Не удалось подтвердить открытие PDF.",
                                                "Open requested. I could not verify the PDF window."), problem: true)
        } catch {
            guard !Task.isCancelled else { return }
            let denied = (error as? CocoaError)?.code == .fileReadNoPermission
            await speakTaskOutcome(lead: denied
                ? spoken("Нет доступа к файлам. Проверьте разрешения Monsee в разделе «Файлы и папки».", "Check Monsee access under Files and Folders.")
                : spoken("Не удалось найти или открыть PDF.", "Could not locate or open the PDF."), problem: true)
        }
    }

    private func renameSelectedFile(to name: String) async {
        guard effectiveMode == .drive, let source = await selectedFinderFile(), let identity = FileJobs.Identity(source) else {
            await speakTaskOutcome(lead: spoken("Выберите один обычный файл в Finder и проверьте режим управления.",
                                                "Select one regular file in Finder and check the control mode."),
                                   problem: true)
            return
        }
        let summary = spoken("Переименовать «\(source.lastPathComponent)» в «\(name)»?",
                             "Rename “\(source.lastPathComponent)” to “\(name)”?")
        describing = false
        label = .waiting
        overlay.model.requestConfirm(id: UUID().uuidString, summary: summary, countdown: 30) { [weak self] approved in
            guard let self else { return }
            if approved {
                self.beginLocalRequest { await $0.finishRename(source, to: name, identity: identity) }
            } else {
                self.label = .listening
                self.speakNow(self.spoken("Файл не переименован.", "The file was not renamed."))
            }
        }
        speakNow(summary + " " + spoken("Скажите «подтверждаю» или «отмена».", "Say confirm or cancel."))
    }

    private func finishRename(_ source: URL, to name: String, identity: FileJobs.Identity) async {
        guard !Task.isCancelled, effectiveMode == .drive, await selectedFinderFile() == source,
              FileJobs.Identity(source) == identity else {
            await changedFileTarget()
            return
        }
        do {
            let destination = try FileJobs.rename(source, to: name)
            guard FileJobs.Identity(destination) == identity else { await changedFileTarget(); return }
            await speakTaskOutcome(lead: spoken("Переименовал файл в \(destination.lastPathComponent).",
                                                "Renamed the file to \(destination.lastPathComponent)."),
                                   problem: false)
        } catch {
            await speakTaskOutcome(lead: spoken("Не получилось переименовать файл.", "Could not rename the file."),
                                   problem: true)
        }
    }

    private func makeFolder(named name: String) async {
        let moving = await selectedFinderFile()
        guard !Task.isCancelled else { return }
        let identity = moving.flatMap { FileJobs.Identity($0) }
        let parent = moving?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard effectiveMode == .drive, let parent, let directory = FileJobs.Identity(parent, directory: true),
              moving == nil || identity != nil else {
            await speakTaskOutcome(lead: spoken("Не вижу папку для новой папки.", "I cannot see where to create the folder."),
                                   problem: true)
            return
        }
        let summary = moving == nil
            ? spoken("Создать папку «\(name)»?", "Create the folder “\(name)”?")
            : spoken("Создать папку «\(name)» и перенести туда «\(moving!.lastPathComponent)»?",
                     "Create the folder “\(name)” and move “\(moving!.lastPathComponent)” into it?")
        describing = false
        label = .waiting
        overlay.model.requestConfirm(id: UUID().uuidString, summary: summary, countdown: 30) { [weak self] approved in
            guard let self else { return }
            if approved {
                self.beginLocalRequest { await $0.finishMakeFolder(named: name, in: parent, moving: moving, directory: directory, identity: identity) }
            } else {
                self.label = .listening
                self.speakNow(self.spoken("Папка не создана.", "The folder was not created."))
            }
        }
        speakNow(summary + " " + spoken("Скажите «подтверждаю» или «отмена».", "Say confirm or cancel."))
    }

    private func changedFileTarget() async {
        await speakTaskOutcome(lead: spoken("Не удалось подтвердить состояние файла или папки. Проверьте Finder.",
                                            "Could not verify the file or folder. Check Finder."), problem: true)
    }

    private func finishMakeFolder(named name: String, in parent: URL, moving: URL?,
                                  directory: FileJobs.Identity, identity: FileJobs.Identity?) async {
        guard !Task.isCancelled, effectiveMode == .drive, await selectedFinderFile() == moving,
              !Task.isCancelled, moving.flatMap({ FileJobs.Identity($0) }) == identity,
              FileJobs.Identity(parent, directory: true) == directory else { await changedFileTarget(); return }
        do {
            let folder = try FileJobs.createFolder(name, in: parent, moving: moving)
            guard FileJobs.Identity(folder, directory: true) != nil,
                  moving.flatMap({ FileJobs.Identity(folder.appendingPathComponent($0.lastPathComponent)) }) == identity
            else { await changedFileTarget(); return }
            let lead = moving == nil
                ? spoken("Создал папку \(name).", "Created the folder \(name).")
                : spoken("Создал папку \(name) и перенёс туда файл.", "Created the folder \(name) and moved the file into it.")
            await speakTaskOutcome(lead: lead, problem: false)
        } catch {
            await speakTaskOutcome(lead: spoken("Операция не завершена. Проверьте папку и файл в Finder.", "Operation incomplete. Check the folder and file in Finder."),
                                   problem: true)
        }
    }

    private var fileMoveUndo: FileMoveUndo?

    private struct FinderMove: Sendable {
        let source: URL
        let destination: URL
        let identity: Data
        let expires: Date
    }

    private func moveSelectedFile(_ move: FinderMove) async {
        guard effectiveMode == .drive, captureMode == .screen,
              let current = await Task.detached(operation: { Self.finderMove() }).value,
              current.source == move.source, current.identity == move.identity,
              !Task.isCancelled, Date() < move.expires else {
            await speakTaskOutcome(lead: spoken("Выбор изменился или подтверждение истекло. Файл не перемещён.",
                                                "The selection changed or the confirmation expired. No file was moved."), problem: true)
            return
        }
        do {
            let original = FileMoveUndo.Folder(move.source.deletingLastPathComponent())
            try FileManager.default.moveItem(at: move.source, to: move.destination)
            fileMoveUndo = original.flatMap { FileMoveUndo(source: move.source, destination: move.destination, sourceFolder: $0) }
            guard fileMoveUndo != nil, !FileManager.default.fileExists(atPath: move.source.path) else {
                await changedFileTarget()
                return
            }
            await speakTaskOutcome(lead: spoken("Переместил файл в Документы.", "Moved the file to Documents."), problem: false)
        } catch {
            await speakTaskOutcome(lead: spoken("Не получилось переместить файл.", "Could not move the file."), problem: true)
        }
    }

    private func undoTextEditInsertion() async {
        let result = effectiveMode == .drive && !Task.isCancelled
            ? (await session?.undoTextEditInsertion() ?? .unavailable) : .unavailable
        let reply: String
        switch result {
        case .restored: reply = spoken("Удалил текст, который ввёл в TextEdit.", "Removed the text I inserted in TextEdit.")
        case .unavailable: reply = spoken("Нет подтверждённого ввода в TextEdit, который можно отменить.",
                                         "There is no verified TextEdit insertion to undo.")
        case .changed: reply = spoken("Документ, окно или позиция курсора изменились. Отмена остановлена.",
                                     "The document, window or cursor position changed. The insertion was not undone.")
        case .unverified: reply = spoken("Не удалось подтвердить отмену ввода в TextEdit.",
                                        "Could not verify that the TextEdit insertion was undone.")
        }
        await speakTaskOutcome(lead: reply, problem: result != .restored)
    }

    private func undoFileMove() async {
        guard effectiveMode == .drive, captureMode == .screen, !Task.isCancelled else {
            await speakTaskOutcome(lead: spoken("Для возврата файла нужен режим управления всем экраном.",
                                                "Returning the file requires whole-screen Drive mode."), problem: true)
            return
        }
        guard let receipt = fileMoveUndo else {
            await speakTaskOutcome(lead: spoken("Нет перемещения файла, которое можно отменить.",
                                                "There is no file move to undo."), problem: true)
            return
        }
        let result = receipt.restore()
        if result == .restored || result == .changed { fileMoveUndo = nil }
        let reply: String
        switch result {
        case .restored: reply = spoken("Вернул файл на прежнее место.", "Returned the file to its original location.")
        case .occupied: reply = spoken("На прежнем месте уже есть файл с этим именем. Освободите имя и повторите команду.",
                                       "A file already has that name at the original location. Free the name and try again.")
        case .changed: reply = spoken("Файл или папка изменились. Возврат отменён.", "The file or folder changed. The file was not returned.")
        case .unavailable: reply = spoken("Не удалось вернуть файл. Проверьте доступ к обеим папкам.",
                                          "Could not return the file. Check access to both folders.")
        }
        await speakTaskOutcome(lead: reply, problem: result != .restored)
    }

    nonisolated private static func finderMove() -> FinderMove? {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
              finder.processIdentifier == Apps.frontmostPID,
              let source = finderSelection(finder.processIdentifier), source.isFileURL,
              let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileResourceIdentifierKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let id = values.fileResourceIdentifier,
              let identity = try? NSKeyedArchiver.archivedData(withRootObject: id, requiringSecureCoding: true),
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let destination = documents.appendingPathComponent(source.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return nil }
        return FinderMove(source: source, destination: destination, identity: identity, expires: Date().addingTimeInterval(30))
    }

    private nonisolated static func finderSelection(_ pid: pid_t) -> URL? {
        if let window = focusedActionWindow(pid: pid) {
            let holder = window.first(maxNodes: 200) { node in
                [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute].contains {
                    (node.attr($0) as? [AXUIElement])?.isEmpty == false
                }
            }
            if let holder {
                let rows = (holder.attr(kAXSelectedRowsAttribute) as? [AXUIElement]) ?? []
                let children = (holder.attr(kAXSelectedChildrenAttribute) as? [AXUIElement]) ?? []
                let selected = rows.isEmpty ? children : rows
                guard selected.count == 1, let element = selected.first else { return nil }
                let entry = AXNode(element)
                let urlNode = entry.first(maxNodes: 20) { $0.attr(kAXURLAttribute) != nil }
                if let value = urlNode?.attr(kAXURLAttribute) {
                    return (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
                }
            }
        }
        // Older Finder views do not expose a selected item's URL through AX.
        let script = NSAppleScript(source: """
        with timeout of 2 seconds
            tell application "Finder" to if (count of selection) is 1 then return URL of (item 1 of selection)
        end timeout
        """)
        var error: NSDictionary?
        return script?.executeAndReturnError(&error).stringValue.flatMap(URL.init(string:))
    }

    private func speakScreenChange() async {
        guard let jpeg = await sharpFrame() else {
            await speakTaskOutcome(lead: spoken("Экран сейчас недоступен.", "The screen is not available yet."), problem: true)
            return
        }
        let pid = Self.activeScreenApplication()?.pid
        let current: ScreenChangeSnapshot
        if let pid, session?.permitsScreenTarget(pid: pid) == true,
           let web = await Task.detached(priority: .userInitiated, operation: {
               Self.focusedActionWindow(pid: pid).flatMap(ScreenDescribe.webChangeSnapshot(window:))
           }).value {
            current = .web(pid, web)
        } else {
            let lines = await Task.detached(priority: .userInitiated) {
                ScreenDescribe.readLines(jpeg, minimumConfidence: 0.30, minimumTextHeight: 0.008).map(\.text)
            }.value
            current = .text(pid, lines)
        }
        guard !Task.isCancelled, Self.activeScreenApplication()?.pid == pid else { return }
        let previous = lastScreenChange
        lastScreenChange = current
        let reply: String
        switch (previous, current) {
        case let (.web(previousPID, before)?, .web(currentPID, after)) where previousPID == currentPID:
            if !ScreenDescribe.sameDocument(before.url, after.url) {
                let title = after.title.isEmpty ? (after.url.host ?? "") : after.title
                reply = spoken("Открылась другая страница. ", "A different page opened. ") + title
            } else if let section = after.section, before.section != section {
                reply = spoken("Открыт раздел «\(section)».", "The “\(section)” section is open.")
            } else {
                let existing = Set(before.headings)
                let headings = after.headings.filter { !existing.contains($0) }.prefix(2)
                reply = headings.isEmpty
                    ? spoken("В заголовках страницы изменений не заметил.", "I didn't notice a change in the page headings.")
                    : spoken("Теперь видны заголовки. ", "New headings are visible. ") + headings.joined(separator: ". ")
            }
        case let (.text(previousPID, before)?, .text(currentPID, after)) where previousPID == currentPID:
            let existing = Set(before.map(SpokenTask.labelKey))
            let added = after.filter { !existing.contains(SpokenTask.labelKey($0)) }.prefix(3)
            reply = added.isEmpty
                ? spoken("В видимом тексте изменений не заметил.", "I didn't notice a change in the visible text.")
                : spoken("Появился текст. ", "New text appeared. ") + added.joined(separator: ". ")
        default:
            reply = spoken("Запомнил текущий экран. Сравню его при следующем запросе.",
                           "I have the current screen. Ask again to compare it.")
        }
        await speakTaskOutcome(lead: reply, problem: false)
    }

    private func runBrowser(_ job: SpokenTask.Browser) async {
        switch job {
        case .openBrowser:
            await openBrowser(resolvedBrowser, learn: false)
        case .openNamedBrowser(let browser):
            await openBrowser(browser, learn: true)
        case .openURL(let address):
            await openBrowserPage(URL(string: address),
                                  verified: spoken("Ссылка открыта.", "The link is open."),
                                  submitted: spoken("Запрос на открытие ссылки отправлен.", "I sent the link to the browser."))
        case .search(let query):
            lastBrowserQuery = query
            await performWebSearch(query)
        case .searchPrevious:
            guard let query = lastBrowserQuery else {
                await speakTaskOutcome(lead: spoken("Что именно найти в поисковике?", "What would you like me to look up?"),
                                       problem: false)
                return
            }
            await performWebSearch(query)
        }
    }

    private func enterCurrentPageSearch(_ request: String, target: ProcessIdentity?, frontmost: pid_t?) async {
        guard effectiveMode == .drive, driveConsent, let target, let frontmost,
              session?.permitsScreenTarget(pid: target.pid) == true else {
            await speakTaskOutcome(lead: spoken("Для ввода нужна активная страница в режиме управления.",
                                                "Text entry requires an active page in Drive mode."), problem: true)
            return
        }
        let capture = Task.detached(priority: .userInitiated) { ActionEvidence.SearchPage.capture(target, frontmost: frontmost) }
        let page = await withTaskCancellationHandler { await capture.value } onCancel: { capture.cancel() }
        guard !Task.isCancelled else { return }
        guard case .success(let page) = page else {
            let message: (String, String)
            switch page {
            case .failure(.targetChanged):
                message = ("Активное приложение изменилось.", "The active application changed.")
            case .failure(.windowUnavailable):
                message = ("Не удалось определить активное окно.", "I could not identify the active window.")
            case .failure(.documentUnavailable):
                message = ("В активном окне не вижу веб-страницу.", "I cannot see a web page in the active window.")
            case .failure(.addressUnavailable):
                message = ("Не удалось подтвердить адрес открытой страницы.", "I could not verify the address of the open page.")
            case .success: return
            }
            await speakTaskOutcome(lead: spoken(message.0, message.1), problem: true)
            return
        }
        let text: String?
        if let direct = SpokenTask.pageSearchEntry(request) {
            text = direct
        } else {
            text = SpokenTask.single(request) ? try? await ScreenDescribe.interpretPageSearchEntry(request) : nil
        }
        guard !Task.isCancelled else { return }
        guard let text else {
            await speakTaskOutcome(lead: spoken("Что именно ввести в поле поиска на этой странице?",
                                                "What should I enter in this page’s search field?"), problem: true)
            return
        }
        let edit = Task.detached(priority: .userInitiated) { ActionEvidence.enterPageSearch(text, in: page) }
        let result = await withTaskCancellationHandler { await edit.value } onCancel: { edit.cancel() }
        guard !Task.isCancelled else { return }
        switch result {
        case .entered:
            await speakTaskOutcome(lead: spoken("Текст в поле поиска.", "The text is in the search field."), problem: false)
        case .unavailable:
            await speakTaskOutcome(lead: spoken("Не нашёл одно доступное поле поиска на активной странице.",
                                                "I could not identify one accessible search field on the active page."), problem: true)
        case .unverified:
            await speakTaskOutcome(lead: spoken("Не удалось проверить текст в поле поиска.",
                                                "I could not verify the text in the search field."), problem: true)
        }
    }

    private var browserChoice: (browser: SpokenTask.BrowserApp, count: Int)?
    private var browserOffers = Set<SpokenTask.BrowserApp>()
    private var initiativeConfirmationID: String?

    var resolvedBrowser: SpokenTask.BrowserApp {
        guard companion.memoryEnabled,
              let id = memory.contents.preferences.first(where: { $0.browser != nil })?.browser,
              let browser = SpokenTask.BrowserApp(rawValue: id),
              NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil else { return .safari }
        return browser
    }

    private var mayOfferInitiative: Bool {
        localOnly && proactiveSuggestions && voiceOn && !quietSessions
    }

    private var mayOfferBrowserPreference: Bool {
        mayOfferInitiative && companion.memoryEnabled
    }

    private var canOpenBrowserDirectly: Bool {
        localOnly && !quietSessions && disclosureAccepted && effectiveMode == .drive && captureMode == .screen
    }

    private func openBrowser(_ browser: SpokenTask.BrowserApp, learn: Bool) async {
        let requested: Bool
        let visible: Bool
        if canOpenBrowserDirectly {
            // Opening a known app does not need a screen frame or a planner round trip.
            visible = await openLocalApplication(browser.rawValue)
            requested = visible
        } else {
            requested = await runInstant("open \"\(browser.rawValue)\"")
            visible = requested ? await waitUntil(timeout: 2) {
                Self.activeScreenApplication()?.app.bundleIdentifier == browser.rawValue
            } : false
        }
        guard !Task.isCancelled else { return }
        let opened = spoken("Открыл \(browser.name).", "Opened \(browser.name).")
        if visible, learn, mayOfferBrowserPreference && browser != resolvedBrowser {
            let count = browserChoice?.browser == browser ? (browserChoice?.count ?? 0) + 1 : 1
            browserChoice = (browser, min(3, count))
            if count >= 3, browserOffers.insert(browser).inserted {
                offerBrowserPreference(browser, after: opened)
                return
            }
        } else if learn {
            browserChoice = nil
        }
        let pending = spoken("Отправил команду открытия \(browser.name).", "I asked \(browser.name) to open.")
        await speakTaskOutcome(lead: visible ? opened : requested ? pending
                               : spoken("Не удалось открыть браузер.", "Could not open the browser."),
                               problem: !requested)
    }

    private func offerBrowserPreference(_ browser: SpokenTask.BrowserApp, after outcome: String) {
        let prompt = spoken("Использовать \(browser.name), когда вы говорите «Открой браузер»?",
                            "Use \(browser.name) when you say Open the browser?")
        offerInitiative(prompt, after: outcome) { state in
            guard state.mayOfferBrowserPreference else { return }
            do {
                try state.memory.rememberBrowserPreference(browser.rawValue,
                    label: state.spoken("Браузер Monsee: \(browser.name)", "Monsee browser: \(browser.name)"))
                state.sendMemory()
                state.publishControlReply(state.spoken("Запомнил \(browser.name).", "Saved \(browser.name) as your Monsee browser."))
            } catch {
                state.showProblem(state.spoken("Не удалось сохранить предпочтение.", "Could not save the preference."))
            }
        }
    }

    private func offerInitiative(_ prompt: String, after outcome: String, accept: @escaping (AppState) -> Void) {
        let id = UUID().uuidString
        let deadline = ContinuousClock.now + .seconds(20)
        initiativeConfirmationID = id
        describing = false
        label = .waiting
        overlay.model.requestConfirm(id: id, summary: prompt, countdown: 20) { [weak self] accepted in
            guard let self, self.initiativeConfirmationID == id else { return }
            self.initiativeConfirmationID = nil
            self.label = .listening
            self.overlay.model.set(state: .listening)
            if accepted, ContinuousClock.now < deadline, self.mayOfferInitiative { accept(self) }
        }
        publishControlReply(outcome + " " + prompt)
        Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, self.overlay.model.confirm?.id == id else { return }
            self.overlay.model.answerConfirm(false)
        }
    }

    private var offeredMessages = Set<String>()
    private var draftExpiry: Task<Void, Never>?
    private var replyDraft: (message: SelectedMessage.Receipt, source: SelectedMessage.Source, expires: ContinuousClock.Instant, body: String?)? {
        didSet {
            draftExpiry?.cancel()
            guard let deadline = replyDraft?.expires else { return }
            draftExpiry = Task { [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled, self?.replyDraft?.expires == deadline else { return }
                self?.replyDraft = nil
            }
        }
    }

    private func readMessage(_ source: SelectedMessage.Source) async {
        let latest = source == .latestVisible
        guard await sharpFrame() != nil, let app = Self.activeScreenApplication(),
              session?.permitsScreenTarget(pid: app.pid) == true else {
            await speakTaskOutcome(lead: spoken("Сообщение сейчас недоступно.", "The message is unavailable."),
                                   problem: true)
            return
        }
        let message = await Task.detached(priority: .userInitiated) { SelectedMessage.read(pid: app.pid, source: source) }.value
        guard !Task.isCancelled else { return }
        guard let message, Self.activeScreenApplication()?.pid == app.pid,
              ProcessIdentity.of(app.pid) == message.receipt.process else {
            let hint = latest
                ? spoken("Не могу определить последнее сообщение. Прокрутите переписку до конца или выделите нужный текст.",
                         "I can't identify the latest message. Scroll to the end or select the message text.")
                : spoken("Выделите текст сообщения и повторите команду.",
                         "Select the message text and repeat the command.")
            await speakTaskOutcome(lead: hint, problem: true)
            return
        }
        let receipt = message.receipt
        let outcome = latest ? spoken("Последнее видимое сообщение. ", "Latest visible message. ") + message.text : message.text
        if mayOfferInitiative, offeredMessages.insert(receipt.fingerprint).inserted {
            offerInitiative(spoken("Хотите продиктовать черновик ответа?", "Would you like to dictate a reply draft?"),
                            after: outcome) { state in
                state.replyDraft = (receipt, source, ContinuousClock.now + .seconds(60), nil)
                state.publishControlReply(state.spoken("Продиктуйте черновик или скажите «отмена».",
                                                        "Dictate your draft or say Cancel."))
            }
        } else {
            await speakTaskOutcome(lead: outcome, problem: false)
        }
    }

    private func handleReplyDraft(_ text: String) -> Bool {
        guard let recording = replyDraft else { return false }
        replyDraft = nil
        if SpokenTask.refuses(text) {
            publishControlReply(spoken("Черновик отменён.", "Draft cancelled."))
            return true
        }
        if MonseeControl.resolve(text) == .forgetConversation { return false }
        var body = text
        if let saved = recording.body {
            let command = SpokenTask.bare(text)
            if ["отправь", "отправь черновик", "отправь сообщение", "send", "send draft", "send message"].contains(command) {
                publishControlReply(spoken("Автоотправка черновика отключена до проверки. Ничего не отправлено.",
                                           "Draft sending is disabled pending review. Nothing was sent."))
                if ContinuousClock.now < recording.expires { replyDraft = recording }
                return true
            }
            if ["прочитай черновик", "повтори черновик", "read draft", "repeat draft"].contains(command) {
                body = saved
            } else if let edit = text.wholeMatch(of: #/(?i)(замени черновик на|исправь черновик на|добавь к черновику|replace draft with|append to draft)\s+(.+)/#) {
                let append = ["добавь к черновику", "append to draft"].contains(edit.1.lowercased())
                body = (append ? saved + " " : "") + String(edit.2)
            } else {
                return false
            }
        }
        let content = body
        let pid = recording.message.process.pid
        guard ContinuousClock.now < recording.expires, Self.activeScreenApplication()?.pid == pid,
              session?.permitsScreenTarget(pid: pid) == true, content.count <= 2_000 else {
            showProblem(spoken("Черновик отменён. Снова прочитайте сообщение.",
                               "Draft cancelled. Read the message again."))
            return true
        }
        beginLocalRequest { state in
            let current = await Task.detached(priority: .userInitiated) { SelectedMessage.read(pid: pid, source: recording.source) }.value
            guard !Task.isCancelled else { return }
            guard Self.activeScreenApplication()?.pid == pid, let current,
                  recording.message.matches(current.receipt) else {
                await state.speakTaskOutcome(lead: state.spoken("Сообщение изменилось. Черновик отменён.",
                                                               "The message changed. Draft cancelled."),
                                             problem: true)
                return
            }
            guard ContinuousClock.now < recording.expires, state.session?.permitsScreenTarget(pid: pid) == true else {
                await state.speakTaskOutcome(lead: state.spoken("Время черновика истекло.", "Draft expired."),
                                             problem: true)
                return
            }
            state.replyDraft = (recording.message, recording.source, recording.expires, content)
            await state.speakTaskOutcome(lead: state.spoken("Черновик: \(content). Скажите «Замени черновик на», «Добавь к черновику» или «Отмена».",
                                                            "Draft: \(content). Say Replace draft with, Append to draft, or Cancel."),
                                         problem: false)
        }
        return true
    }

    private var lastBrowserQuery: String?

    private func performWebSearch(_ query: String) async {
        await openBrowserPage(SpokenTask.searchURL(query).flatMap(URL.init(string:)),
                              verified: spoken("Открыты результаты поиска.", "The search results are open."),
                              submitted: spoken("Поисковый запрос отправлен.", "I sent the search query to the browser."))
    }

    private func openBrowserPage(_ url: URL?, verified: String, submitted: String) async {
        guard let url, !Task.isCancelled else { return }
        let requested = await runInstant("open \"\(url.absoluteString)\"")
        guard !Task.isCancelled else { return }
        let visible: Bool
        if let app = Self.activeScreenApplication(), session?.permitsScreenTarget(pid: app.pid) == true {
            visible = await verifiedPage(url, pid: app.pid)
        } else {
            visible = false
        }
        let problem = !visible && !requested
        await speakTaskOutcome(lead: visible ? verified :
            requested ? submitted : spoken("Не удалось подтвердить открытие страницы.", "I could not verify the page opened."),
            problem: problem)
    }

    private func openAndReadHeadlines(_ url: URL) async {
        let requested = await runInstant("open \"\(url.absoluteString)\"")
        guard !Task.isCancelled else { return }
        var titles: [String] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        while requested, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline {
            if let app = Self.activeScreenApplication(), session?.permitsScreenTarget(pid: app.pid) == true {
                let result = await Task.detached(priority: .userInitiated) {
                    guard let window = Self.focusedActionWindow(pid: app.pid),
                          let page = ScreenDescribe.pageURL(window: window),
                          ScreenDescribe.pageMatches(page, url) else { return [] as [String] }
                    return ScreenDescribe.webHeadlines(window: window, limit: 3)
                }.value
                if result.count == 3, await verifiedPage(url, pid: app.pid) {
                    titles = result
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard !Task.isCancelled else { return }
        let outcome = titles.count == 3
            ? spoken("Открыл страницу. Первые три заголовка. ", "The page is open. The first three headlines. ")
                + titles.joined(separator: ". ")
            : spoken("Не удалось подтвердить, что страница открылась и три заголовка доступны.",
                     "I couldn't verify that the page opened with three readable headlines.")
        await speakTaskOutcome(lead: outcome, problem: titles.isEmpty)
    }

    private func sharpFrame() async -> Data? {
        guard await waitForFreshFrame(), !Task.isCancelled else { return nil }
        // The live frame already applies Private mode, display mapping and
        // secure-field masking. A second unguarded full-screen capture does not.
        return session?.lastScreenJPEG
    }

    /// Stop the planner without leaving the session paused.
    private func cancelPlanner() {
        freshFrameAfter = Date()
        session?.userStop()
        resumeFromStop()
    }

    /// Send one instant command and wait until that task ends.
    private func runInstant(_ command: String, clickTarget: ProcessIdentity? = nil,
                            clickValidator: (@Sendable () -> Bool)? = nil) async -> Bool {
        guard !Task.isCancelled else { return false }
        instantFailureHint = nil
        localCommands = [command]
        defer { if !Task.isCancelled { localCommands.remove(command) } }
        return await sendInstant(command, clickTarget: clickTarget, clickValidator: clickValidator)
    }

    private func sendInstant(_ command: String, clickTarget: ProcessIdentity?,
                             clickValidator: (@Sendable () -> Bool)?) async -> Bool {
        let id = UUID()
        guard await sendWhenScreenReady(command, replay: false, clickTarget: clickTarget, clickValidator: clickValidator, requestID: id),
              let currentSession = session else { return false }
        defer {
            if activeRequest?.id == id { activeRequest = nil }
        }
        func commandTask() -> TaskRecord? {
            guard activeRequest?.id == id, let instantRun = activeRequest?.run else { return nil }
            return tasks.first { $0.run == instantRun }
        }
        let finished = await waitUntil(timeout: 12) {
            guard self.session === currentSession, self.activeRequest?.id == id else { return true }
            guard let task = commandTask() else { return false }
            return task.state == "done" || task.state == "stopped"
        }
        guard !Task.isCancelled, session === currentSession, activeRequest?.id == id else { return false }
        let task = commandTask()
        if !finished { cancelPlanner() }
        return Self.instantSucceeded(command: command, task: task)
    }

    static func instantSucceeded(command: String, task: TaskRecord?) -> Bool {
        guard let task else { return false }
        if command.hasPrefix("open "),
           let step = task.steps.last(where: { $0.line == command }) {
            // An NSWorkspace acknowledgement records the completed open.
            // A later planner stop cannot undo it. Scrolls and other actions
            // still depend on their normal task verification.
            return step.ok && step.via != "dry-run"
        }
        return task.state == "done"
    }

    /// Keep the result independent of what happens to be visible afterwards.
    private func speakTaskOutcome(lead: String, problem: Bool) async {
        guard !Task.isCancelled, session?.stopped != true else { return }
        let detail = problem ? instantFailureHint : nil
        instantFailureHint = nil
        let result = detail.map { raw in
            let note = MonseeNotice.message(raw, russian: spoken("да", "no") == "да")
            let prefix = "Blocked by "
            let blocker = note.hasPrefix(prefix) ? String(note.dropFirst(prefix.count)) : nil
            return lead + " " + (blocker.map {
                spoken("Действие перекрывает окно: \($0).", "The action was blocked by \($0).")
            } ?? note)
        } ?? lead
        let announced = problem && !result.hasPrefix(spoken("Извините", "Sorry"))
            ? spoken("Извините. ", "Sorry. ") + result
            : result
        answer = announced
        answerNote = nil
        answerIsProblem = problem
        speakNow(announced)
        describing = false
        label = .listening
        overlay.model.set(state: .listening, text: "")
    }

    private func runScreenDescribe(_ request: String) async {
        guard let jpeg = await sharpFrame() else {
            guard !Task.isCancelled else { return }
            describing = false
            showProblem(spoken("Экран сейчас недоступен. Проверьте доступ к записи экрана.", "The screen is unavailable. Check Screen Recording access."))
            label = .listening
            return
        }
        guard !Task.isCancelled else { return }
        do {
            var lead: String?
            let problem = answerIsProblem
            if let count = ScreenDescribe.searchResultCount(request),
               let app = Self.activeScreenApplication(), session?.permitsScreenTarget(pid: app.pid) == true {
                let titles = await Task.detached(priority: .userInitiated) {
                    Self.focusedActionWindow(pid: app.pid).map { ScreenDescribe.webResultTitles(window: $0, limit: count) } ?? []
                }.value
                if titles.count == count, Self.activeScreenApplication()?.pid == app.pid {
                    await speakTaskOutcome(lead: titles.joined(separator: ". "), problem: false)
                    return
                }
            }
            if ScreenDescribe.isPageRead(request) {
                if let app = Self.activeScreenApplication(), session?.permitsScreenTarget(pid: app.pid) == true,
                   let spokenPage = await Task.detached(priority: .userInitiated, operation: {
                       Self.focusedActionWindow(pid: app.pid).flatMap { ScreenDescribe.visiblePageText(window: $0) }
                   }).value, Self.activeScreenApplication()?.pid == app.pid, session?.permitsScreenTarget(pid: app.pid) == true {
                    await speakTaskOutcome(lead: spokenPage, problem: false)
                    return
                }
            }
            guard !Task.isCancelled else { return }
            if let count = ScreenDescribe.headlineCount(request),
               let app = Self.activeScreenApplication(), session?.permitsScreenTarget(pid: app.pid) == true {
                let headlines = await Task.detached(priority: .userInitiated) {
                    Self.focusedActionWindow(pid: app.pid).map { ScreenDescribe.webHeadlines(window: $0, limit: count) } ?? []
                }.value
                guard !Task.isCancelled else { return }
                if headlines.count == count, Self.activeScreenApplication()?.pid == app.pid {
                    await speakTaskOutcome(lead: headlines.joined(separator: ". "), problem: false)
                    return
                }
            }
            var activePage: String?
            let overview = ScreenDescribe.isOverview(request)
            async let preview: String? = overview ? ScreenDescribe.prepare(jpeg, request: request) : nil
            if overview, let app = Self.activeScreenApplication(),
               session?.permitsScreenTarget(pid: app.pid) == true {
                let pid = app.pid
                let name = app.app.localizedName ?? ""
                let russian = ScreenDescribe.wantsRussian(request)
                async let reading = Task.detached(priority: .userInitiated) {
                    Self.focusedActionWindow(pid: pid).map { window in
                        [window.title, ScreenDescribe.visiblePageText(window: window, limit: 1000)]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
                    }
                }.value
                if let first = await Task.detached(priority: .userInitiated, operation: {
                    NativeScreenSummary.lead(pid: pid, name: name, russian: russian)
                }).value, !Task.isCancelled, Self.activeScreenApplication()?.pid == pid,
                   session?.observationAllowed == true, session?.permitsScreenTarget(pid: pid) == true {
                    lead = first
                    showSpokenAnswer(first)
                }
                let context = await reading
                try Task.checkCancellation()
                guard Self.activeScreenApplication()?.pid == pid, session?.permitsScreenTarget(pid: pid) == true,
                      session?.observationAllowed == true else { throw URLError(.cannotLoadFromNetwork) }
                activePage = context
            }
            var picture = jpeg
            if ScreenDescribe.isPictureQuestion(request), let app = Self.activeScreenApplication(),
               let currentSession = session, currentSession.permitsScreenTarget(pid: app.pid),
               let mapping = currentSession.screenMapping,
               let region = await Task.detached(priority: .userInitiated, operation: {
                   Self.focusedActionWindow(pid: app.pid).flatMap(ScreenDescribe.singlePictureRegion(window:))
               }).value,
               !Task.isCancelled, session === currentSession, currentSession.screenMapping == mapping,
               Self.activeScreenApplication()?.pid == app.pid,
               let fresh = currentSession.lastScreenJPEG,
               let cropped = ScreenDescribe.cropPicture(fresh, region: region, mapping: mapping) {
                picture = cropped
            }
            try Task.checkCancellation()
            let full = try await ScreenDescribe.stream(jpeg: picture, request: request, activePage: activePage, preview: await preview, introduced: lead != nil) { [weak self] sentence in
                guard !Task.isCancelled, let self else { return }
                self.showSpokenAnswer(sentence)
                self.answerIsProblem = problem
            }
            guard !Task.isCancelled else { return }
            answer = [lead, full].compactMap { $0 }.joined(separator: " ")
            answerNote = nil
            answerIsProblem = problem
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            describing = false
            showProblem(spoken("Не получилось прочитать экран.", "Could not describe the screen."))
            label = .error
            return
        }
        describing = false
        label = .listening
        overlay.model.set(state: .listening, text: "")
    }

    private func waitUntil(timeout: TimeInterval, _ ready: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Task.isCancelled { return false }
            if ready() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return !Task.isCancelled && ready()
    }

    // MARK: - First-run dry run

    var demoSaid = ""
    var demoTaskID: String?

    /// Onboarding's "Use the Demo model": the scripted model, no key, no network.
    func useDemoModel() {
        provider = "Demo"
        model = BrainLaunch.provider(named: "Demo").defaultModel
    }

    /// A safe first run: a dry-run session (nothing is posted to any app) with
    /// the picked model, or the scripted Demo model when no key is set.
    func runDemo(text: String = "Find the most obvious button on screen and say what it does. Dry run: do not change anything.") {
        if let missing = missingKey {
            demo = .failed(missing + " Or go back and pick the Demo model.")
            return
        }
        demo = .running
        demoInstant = false
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = [PendingText(text: text)]
        connect()
    }

    /// The first value moment, before any key: an instant command in a dry
    /// run. The brain matches "scroll down" before any model call, so it
    /// works with no model key and makes no network call.
    var demoInstant = false
    static let instantDemoText = "scroll down"

    func runInstantDemo() {
        demo = .running
        demoInstant = true
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = [PendingText(text: Self.instantDemoText)]
        connect()
    }

    // MARK: - First look (agent page, before the disclosure)

    /// Offered when the app can start its own brain on this Mac and nothing is connected.
    var firstLookAvailable: Bool {
        OnboardingFlow.firstLookAllowed(autoStartBrain: autoStartBrain, brainURL: brainURL, sessionOpen: session != nil)
    }

    /// Keychain accounts read for the brain we start: none during the first look.
    var brainAccounts: [String] { localOnly || firstLook ? [] : keyAccountsForBrain }

    /// The model spec the brain we start gets: the Demo model during the first look.
    var brainProviderSpec: String {
        firstLook ? BrainLaunch.spec(provider: OnboardingFlow.firstLookProvider, model: "") : providerSpec
    }

    /// A session that captures nothing: plain gray frames, no input tap, no
    /// voice and no Keychain read. `drawOnScreen`: the companion may still
    /// show where it would act (the first look); the self-test draws nothing.
    static func withoutCapture(_ base: SessionConfig, drawOnScreen: Bool) -> SessionConfig {
        var cfg = base
        cfg.captureEnabled = false
        cfg.blankFrames = true
        cfg.targetApp = nil
        cfg.inputTap = false
        cfg.flyToTargets = drawOnScreen && base.flyToTargets
        cfg.speakLive = false
        cfg.speech = nil  // silent: no spoken `say`, no Keychain read for a cloud voice
        cfg.speechKey = { nil }
        cfg.onDeviceSpeech = nil
        return cfg
    }

    /// "See it work first": "scroll down" as a dry run, before any key,
    /// consent or permission. The brain matches it before any model call.
    func runFirstLook() {
        guard firstLookAvailable, !firstLook else { return }
        firstLook = true
        firstLookState = .running
        firstLookMS = nil
        firstLookTaskID = nil
        firstLookStarted = audioClock()
        forcedMode = .dryRun
        pendingText = [PendingText(text: Self.instantDemoText)]
        connect()
    }

    /// Closes the first look's session, and stops its brain while the consent
    /// is not given. After the consent the next connect restarts the brain
    /// with the chosen model and its keys (BrainProcess.ensure restarts on a
    /// new model spec or new keys).
    func endFirstLook() {
        firstLook = false
        forcedMode = nil
        pendingText.removeAll()
        session?.close()
        session = nil
        status = .off
        // No Demo brain stays behind before the consent; after it, the next
        // connect restarts the brain with the chosen model anyway.
        if !disclosureAccepted && brainIsRunning() { stopOwnBrain() }
    }

    /// Called from task updates; finishes the demo and returns to the chosen mode.
    func demoProgress(_ t: TaskUpdated) {
        if firstLook {
            if firstLookTaskID == nil { firstLookTaskID = t.task_id }
            guard t.task_id == firstLookTaskID, t.state == "done" || t.state == "stopped" else { return }
            firstLookMS = firstLookStarted.map { Int(((audioClock() - $0) * 1000).rounded()) }
            firstLookState = t.state == "done" ? .done(planned: 0, said: "")
                : .failed(t.notes?.last ?? "The first look stopped before it finished.")
            endFirstLook()
            return
        }
        guard demo == .running else { return }
        if demoTaskID == nil { demoTaskID = t.task_id }
        guard t.task_id == demoTaskID, t.state == "done" || t.state == "stopped" else { return }
        let key = TaskBook.run(session: brainSession, task: t.task_id)
        let planned = tasks.first { $0.run == key }?.steps.count ?? 0
        demo = t.state == "done" ? .done(planned: planned, said: demoSaid)
            : .failed(t.notes?.last ?? "The dry run stopped before it finished.")
        forcedMode = nil
        connect()
    }

    func stop() { stop(clientAlreadyStopped: false) }

    private func stop(clientAlreadyStopped: Bool) {
        speechPreview = nil
        talkReleaseModifiers.removeAll()
        invalidateObservation()
        overlay.model.answerConfirm(false)
        replyDraft = nil
        listedPreferences = nil
        scenarioDraft = nil
        contactClarification = nil
        recentContact = nil
        pendingText.removeAll()  // a request still waiting for the brain is dropped too
        cancelLocalRequest()
        freshFrameAfter = Date()
        if listening {
            endAudioCapture()
            mic.stop()
            listening = false
        }
        if !clientAlreadyStopped { session?.userStop() }
        testVoice?.stop()
        label = .paused
        overlay.model.set(state: .paused, text: spoken("Остановлено", "Stopped"))
        cancelFirstLook("Stopped before it finished.")
        cue("Pop")
        if !localOnly { speakNow("Stopped") }
    }

    /// Leave pause so the next command, Talk or Describe can run.
    func resumeFromStop() {
        let paused = label == .paused || session?.stopped == true
        session?.resumeInput()
        if paused {
            label = .listening
            overlay.model.set(state: .listening, text: "")
        }
    }

    /// Ends a first look that did not finish (Stop, a mode change).
    func cancelFirstLook(_ why: String) {
        guard firstLook else { return }
        firstLookState = .failed(why)
        endFirstLook()
    }

    // MARK: - Microphone audio arrival

    /// Starts the watchdog for one capture run and wires the mic callbacks to
    /// that run's generation, so a late callback from an earlier run is ignored.
    private func beginAudioCapture(requiresLive: Bool) {
        audioWarningShowing = false
        audioWatchLock.lock()
        audioGeneration &+= 1
        let gen = audioGeneration
        audioWatch.start(now: audioClock())
        audioWatchLock.unlock()
        mic.onLevel = { [weak self] lv in
            DispatchQueue.main.async {
                guard let self, self.audioGeneration == gen else { return }
                self.overlay.model.setMicLevel(lv)
            }
        }
        mic.onChunk = { [weak self] c in
            guard let self else { return }
            self.audioWatchLock.lock()
            let current = self.audioGeneration
            self.audioWatchLock.unlock()
            guard current == gen else { return }
            if requiresLive && !self.live { return }
            self.audioSeq &+= 1
            self.session?.sendAudio(c, seq: self.audioSeq)
            self.noteAudio(gen, at: self.audioClock())
        }
        stopAudioWatch?()
        stopAudioWatch = startAudioWatch { [weak self] in self?.checkMicrophoneAudio() }
    }

    private func endAudioCapture() {
        stopAudioWatch?()
        stopAudioWatch = nil
        audioWarningShowing = false
        audioWatchLock.lock()
        audioGeneration &+= 1
        audioWatch.stop()
        audioWatchLock.unlock()
    }

    private func noteAudio(_ gen: Int, at t: TimeInterval) {
        audioWatchLock.lock()
        let recovered = gen == audioGeneration ? audioWatch.pcm(now: t) : false
        audioWatchLock.unlock()
        guard recovered else { return }
        if Thread.isMainThread {
            clearAudioWarning()
        } else {
            DispatchQueue.main.async { [weak self] in self?.clearAudioWarning() }
        }
    }

    /// The pill may show the warning, or Idle once the overlay's 4 s error
    /// reset ran, or Listening: in any of these the mic is the news.
    /// Never over a pending confirmation (leaving Waiting answers it no) or
    /// the agent's own Thinking or Working.
    private var pillShowsMicState: Bool {
        let m = overlay.model
        return m.state == .idle || m.state == .listening || (m.state == .error && m.labelText == Self.noAudioWarning)
    }

    private func clearAudioWarning() {
        guard audioWarningShowing else { return }
        audioWarningShowing = false
        if listening || live, pillShowsMicState {
            overlay.model.set(state: .listening)
        }
    }

    /// No PCM for this long (the warning came at `MicrophoneAudioWatch`'s
    /// 2 s, then 10 s more): the capture is stopped, with a clear message.
    static let micStopAfter: TimeInterval = MicrophoneAudioWatch.defaultTimeout + 10
    static let liveMicStopped = "Microphone stopped: Live is off"
    static let talkMicStopped = "Microphone stopped: no sound"

    /// Called while capture is active: warns once no PCM arrived for the
    /// watchdog's timeout, keeps the warning on the pill while the stall goes
    /// on (the overlay clears errors after 4 s), and after `micStopAfter`
    /// without PCM stops: Live ends, push to talk stops listening. Quiet
    /// audio still delivers PCM, so it stays healthy.
    func checkMicrophoneAudio() {
        guard listening || live else { return }
        let now = audioClock()
        audioWatchLock.lock()
        let stalled = audioWatch.check(now: now)
        let stalledFor = audioWatch.stalledFor(now: now)
        audioWatchLock.unlock()
        if let stalledFor, stalledFor >= Self.micStopAfter {
            if live {
                endLive(notify: true)
                overlay.model.showError(Self.liveMicStopped)
            } else {
                stopListening()
                overlay.model.showError(Self.talkMicStopped)
            }
            return
        }
        // The first warning too waits for a free pill: over Waiting it would
        // answer the pending confirmation no. Once the pill is free, the next
        // check shows it (audioWarningShowing is set either way).
        if stalled { audioWarningShowing = true }
        if audioWarningShowing, stalledFor != nil, pillShowsMicState, overlay.model.labelText != Self.noAudioWarning {
            overlay.model.showError(Self.noAudioWarning)
        }
    }

    // MARK: - Live

    /// Live on: the mic streams continuously to the live model, which watches
    /// the screen and acts through the same safety gate and modes.
    func setLive(_ on: Bool) {
        if on == live { return }
        if !on { wantsLive = false; endLive(notify: true); return }
        // Live streams the mic to its model: refused while the voice stays on
        // this Mac (the brain refuses it too), before asking for any consent.
        if voiceKeptLocal || voiceStaysLocal {
            wantsLive = false
            notify(.liveRefused(model: LocalSpeechModel.named(speechModel), whisperServer: voiceLocal), state: .error)
            return
        }
        // The Live model's company must be in what the user accepted; if it
        // is new, ask first (accepting turns Live on). No audio or frame before.
        guard consent.covers(recipients(includeLive: true)) else {
            wantsLive = true
            needsDisclosure = true
            showDisclosure()
            return
        }
        if listening { stopListening() }
        mic.deviceID = chosenMicrophone
        beginAudioCapture(requiresLive: true)
        do { try mic.start() } catch {
            endAudioCapture()
            overlay.model.showError(spoken("Микрофон недоступен", "Microphone unavailable"))
            return
        }
        live = true
        liveDetail = "Starting"
        if let session, status == .connected { session.startLive(provider: LiveProviders.forApp(liveProvider)) } else if status != .connecting { connect() }
        overlay.model.set(state: .listening)
    }

    func endLive(notify: Bool) {
        guard live else { return }
        live = false
        liveDetail = nil
        mic.stop()
        endAudioCapture()
        if notify { session?.stopLive() }
        overlay.model.setMicLevel(0)
        overlay.model.set(state: .idle)
    }

    /// Push to talk: hold ⌃Space. In Live mode the mic is already open.
    func startListening() {
        guard !listening, !live else { return }
        talkReleaseModifiers.removeAll()
        guard disclosureAccepted else { needsDisclosure = true; showDisclosure(); return }
        // A denied microphone records silence: say so instead of showing Listening.
        if let problem = checkReadiness(for: .spoken) {
            notify(CompanionNotice(short: problem.short, full: problem.full), state: .error)
            return
        }
        let interrupt = hybridInFlight || describing || label == .thinking || label == .working
        // Talking to answer an outstanding question must not cancel that question.
        if overlay.model.confirm == nil {
            cancelLocalRequest()
            if interrupt { cancelPlanner() }
        }
        session?.stopSpeaking()
        testVoice?.stop()
        guard session != nil, status == .connected else {
            if status != .connecting { connect() }
            speakNow(spoken("Подключаюсь. Попробуйте снова, когда Monsee будет готов.",
                            "Connecting. Try again when Monsee is ready."))
            return
        }
        resumeFromStop()
        mic.deviceID = chosenMicrophone
        session?.beginTalk(afterAudioSequence: audioSeq)
        beginAudioCapture(requiresLive: false)
        do {
            try mic.start()
            recognizedSpeech = nil
            speechPreview = nil
            listening = true
            cue("Tink")
            if overlay.model.confirm == nil { overlay.model.set(state: .listening) }
        } catch {
            endAudioCapture()
            overlay.model.showError(spoken("Микрофон недоступен", "Microphone unavailable"))
            speakNow(spoken("Микрофон недоступен", "Microphone unavailable"))
        }
    }

    func stopListening(shortcut: Shortcut? = nil) {
        guard listening, !live else { return }
        talkReleaseModifiers = shortcut?.modifiers ?? []
        mic.stop()
        endAudioCapture()
        listening = false
        session?.endAudio()
        if overlay.model.confirm == nil { overlay.model.set(state: .thinking) }
    }

    private func runRecognizedCommand(_ transcript: String) {
        let command = SpokenTask.finalUtterance(transcript)
        let modifiers = talkReleaseModifiers
        talkReleaseModifiers.removeAll()
        func shortcutReleased() -> Bool {
            let held = Shortcut.modifiers(fromFlags: CGEventSource.flagsState(.combinedSessionState).rawValue)
            return held.isDisjoint(with: modifiers)
        }
        guard !shortcutReleased() else { ask(command, fromSpeech: true); return }
        // The shortcut's main key can come up before its modifiers. During a
        // fast transcript that later release would look like user takeover,
        // and a still-held modifier could alter the requested input.
        foreground.start { [weak self] in
            guard let self else { return }
            let released = await self.waitUntil(timeout: 2, shortcutReleased)
            guard !Task.isCancelled else { return }
            if released {
                self.ask(command, fromSpeech: true)
            } else {
                self.showProblem(self.spoken("Отпустите клавиши записи и повторите команду.",
                                             "Release the talk keys and repeat the command."))
            }
        }
    }

    // MARK: - Companion: microphone, answer, memory

    /// The saved microphone when it is connected; nil = system default.
    var chosenMicrophone: UInt32? {
        guard companion.microphoneUID != nil else { return nil }
        return MicrophoneChoice.resolve(uid: companion.microphoneUID, in: microphones.inputDevices())?.id
    }

    /// Shows and speaks the next piece of a description without waiting for the rest.
    func showSpokenAnswer(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if let current = answer, !current.isEmpty, current != t, !t.contains(current) {
            answer = current + " " + t
        } else {
            answer = t
        }
        answerNote = nil
        answerIsProblem = false
        speakContinue(t)
    }

    func showAnswer(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, forcedMode == nil else { return }  // the first-run dry run shows its own result
        if let current = answer, !answerIsProblem, !current.isEmpty {
            if current == t || current.contains(t) { return }
            if t.contains(current) {
                answer = t
                answerNote = nil
                answerIsProblem = false
                speakNow(t)
                return
            }
            answer = current + " " + t
            answerNote = nil
            answerIsProblem = false
            speakNow(t)
            return
        }
        answer = t
        answerNote = nil
        answerIsProblem = false
        speakNow(t)
    }

    /// What went wrong, in full, in the answer card ("What happened").
    func showProblem(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let message = localOnly ? MonseeNotice.message(t, russian: spoken("да", "no") == "да") : t
        answer = message
        answerNote = nil
        answerIsProblem = true
        speakNow(message)
    }

    /// The companion says it in a few words (40 characters at most), the
    /// bubble next to it and the card say it in full.
    func notify(_ n: CompanionNotice, state: BuddyState) {
        let ru = spoken("да", "no") == "да"
        overlay.model.set(state: state, text: localOnly ? MonseeNotice.message(n.short, russian: ru) : n.short)
        overlay.model.say(localOnly ? MonseeNotice.message(n.full, russian: ru) : n.full)
        showProblem(n.full)
    }

    /// The connection dropped: say so, and try again by itself on the
    /// policy's schedule. After the last try it says it gave up, and the
    /// next request (or Settings) tries again.
    func recover(after why: String) {
        guard disclosureAccepted else {
            reconnectAttempt = 0
            return
        }
        reconnectAttempt += 1
        guard let delay = reconnectPolicy.delay(before: reconnectAttempt) else {
            reconnectAttempt = 0
            notify(.gaveUp(reason: why, tries: reconnectPolicy.tries), state: .error)
            return
        }
        notify(.reconnecting(reason: why, attempt: reconnectAttempt, of: reconnectPolicy.tries), state: .error)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.reconnectAttempt > 0 else { return }
            self.connect()
        }
        reconnectWork = work
        scheduleReconnect(delay, work)
    }

    /// Runs a retry after its delay; replaced in tests so it runs at once.
    lazy var scheduleReconnect: (Double, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func copyAnswer() {
        guard let answer else { return }
        answerNote = AnswerActions.copy(answer, to: pasteboard) ? "Copied" : "Could not copy"
    }

    /// Type the answer into the focused field of the app the user was in.
    /// The brain runs it as a `type` command through the safety gate, in the
    /// current mode (Dry run only shows it). The popover closes first so
    /// focus goes back to that app.
    func insertAnswer(after delay: TimeInterval = 0.35) {
        guard let answer else { return }
        guard let session, status == .connected else {
            answerNote = "Not connected to the brain."
            return
        }
        NSApp.deactivate()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.session === session else { return }
            self.insertPending = session.insertAnswer(answer)
            self.answerNote = self.insertPending ? "Inserting" : "Nothing to insert"
        }
    }

    /// An Insert waits for its `type` command or for the brain's error.
    var insertPending = false

    func insertFinished(ok: Bool, dryRun: Bool) {
        guard insertPending else { return }
        insertPending = false
        answerNote = !ok ? "Insert did not run" : dryRun ? "Dry run: planned, nothing typed" : "Inserted"
    }

    /// Task ids of this session already in memory (ids restart per brain session).
    var rememberedTaskIDs = Set<String>()

    func remember(task: String) {
        if localOnly { memory.recordPreference(from: task) }
        else { memory.record(task: task) }
        sendMemory()
    }

    private func rememberStatedPreference(_ text: String) {
        guard companion.memoryEnabled else {
            publishControlReply(spoken("Память предпочтений выключена.", "Preference memory is turned off."))
            return
        }
        guard let preference = MemoryStore.statedPreference(in: text), MemoryStore.validPreferenceText(preference) else {
            showProblem(spoken("Не могу сохранить этот текст как предпочтение.", "That text cannot be saved as a preference."))
            return
        }
        memory.recordPreference(from: text)
        sendMemory()
        publishControlReply(spoken("Запомнил: \(preference).", "Remembered: \(preference)."))
    }

    /// The planner context for the brain: the memory when on, else "".
    var memoryContext: String {
        guard companion.memoryEnabled else { return "" }
        return localOnly ? memory.preferencesContext() : memory.context()
    }

    func sendMemory() {
        guard status == .connected else { return }
        session?.setMemory(memoryContext)
    }

    func clearMemory() {
        try? memory.clear()
        sendMemory()
        objectWillChange.send()
    }

    // MARK: - Task bookkeeping

    private var freshFrameAfter = Date.distantPast
    /// Instant commands this app sent, so their end does not get a second explanation.
    private var localCommands: Set<String> = []
    private var instantFailureHint: String?
    /// Tasks whose outcome was already spoken.
    private var explainedTasks: Set<String> = []
    private enum ScreenChangeSnapshot {
        case web(pid_t, ScreenDescribe.WebChangeSnapshot)
        case text(pid_t?, [String])
    }
    private var lastScreenChange: ScreenChangeSnapshot?
    private var observationTimer: Timer?
    private var seenObservation = Set<String>()
    private var knownDownloads = Set<String>()
    private var knownIncomplete = Set<String>()
    private var knownMessages: [pid_t: String] = [:]
    private var knownDialogs = Set<String>()
    private var observationPrimed = false
    private var observationJob: Task<Void, Never>?
    private var observationGeneration = UUID()

    private var canObserve: Bool {
        observationEnabled && localOnly && disclosureAccepted && session?.observationAllowed == true
            && !listening && !describing && !requestingAdvice && overlay.model.confirm == nil
            && (label == .listening || label == .idle || label == .done) && activeRequest?.finished != false
    }

    private func invalidateObservation() {
        observationGeneration = UUID()
        observationJob?.cancel()
        observationJob = nil
        knownMessages.removeAll()
        seenObservation.removeAll()
        observationPrimed = false
    }

    private func startObservation() {
        guard localOnly, observationEnabled, observationTimer == nil else { return }
        observationPrimed = false
        observationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.pollObservation()
        }
        pollObservation()
    }

    private func stopObservation() {
        invalidateObservation()
        observationTimer?.invalidate()
        observationTimer = nil
        observationPrimed = false
        knownDownloads.removeAll()
        knownIncomplete.removeAll()
        knownDialogs.removeAll()
        knownMessages.removeAll()
    }

    private func pollObservation() {
        guard observationJob == nil, canObserve, let session else { return }
        let generation = observationGeneration
        let pid = Self.activeScreenApplication()?.pid
        let pids = Self.onScreenAppPIDs().filter { session.permitsScreenTarget(pid: $0) }
        let downloadsDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        observationJob = Task { [weak self, weak session] in
            let snapshot = await Task.detached(priority: .utility) {
                let names = try? FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path)
                let dialogs = pids.flatMap { Self.visibleDialogs(pid: $0) }
                let message = pid.flatMap { pids.contains($0) ? SelectedMessage.read(pid: $0, source: .latestVisible) : nil }
                return (names, dialogs, message)
            }.value
            guard let self, self.observationGeneration == generation else { return }
            self.observationJob = nil
            guard !Task.isCancelled, self.canObserve, self.session === session,
                  Self.activeScreenApplication()?.pid == pid,
                  pids.allSatisfy({ session?.permitsScreenTarget(pid: $0) == true }) else { return }
            self.consumeObservation(snapshot.0, dialogs: snapshot.1, message: snapshot.2,
                                    pid: pid, downloadsDirectory: downloadsDirectory)
        }
    }

    private func consumeObservation(_ listing: [String]?, dialogs: [ScreenWatch.DialogSighting],
                                    message: SelectedMessage?, pid: pid_t?, downloadsDirectory: URL) {
        let names = listing ?? Array(knownDownloads.union(knownIncomplete))
        let downloads = ScreenWatch.completedDownloads(in: names)
        let incomplete = ScreenWatch.incompleteDownloads(in: names)
        if !observationPrimed {
            knownDownloads = Set(downloads)
            knownIncomplete = Set(incomplete)
            knownDialogs = Set(dialogs.map { ScreenWatch.dialogKey(pid: $0.pid, title: $0.spokenText) })
            if let pid, let message { knownMessages[pid] = message.receipt.fingerprint }
            observationPrimed = true
            return
        }
        let finished = ScreenWatch.newlyFinishedDownloads(
            previousCompleted: knownDownloads,
            previousIncomplete: knownIncomplete,
            currentNames: names,
            looksDownloaded: { name in ScreenWatch.looksDownloaded(downloadsDirectory.appendingPathComponent(name)) }
        )
        for name in finished {
            announceObservation(ScreenWatch.downloadKey(name),
                                spoken("Загрузка завершена: \(name).", "Download finished: \(name)."))
        }
        knownDownloads = Set(downloads)
        knownIncomplete = Set(incomplete)
        let russian = spoken("да", "no") == "да"
        for dialog in dialogs {
            let key = ScreenWatch.dialogKey(pid: dialog.pid, title: dialog.spokenText)
            guard !knownDialogs.contains(key), let announcement = ScreenWatch.dialogAnnouncement(dialog, russian: russian) else { continue }
            announceObservation(key, announcement)
        }
        knownDialogs = Set(dialogs.map { ScreenWatch.dialogKey(pid: $0.pid, title: $0.spokenText) })
        if let pid, let message {
            if let previous = knownMessages[pid], message.receipt.fingerprint != previous {
                announceObservation(ScreenWatch.messageKey(pid: pid, text: message.receipt.fingerprint),
                                    spoken("Новое сообщение. ", "New message. ") + message.text)
            }
            knownMessages[pid] = message.receipt.fingerprint
        }
    }

    nonisolated private static func onScreenAppPIDs() -> [pid_t] {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var seen = Set<pid_t>()
        var pids: [pid_t] = []
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid > 0, pid != own, seen.insert(pid).inserted else { continue }
            pids.append(pid)
        }
        return pids
    }

    private func announceObservation(_ key: String, _ text: String) {
        if seenObservation.count >= 256 { seenObservation.removeAll() }
        guard seenObservation.insert(key).inserted else { return }
        publishControlReply(text)
    }

    nonisolated private static func visibleDialogs(pid: pid_t) -> [ScreenWatch.DialogSighting] {
        let app = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.15)
        var windows = app.windows
        for window in app.windows {
            windows.append(contentsOf: window.children.filter { $0.role == "AXSheet" || $0.subrole == "AXDialog" })
        }
        return windows.compactMap { window in
            let dialog = window.role == "AXDialog" || window.subrole == "AXDialog" || window.role == "AXSheet"
                || window.subrole == "AXSystemDialog" || window.role == "AXSystemDialog"
            guard dialog, !window.isSecure else { return nil }
            var buttons: [String] = []
            var hasTextField = false
            var hasFileBrowser = false
            var message = [window.title, window.label].first(where: { !$0.isEmpty }) ?? ""
            var stack = window.children
            var seen = 0
            while let node = stack.popLast(), seen < 80 {
                seen += 1
                if node.isSecure { continue }
                if node.role == "AXButton" {
                    let name = [node.title, node.label, node.value].compactMap { $0 }.first { !$0.isEmpty } ?? ""
                    if !name.isEmpty { buttons.append(name) }
                }
                if node.role == "AXTextField", !node.isSecure { hasTextField = true }
                if ["AXBrowser", "AXOutline", "AXTable"].contains(node.role) { hasFileBrowser = true }
                if message.isEmpty, node.role == "AXStaticText",
                   let text = [node.value, node.title, node.label].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                    message = text
                }
                stack.append(contentsOf: node.children)
            }
            let sighting = ScreenWatch.DialogSighting(
                pid: pid, title: window.title, message: message, buttons: buttons,
                hasTextField: hasTextField, hasFileBrowser: hasFileBrowser,
                role: window.role, subrole: window.subrole
            )
            return ScreenWatch.isImportantDialog(sighting) ? sighting : nil
        }
    }

    func spoken(_ russian: String, _ english: String) -> String {
        if voiceLanguage == "ru" { return russian }
        if voiceLanguage == "en" { return english }
        return Locale.preferredLanguages.first?.hasPrefix("ru") == true ? russian : english
    }

    func taskUpdated(_ t: TaskUpdated) {
        if t.request_id != nil, localOnly {
            guard activeRequest?.accept(t, session: brainSession) == true else { return }
            if activeRequest?.finished == true { planningStatus = nil }
        }
        TaskBook.update(t, session: brainSession, mode: effectiveMode.rawValue, in: &tasks)
        explainFinishedTask(t)
        // Task ids restart with each brain session; this set is cleared on connect.
        if MemoryPolicy.remembers(t, memoryOn: companion.memoryEnabled, firstRun: forcedMode != nil),
           rememberedTaskIDs.insert(t.task_id).inserted {
            remember(task: t.title)
        }
        HistoryStore.save(tasks, session: brainSession)
        demoProgress(t)
    }

    /// A brain task that finished on its own. Local clicks and opens explain themselves.
    private func explainFinishedTask(_ t: TaskUpdated) {
        guard localOnly, !requestingAdvice, t.startedByUser, t.state == "done" || t.state == "stopped" else { return }
        guard explainedTasks.insert(t.task_id).inserted else { return }
        guard !localCommands.contains(t.title), !describing else { return }
        if label == .paused || session?.stopped == true || listening { return }
        let record = tasks.first { $0.run == TaskBook.run(session: brainSession, task: t.task_id) }
        let steps = (record?.steps ?? []).filter(\.ok).map(\.text)
        let russian = spoken("да", "no") == "да"
        let failed = t.state != "done"
        let lead = failed
            ? SpokenTask.failure(note: t.notes?.last ?? "", steps: steps, russian: russian)
            : SpokenTask.success(steps: steps, summary: t.notes?.last ?? "", russian: russian)
        // A plain spoken answer already said the result. Actions receive only their outcome.
        let action = ScreenDescribe.isActionRequest(t.title) || failed
        guard action else { return }
        cancelLocalRequest()
        describing = true
        foreground.start { [weak self] in
            await self?.speakTaskOutcome(lead: lead, problem: failed)
        }
    }

    func commandDone(_ c: WireCommand, _ out: ExecOutcome) {
        var s = Step(id: c.cmd_id, line: c.line, text: Step.words(for: c.line), status: out.ok ? .done : .failed, ok: out.ok, via: out.via)
        if let w = confirmStarted.removeValue(forKey: c.cmd_id) { s.waitedMs = Date().timeIntervalSince(w) * 1000 }
        TaskBook.record(s, session: brainSession, in: &tasks)
    }

    func clock(_ c: ClockReport) {
        guard let (i, j) = TaskBook.stepIndex(cmd: c.cmd_id, session: brainSession, in: tasks) else { return }
        tasks[i].steps[j].see = c.obs
        tasks[i].steps[j].send = c.net
        tasks[i].steps[j].think = c.inf
        tasks[i].steps[j].act = c.disp
        tasks[i].steps[j].app = c.app
        tasks[i].steps[j].check = c.fb
        HistoryStore.save(tasks, session: brainSession)
    }
}

extension Step {
    /// Plain words for a command line ("click 712 116" -> "Clicked").
    static func words(for line: String) -> String {
        guard let c = CommandParser.parse(line)?.command else { return line }
        switch c {
        case .type(let t): return "Typed \"\(t)\""
        case .click: return "Clicked"
        case .double: return "Double-clicked"
        case .press(let k): return "Pressed \(k.joined(separator: "+"))"
        case .scroll: return "Scrolled"
        case .drag: return "Dragged"
        case .move: return "Moved"
        case .wait(let ms): return "Waited \(ms) ms"
        case .say(let t): return "Said \"\(t)\""
        case .done(let t): return t.isEmpty ? "Done" : t
        case .inspect: return "Looked closer"
        case .pressElement: return "Pressed"
        case .typeElement(_, let t): return "Typed \"\(t)\""
        case .focusElement: return "Focused"
        case .open(let name): return "Opened \(name)"
        case .pointAt(_, _, let l), .pointElement(_, let l): return l.isEmpty ? "Pointed" : "Pointed at \"\(l)\""
        case .draw(let d): return DrawWords.done(d)
        case .clearInk: return "Cleared the drawings"
        default: return line
        }
    }
}

enum HistoryStore {
    /// Off for `--self-test`: its dry run never reads or joins the user's history.
    static var enabled = true
    static var url: URL {
        let dir = MonseeApp.support
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }
    static func load() -> [TaskRecord] {
        guard enabled, let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([TaskRecord].self, from: d)) ?? []
    }
    static func save(_ t: [TaskRecord], session: String?) {
        guard enabled else { return }
        if let d = try? JSONEncoder().encode(TaskBook.retainingHistory(t, session: session)) { try? d.write(to: url, options: .atomic) }
    }
}

/// Permission checks; none of these prompt.
final class PermissionsModel: ObservableObject {
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var accessibility = AXIsProcessTrusted()
    // Microphone state lives in MicrophonePermission (FreefallClient/Audio.swift).
    private var timer: Timer?

    func poll() {
        stopPolling()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }
    /// This app's grants as `InputReadiness` reads them (no prompt).
    static var current: InputReadiness.Permissions {
        let mic: InputReadiness.Microphone = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .denied: .denied
        case .restricted: .restricted
        default: .notAsked
        }
        return InputReadiness.Permissions(screenRecording: CGPreflightScreenCaptureAccess(),
                                          accessibility: AXIsProcessTrusted(), microphone: mic)
    }
    /// Accessibility, Screen Recording and Microphone are all allowed (no prompt).
    static var allGranted: Bool {
        AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    static func open(_ pane: String) {
        // macOS lists an app under a privacy setting only after the app has asked for it.
        switch pane {
        case "Privacy_Microphone":
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
        case "Privacy_ScreenCapture":
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case "Privacy_Accessibility":
            if !AXIsProcessTrusted() {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        default: break
        }
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
    }
}
