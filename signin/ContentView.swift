//
//  ContentView.swift
//  signin
//

import SwiftUI
import Combine

private enum AppScreen {
    case start
    case counselorQuestion
    case dateQuestion
    case topicQuestion
    case waitingRoom
    case participantForm
    case signedInConfirmation
}

@MainActor
final class SignInViewModel: ObservableObject {
    @Published var counselorChoice = ""
    @Published var otherCounselorName = ""
    @Published var sessionDate = Calendar.current.startOfDay(for: .now)
    @Published var topic = ""

    @Published var patientName = ""
    @Published var patientSignature = SignatureData()

    @Published var activeSetup: SessionSetup?
    @Published var signIns: [ParticipantSignIn] = []
    @Published var sessionEnd: SessionEnd?

    @Published var patientLibrary: [String: String] = [:]

    @Published var staffCodeEntry = ""
    @Published var staffUnlocked = false
    @Published var endTime = Date()
    @Published var counselorSignName = ""
    @Published var counselorSignature = SignatureData()
    @Published var syncEmail = ""
    @Published var syncPassword = ""
    @Published private(set) var syncSignedInEmail: String?
    @Published private(set) var syncStatusMessage = "Azure demo sync is disconnected."
    @Published private(set) var syncBusy = false
    @Published private(set) var remotePatients: [RemotePatientRecord] = []

    let counselors = [
        "Michael Yeiter",
        "Robert Aranda Nunez",
        "Derek Bourdess",
        "Susana Saldivar",
        "Steven Masters",
        "Other"
    ]

    let staffCode = "123456"
    let locationName = "NCADD in Van Nuys"
    let addressLine = "6166 Vesper Ave Van Nuys, CA 91411"

    private let defaults = UserDefaults.standard
    private let lastSetupKey = "signin.lastSetup.v3"
    private let libraryKey = "signin.patientLibrary.v3"
    private let syncClient = SupabaseSyncClient.shared
    private var remoteSessionId: UUID?
    private var syncedPatientIdsBySignInId: [ParticipantSignIn.ID: String] = [:]
    private var explicitPatientIdsBySignInId: [ParticipantSignIn.ID: String] = [:]
    private var suppressedAutoMatchSignInIds: Set<ParticipantSignIn.ID> = []

    init() {
        loadLastSetup()
        loadLibrary()
        endTime = fixedEndDate
        Task {
            await restoreCloudSession()
        }
    }

    var selectedCounselorName: String {
        counselorChoice == "Other"
            ? otherCounselorName.trimmingCharacters(in: .whitespacesAndNewlines)
            : counselorChoice
    }

    var fixedStartDate: Date {
        date(bySettingHour: 10, minute: 0, on: sessionDate)
    }

    var fixedEndDate: Date {
        date(bySettingHour: 11, minute: 30, on: sessionDate)
    }

    var startTimeText: String {
        SignInFormatters.timeOnly.string(from: fixedStartDate).lowercased()
    }

    var endTimeText: String {
        SignInFormatters.timeOnly.string(from: fixedEndDate).lowercased()
    }

    var setupSummaryText: String {
        "Welcome to \(locationName)! The group you are about to join is \(activeSetup?.topic ?? topic) and will be led by \(activeSetup?.counselorName ?? selectedCounselorName). This group will take place at \(addressLine) from \(startTimeText) until \(endTimeText). Please type your name and sign in to join."
    }

    var exportedSession: ExportedSession? {
        guard let activeSetup else { return nil }
        return ExportedSession(
            setup: activeSetup,
            signIns: signIns,
            end: sessionEnd,
            patientLibrary: patientLibrary,
            exportedAt: Date()
        )
    }

    func startFreshGroup() {
        activeSetup = nil
        signIns = []
        sessionEnd = nil
        patientName = ""
        patientSignature.clear()
        counselorChoice = ""
        otherCounselorName = ""
        topic = ""
        sessionDate = Calendar.current.startOfDay(for: .now)
        counselorSignature.clear()
        counselorSignName = ""
        endTime = fixedEndDate
        remoteSessionId = nil
        syncedPatientIdsBySignInId = [:]
        explicitPatientIdsBySignInId = [:]
        suppressedAutoMatchSignInIds = []
        syncStatusMessage = syncSignedInEmail == nil
            ? "Azure demo sync is disconnected."
            : "Connected to the Azure demo. New sign-ins will sync automatically."
        lockStaff()
    }

    func saveSessionSetup() throws {
        let counselorName = selectedCounselorName
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !counselorName.isEmpty, !trimmedTopic.isEmpty else {
            throw SignInError.invalidSetup
        }

        activeSetup = SessionSetup(
            counselorName: counselorName,
            location: locationName,
            date: sessionDate,
            startTime: fixedStartDate,
            topic: trimmedTopic,
            createdAt: Date()
        )
        sessionEnd = nil
        counselorSignName = counselorName
        endTime = fixedEndDate
        remoteSessionId = nil
        syncedPatientIdsBySignInId = [:]
        explicitPatientIdsBySignInId = [:]
        suppressedAutoMatchSignInIds = []
        saveLastSetup()

        Task {
            await ensureRemoteSessionExists()
        }
    }

    func submitPatient() throws {
        let trimmedName = patientName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard activeSetup != nil else { throw SignInError.missingSetup }
        guard !trimmedName.isEmpty, !patientSignature.isEmpty else {
            throw SignInError.invalidSignIn
        }

        let suggestedSage = patientLibrary.first(where: { normalize($0.key) == normalize(trimmedName) })?.value ?? ""
        let newSignIn = ParticipantSignIn(
            name: trimmedName,
            sageNumber: suggestedSage,
            signature: patientSignature,
            signedAt: Date()
        )
        signIns.append(newSignIn)

        patientName = ""
        patientSignature.clear()

        Task {
            await loadRemotePatients(forceRefresh: false)
            await syncParticipant(newSignIn.id)
        }
    }

    func unlockStaff() -> Bool {
        let didUnlock = staffCodeEntry == staffCode
        staffUnlocked = didUnlock
        return didUnlock
    }

    func lockStaff() {
        staffCodeEntry = ""
        staffUnlocked = false
    }

    func endSession() throws {
        guard activeSetup != nil else { throw SignInError.missingSetup }
        guard !signIns.isEmpty else { throw SignInError.noSignIns }

        let trimmedCounselor = counselorSignName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCounselor.isEmpty, !counselorSignature.isEmpty else {
            throw SignInError.invalidEndSession
        }

        sessionEnd = SessionEnd(
            endTime: endTime,
            counselorSignName: trimmedCounselor,
            counselorSignature: counselorSignature,
            endedAt: Date()
        )

        Task {
            await ensureRemoteSessionExists()
        }
    }

    func removeSignIn(id: ParticipantSignIn.ID) {
        let removedPatientId = syncedPatientIdsBySignInId[id]
        if let remoteSessionId {
            Task {
                try? await syncClient.deleteParticipant(signInId: id, sessionId: remoteSessionId, patientId: removedPatientId)
            }
        }
        syncedPatientIdsBySignInId.removeValue(forKey: id)
        explicitPatientIdsBySignInId.removeValue(forKey: id)
        signIns.removeAll { $0.id == id }
    }

    func suggestion(for signIn: ParticipantSignIn) -> String? {
        let normalized = normalize(signIn.name)

        for (name, sage) in patientLibrary where normalize(name) == normalized {
            return sage
        }

        for (name, sage) in patientLibrary where normalize(name).contains(normalized) || normalized.contains(normalize(name)) {
            return sage
        }

        return nil
    }

    func saveMapping(for signIn: ParticipantSignIn) {
        let trimmedName = signIn.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSage = signIn.sageNumber.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedName.isEmpty, !trimmedSage.isEmpty else { return }
        suppressedAutoMatchSignInIds.remove(signIn.id)
        patientLibrary[trimmedName] = trimmedSage
        persistLibrary()

        Task {
            await syncParticipant(signIn.id)
        }
    }

    func applySuggestion(_ sageNumber: String, to signIn: ParticipantSignIn.ID) {
        guard let index = signIns.firstIndex(where: { $0.id == signIn }) else { return }
        suppressedAutoMatchSignInIds.remove(signIn)
        signIns[index].sageNumber = sageNumber
        Task {
            await syncParticipant(signIn)
        }
    }

    func restoreCloudSession() async {
        let session = await syncClient.currentSession()
        syncSignedInEmail = session?.user.email
        syncStatusMessage = session == nil
            ? "Azure demo sync is disconnected."
            : "Connected to the Azure demo as \(session?.user.email ?? "staff")."
    }

    func signInToPatientFinder() async {
        let email = syncEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !syncPassword.isEmpty else {
            syncStatusMessage = "Enter your Azure demo email and password to turn on sync."
            return
        }

        syncBusy = true
        defer { syncBusy = false }

        do {
            let session = try await syncClient.signIn(email: email, password: syncPassword)
            syncSignedInEmail = session.user.email
            syncPassword = ""
            syncStatusMessage = "Connected to the Azure demo as \(session.user.email ?? email)."
            await loadRemotePatients(forceRefresh: true)
            await ensureRemoteSessionExists()
            await syncAllSignIns()
        } catch {
            syncStatusMessage = error.localizedDescription
        }
    }

    func signOutOfPatientFinder() {
        Task {
            await syncClient.signOut()
            await MainActor.run {
                syncSignedInEmail = nil
                syncPassword = ""
                syncStatusMessage = "Azure demo sync is disconnected."
                remoteSessionId = nil
                syncedPatientIdsBySignInId = [:]
                explicitPatientIdsBySignInId = [:]
                remotePatients = []
            }
        }
    }

    func uploadGroupPDFToPatientFinder() async throws {
        guard let setup = activeSetup else { throw SignInError.missingSetup }
        guard let sessionEnd else { throw SignInError.invalidEndSession }

        await loadRemotePatients(forceRefresh: false)
        hydrateAutomaticMatches()

        let unmatched = unresolvedSignIns.map(\.name)
        guard unmatched.isEmpty else {
            throw SignInError.unmatchedPatients(unmatched)
        }

        await ensureRemoteSessionExists()
        guard let remoteSessionId else {
            throw SupabaseSyncError.missingSession
        }

        await syncAllSignIns()

        let unsyncedNames = signIns.compactMap { signIn in
            syncedPatientIdsBySignInId[signIn.id] == nil ? signIn.name : nil
        }
        guard unsyncedNames.isEmpty else {
            throw SignInError.unmatchedPatients(unsyncedNames)
        }

        guard let session = exportedSession else {
            throw SignInError.missingSetup
        }

        let fileName = "Group-SignIn-\(setup.location.replacingOccurrences(of: " ", with: "-"))-\(SignInFormatters.filenameDate.string(from: setup.date)).pdf"
        let pdfData = ExportSupport.pdfData(for: session)

        syncBusy = true
        defer { syncBusy = false }

        do {
            try await syncClient.uploadGroupSessionPDF(
                sessionId: remoteSessionId,
                setup: setup,
                sessionEnd: sessionEnd,
                pdfData: pdfData,
                fileName: fileName
            )
            syncStatusMessage = "Group PDF saved to Patient Finder > Groups."
        } catch {
            syncStatusMessage = error.localizedDescription
            throw error
        }
    }

    func loadRemotePatients(forceRefresh: Bool) async {
        guard syncSignedInEmail != nil else { return }
        if !forceRefresh, !remotePatients.isEmpty { return }

        do {
            remotePatients = try await syncClient.fetchPatients()
            hydrateAutomaticMatches()
        } catch {
            syncStatusMessage = error.localizedDescription
        }
    }

    func remotePatientMatch(for signIn: ParticipantSignIn) -> RemotePatientRecord? {
        if let explicitId = explicitPatientIdsBySignInId[signIn.id] {
            return remotePatients.first(where: { $0.id == explicitId })
        }

        if suppressedAutoMatchSignInIds.contains(signIn.id) {
            return nil
        }

        let normalizedName = normalize(signIn.name)
        let compactName = compact(normalizedName)
        let candidateSage = signIn.sageNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (suggestion(for: signIn) ?? "")
            : signIn.sageNumber.trimmingCharacters(in: .whitespacesAndNewlines)

        if !candidateSage.isEmpty,
           let exactMrn = remotePatients.first(where: { ($0.mrn ?? "").caseInsensitiveCompare(candidateSage) == .orderedSame }) {
            return exactMrn
        }

        if let exactName = remotePatients.first(where: { normalize($0.full_name) == normalizedName }) {
            return exactName
        }

        if !compactName.isEmpty,
           let compactMatch = remotePatients.first(where: { compact(normalize($0.full_name)) == compactName }) {
            return compactMatch
        }

        return nil
    }

    var unresolvedSignIns: [ParticipantSignIn] {
        signIns.filter { remotePatientMatch(for: $0) == nil }
    }

    func matchCandidates(for searchText: String) -> [RemotePatientRecord] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Array(remotePatients.prefix(8))
        }

        let normalizedQuery = normalize(trimmed)
        let compactQuery = compact(normalizedQuery)

        return remotePatients.filter { patient in
            let normalizedName = normalize(patient.full_name)
            if normalizedName.contains(normalizedQuery) {
                return true
            }

            if !compactQuery.isEmpty && compact(normalizedName).contains(compactQuery) {
                return true
            }

            if let mrn = patient.mrn?.lowercased(), mrn.contains(trimmed.lowercased()) {
                return true
            }

            return false
        }
        .prefix(10)
        .map { $0 }
    }

    func assign(patient: RemotePatientRecord, to signInId: ParticipantSignIn.ID) {
        suppressedAutoMatchSignInIds.remove(signInId)
        explicitPatientIdsBySignInId[signInId] = patient.id

        if let index = signIns.firstIndex(where: { $0.id == signInId }), let mrn = patient.mrn, !mrn.isEmpty {
            signIns[index].sageNumber = mrn
            patientLibrary[signIns[index].name] = mrn
            persistLibrary()
        }

        Task {
            await syncParticipant(signInId)
        }
    }

    func clearAssignedPatient(for signInId: ParticipantSignIn.ID) {
        explicitPatientIdsBySignInId.removeValue(forKey: signInId)
        syncedPatientIdsBySignInId.removeValue(forKey: signInId)
        suppressedAutoMatchSignInIds.insert(signInId)

        Task {
            await syncParticipant(signInId)
        }
    }

    func hydrateAutomaticMatches() {
        guard !remotePatients.isEmpty else { return }

        for signIn in signIns {
            guard explicitPatientIdsBySignInId[signIn.id] == nil else { continue }
            guard !suppressedAutoMatchSignInIds.contains(signIn.id) else { continue }
            guard let match = inferredAutoMatch(for: signIn) else { continue }

            explicitPatientIdsBySignInId[signIn.id] = match.id

            if let index = signIns.firstIndex(where: { $0.id == signIn.id }),
               let mrn = match.mrn,
               !mrn.isEmpty,
               signIns[index].sageNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                signIns[index].sageNumber = mrn
                patientLibrary[signIns[index].name] = mrn
            }
        }

        persistLibrary()
    }

    func syncAllSignIns() async {
        for signIn in signIns {
            await syncParticipant(signIn.id)
        }
    }

    private func ensureRemoteSessionExists() async {
        guard let setup = activeSetup else { return }

        let nextId = remoteSessionId ?? UUID()
        syncBusy = true
        defer { syncBusy = false }

        do {
            let session = try await syncClient.upsertGroupSession(
                sessionId: nextId,
                setup: setup,
                sessionEnd: sessionEnd
            )
            remoteSessionId = nextId
            syncSignedInEmail = session.user.email
            syncStatusMessage = sessionEnd == nil
                ? "Connected to the Azure demo as \(session.user.email ?? "staff")."
                : "Group end time synced to the Azure demo."
        } catch {
            syncStatusMessage = error.localizedDescription
        }
    }

    private func syncParticipant(_ signInId: ParticipantSignIn.ID) async {
        guard let signIn = signIns.first(where: { $0.id == signInId }) else { return }
        await ensureRemoteSessionExists()
        guard let remoteSessionId else { return }

        syncBusy = true
        defer { syncBusy = false }

        do {
            let patientId = try await matchedPatientId(for: signIn)
            try await syncClient.upsertParticipant(signIn: signIn, sessionId: remoteSessionId, patientId: patientId)
            if let patientId {
                syncedPatientIdsBySignInId[signIn.id] = patientId
                syncStatusMessage = "\(signIn.name) is now signed in across the Azure demo."
            } else {
                syncedPatientIdsBySignInId.removeValue(forKey: signIn.id)
                syncStatusMessage = "\(signIn.name) was saved to the Azure demo, but still needs a Patient Finder match."
            }
        } catch {
            syncStatusMessage = error.localizedDescription
        }
    }

    private func matchedPatientId(for signIn: ParticipantSignIn) async throws -> String? {
        if let explicitId = explicitPatientIdsBySignInId[signIn.id] {
            return explicitId
        }

        if remotePatients.isEmpty {
            remotePatients = try await syncClient.fetchPatients()
            hydrateAutomaticMatches()
        }

        if let match = remotePatientMatch(for: signIn) {
            return match.id
        }

        return nil
    }

    private func inferredAutoMatch(for signIn: ParticipantSignIn) -> RemotePatientRecord? {
        let normalizedName = normalize(signIn.name)
        let compactName = compact(normalizedName)
        let candidateSage = signIn.sageNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (suggestion(for: signIn) ?? "")
            : signIn.sageNumber.trimmingCharacters(in: .whitespacesAndNewlines)

        if !candidateSage.isEmpty,
           let exactMrn = remotePatients.first(where: { ($0.mrn ?? "").caseInsensitiveCompare(candidateSage) == .orderedSame }) {
            return exactMrn
        }

        if let exactName = remotePatients.first(where: { normalize($0.full_name) == normalizedName }) {
            return exactName
        }

        if !compactName.isEmpty,
           let compactMatch = remotePatients.first(where: { compact(normalize($0.full_name)) == compactName }) {
            return compactMatch
        }

        return nil
    }

    func loadLastSetup() {
        guard
            let data = defaults.data(forKey: lastSetupKey),
            let payload = try? JSONDecoder().decode(SavedSetup.self, from: data)
        else {
            return
        }

        counselorChoice = payload.counselorChoice
        otherCounselorName = payload.otherCounselorName
        sessionDate = payload.sessionDate
        topic = payload.topic
        endTime = fixedEndDate
    }

    private func saveLastSetup() {
        let payload = SavedSetup(
            counselorChoice: counselorChoice,
            otherCounselorName: otherCounselorName,
            sessionDate: sessionDate,
            topic: topic
        )

        guard let data = try? JSONEncoder().encode(payload) else { return }
        defaults.set(data, forKey: lastSetupKey)
    }

    private func loadLibrary() {
        guard
            let data = defaults.data(forKey: libraryKey),
            let payload = try? JSONDecoder().decode([String: String].self, from: data)
        else {
            return
        }

        patientLibrary = payload
    }

    private func persistLibrary() {
        guard let data = try? JSONEncoder().encode(patientLibrary) else { return }
        defaults.set(data, forKey: libraryKey)
    }

    private func date(bySettingHour hour: Int, minute: Int, on date: Date) -> Date {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return calendar.date(from: DateComponents(
            year: components.year,
            month: components.month,
            day: components.day,
            hour: hour,
            minute: minute
        )) ?? date
    }

    private func normalize(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private func compact(_ text: String) -> String {
        text.replacingOccurrences(of: "[^a-z0-9]+", with: "", options: .regularExpression)
    }

    private struct SavedSetup: Codable {
        var counselorChoice: String
        var otherCounselorName: String
        var sessionDate: Date
        var topic: String
    }
}

struct ContentView: View {
    @StateObject private var viewModel = SignInViewModel()
    @State private var screen: AppScreen = .start
    @State private var showingStaffSheet = false
    @State private var showingShareSheet = false
    @State private var shareItems: [Any] = []
    @State private var alertMessage: String?
    @State private var signedInMessage = "You're all set for group."
    @State private var counselorWarmupIndex = 0

    private let warmupTimer = Timer.publish(every: 6.5, on: .main, in: .common).autoconnect()
    private let counselorAccentPairs: [[Color]] = [
        [Color(red: 0.28, green: 0.41, blue: 0.70), Color(red: 0.22, green: 0.31, blue: 0.54)],
        [Color(red: 0.20, green: 0.51, blue: 0.60), Color(red: 0.15, green: 0.35, blue: 0.43)],
        [Color(red: 0.44, green: 0.42, blue: 0.72), Color(red: 0.28, green: 0.27, blue: 0.52)],
        [Color(red: 0.43, green: 0.48, blue: 0.66), Color(red: 0.28, green: 0.33, blue: 0.50)],
        [Color(red: 0.32, green: 0.55, blue: 0.74), Color(red: 0.21, green: 0.36, blue: 0.55)],
        [Color(red: 0.35, green: 0.49, blue: 0.61), Color(red: 0.23, green: 0.32, blue: 0.42)]
    ]
    private let counselorWarmups = [
        "Reminder: nodding thoughtfully counts as cardio before group.",
        "If someone says \"I almost didn't come today,\" you are officially in business.",
        "Today's goal: hold space, drink water, and avoid becoming the group IT department.",
        "You are moments away from turning chaos into a treatment intervention.",
        "Deep breath. If everyone talks at once, that still technically means they are sharing.",
        "Counselor mode loading: compassion, boundaries, and one really good redirect.",
        "If the room gets awkward, congratulations, you have started a real group.",
        "Somewhere between check-in and wrap-up, you will absolutely earn your lunch.",
        "If the topic drifts to aliens, you still get credit for maintaining process.",
        "You are one reflective statement away from looking extremely organized.",
        "Remember: silence is therapeutic right up until somebody asks if the Wi-Fi is down.",
        "A gentle redirect now can save twelve side stories later.",
        "There is still time to pretend the broken marker was part of the intervention.",
        "Today's group may contain breakthroughs, resistance, and at least one dramatic chair shift.",
        "You have the rare gift of making \"let's bring it back to the topic\" sound caring.",
        "If everybody says they are \"fine,\" your real work has officially begun.",
        "At some point today, boundary setting will count as self-care.",
        "You are about to make eye contact with someone who definitely has a side quest.",
        "Every good group starts with hope and at least one person eating chips too loudly.",
        "Stay calm. You have training, instincts, and a very professional nod.",
        "By the end of this session, somebody will thank you for saying the obvious thing out loud.",
        "No matter what happens, you can always say, \"Let's notice what's coming up.\"",
        "If two members start giving each other advice immediately, congratulations, tradition continues.",
        "You are fully prepared to validate feelings and confiscate the room's momentum from chaos.",
        "Today's challenge level: one person over-sharing, one person under-sharing, and one person doing both.",
        "If the energy dips, ask an open-ended question and watch destiny take over.",
        "You are entering the part of the day where time is a suggestion and process is everything.",
        "Somewhere in this group is a sentence you will quote to a coworker later.",
        "If someone opens with \"This is probably going to sound weird,\" you are right on schedule.",
        "The agenda is simple: safety, honesty, and maybe finishing on time for once.",
        "You are about to turn scattered stories into something surprisingly meaningful.",
        "Should the room become a podcast, you still have the power to moderate."
    ]
    private let patientSupportLines = [
        "Thanks for being here today.",
        "You're checked in and ready to join.",
        "One step at a time. You're in the right place.",
        "Glad you made it in today.",
        "You're all set for group.",
        "You did the hard part by showing up.",
        "Your seat is ready when you are.",
        "You're signed in and good to go."
    ]

    var body: some View {
        ZStack {
            backgroundGradient
            ambientGlow

            NavigationStack {
                currentScreen
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.clear)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if screen != .start {
                            Button("Start Over") {
                                viewModel.startFreshGroup()
                                screen = .start
                            }
                            .font(.headline.weight(.semibold))
                        }
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showingStaffSheet = true
                        } label: {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(.white.opacity(0.92))
                        }
                    }
                }
            }
            .background(Color.clear)

        }
        .fullScreenCover(isPresented: $showingStaffSheet) {
            StaffControlsView(
                viewModel: viewModel,
                onShare: share,
                onShowMessage: showMessage
            )
        }
        .fullScreenCover(isPresented: $showingShareSheet) {
            ShareSheet(items: shareItems)
        }
        .alert("NCADD Sign-In", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .onReceive(warmupTimer) { _ in
            guard screen == .start else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                counselorWarmupIndex = (counselorWarmupIndex + 1) % counselorWarmups.count
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var currentScreen: some View {
        switch screen {
        case .start:
            startScreen
        case .counselorQuestion:
            counselorQuestionScreen
        case .dateQuestion:
            dateQuestionScreen
        case .topicQuestion:
            topicQuestionScreen
        case .waitingRoom:
            waitingRoomScreen
        case .participantForm:
            participantFormScreen
        case .signedInConfirmation:
            signedInConfirmationScreen
        }
    }

    private var startScreen: some View {
        VStack(spacing: 28) {
            screenShell(maxWidth: .infinity, padding: 42, fillHeight: true) {
                VStack(spacing: 26) {
                    Spacer(minLength: 10)

                    brandHero(maxWidth: 680, height: 280)

                    VStack(spacing: 12) {
                        Text("Group Sign-In")
                            .font(.system(size: 48, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text(counselorWarmups[counselorWarmupIndex])
                            .id(counselorWarmupIndex)
                            .font(.system(size: 21, weight: .medium, design: .rounded))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.white.opacity(0.72))
                            .frame(maxWidth: 700)
                            .frame(minHeight: 82)
                    }

                    HStack(spacing: 14) {
                        detailChip(title: "Location", value: "Van Nuys")
                        detailChip(title: "Duration", value: "10:00 - 11:30")
                        detailChip(title: "Privacy", value: "No paper roster")
                    }
                    .frame(maxWidth: 720)

                    Button {
                        viewModel.startFreshGroup()
                        screen = .counselorQuestion
                    } label: {
                        Text("Start Group")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .background(
                        RoundedRectangle(cornerRadius: 22)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.29, green: 0.44, blue: 0.79).opacity(0.62),
                                        Color(red: 0.36, green: 0.48, blue: 0.76).opacity(0.50)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22)
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .frame(maxWidth: 420)
                    .shadow(color: Color.black.opacity(0.18), radius: 16, y: 8)

                    Spacer(minLength: 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var counselorQuestionScreen: some View {
        questionCard(
            title: "Who is running this group?",
            footer: {
                Button("Next") {
                    if viewModel.selectedCounselorName.isEmpty {
                        showMessage("Choose a counselor, or pick Other and type their name.")
                    } else {
                        screen = .dateQuestion
                    }
                }
                .buttonStyle(.plain)
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 30)
                .padding(.vertical, 16)
                .background(primaryButtonFill)
                .overlay(buttonOutline)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .padding(.top, 12)
            }
        ) {
            VStack(spacing: 14) {
                let columns = [
                    GridItem(.flexible(), spacing: 16),
                    GridItem(.flexible(), spacing: 16)
                ]

                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(Array(viewModel.counselors.enumerated()), id: \.element) { index, counselor in
                        let accentPair = counselorAccentPairs[index % counselorAccentPairs.count]

                        Button {
                            if viewModel.counselorChoice == counselor {
                                viewModel.counselorChoice = ""
                                if counselor == "Other" {
                                    viewModel.otherCounselorName = ""
                                }
                            } else {
                                viewModel.counselorChoice = counselor
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Text(counselor)
                                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                if viewModel.counselorChoice == counselor {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 18)
                        }
                        .buttonStyle(.plain)
                        .background(
                            RoundedRectangle(cornerRadius: 24)
                                .fill(
                                    viewModel.counselorChoice == counselor
                                    ? LinearGradient(
                                        colors: [
                                            accentPair[0].opacity(0.86),
                                            accentPair[1].opacity(0.82)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                    : LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.08),
                                            Color.white.opacity(0.05)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 24)
                                .stroke(
                                    viewModel.counselorChoice == counselor
                                    ? Color.white.opacity(0.24)
                                    : Color.white.opacity(0.10),
                                    lineWidth: 1
                                )
                        )
                        .foregroundStyle(.white)
                        .shadow(
                            color: viewModel.counselorChoice == counselor ? Color.black.opacity(0.18) : .clear,
                            radius: 14,
                            y: 8
                        )
                    }
                }

                if viewModel.counselorChoice == "Other" {
                    TextField("Type counselor name", text: $viewModel.otherCounselorName)
                        .font(.title3)
                        .padding(.top, 6)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 18)
                                .fill(Color.white.opacity(0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 18)
                                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                        )
                        .foregroundStyle(.white)
                }
            }
        }
    }

    private var dateQuestionScreen: some View {
        questionCard(
            title: "What is the date?",
            footer: {
                HStack {
                    Button("Back") {
                        screen = .counselorQuestion
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("Next") {
                        screen = .topicQuestion
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 30)
                    .padding(.vertical, 16)
                    .background(primaryButtonFill)
                    .overlay(buttonOutline)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                }
                .font(.title3.bold())
                .padding(.top, 12)
            }
        ) {
            DatePicker(
                "",
                selection: $viewModel.sessionDate,
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .labelsHidden()
            .frame(maxWidth: .infinity, minHeight: 360)
            .padding(20)
            .background(
                RoundedRectangle(cornerRadius: 24)
                    .fill(Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 24)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
            .colorScheme(.dark)
        }
    }

    private var topicQuestionScreen: some View {
        questionCard(
            title: "What is the group topic today?",
            footer: {
                HStack {
                    Button("Back") {
                        screen = .dateQuestion
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("Continue") {
                        do {
                            try viewModel.saveSessionSetup()
                            screen = .waitingRoom
                        } catch {
                            showMessage(error.localizedDescription)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 30)
                    .padding(.vertical, 16)
                    .background(primaryButtonFill)
                    .overlay(buttonOutline)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                }
                .font(.title3.bold())
                .padding(.top, 12)
            }
        ) {
            TextField("Type today's topic", text: $viewModel.topic, axis: .vertical)
                .font(.system(size: 28, weight: .medium, design: .rounded))
                .lineLimit(2...4)
                .padding(.horizontal, 22)
                .padding(.vertical, 20)
                .background(
                    RoundedRectangle(cornerRadius: 20)
                        .fill(Color.white.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )
                .foregroundStyle(.white)
        }
    }

    private var waitingRoomScreen: some View {
        VStack(spacing: 26) {
            screenShell(maxWidth: .infinity, padding: 42, fillHeight: true) {
                VStack(spacing: 28) {
                    Spacer(minLength: 6)

                    brandHero(maxWidth: 620, height: 230)

                    if let setup = viewModel.activeSetup {
                        VStack(spacing: 14) {
                            Text(setup.topic)
                                .font(.system(size: 38, weight: .bold, design: .rounded))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)

                            Text("Led by \(setup.counselorName)")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.74))

                            HStack(spacing: 14) {
                                detailChip(title: "Date", value: SignInFormatters.dateOnly.string(from: setup.date))
                                detailChip(title: "Time", value: "\(viewModel.startTimeText) - \(viewModel.endTimeText)")
                                detailChip(title: "Address", value: "6166 Vesper Ave")
                            }
                            .frame(maxWidth: 860)
                        }
                    }

                    Button {
                        screen = .participantForm
                    } label: {
                        Text("Join Group")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .background(primaryButtonFill)
                    .overlay(buttonOutline)
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                    .frame(maxWidth: 340)
                    .shadow(color: Color.black.opacity(0.18), radius: 18, y: 10)

                    Spacer(minLength: 6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var participantFormScreen: some View {
        VStack(spacing: 22) {
            screenShell(maxWidth: .infinity, padding: 38, fillHeight: true) {
                VStack(spacing: 20) {
                    Spacer(minLength: 0)

                    brandHero(maxWidth: 500, height: 160)

                    Text("Type your name and sign below.")
                        .font(.system(size: 24, weight: .medium, design: .rounded))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 920)
                        .foregroundStyle(.white.opacity(0.82))

                    VStack(alignment: .leading, spacing: 14) {
                        TextField("Type your name", text: $viewModel.patientName)
                            .font(.system(size: 24, weight: .medium, design: .rounded))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 15)
                            .background(
                                RoundedRectangle(cornerRadius: 18)
                                    .fill(Color.white.opacity(0.08))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 18)
                                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
                            )
                            .foregroundStyle(.white)

                        SignaturePadView(signature: $viewModel.patientSignature)
                            .frame(height: 190)
                    }
                    .padding(20)
                    .background(
                        RoundedRectangle(cornerRadius: 28)
                            .fill(Color.white.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 28)
                            .stroke(Color.white.opacity(0.10), lineWidth: 1)
                    )
                    .frame(maxWidth: 1020)

                    if !viewModel.patientName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !viewModel.patientSignature.isEmpty {
                        Button {
                            submitAndResetToWaitingRoom()
                        } label: {
                            Text("Join")
                                .font(.system(size: 28, weight: .bold, design: .rounded))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 18)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .background(successButtonFill)
                        .overlay(buttonOutline)
                        .clipShape(RoundedRectangle(cornerRadius: 22))
                        .frame(maxWidth: 380)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    HStack {
                        Button("Back") {
                            viewModel.patientName = ""
                            viewModel.patientSignature.clear()
                            screen = .waitingRoom
                        }
                        .buttonStyle(.bordered)
                        .font(.title3.weight(.semibold))

                        Spacer()
                    }

                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 8)
        .animation(.easeInOut(duration: 0.2), value: viewModel.patientSignature.isEmpty)
        .animation(.easeInOut(duration: 0.2), value: viewModel.patientName)
    }

    private func questionCard<Content: View, Footer: View>(
        title: String,
        @ViewBuilder footer: () -> Footer,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 28) {
            screenShell(maxWidth: .infinity, padding: 42, fillHeight: true) {
                VStack(spacing: 24) {
                    Spacer(minLength: 4)

                    Text(title)
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .frame(maxWidth: 900)

                    VStack(spacing: 18) {
                        content()
                        footer()
                    }
                    .frame(maxWidth: 1100)

                    Spacer(minLength: 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var signedInConfirmationScreen: some View {
        screenShell(maxWidth: .infinity, padding: 42, fillHeight: true) {
            VStack(spacing: 28) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 150, height: 150)

                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 86, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.76, green: 0.90, blue: 0.83),
                                    Color(red: 0.36, green: 0.69, blue: 0.58)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }

                VStack(spacing: 14) {
                    Text("You're signed in")
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)

                    Text(signedInMessage)
                        .font(.system(size: 26, weight: .medium, design: .rounded))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.78))
                        .frame(maxWidth: 700)
                }

                Spacer()
            }
        }
    }

    private var backgroundGradient: some View {
        ZStack {
            Color(red: 0.12, green: 0.15, blue: 0.22)

            LinearGradient(
                colors: [
                    Color(red: 0.18, green: 0.22, blue: 0.33),
                    Color(red: 0.14, green: 0.18, blue: 0.28),
                    Color(red: 0.17, green: 0.20, blue: 0.31)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .ignoresSafeArea()
    }

    private var ambientGlow: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.45, green: 0.58, blue: 0.92).opacity(0.18))
                .frame(width: 660, height: 660)
                .blur(radius: 100)
                .offset(x: -250, y: -330)

            Circle()
                .fill(Color(red: 0.49, green: 0.69, blue: 0.96).opacity(0.11))
                .frame(width: 520, height: 520)
                .blur(radius: 90)
                .offset(x: 270, y: -240)

            Circle()
                .fill(Color.white.opacity(0.05))
                .frame(width: 360, height: 360)
                .blur(radius: 90)
                .offset(x: 40, y: 250)
        }
        .ignoresSafeArea()
    }

    private func brandHero(maxWidth: CGFloat, height: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26)
                .fill(Color.white.opacity(0.24))
                .frame(width: maxWidth * 0.92, height: height * 0.80)
                .blur(radius: 2)

            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.white.opacity(0.98),
                            Color(red: 0.92, green: 0.96, blue: 1.00).opacity(0.74),
                            Color.white.opacity(0.00)
                        ],
                        center: .center,
                        startRadius: 12,
                        endRadius: max(height * 0.72, 40)
                    )
                )
                .frame(width: maxWidth * 0.90, height: height * 0.78)
                .blur(radius: 16)

            RoundedRectangle(cornerRadius: 26)
                .fill(.ultraThinMaterial)
                .frame(width: maxWidth * 0.92, height: height * 0.80)
                .overlay(
                    RoundedRectangle(cornerRadius: 26)
                        .stroke(Color.white.opacity(0.22), lineWidth: 1)
                )
                .shadow(color: Color.white.opacity(0.10), radius: 8)

            LogoHeroView()
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
        }
        .frame(maxWidth: maxWidth)
        .frame(height: height)
        .shadow(color: Color.black.opacity(0.24), radius: 26, y: 14)
    }

    private var primaryButtonFill: some View {
        LinearGradient(
            colors: [
                Color(red: 0.34, green: 0.43, blue: 0.60).opacity(0.92),
                Color(red: 0.24, green: 0.31, blue: 0.45).opacity(0.90)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var successButtonFill: some View {
        LinearGradient(
            colors: [
                Color(red: 0.26, green: 0.56, blue: 0.49).opacity(0.92),
                Color(red: 0.18, green: 0.40, blue: 0.35).opacity(0.90)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var buttonOutline: some View {
        RoundedRectangle(cornerRadius: 22)
            .stroke(Color.white.opacity(0.15), lineWidth: 1)
    }

    private func screenShell<Content: View>(
        maxWidth: CGFloat,
        padding: CGFloat,
        fillHeight: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack {
            content()
        }
        .frame(maxWidth: maxWidth)
        .frame(maxHeight: fillHeight ? .infinity : nil)
        .padding(padding)
        .background(
            RoundedRectangle(cornerRadius: 34)
                .fill(Color(red: 0.17, green: 0.21, blue: 0.31).opacity(0.74))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 34)
                .stroke(Color.white.opacity(0.13), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.28), radius: 34, y: 18)
        .padding(.horizontal, fillHeight ? 6 : 0)
        .padding(.vertical, fillHeight ? 10 : 0)
    }

    private func detailChip(title: String, value: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .textCase(.uppercase)
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.55))

            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func submitAndResetToWaitingRoom() {
        do {
            try viewModel.submitPatient()
            signedInMessage = patientSupportLines.randomElement() ?? "You're all set for group."
            screen = .signedInConfirmation

            Task {
                try? await Task.sleep(for: .seconds(2))
                await MainActor.run {
                    screen = .waitingRoom
                }
            }
        } catch {
            showMessage(error.localizedDescription)
        }
    }

    private func share(_ items: [Any]) {
        shareItems = items
        showingShareSheet = true
    }

    private func showMessage(_ message: String) {
        alertMessage = message
    }
}

struct StaffControlsView: View {
    @ObservedObject var viewModel: SignInViewModel
    let onShare: ([Any]) -> Void
    let onShowMessage: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showingExportSheet = false

    private func dismissThenShare(_ items: [Any]) {
        dismiss()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            onShare(items)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.staffUnlocked {
                    unlockedView
                } else {
                    lockedView
                }
            }
            .navigationTitle("Staff Controls")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showingExportSheet) {
            ExportSessionSheet(
                viewModel: viewModel,
                onShowMessage: onShowMessage
            )
        }
    }

    private var lockedView: some View {
        Form {
            Section("Azure Demo Sync") {
                if let email = viewModel.syncSignedInEmail {
                    LabeledContent("Connected as", value: email)
                    Text(viewModel.syncStatusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Button("Disconnect Sync") {
                        viewModel.signOutOfPatientFinder()
                    }
                    .buttonStyle(.bordered)
                } else {
                    TextField("Azure demo email", text: $viewModel.syncEmail)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()

                    SecureField("Password", text: $viewModel.syncPassword)

                    Text(viewModel.syncStatusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Button(viewModel.syncBusy ? "Connecting..." : "Connect Sync") {
                        Task {
                            await viewModel.signInToPatientFinder()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.syncBusy)
                }
            }

            Section("Unlock") {
                SecureField("6-digit code", text: $viewModel.staffCodeEntry)
                    .keyboardType(.numberPad)

                Button("Unlock") {
                    if !viewModel.unlockStaff() {
                        onShowMessage("Incorrect staff code.")
                    }
                }
                .buttonStyle(.borderedProminent)
            }

            Section("Current Session") {
                if let setup = viewModel.activeSetup {
                    LabeledContent("Counselor", value: setup.counselorName)
                    LabeledContent("Date", value: SignInFormatters.dateOnly.string(from: setup.date))
                    LabeledContent("Topic", value: setup.topic)
                    LabeledContent("Sign-Ins", value: "\(viewModel.signIns.count)")
                } else {
                    Text("No active session yet.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var unlockedView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                staffSection("Azure Demo Sync") {
                    if let email = viewModel.syncSignedInEmail {
                        LabeledContent("Connected as", value: email)
                    } else {
                        TextField("Azure demo email", text: $viewModel.syncEmail)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.emailAddress)
                            .autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)

                        SecureField("Password", text: $viewModel.syncPassword)
                            .textFieldStyle(.roundedBorder)
                    }

                    Text(viewModel.syncStatusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    HStack {
                        Button(viewModel.syncSignedInEmail == nil ? (viewModel.syncBusy ? "Connecting..." : "Connect Sync") : "Sync Sign-Ins Now") {
                            Task {
                                if viewModel.syncSignedInEmail == nil {
                                    await viewModel.signInToPatientFinder()
                                } else {
                                    await viewModel.syncAllSignIns()
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(viewModel.syncBusy)

                        if viewModel.syncSignedInEmail != nil {
                            Button("Disconnect") {
                                viewModel.signOutOfPatientFinder()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                staffSection("Session") {
                    if let setup = viewModel.activeSetup {
                        LabeledContent("Counselor", value: setup.counselorName)
                        LabeledContent("Location", value: setup.location)
                        LabeledContent("Date", value: SignInFormatters.dateOnly.string(from: setup.date))
                        LabeledContent("Time", value: "\(viewModel.startTimeText) - \(viewModel.endTimeText)")
                        LabeledContent("Topic", value: setup.topic)
                    } else {
                        Text("No active session.")
                            .foregroundStyle(.secondary)
                    }
                }

                staffSection("Captured Sign-Ins") {
                    if viewModel.signIns.isEmpty {
                        Text("No sign-ins yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($viewModel.signIns) { $signIn in
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("Patient name", text: $signIn.name)
                                    .textFieldStyle(.roundedBorder)
                                TextField("SAGE #", text: $signIn.sageNumber)
                                    .textInputAutocapitalization(.never)
                                    .textFieldStyle(.roundedBorder)

                                if let suggestion = viewModel.suggestion(for: signIn), signIn.sageNumber.isEmpty {
                                    Button("Apply suggested SAGE \(suggestion)") {
                                        viewModel.applySuggestion(suggestion, to: signIn.id)
                                    }
                                    .buttonStyle(.bordered)
                                }

                                HStack {
                                    Button("Save To Library") {
                                        viewModel.saveMapping(for: signIn)
                                        onShowMessage("Saved that name and SAGE number on this device.")
                                    }
                                    .buttonStyle(.bordered)

                                    Button("Remove", role: .destructive) {
                                        viewModel.removeSignIn(id: signIn.id)
                                    }
                                }
                            }
                            .padding(.vertical, 6)

                            if signIn.id != viewModel.signIns.last?.id {
                                Divider()
                            }
                        }
                    }
                }

                staffSection("Groups PDF") {
                    Text("Open a focused save screen so the counselor signature pad has room to work before the PDF goes to Patient Finder.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Button("Open Save Screen") {
                        showingExportSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                }

                staffSection("Data") {
                    Button("Share Session JSON") {
                        do {
                            guard let session = viewModel.exportedSession else {
                                throw SignInError.missingSetup
                            }
                            let url = try ExportSupport.exportJSON(for: session)
                            dismissThenShare([url])
                        } catch {
                            onShowMessage(error.localizedDescription)
                        }
                    }
                    .buttonStyle(.bordered)

                    Button("Lock Staff Controls") {
                        viewModel.lockStaff()
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding()
        }
    }

    private func staffSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
    }
}

private struct ExportSessionSheet: View {
    @ObservedObject var viewModel: SignInViewModel
    let onShowMessage: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var uploading = false
    @State private var matchSearchQueries: [ParticipantSignIn.ID: String] = [:]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                DatePicker("End time", selection: $viewModel.endTime, displayedComponents: .hourAndMinute)

                TextField("Counselor name for PDF", text: $viewModel.counselorSignName)
                    .textFieldStyle(.roundedBorder)

                Text("Counselor signature")
                    .font(.headline)

                SignaturePadView(signature: $viewModel.counselorSignature)
                    .frame(maxWidth: .infinity)
                    .frame(height: 280)

                VStack(alignment: .leading, spacing: 14) {
                    Text("Patient matching")
                        .font(.headline)

                    if viewModel.syncSignedInEmail == nil {
                        Text("Sign into Patient Finder in Staff Controls to load the patient list before saving this group.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if viewModel.remotePatients.isEmpty {
                        Text("Loading patient list from Patient Finder...")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.signIns) { signIn in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(signIn.name)
                                        .font(.subheadline.weight(.semibold))

                                    Spacer()

                                    if let match = viewModel.remotePatientMatch(for: signIn) {
                                        Text("Matched to \(match.full_name)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.green)
                                    } else {
                                        Text("Needs match")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }
                                }

                                if let match = viewModel.remotePatientMatch(for: signIn) {
                                    HStack {
                                        Text("MRN \(match.mrn ?? "—")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)

                                        Spacer()

                                        Button("Clear Match") {
                                            viewModel.clearAssignedPatient(for: signIn.id)
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                } else {
                                    TextField(
                                        "Search Patient Finder by name or MRN",
                                        text: Binding(
                                            get: { matchSearchQueries[signIn.id, default: signIn.name] },
                                            set: { matchSearchQueries[signIn.id] = $0 }
                                        )
                                    )
                                    .textFieldStyle(.roundedBorder)

                                    let searchText = matchSearchQueries[signIn.id, default: signIn.name]
                                    let candidates = viewModel.matchCandidates(for: searchText)

                                    if candidates.isEmpty {
                                        Text("No Patient Finder matches yet.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 10) {
                                                ForEach(candidates, id: \.id) { patient in
                                                    Button {
                                                        viewModel.assign(patient: patient, to: signIn.id)
                                                    } label: {
                                                        VStack(alignment: .leading, spacing: 4) {
                                                            Text(patient.full_name)
                                                                .font(.caption.weight(.semibold))
                                                                .foregroundStyle(.primary)
                                                            Text("MRN \(patient.mrn ?? "—")")
                                                                .font(.caption2)
                                                                .foregroundStyle(.secondary)
                                                        }
                                                        .padding(.horizontal, 12)
                                                        .padding(.vertical, 10)
                                                        .background(
                                                            RoundedRectangle(cornerRadius: 12)
                                                                .fill(Color(uiColor: .secondarySystemBackground))
                                                        )
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 16)
                                    .fill(Color(uiColor: .tertiarySystemBackground))
                            )
                        }
                    }
                }

                HStack {
                    Button("Clear Signature") {
                        viewModel.counselorSignature.clear()
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button(uploading ? "Saving..." : "Save To PatientFinder") {
                        do {
                            try viewModel.endSession()
                            uploading = true
                            Task {
                                do {
                                    try await viewModel.uploadGroupPDFToPatientFinder()
                                    await MainActor.run {
                                        uploading = false
                                        onShowMessage("The group PDF is now in Patient Finder under Groups.")
                                        dismiss()
                                    }
                                } catch {
                                    await MainActor.run {
                                        uploading = false
                                        onShowMessage(error.localizedDescription)
                                    }
                                }
                            }
                        } catch {
                            onShowMessage(error.localizedDescription)
                        }
                    }
                    .disabled(uploading)
                    .buttonStyle(.borderedProminent)
                }

                Text("This saves the finished group PDF directly into Patient Finder instead of opening the iPad share sheet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Spacer()
            }
            .padding(24)
            .navigationTitle("Save Group PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .task {
            await viewModel.loadRemotePatients(forceRefresh: false)
        }
    }
}

#Preview {
    ContentView()
}
