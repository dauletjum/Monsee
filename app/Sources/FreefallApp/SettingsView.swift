import FreefallClient
import FreefallCore
import SwiftUI

/// Settings: 700 x 520, sidebar + grouped forms.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General", accessibility = "Accessibility", voice = "Voice", models = "Models",
             safety = "Safety", shortcuts = "Shortcuts", privacy = "Privacy", performance = "Performance",
             devices = "Devices", about = "About"
        var id: String { rawValue }
        var title: String {
            guard MonseeApp.active else { return rawValue }
            switch self {
            case .general: return "Основные"
            case .accessibility: return "Доступность"
            case .voice: return "Голос"
            case .models: return "Модель"
            case .safety: return "Безопасность"
            case .shortcuts: return "Клавиши"
            case .privacy: return "Конфиденциальность"
            case .performance: return "Скорость"
            case .devices: return "Устройства"
            case .about: return "О программе"
            }
        }
        static var visible: [Pane] {
            if MonseeApp.active {
                return [.general, .accessibility, .voice, .shortcuts, .models, .privacy, .performance, .devices, .about]
            }
            return [.general, .voice, .models, .safety, .shortcuts, .privacy, .about]
        }
        var icon: (String, Color) {
            switch self {
            case .general: return ("gearshape.fill", .gray)
            case .accessibility: return ("accessibility", P.canopy)
            case .voice: return ("mic.fill", P.canopy)
            case .models: return ("cpu", P.sky)
            case .safety: return ("shield.fill", P.hold)
            case .shortcuts: return ("command", .gray)
            case .privacy: return ("lock.fill", P.landed)
            case .performance: return ("gauge", P.canopy)
            case .devices: return ("externaldrive", .gray)
            case .about: return ("info", .gray)
            }
        }
    }

    @ObservedObject var state: AppState
    @ViewState var pane: Pane?
    @ViewState private var askHybridConsent = false
    @ViewState private var helperPermissions: InputReadiness.Permissions?

    let finishSetup: (() -> Void)?

    init(state: AppState, pane: Pane = .general, finishSetup: (() -> Void)? = nil) {
        self.finishSetup = finishSetup
        self.state = state
        _pane = ViewState(initialValue: pane)
    }
    @StateObject var mic = MicrophonePermission()
    @StateObject var appNotes = AppNotesModel()
    @ViewState var reportNote: String?
    @ViewState var noteApp = ""
    @ViewState var noteText = ""
    /// The app whose notes Remove is about to delete (asks first).
    @ViewState var removeNotesApp: String?

    var body: some View {
        if let finishSetup {
            setup(finishSetup)
        } else {
            preferences
        }
    }

    private func setup(_ finish: @escaping () -> Void) -> some View {
        VStack(alignment: .leading) {
            Text(state.spoken("Настройка Monsee", "Set up Monsee")).font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Picker("Язык / Language", selection: Binding(get: { state.spoken("ru", "en") }, set: {
                state.voiceLanguage = $0
                state.brainSettingsChanged()
            })) {
                Text("Русский").tag("ru")
                Text("English").tag("en")
            }.pickerStyle(.segmented)
            Form {
                permissionsSection
                Section {
                    MonseeModelStatus(russian: state.spoken("ru", "en") == "ru")
                    Text(state.spoken("Экран и голос обрабатываются на Mac. Для автоматического планирования GPT нужно отдельное согласие.",
                                      "Screen and voice processing runs on this Mac. Automatic GPT planning requires separate consent."))
                }
                SpeechRecognitionSection(state: state)
                Section {
                    Button(state.spoken("Проверить голос", "Test voice")) {
                        state.playTestReply(state.spoken("Monsee готов говорить.", "Monsee is ready to speak."))
                    }
                    LabeledContent(state.spoken("Удерживайте для записи", "Hold to talk")) {
                        ShortcutRecorder(current: state.companion.talk, others: [state.companion.stop, state.companion.open],
                                         clearable: false) { if let key = $0 { state.companion.talk = key } }
                    }
                    if let note = state.talkMovedNote { Text(note) }
                    Text(state.spoken("Чтобы остановить всё, дважды нажмите Escape.", "Press Escape twice to stop everything."))
                }
            }.formStyle(.grouped)
            HStack {
                Button(state.spoken("Стоп", "Stop")) { state.stop() }
                Spacer()
                Button(state.spoken("Готово", "Finish")) { completeSetup(finish) }
                Button(state.spoken("Готово и описать экран", "Finish and describe screen")) {
                    completeSetup(finish)
                    state.ask(state.spoken("Опиши экран", "Describe this screen"))
                }.disabled(helperPermissions?.screenRecordingWorks != true)
            }
        }.padding(24).frame(width: 610, height: 610)
    }

    private func completeSetup(_ finish: () -> Void) {
        state.testVoice?.stop()
        state.acceptDisclosure()
        state.onboarded = true
        state.onboardingResumeStep = nil
        finish()
    }

    private var preferences: some View {
        NavigationSplitView {
            List(Pane.visible, selection: $pane) { p in
                if MonseeApp.active {
                    Text(p.title).font(.system(size: 14, weight: pane == p ? .semibold : .regular)).tag(p)
                } else {
                    Label {
                        Text(p.title).font(T.body)
                    } icon: {
                        Image(systemName: p.icon.0).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(RoundedRectangle(cornerRadius: 5).fill(p.icon.1.opacity(0.85)))
                    }
                    .tag(p)
                }
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Group {
                switch pane ?? .general {
                case .general:
                    if state.localOnly { monseeGeneral } else { general }
                case .accessibility: accessibility
                case .models: models
                case .safety: safety
                case .privacy: privacy
                case .shortcuts: shortcuts
                case .voice:
                    if state.localOnly { monseeVoice } else { voice }
                case .performance: performance
                case .devices: devices
                case .about: about
                }
            }
            .formStyle(.grouped)
            .toggleStyle(CanopySwitch())
            .safeAreaInset(edge: .top, spacing: 0) {
                Text((pane ?? .general).title).font(T.title).foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 14)
            }
        }
        .tint(P.canopy)
        .frame(width: 700, height: 520)
    }

    private var monseeGeneral: some View {
        Form {
            Section(header: FormHeader(state.spoken("Управление", "Controls"))) {
                Text(state.spoken("Удерживайте \(state.companion.talk.display), чтобы говорить. Дважды нажмите Esc для остановки.",
                                  "Hold \(state.companion.talk.display) to talk. Press Escape twice to stop."))
                Picker(state.spoken("Темп действий", "Action speed"), selection: $state.speed) {
                    Text(state.spoken("Осторожно", "Careful")).tag(0.0)
                    Text(state.spoken("Обычно", "Normal")).tag(0.5)
                    Text(state.spoken("Быстро", "Fast")).tag(1.0)
                }
                Button(state.spoken("Повторить первую настройку", "Run setup again")) { state.runOnboarding() }
            }
            startupSection
            Section(header: FormHeader(state.spoken("Визуальные подсказки", "Visual cues"))) {
                Toggle(state.spoken("Показывать индикатор", "Show indicator"), isOn: $state.showBuddy)
                if state.showBuddy {
                    Toggle(state.spoken("Следовать за курсором", "Follow pointer"), isOn: $state.followCursor)
                }
                Toggle(state.spoken("Подсветка на экране", "On-screen annotations"), isOn: $state.drawingOn)
                if state.drawingOn {
                    Toggle(state.spoken("Включать подсветку в анализ", "Include annotations in analysis"), isOn: $state.drawingsVisible)
                }
                Picker(state.spoken("Скорость указателя", "Pointer speed"), selection: $state.cursorSpeed) {
                    Text(state.spoken("Медленно", "Slow")).tag(Theme.Buddy.Speed.slow)
                    Text(state.spoken("Обычно", "Normal")).tag(Theme.Buddy.Speed.normal)
                    Text(state.spoken("Быстро", "Fast")).tag(Theme.Buddy.Speed.fast)
                }
            }
        }
    }

    private var monseeVoice: some View {
        Form {
            Section(header: FormHeader(state.spoken("Голосовые команды", "Voice commands"))) {
                Picker(state.spoken("Микрофон", "Microphone"), selection: Binding(get: { state.companion.microphoneUID ?? "" },
                       set: { state.companion.microphoneUID = $0.isEmpty ? nil : $0 })) {
                    Text(state.spoken("Системный", "System default")).tag("")
                    ForEach(microphoneList) { Text($0.name).tag($0.uid) }
                    if let id = state.companion.microphoneUID, MicrophoneChoice.resolve(uid: id, in: microphoneList) == nil {
                        Text(state.spoken("Отключён", "Disconnected")).tag(id)
                    }
                }
                Picker(state.spoken("Язык", "Language"), selection: Binding(get: { state.voiceLanguage }, set: {
                    state.voiceLanguage = $0
                    state.brainSettingsChanged()
                })) {
                    ForEach(BrainLaunch.Voice.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
            }
            SpeechRecognitionSection(state: state)
            Section(header: FormHeader(state.spoken("Озвучивание", "Spoken replies"))) {
                Toggle(state.spoken("Читать ответы вслух", "Speak answers"), isOn: $state.voiceOn)
                if state.voiceOn {
                    if state.voiceEngine == .system {
                        Picker(state.spoken("Голос", "Voice"), selection: $state.voiceName) {
                            Text(state.spoken("Системный", "System default")).tag("")
                            ForEach(SystemSpeech.voices, id: \.id) { Text($0.name).tag($0.id) }
                        }
                    } else {
                        Text(state.spoken("Ирина для русского, Эми для английского", "Irina for Russian, Amy for English"))
                    }
                    LabeledContent(state.spoken("Темп", "Rate")) {
                        Slider(value: $state.voiceRate, in: 0...1).accessibilityLabel(state.spoken("Скорость речи", "Speech rate"))
                    }
                    LabeledContent(state.spoken("Громкость", "Volume")) {
                        Slider(value: $state.voiceVolume, in: 0...1).accessibilityLabel(state.spoken("Громкость речи", "Speech volume"))
                    }
                    Button(state.spoken("Прослушать пример", "Preview voice")) { state.playTestReply() }
                }
            }
        }
        .onAppear { microphoneList = state.microphones.inputDevices() }
    }

    var general: some View {
        Form {
            Section(header: FormHeader("Behaviour")) {
                if !state.localOnly {
                    LabeledContent("Input mode") {
                        ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent).frame(width: 320)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Speed").accessibilityHidden(true)
                        Spacer()
                        Text("Careful").font(T.caption).foregroundStyle(P.ink3)
                        Slider(value: $state.speed, in: 0...1, step: 0.5).frame(width: 150)
                            .accessibilityLabel("Speed")
                        Text("Fast").font(T.caption).foregroundStyle(P.ink3)
                    }
                    Text("Careful waits for the screen to settle after every step.").font(T.callout).foregroundStyle(P.ink2)
                }
                Toggle("Show the buddy", isOn: $state.showBuddy)
                Toggle("Follow my cursor when idle", isOn: $state.followCursor)
            }
            Section(header: FormHeader("Drawing on screen")) {
                Toggle(isOn: $state.drawingOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let \(MonseeApp.name) draw on my screen")
                        Text("Boxes, arrows, numbered steps, notes and written answers. Esc clears them; click one to dismiss it.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Toggle(isOn: $state.drawingsVisible) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let the model see its drawings")
                        Text("On: the drawings are in the screenshots, so the model can check where it drew. Private mode never includes them.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Picker("Pointer speed", selection: $state.cursorSpeed) {
                    Text("Slow").tag(Theme.Buddy.Speed.slow)
                    Text("Normal").tag(Theme.Buddy.Speed.normal)
                    Text("Fast").tag(Theme.Buddy.Speed.fast)
                }
                .pickerStyle(.segmented)
            }
            startupSection
            safetySection
            brainSection
            Section(header: FormHeader("Setup")) {
                LabeledContent("Onboarding") {
                    Button("Run onboarding again") { state.runOnboarding() }
                        .accessibilityHint("Opens the first-run setup from the start. Your settings and consent stay.")
                }
            }
        }
    }

    var safetySection: some View {
        Section(header: FormHeader(state.spoken("Безопасность", "Safety"))) {
            if state.localOnly {
                Text(state.spoken("Отправка, удаление, оплата и ввод пароля требуют подтверждения.",
                                  "Sending, deleting, paying and entering a password require confirmation."))
            } else {
                Toggle(isOn: $state.confirmRisky) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ask before sending, deleting, paying or entering a password")
                        Text("Off: \(MonseeApp.name) asks only before quitting an app or closing a window or tab.").font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
            Stepper(value: $state.countdown, in: 1...state.confirmationLimit) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(state.spoken("Время для подтверждения", "Confirmation timeout"))
                        Spacer()
                        Text(state.spoken("\(state.countdown) с", "\(state.countdown) s")).font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
                    }
                    Text(state.spoken("Без явного подтверждения команда не выполняется.",
                                      "Nothing happens without explicit approval.")).font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Toggle(isOn: $state.driveConsent) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow Drive mode")
                    Text("Drive uses your real mouse and keyboard. Press Esc twice to stop.").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            LabeledContent("Stop") { Text("Esc twice, always on").foregroundStyle(P.ink2) }
            VStack(alignment: .leading, spacing: 4) {
                Picker("Pointer tolerance", selection: $state.pointerTolerance) {
                    ForEach(PointerTolerance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(state.pointerTolerance.note + " Used in Drive and Dry-run.").font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    var brainSection: some View {
        Section(header: FormHeader(state.localOnly ? state.spoken("На этом Mac", "On this Mac") : "Brain")) {
            if state.localOnly {
                MonseeModelStatus(russian: state.spoken("ru", "en") == "ru")
                LabeledContent(state.spoken("Соединение", "Connection")) { statusDot }
                if case .unreachable = state.status { Button(state.spoken("Повторить", "Retry")) { state.connect() } }
                if let note = state.brainNote { Text(MonseeNotice.message(note, russian: state.spoken("да", "no") == "да")).font(T.callout).textSelection(.enabled) }
            } else {
                upstreamBrainSettings
            }
        }
    }

    @ViewBuilder private var upstreamBrainSettings: some View {
        LabeledContent("Brain") {
            HStack(spacing: 8) {
                statusDot
                TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 230)
                if case .unreachable = state.status { Button("Retry") { state.connect() } }
            }
        }
        if let note = state.brainNote {
            Text(note).font(T.callout).foregroundStyle(P.ink2).textSelection(.enabled)
        }
        Toggle(isOn: $state.autoStartBrain) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Start the brain automatically")
                Text("When nothing answers at a local brain URL, Freefall starts one with your model and keys.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
        LabeledContent("Provider and model") {
            HStack {
                Picker("", selection: Binding(get: { state.provider }, set: { name in
                    state.provider = name
                    state.model = ModelChoice.preselectedModel(provider: name)
                    state.brainSettingsChanged()
                })) {
                    ForEach(BrainLaunch.providers, id: \.name) { Text($0.name).tag($0.name) }
                }.labelsHidden().frame(width: 110)
                TextField("", text: $state.model).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 130)
                    .onSubmit { state.brainSettingsChanged() }
            }
        }
        ModelPicksNote(provider: state.provider, model: state.model)
        ChatGPTPlanRow(state: state)
    }

    var statusDot: some View {
        let (text, color): (String, Color) = {
            switch state.status {
            case .connected: return (state.localOnly ? state.spoken("Подключено", "Connected") : "Connected", P.landed)
            case .connecting: return (state.localOnly ? state.spoken("Подключение…", "Connecting") : "Connecting", P.hold)
            case .unreachable: return (state.localOnly ? state.spoken("Помощник недоступен", "Not reachable") : "Not reachable", P.cutaway)
            case .off: return (state.localOnly ? state.spoken("Нет подключения", "Not connected") : "Not connected", P.ink3)
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(text).font(T.caption).foregroundStyle(P.ink2)
        }
    }

    @ViewState var keyDraft = KeychainDraft()
    @ViewState var keyAccount = "OPENAI_API_KEY"

    var models: some View {
        Form {
            if state.localOnly {
                Section(header: FormHeader("Monsee Premium")) {
                    Toggle("Monsee Premium", isOn: $state.premiumEnabled)
                    if state.premiumEnabled {
                        Toggle(state.spoken("Автоматическое планирование с GPT", "Automatic planning with GPT"),
                               isOn: Binding(get: { state.automaticPlanning }, set: { enable in
                            if enable { askHybridConsent = true }
                            else { state.setAutomaticPlanning(false) }
                        }))
                        .alert(state.spoken("Разрешить помощь GPT?", "Allow GPT assistance?"), isPresented: $askHybridConsent) {
                            Button(state.spoken("Отмена", "Cancel"), role: .cancel) {}
                            Button(state.spoken("Разрешить", "Allow")) { state.setAutomaticPlanning(true) }
                        } message: {
                            Text(state.spoken("Для сложных задач Monsee может автоматически отправить через Codex снимок текущей области захвата, видимый текст, элементы интерфейса, текст команды и ход её выполнения. На снимке могут быть личные данные. Сырой звук, файлы и история других задач не отправляются. Действуют лимиты ChatGPT. Разрешение можно отозвать здесь.",
                                              "For complex tasks Monsee can automatically send Codex a screenshot of the current capture area, visible text, interface elements, the command text and task progress. The screenshot may show personal data. Raw audio, files and other task history are not sent. ChatGPT plan limits apply. Revoke here at any time."))
                        }
                        Text(state.automaticPlanning
                             ? state.spoken("GPT видит контекст сложной задачи и выбирает шаги. Monsee выполняет их на Mac.", "GPT sees the context of a complex task and chooses steps. Monsee carries them out on the Mac.")
                             : state.spoken("Только по запросу «Совет GPT» и после подтверждения.", "Only with Ask GPT and your confirmation."))
                            .font(T.callout).foregroundStyle(P.ink2)
                    } else {
                        Text(state.spoken("Только локальная модель.", "Local model only."))
                    }
                }
            }
            brainSection
            if !state.localOnly { apiKeysSection }
        }
    }

    var accessibility: some View {
        Form {
            Section(header: FormHeader(state.spoken("Обратная связь", "Feedback"))) {
                Toggle(state.spoken("Читать ответы вслух", "Speak replies"), isOn: $state.voiceOn)
                Text(state.spoken("Дважды нажмите Esc для остановки. При подтверждении сначала выбрана отмена.",
                                  "Press Escape twice to stop. Cancel receives focus first when confirming."))
            }
            safetySection
        }
    }

    var performance: some View {
        Form {
            Section(header: FormHeader(state.spoken("Локальная обработка", "Local processing"))) {
                LabeledContent("Model") { Text(MonseeApp.model).font(T.mono) }
                Text(state.localOnly
                     ? "Описание смотрит весь текущий экран и коротко говорит, что на нём."
                     : "Describe screen looks at the current window and speaks the full description.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    var devices: some View {
        Form {
            Section(header: FormHeader(state.spoken("Устройства", "Hardware"))) {
                if state.localOnly {
                    LabeledContent(state.spoken("Контроллер Arduino", "Arduino controller")) {
                        Text(hardwareStatus)
                    }
                    Text(state.spoken("S4 — описание, S8 — запись, S12 — повтор, S16 — стоп.",
                                      "S4 describes, S8 records, S12 repeats, S16 stops."))
                        .font(T.callout).foregroundStyle(P.ink2)
                } else {
                    Text("No hardware device is connected. Commands still come from the keyboard, voice and the menu bar.")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
        }
    }

    private var hardwareStatus: String {
        switch state.hardwareStatus {
        case .connected: return state.spoken("Подключён", "Connected")
        case .disconnected: return state.spoken("Не подключён", "Disconnected")
        case .unavailable: return state.spoken("Порт недоступен", "Port unavailable")
        case .multipleDevices: return state.spoken("Найдено несколько контроллеров", "Multiple controllers found")
        }
    }

    private var apiKeysSection: some View {
        Section(header: FormHeader("API keys")) {
            Picker("Key", selection: $keyAccount) {
                ForEach(BrainLaunch.keyAccounts, id: \.self) { Text($0).font(T.mono) }
            }
            .onChange(of: keyAccount) { _, _ in
                keyDraft = KeychainDraft()
            }
            if KeychainStore.has(account: keyAccount) && !keyDraft.replacing {
                LabeledContent("Saved in Keychain") {
                    Button("Replace") { keyDraft.beginReplacement() }
                }
            } else {
                HStack {
                    SecureField("Paste the key", text: $keyDraft.value)
                    Button("Save") {
                        if keyDraft.save(using: { KeychainStore.save($0, account: keyAccount) }) {
                            state.keySaved(account: keyAccount)
                        }
                    }.disabled(!keyDraft.canSave)
                }
            }
            if keyDraft.saveFailed { Text("Could not save to Keychain. Try again.").foregroundStyle(.red) }
            Text("Keys stay in your login Keychain. Freefall hands the selected model's key (and the OpenAI key, for voice) only to the brain it starts on this Mac, as that process's environment: never over the network, never to files or logs. Saving a key or changing the model restarts that brain. A brain you start yourself, or a remote one, uses its own environment.")
                .font(T.callout).foregroundStyle(P.ink2)
        }
    }

    var safety: some View { Form { safetySection } }

    private var permissionsSection: some View {
            Section(header: FormHeader(state.spoken("Настройка с помощником", "Setup with a helper"))) {
                let granted = helperPermissions ?? state.currentPermissions()
                Text(state.spoken(
                    "Помощник может один раз выдать необходимые разрешения для голосового управления. macOS сохраняет выданный доступ для этой сборки Monsee.",
                    "A helper can grant the permissions for voice control once. macOS keeps the grants for this build of Monsee."
                )).font(T.callout)
                permissionRow(state.spoken("Микрофон", "Microphone"), mic.status == .authorized) {
                    Task {
                        await mic.resolve { PermissionsModel.open("Privacy_Microphone") }
                        refreshHelperPermissions()
                    }
                }
                .disabled(mic.requesting)
                permissionRow(state.spoken("Запись экрана", "Screen Recording"), granted.screenRecordingWorks) {
                    PermissionsModel.open("Privacy_ScreenCapture")
                }
                permissionRow(state.spoken("Управление Mac", "Control your Mac"), granted.accessibility) {
                    PermissionsModel.open("Privacy_Accessibility")
                }
                if let note = ControlPermission.note() {
                    Text(note).font(T.callout).foregroundStyle(P.ink2)
                }
                if let stale = InputReadiness.staleGrantNote(granted) {
                    Text(stale).font(T.callout).foregroundStyle(P.ink2)
                }
                Button(state.spoken("Открыть «Файлы и папки»", "Open Files and Folders")) {
                    PermissionsModel.open("Privacy_FilesAndFolders")
                }
                Button(state.spoken("Проверить разрешения", "Check permissions"), action: refreshHelperPermissions)
            }
            .onAppear { refreshHelperPermissions() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshHelperPermissions()
            }
    }

    var privacy: some View {
        Form {
            permissionsSection
            Section(header: FormHeader(state.spoken("Область анализа", "Capture area"))) {
                Picker(state.spoken("Анализировать", "Capture"), selection: $state.captureMode) {
                    Text(state.spoken("Весь экран", "Whole screen")).tag(CaptureMode.screen)
                    Text(state.spoken("Одно приложение", "One application")).tag(CaptureMode.app)
                }
                if state.captureMode == .app {
                    Picker(state.spoken("Приложение для анализа", "App to share"), selection: $state.privateApp) {
                        Text(state.spoken("Выберите приложение", "Pick an app")).tag("")
                        ForEach(Self.appChoices(state.privateApp), id: \.self) { Text($0).tag($0) }
                    }
                }
                Text(state.sendingText + ".").font(T.callout).foregroundStyle(P.ink2)
                if state.localOnly {
                    Text(state.captureMode == .screen
                         ? state.spoken("Monsee анализирует видимый экран на этом Mac.", "Monsee analyzes the visible screen on this Mac.")
                         : state.spoken("Monsee анализирует только выбранное приложение на этом Mac.", "Monsee analyzes only the selected app on this Mac."))
                        .font(T.callout).foregroundStyle(P.ink2)
                } else {
                    Text(state.captureMode == .screen
                         ? "Every window on the display you are using streams to the model while \(MonseeApp.name) runs, plus your voice and the text of the app you are using."
                         : "Only that app's windows are sent; everything else is blacked out, and \(MonseeApp.name) reads and acts in that app only.")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
                if state.companion.memoryEnabled {
                    Text(state.shownRecipients.isEmpty ? Disclosure.memoryLocal : Disclosure.memorySent)
                        .font(T.callout).foregroundStyle(P.ink2)
                }
                if appNotes.answer.enabled, !appNotes.answer.apps.isEmpty {
                    Text(Disclosure.appNotesLine(recipient: state.notesRecipient))
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Section(header: FormHeader("What the model sees")) {
                Toggle("Let the model see \(MonseeApp.name)", isOn: $state.letModelSeeFreefall)
                Text(state.spoken("Если выключено, интерфейс Monsee скрыт от модели.", "When off, Monsee controls are hidden from screen capture.")).font(T.callout).foregroundStyle(P.ink2)
            }
            memorySection
            appNotesSection

        }
    }

    /// Running apps for the Private mode picker, keeping the saved one listed.
    static func appChoices(_ saved: String) -> [String] {
        var apps = AppState.shareableApps()
        if !saved.isEmpty, !apps.contains(saved) { apps.insert(saved, at: 0) }
        return apps
    }

    private func refreshHelperPermissions() {
        mic.refresh()
        helperPermissions = state.currentPermissions()
    }

    func permissionRow(_ name: String, _ ok: Bool, action: @escaping () -> Void) -> some View {
        LabeledContent(name) {
            HStack {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? P.landed : P.ink3)
                    .accessibilityHidden(true)
                Text(ok ? state.spoken("Доступ есть", "Granted") : state.spoken("Нужен доступ", "Access needed"))
                Button(state.spoken("Настроить", "Configure"), action: action)
                    .accessibilityLabel(state.spoken("Настроить доступ", "Configure access") + " — " + name)
            }
        }
    }

    var shortcuts: some View {
        Form {
            Section(header: FormHeader(state.spoken("Клавиши", "Keys"))) {
                LabeledContent(state.spoken("Удерживать для записи", "Push to talk (hold)")) {
                    ShortcutRecorder(current: state.companion.talk, others: [state.companion.stop, state.companion.open],
                                     clearable: false) { s in
                        if let s { state.companion.talk = s }
                    }
                }
                LabeledContent(state.spoken("Открыть окно команд", "Open the command box")) {
                    ShortcutRecorder(current: state.companion.open, others: [state.companion.talk, state.companion.stop],
                                     clearable: true) { s in
                        state.companion.open = s
                    }
                }
                if let note = state.openShortcutNote { Text(note).font(T.callout).foregroundStyle(P.cutaway) }
                LabeledContent(state.spoken("Остановить всё", "Stop everything")) { Keycap(text: "Esc Esc") }
                LabeledContent(state.spoken("Дополнительная остановка", "Also stop with")) {
                    ShortcutRecorder(current: state.companion.stop, others: [state.companion.talk, state.companion.open],
                                     clearable: true) { s in
                        state.companion.stop = s
                    }
                }
                LabeledContent("Confirm / cancel") { HStack { Keycap(text: "Return"); Keycap(text: "Esc") } }
                if let note = state.shortcutNote { Text(note).font(T.callout).foregroundStyle(P.cutaway) }
                Text("Esc twice always stops everything and cannot be changed. Shortcuts macOS already uses (Spotlight, screenshots, app switching and others) are refused.")
                    .font(T.callout).foregroundStyle(P.ink2)
                if state.companion.talk != .defaultTalk {
                    Button("Restore ⌃Space") { state.companion.talk = .defaultTalk }.buttonStyle(LinkButton())
                }
            }
        }
    }

    @ViewState var microphoneList: [AudioInputDevice] = []

    var voice: some View {
        Form {
            Section(header: FormHeader("Voice")) {
                Picker("Microphone", selection: Binding(get: { state.companion.microphoneUID ?? "" },
                                                        set: { state.companion.microphoneUID = $0.isEmpty ? nil : $0 })) {
                    Text("System default").tag("")
                    ForEach(microphoneList) { Text($0.name).tag($0.uid) }
                    if let uid = state.companion.microphoneUID, MicrophoneChoice.resolve(uid: uid, in: microphoneList) == nil {
                        Text("Not connected (system default)").tag(uid)
                    }
                }
                LabeledContent("Format") { Text("24 kHz mono, 40 ms chunks").font(T.mono).foregroundStyle(P.ink2) }
                Text("The microphone opens while you hold the talk keys, and stays open while Live is on. A chosen microphone that is unplugged falls back to the system default.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            Section(header: FormHeader("Speech to text")) {
                Toggle(isOn: Binding(get: { state.voiceLocal }, set: { on in state.setVoiceLocal(on) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Voice stays on this Mac")
                        Text("Your speech is turned into text by a Whisper server on this Mac (\(BrainLaunch.Voice.localURL)), never sent to a cloud service. The text of your request still goes to the model you picked. Live mode stays off while this is on, because it streams your voice to its model. Set up the server once: the README section Voice that stays on your Mac.")
                            .font(T.callout).foregroundStyle(P.ink2)
                        if let m = LocalSpeechModel.named(state.speechModel) {
                            // The model wins over this switch, so off here does not mean Live can start.
                            Text("\(m.name) is picked below, in Speech recognition. Live mode stays off while it is, even with this switch off.")
                                .font(T.callout).foregroundStyle(P.ink2)
                        }
                    }
                }
                .disabled(state.localOnly)
                Picker("Language", selection: Binding(get: { state.voiceLanguage }, set: { code in
                    state.voiceLanguage = code
                    state.brainSettingsChanged()
                })) {
                    ForEach(BrainLaunch.Voice.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                Text("The language you speak. It goes to speech to text and tells the model how to read your request. Applies to the brain \(MonseeApp.name) starts.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            SpeechRecognitionSection(state: state)
            Section(header: FormHeader("Spoken replies")) {
                Toggle(isOn: $state.voiceOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Speak replies")
                        Text(state.localOnly
                             ? "On by default. Answers are written on screen and spoken."
                             : "Off by default. Answers are always written on screen; this reads them out loud too.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Picker("Voice engine", selection: $state.voiceEngine) {
                    if PiperSpeech.available { Text("Neural voice").tag(SpeechSettings.Engine.piper) }
                    Text("On this Mac").tag(SpeechSettings.Engine.system)
                    if !state.localOnly { Text("OpenAI (cloud)").tag(SpeechSettings.Engine.openai) }
                }
                .disabled(!state.voiceOn || state.localOnly)
                .onChange(of: state.voiceEngine) { _, _ in state.voiceName = "" }
                Picker("Voice", selection: $state.voiceName) {
                    Text("Default").tag("")
                    if state.voiceEngine == .system {
                        ForEach(SystemSpeech.voices, id: \.id) { v in Text(v.name).tag(v.id) }
                    } else if state.voiceEngine == .openai {
                        ForEach(SpeechSettings.cloudVoices, id: \.self) { Text($0.capitalized).tag($0) }
                    } else {
                        Text("Irina for Russian, Amy for English").tag("")
                    }
                }
                .disabled(!state.voiceOn)
                HStack {
                    Text("Rate").accessibilityHidden(true)
                    Spacer()
                    Text("Slow").font(T.caption).foregroundStyle(P.ink3)
                    Slider(value: $state.voiceRate, in: 0...1).frame(width: 150)
                        .accessibilityLabel("Speech rate")
                    Text("Fast").font(T.caption).foregroundStyle(P.ink3)
                }
                .disabled(!state.voiceOn)
                HStack {
                    Text("Volume").accessibilityHidden(true)
                    Spacer()
                    Text("Quiet").font(T.caption).foregroundStyle(P.ink3)
                    Slider(value: $state.voiceVolume, in: 0...1).frame(width: 150)
                        .accessibilityLabel("Speech volume")
                    Text("Loud").font(T.caption).foregroundStyle(P.ink3)
                }
                .disabled(!state.voiceOn)
                LabeledContent("Test") {
                    Button("Play a test reply") { state.playTestReply() }
                        .accessibilityHint("Speaks one sample line in the chosen voice. No microphone needed.")
                }
                .disabled(!state.voiceOn)
                Text(state.voiceEngine != .openai
                     ? "Spoken on this Mac: no key, nothing leaves your computer. The talk keys or Esc stop it at once."
                     : (KeychainStore.has(account: "OPENAI_API_KEY")
                        ? "Each reply's text goes to OpenAI with your OpenAI key and plays as it streams. The talk keys or Esc stop it at once."
                        : "Needs an OpenAI key (Settings > Models). Until then replies are spoken on this Mac."))
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
        .onAppear { microphoneList = state.microphones.inputDevices() }
    }

    @ViewState var launchAtLogin = false
    @ViewState var launchNote: String?

    var startupSection: some View {
        Section(header: FormHeader(state.spoken("Запуск", "Startup"))) {
            Toggle(state.spoken("Открывать при входе", "Open \(MonseeApp.name) at login"), isOn: Binding(get: { launchAtLogin }, set: { on in
                state.loginItem.set(on)
                launchAtLogin = state.loginItem.isOn
                launchNote = state.loginItem.note
            }))
            if let launchNote { Text(launchNote).font(T.callout).foregroundStyle(P.ink2) }
            if !state.localOnly {
                Toggle(isOn: $state.updateDaily) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Check for updates once a day")
                        Text("Asks GitHub for a newer signed release and only tells you; nothing downloads without your OK. Off: \(MonseeApp.name) checks only when you pick Check for Updates in the menu-bar icon's right-click menu.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
        }
        .onAppear {
            launchAtLogin = state.loginItem.isOn
            launchNote = state.loginItem.note
        }
    }

    @ViewState var memoryContents = MemoryStore.Contents()

    var memorySection: some View {
        Section(header: FormHeader("Memory")) {
            Toggle(isOn: $state.companion.memoryEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    if state.localOnly {
                        Text(state.spoken("Запоминать мои предпочтения", "Remember my preferences"))
                        Text(state.spoken("Предпочтения хранятся на Mac. Контекст текущего разговора хранится отдельно до конца сессии или команды «Забудь разговор».",
                                          "Preferences stay on this Mac. Conversation context ends with the session or when you say Forget this conversation."))
                            .font(T.callout).foregroundStyle(P.ink2)
                    } else {
                        Text("Remember my recent tasks and preferences")
                        Text("Kept only on this Mac in ~/.freefall/memory.json (readable by you alone). A short summary goes to the model you picked with each request, so it plans with your context. Nothing else leaves the Mac.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
            if state.localOnly {
                Toggle(state.spoken("Инициативные подсказки", "Proactive suggestions"), isOn: $state.proactiveSuggestions)
                Toggle(isOn: $state.rememberInterfaceRoutes) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.spoken("Запоминать кнопки панелей", "Remember toolbar buttons"))
                        Text(state.spoken("Повторите действие командой «Повтори кнопку панели» и назовите кнопку.",
                                          "Say Repeat toolbar button followed by the button’s name."))
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Toggle(isOn: $state.observationEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.spoken("Наблюдать за экраном", "Watch the screen"))
                        Text(state.spoken("Один раз сообщить о завершённой загрузке, ошибке или новом сообщении.",
                                          "Mention a finished download, an error, or a new message once."))
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
            if memoryContents.isEmpty {
                Text("Nothing remembered yet.").font(T.callout).foregroundStyle(P.ink3)
            } else {
                if state.localOnly, let count = memoryContents.interfaceRoutes?.count, count > 0 {
                    LabeledContent(state.spoken("Маршруты панелей", "Toolbar routes")) { Text(count.formatted()) }
                }
                if state.localOnly {
                    ForEach(memoryContents.scenarios ?? [], id: \.key) { item in
                        LabeledContent(state.spoken("Сценарий", "Routine")) { Text(item.name) }
                    }
                }
                ForEach(memoryContents.preferences) { e in
                    LabeledContent("Preference") { Text(e.text).font(T.callout).lineLimit(2).textSelection(.enabled) }
                }
                ForEach(memoryContents.tasks) { e in
                    LabeledContent("Task") { Text(e.text).font(T.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                }
            }
            Button("Clear memory") {
                state.clearMemory()
                memoryContents = state.memory.load()
            }
            .disabled(memoryContents.isEmpty)
        }
        .onAppear { memoryContents = state.memory.load() }
    }

    /// Per-app notes (#143): the brain keeps them and sends an app's notes
    /// only while that app is the one Freefall works in or the one in front.
    var appNotesSection: some View {
        Section(header: FormHeader("Notes for one app")) {
            Text("Instructions the model follows in one app only, such as how to sign emails in your mail app. An app's notes are sent only with requests while that app is the one \(MonseeApp.name) works in or the one in front, never for other apps. They never turn confirmations off.")
                .font(T.callout).foregroundStyle(P.ink2)
            Text(Disclosure.appNotesLine(recipient: state.notesRecipient)).font(T.callout).foregroundStyle(P.ink2)
            if !appNotes.answer.enabled {
                Text("Notes are off in the brain's config (app_notes = false), so none are sent.")
                    .font(T.callout).foregroundStyle(P.ink3)
            }
            ForEach(appNotes.answer.appNames, id: \.self) { app in
                LabeledContent(app) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            // Keyed by position, never by the text: two equal notes
                            // would make SwiftUI log a fault that quotes them.
                            ForEach(Array((appNotes.answer.apps[app] ?? []).enumerated()), id: \.offset) { _, line in
                                Text(line).font(T.callout).lineLimit(2).textSelection(.enabled)
                            }
                        }
                        Button("Remove") { removeNotesApp = app }
                            .disabled(appNotes.working)
                    }
                }
            }
            Picker("App", selection: $noteApp) {
                Text("Choose a running app").tag("")
                ForEach(appNotes.choices, id: \.self) { Text($0).tag($0) }
            }
            TextField("Note", text: $noteText, prompt: Text("One line, up to 200 characters"))
            Button("Add note") {
                appNotes.add(app: noteApp, note: noteText) { ok in if ok { noteText = "" } }
            }
            .disabled(appNotes.working || noteApp.isEmpty || noteText.trimmingCharacters(in: .whitespaces).isEmpty)
            if let why = appNotes.error { Text(why).font(T.callout).foregroundStyle(.red) }
        }
        .confirmationDialog(
            "Remove all notes for \(removeNotesApp ?? "this app")?",
            isPresented: Binding(get: { removeNotesApp != nil }, set: { if !$0 { removeNotesApp = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove all notes", role: .destructive) {
                if let app = removeNotesApp { appNotes.remove(app: app) }
                removeNotesApp = nil
            }
            Button("Cancel", role: .cancel) { removeNotesApp = nil }
        } message: {
            Text("Every note for this app is deleted. This cannot be undone.")
        }
        .onAppear {
            appNotes.refreshChoices()
            appNotes.refresh()
        }
    }

    var about: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    BrandMark(size: 36)
                    VStack(alignment: .leading) {
                        Text(MonseeApp.name).font(T.title)
                        Text(state.localOnly
                             ? "Версия 2.0 MVP. Экран и голос остаются на этом Mac."
                             : "Version \(Freefall.version). Open source, model-agnostic.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
            Section(header: FormHeader("Something not working?")) {
                HStack {
                    Button("Copy a report") { reportNote = state.pasteboard.write(state.diagnosticReport()) ? "Copied" : "Could not copy" }
                    if let reportNote { Text(reportNote).font(T.caption).foregroundStyle(P.ink2) }
                }
                Text(DiagnosticReport.contents).font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }
}
