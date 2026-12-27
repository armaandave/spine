import SwiftUI

struct GameProgressFields: View {
    @Binding var draft: GameProgressDraft
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Hours played", text: hours, unit: "h")
                .keyboardType(.numberPad)
            field("Percent complete", text: $draft.percentage, unit: "%")
                .keyboardType(.decimalPad)
            Text("Leave either blank if you don't know.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .focused($focused)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focused = false }
            }
        }
    }

    /// Whole hours only: typing hours drops any minutes left over from an import.
    private var hours: Binding<String> {
        Binding(get: { draft.hours }, set: { draft.hours = $0; draft.minutes = "" })
    }

    private func field(_ title: String, text: Binding<String>, unit: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("–", text: text)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 90)
                .accessibilityLabel(title)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}

struct GamePlaythroughEditor: View {
    @Environment(\.dismiss) private var dismiss
    let playthrough: GamePlaythroughState
    let onSave: (GamePlaythroughWriteRequest) async -> Bool
    let onAction: (String) -> Void
    let onDelete: () -> Void
    let onFinish: () -> Void
    let errorMessage: () -> String?
    @State private var draft: GameProgressDraft
    private let initialDraft: GameProgressDraft
    @State private var startDate: Date
    @State private var endDate: Date
    @State private var hasStartDate: Bool
    @State private var saving = false
    @State private var isClosing = false
    @State private var error: String?
    @State private var confirmation: String?

    init(playthrough: GamePlaythroughState, onSave: @escaping (GamePlaythroughWriteRequest) async -> Bool,
         onAction: @escaping (String) -> Void, onDelete: @escaping () -> Void,
         onFinish: @escaping () -> Void, errorMessage: @escaping () -> String?) {
        self.playthrough = playthrough
        self.onSave = onSave
        self.onAction = onAction
        self.onDelete = onDelete
        self.onFinish = onFinish
        self.errorMessage = errorMessage
        let draft = GameProgressDraft(totalMinutes: playthrough.totalMinutes, percentage: playthrough.completion)
        initialDraft = draft
        _draft = State(initialValue: draft)
        _startDate = State(initialValue: CalendarDateCodec.date(from: playthrough.startDate) ?? Date())
        _endDate = State(initialValue: CalendarDateCodec.date(from: playthrough.endDate) ?? Date())
        _hasStartDate = State(initialValue: playthrough.startDate != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Progress") { GameProgressFields(draft: $draft) }
                Section("Playthrough dates") {
                    if playthrough.origin != "live" { Toggle("Known start date", isOn: $hasStartDate) }
                    if hasStartDate { DatePicker("Started", selection: $startDate, in: ...Date(), displayedComponents: .date) }
                    if playthrough.status == "Dropped" {
                        DatePicker("Dropped", selection: $endDate, in: ...Date(), displayedComponents: .date)
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if playthrough.isUnfinished {
                    Section("Status") {
                        Button(playthrough.status == "Paused" ? "Resume" : "Pause") {
                            choose { onAction(playthrough.status == "Paused" ? "resume" : "pause") }
                        }
                        Button("Finish", action: onFinish)
                        Button("Drop", role: .destructive) { confirmation = "drop" }
                    }
                    .disabled(saving)
                    Section {
                        Button("Restart from Beginning") { confirmation = "restart" }
                        Button("Delete Playthrough", role: .destructive) { confirmation = "delete" }
                    }
                    .disabled(saving)
                } else if playthrough.status == "Dropped" {
                    Section { Button("Delete Playthrough", role: .destructive) { confirmation = "delete" } }
                        .disabled(saving)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Edit Playthrough")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            let start = hasStartDate ? CalendarDateCodec.string(from: startDate) : nil
                            let end = playthrough.status == "Dropped" ? CalendarDateCodec.string(from: endDate) : nil
                            var request = try draft.request(comparedTo: initialDraft,
                                startDate: start == playthrough.startDate ? nil : start,
                                endDate: end == playthrough.endDate ? nil : end)
                            request.includesStartDate = start != playthrough.startDate
                            run { await onSave(request) }
                        } catch { self.error = error.localizedDescription }
                    }.disabled(saving)
                }
            }
            .overlay { if saving { ProgressView() } }
            .confirmationDialog(confirmationTitle, isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible) {
                Button(confirmation == "restart" ? "Restart" : confirmation == "delete" ? "Delete Playthrough" : "Drop", role: .destructive) {
                    let action = confirmation ?? ""
                    confirmation = nil
                    choose { action == "delete" ? onDelete() : onAction(action) }
                }
                Button("Cancel", role: .cancel) { confirmation = nil }
            } message: { Text(confirmationMessage) }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(saving)
    }

    private var confirmationTitle: String {
        switch confirmation {
        case "restart": "Restart from Beginning?"
        case "delete": "Delete this playthrough?"
        default: "Drop this playthrough?"
        }
    }
    private var confirmationMessage: String {
        switch confirmation {
        case "restart": "The previous attempt and its progress will remain in history as Dropped."
        case "delete": "This deletes this attempt and all its progress. Earlier attempts and logs stay unchanged."
        default: "Your progress will be kept in history."
        }
    }
    /// Status changes apply behind the sheet, so it closes on the tap. A second tap while it slides away is ignored.
    private func choose(_ choice: () -> Void) {
        guard !saving, !isClosing else { return }
        isClosing = true
        choice()
        dismiss()
    }

    private func run(_ operation: @escaping () async -> Bool) {
        guard !saving, !isClosing else { return }
        saving = true
        error = nil
        Task {
            if await operation() { dismiss() }
            else { error = errorMessage() ?? "Could not save. Try again." }
            saving = false
        }
    }
}

/// Sizes a sheet to its list's rows, so it opens with no empty space and has no taller
/// height to drag into. Apply it to the List inside the sheet. While the sheet sits on the
/// keyboard (`aboveKeyboard`) it leaves out the home indicator's inset, which the keyboard covers.
struct FitsSheetToContent: ViewModifier {
    private struct Measure: Equatable {
        let rows: CGFloat
        let bar: CGFloat
        let bottom: CGFloat
    }

    var aboveKeyboard = false
    @State private var rows: CGFloat = 0
    @State private var bar: CGFloat = 0
    @State private var bottom: CGFloat = 0

    /// A grouped list ends with about 40 pt of its own space under the last row. A sheet on the number pad leaves most
    /// of it out, so the last row sits a comfortable distance above the keys instead of a band of nothing; the form
    /// reaches under the pad, so nothing scrolls.
    static let aboveKeyboardSlack: CGFloat = 28

    /// A list measured before its first layout reads zero; sizing the sheet to that would leave it no room to lay
    /// out, so it would never measure again.
    private var height: CGFloat {
        guard rows > 0 else { return 320 }
        return aboveKeyboard ? max(rows + bar - Self.aboveKeyboardSlack, 1) : rows + bar + bottom
    }

    func body(content: Content) -> some View {
        content
            .listSectionSpacing(.compact)
            .onScrollGeometryChange(for: Measure.self) { geometry in
                Measure(
                    rows: geometry.contentSize.height,
                    bar: geometry.contentInsets.top,
                    bottom: geometry.contentInsets.bottom
                )
            } action: { _, measure in
                rows = measure.rows
                // While the keyboard rises the bar's inset reads zero for a moment, and the bar never shrinks.
                bar = max(bar, measure.bar)
                bottom = measure.bottom
            }
            .presentationDetents([.height(height)])
    }
}

extension View {
    func fitsSheetToContent(aboveKeyboard: Bool = false) -> some View {
        modifier(FitsSheetToContent(aboveKeyboard: aboveKeyboard))
    }
}

struct GameActionSheet: View {
    /// What the sheet showed when a choice was made. The rows keep it while the sheet slides away, so neither
    /// they nor the detent change under the finger, and a second tap is ignored.
    private struct Snapshot {
        let status: String?
        let game: GameTrackingState?
    }

    let status: String?
    let game: GameTrackingState?
    let onAction: (MediaDetailQuickAction) -> Void
    let onLog: () -> Void
    let onProgress: () -> Void
    let onRemove: () -> Void
    @State private var committed: Snapshot?
    @State private var confirmDrop = false
    @State private var confirmRemove = false

    private var shown: Snapshot { committed ?? Snapshot(status: status, game: game) }

    var body: some View {
        let menu = GameMenu(status: shown.status, game: shown.game)
        NavigationStack {
            List {
                Section {
                    ForEach(menu.rows) { row in
                        Button { perform(row.command) } label: {
                            HStack {
                                Label(row.title, systemImage: row.systemImage)
                                if row.isSelected {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .accessibilityLabel("Current")
                                }
                            }
                        }
                        .disabled(row.isSelected)
                    }
                } footer: {
                    if !menu.offersRemoval { notesFooter(menu.notes) }
                }
                if menu.offersRemoval {
                    Section {
                        Button("Remove from Library", systemImage: "trash", role: .destructive) { confirmRemove = true }
                    } footer: {
                        notesFooter(menu.notes)
                    }
                }
            }
            .fitsSheetToContent()
            .navigationTitle("Track this game")
            .navigationSubtitle(menu.shelf)
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Drop this playthrough?", isPresented: $confirmDrop, titleVisibility: .visible) {
                Button("Drop", role: .destructive) { commit { onAction(.stopped) } }
            } message: { Text("Your progress will be kept in history.") }
            .confirmationDialog("Remove from Library?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { commit(onRemove) }
            } message: { Text("This clears current rating and heart. Custom lists stay unchanged.") }
        }.preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func notesFooter(_ notes: [String]) -> some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(notes, id: \.self) { Text($0) }
            }
        }
    }

    private func perform(_ command: GameMenu.Row.Command) {
        switch command {
        case .planning: commit { onAction(.planning) }
        case .playing, .resume: commit { onAction(.currently) }
        case .paused: commit { onAction(.paused) }
        case .dropped(asks: true): confirmDrop = true
        case .dropped(asks: false): commit { onAction(.stopped) }
        case .log: commit(onLog)
        case .updateProgress: commit(onProgress)
        }
    }

    private func commit(_ choice: () -> Void) {
        guard committed == nil else { return }
        committed = Snapshot(status: status, game: game)
        choice()
    }
}

/// What −1h and +1h on a game's hours do: one hour from the number typed, else from the last saved hours, never below
/// nothing and never past what the field holds (five digits).
nonisolated enum GameHoursStep {
    static let maximum = 99_999

    static func hours(typed: Int?, last: Int?, change: Int) -> Int {
        min(max((typed ?? last ?? 0) + change, 0), maximum)
    }
}

/// Update Progress for a game, laid out like the book's sheet (`ProgressSheetForm`): hours played or percent
/// complete against the last saved value, and Finished Playing. Pause, Edit Dates, Drop, Restart and Delete sit in ⋯.
struct GameProgressSheet: View {
    private enum PendingAction: Identifiable {
        case drop, restart, delete
        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    let title: String
    let ref: MediaRef
    /// The poster whose primary color marks today's part.
    let poster: ProgressSheetPoster
    let playthrough: GamePlaythroughState
    let onSave: (GamePlaythroughWriteRequest) async -> Bool
    let onAction: (String) -> Void
    let onDelete: () -> Void
    let onFinish: () -> Void
    let onEditDates: () -> Void
    let errorMessage: () -> String?
    @State private var mode: GameProgressMode
    @State private var input = ""
    @State private var saving = false
    @State private var isClosing = false
    @State private var error: String?
    @State private var pending: PendingAction?
    /// The day this save is on, today until the date row says otherwise.
    @State private var date = Date()
    /// What the game had today before the save that is on its way, in the unit it is counted in. Home's tile moves with
    /// the write, so the lit part keeps this until the sheet has gone.
    @State private var todayBeforeSave: Decimal?
    /// What's written with this save, and whether it spoils.
    @State private var note = ProgressNote()
    /// Counts taps on −1h and +1h, for their haptic.
    @State private var hourSteps = 0
    /// The poster's colors when the server sent none, counted on this phone.
    @State private var countedColors: [PosterSwatch]?
    @Environment(\.progressSheetTodayPart) private var todayPart
    @Environment(\.colorSchemeContrast) private var contrast

    init(title: String, ref: MediaRef, poster: ProgressSheetPoster, playthrough: GamePlaythroughState,
         onSave: @escaping (GamePlaythroughWriteRequest) async -> Bool, onAction: @escaping (String) -> Void,
         onDelete: @escaping () -> Void, onFinish: @escaping () -> Void, onEditDates: @escaping () -> Void,
         errorMessage: @escaping () -> String?) {
        self.title = title
        self.ref = ref
        self.poster = poster
        self.playthrough = playthrough
        self.onSave = onSave
        self.onAction = onAction
        self.onDelete = onDelete
        self.onFinish = onFinish
        self.onEditDates = onEditDates
        self.errorMessage = errorMessage
        _mode = State(initialValue: GameProgressMode.initial(for: ref, playthrough: playthrough))
    }

    private var lastValue: String? {
        mode == .hours
            ? playthrough.totalMinutes.map { String($0 / 60) }
            : playthrough.completion.map(ProgressPercent.text)
    }

    private var lastSaved: String? {
        switch mode {
        case .hours: playthrough.totalMinutes.map { "Last saved at \(GameProgressValues.timeLabel($0))" }
        case .percent: playthrough.completion.map { "Last saved at \(ProgressPercent.text($0))%" }
        }
    }

    private var newHours: Int? { mode == .hours ? Int(input) : nil }
    private var newPercent: Decimal? { mode == .percent ? ProgressPercent.value(input) : nil }

    private var validation: String? {
        guard let newPercent, newPercent > 100 else { return nil }
        return "Enter a percentage from 0 to 100."
    }

    private var meterUnit: MeterUnit { mode == .hours ? .minutes : .percent }

    private var accent: Color {
        ProgressSheetAccent.color(for: poster, counted: countedColors, highContrast: contrast == .increased)
    }

    /// Hours are saved as whole hours: the minutes on record, the minutes typed.
    private var lastMinutes: Decimal? { playthrough.totalMinutes.map { Decimal($0) } }
    private var newMinutes: Decimal? { newHours.map { Decimal($0 * 60) } }

    /// What the game already had today, in this sheet's unit, before the number typed here.
    private var todayBefore: Decimal {
        todayBeforeSave ?? ProgressSheetToday.before(
            part: todayPart?(ref),
            unit: meterUnit,
            total: nil,
            last: mode == .hours ? lastMinutes : playthrough.completion
        )
    }

    /// Percent mode only: hours have no bar, since a game has no set length. Its lit part is all of today's progress on
    /// the game, as Home's tile shows it, and follows what is typed.
    private var progressBar: ProgressSheetBar? {
        guard mode == .percent else { return nil }
        return ProgressSheetBar.make(
            unit: .percent,
            last: playthrough.completion,
            typed: newPercent,
            total: 100,
            accent: accent,
            todayBefore: todayBefore
        )
    }

    /// "+3h today" for hours, which have no bar to carry it, or the bar's own words for percent.
    private func todayLine(bar: ProgressSheetBar?) -> ProgressSheetTodayLine? {
        if let bar { return bar.todayLine.map { ProgressSheetTodayLine(text: $0, accent: accent) } }
        let lit = mode == .hours
            ? ProgressSheetToday.lit(before: todayBefore, last: lastMinutes, typed: newMinutes)
            : ProgressSheetToday.lit(before: todayBefore, last: playthrough.completion, typed: newPercent)
        return ProgressSheetToday.line(
            forAmountText: ProgressSheetToday.amountText(unit: meterUnit, lit: lit.amount, movedBack: lit.movedBack)
        ).map { ProgressSheetTodayLine(text: $0, accent: accent) }
    }

    /// −1h and +1h from the number typed, else from the last saved hours.
    private func stepHours(_ change: Int) {
        let lastHours = playthrough.totalMinutes.map { $0 / 60 }
        input = String(GameHoursStep.hours(typed: newHours, last: lastHours, change: change))
        hourSteps += 1
    }

    var body: some View {
        let warning = validation ?? error
        let bar = progressBar
        ProgressSheetForm(
            title: title,
            subtitle: playthrough.status == "Paused" ? "Paused" : nil,
            numberLabel: mode == .hours ? "Hours played" : "Percent complete",
            number: $input,
            placeholder: lastValue ?? "0",
            allowsDecimal: mode == .percent,
            unit: mode == .hours ? "h" : "%",
            footer: warning ?? lastSaved,
            footerIsWarning: warning != nil,
            finishTitle: playthrough.isUnfinished ? "Finished Playing" : nil,
            canSave: (newHours != nil || newPercent != nil || note.words != nil) && validation == nil && !isClosing,
            isSaving: saving,
            date: $date,
            note: $note,
            onSave: save,
            onFinish: { finish() }
        ) {
            if mode == .hours {
                hourButtons
            }
            Picker("Track by", selection: $mode) {
                ForEach(GameProgressMode.allCases) { Text($0.rawValue).tag($0) }
            }
        } moreActions: {
            if playthrough.isUnfinished {
                if playthrough.status == "Paused" {
                    Button("Resume", systemImage: "play.fill") { choose { onAction("resume") } }
                } else {
                    Button("Pause", systemImage: "pause.fill") { choose { onAction("pause") } }
                }
            }
            Button("Edit Dates", systemImage: "calendar", action: onEditDates)
            if playthrough.isUnfinished {
                Button("Drop", systemImage: "xmark") { pending = .drop }
                Divider()
                Button("Restart from Beginning", systemImage: "arrow.counterclockwise") { pending = .restart }
                Button("Delete Playthrough", systemImage: "trash", role: .destructive) { pending = .delete }
            }
        }
        .environment(\.progressSheetBar, bar)
        .environment(\.progressSheetTodayLine, todayLine(bar: bar))
        .environment(\.progressSheetSetNumber, { input = ProgressPercent.text($0) })
        .countsPosterColors(of: poster, into: $countedColors)
        .onChange(of: mode) { input = "" }
        .onChange(of: input) { _, value in
            let text = mode == .hours ? String(value.filter(\.isNumber).prefix(5)) : ProgressPercent.sanitized(value)
            if text != value { input = text }
        }
        .confirmationDialog(confirmationTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            Button(confirmationButton, role: .destructive) {
                let action = pending
                pending = nil
                switch action {
                case .drop: choose { onAction("drop") }
                case .restart: choose { onAction("restart") }
                case .delete: choose(onDelete)
                case nil: break
                }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { Text(confirmationMessage) }
    }

    private func save() {
        guard validation == nil else { return }
        var request = GamePlaythroughWriteRequest(progressedOn: CalendarDateCodec.string(from: date))
        request.note = note.words
        request.containsSpoilers = note.spoilerMark
        if let newHours {
            request.totalMinutes = newHours * 60
            request.includesMinutes = true
        } else if let newPercent {
            request.percentage = newPercent
            request.includesPercentage = true
        } else if note.words == nil {
            return
        }
        // Words alone say nothing about how the game is counted.
        let savedMode = newHours != nil || newPercent != nil ? mode : nil
        todayBeforeSave = todayBefore
        run {
            let saved = await onSave(request)
            if saved {
                if let savedMode { ProgressDisplayPreferences.setGameMode(savedMode, for: ref) }
            } else {
                todayBeforeSave = nil
            }
            return saved
        }
    }

    /// −1h and +1h under the number: two equal capsules, as the mock has them. A native bordered button each, so the
    /// row does not turn into one button.
    private var hourButtons: some View {
        HStack(spacing: 10) {
            Button { stepHours(-1) } label: { Text(verbatim: "\u{2212}1h").frame(maxWidth: .infinity) }
                .accessibilityLabel("Subtract an hour")
            Button { stepHours(1) } label: { Text(verbatim: "+1h").frame(maxWidth: .infinity) }
                .accessibilityLabel("Add an hour")
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(.white)
        .font(.body.weight(.semibold))
        .sensoryFeedback(.selection, trigger: hourSteps)
        .listRowSeparator(.hidden, edges: .top)
    }

    private var confirmationTitle: String {
        switch pending {
        case .restart: "Restart from Beginning?"
        case .delete: "Delete this playthrough?"
        default: "Drop this playthrough?"
        }
    }
    private var confirmationButton: String {
        switch pending {
        case .restart: "Restart"
        case .delete: "Delete Playthrough"
        default: "Drop"
        }
    }
    private var confirmationMessage: String {
        switch pending {
        case .restart: "The previous attempt and its progress will remain in history as Dropped."
        case .delete: "This deletes this attempt and all its progress. Earlier attempts and logs stay unchanged."
        default: "Your progress will be kept in history."
        }
    }

    /// Finished Playing: the completion log, which closes the sheet before it opens.
    private func finish() {
        guard !saving, !isClosing else { return }
        isClosing = true
        onFinish()
    }

    /// Status changes apply behind the sheet, so it closes on the tap. A second tap while it slides away is ignored.
    private func choose(_ choice: () -> Void) {
        guard !saving, !isClosing else { return }
        isClosing = true
        choice()
        dismiss()
    }

    private func run(_ operation: @escaping () async -> Bool) {
        guard !saving, !isClosing else { return }
        saving = true
        error = nil
        Task {
            if await operation() { dismiss() }
            else { error = errorMessage() ?? "Could not save. Try again." }
            saving = false
        }
    }
}

struct GamePlayHistorySection: View {
    let game: GameTrackingState
    let onEdit: (GamePlaythroughState) -> Void
    let onDeleteUndated: () -> Void
    @State private var confirmUndated = false

    var body: some View {
        if !game.playHistory.isEmpty || game.undatedCompletion != nil || game.importedLifetimeMinutes != nil {
            VStack(alignment: .leading, spacing: 14) {
                Text("Play History").font(.title3.weight(.bold))
                ForEach(game.playHistory.filter { $0.status == "Dropped" }) { attempt in
                    Button { onEdit(attempt) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Dropped" + (attempt.progress.summary.isEmpty ? "" : " · \(attempt.progress.summary)"))
                                Text([attempt.startDate, attempt.endDate].compactMap { $0 }.joined(separator: " → "))
                                    .font(.caption).foregroundStyle(.white.opacity(0.65))
                            }
                            Spacer()
                            Image(systemName: "pencil")
                        }.padding(14).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(.plain).accessibilityLabel("Edit dropped playthrough \(attempt.id)")
                }
                if game.undatedCompletion != nil {
                    HStack {
                        Text("Completed — date unknown")
                        Spacer()
                        Button(role: .destructive) { confirmUndated = true } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete undated completion")
                    }
                }
                if let minutes = game.importedLifetimeMinutes {
                    Text("Imported lifetime playtime: \(GameProgressValues.timeLabel(minutes))")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.65))
                    Text("Separate from playthrough hours.").font(.caption).foregroundStyle(.white.opacity(0.65))
                }
            }
            .foregroundStyle(.white)
            .confirmationDialog("Delete undated completion?", isPresented: $confirmUndated, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: onDeleteUndated)
            } message: { Text("Current playthroughs and diary logs stay unchanged.") }
        }
    }
}
