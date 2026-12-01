import SwiftUI
import MediaPlayer
import StoreKit
import UniformTypeIdentifiers

struct PracticeView: View {
    private enum ActiveSheet: Identifiable, Equatable {
        case purchaseUnlock
        case setup
        case musicLibraryPicker
        case addSongOptions
        case songRecorder

        var id: String {
            switch self {
            case .purchaseUnlock: return "purchaseUnlock"
            case .setup: return "setup"
            case .musicLibraryPicker: return "musicLibraryPicker"
            case .addSongOptions: return "addSongOptions"
            case .songRecorder: return "songRecorder"
            }
        }
    }

    private enum PendingPostDismissAction: Equatable {
        case showSheet(ActiveSheet)
        case showOnboarding
        case showFileImporter
        case requestMusicLibrary
        case showSongLinkPrompt
        case showRenamePrompt
        case showDeleteConfirm
    }

    @StateObject private var viewModel = PracticeViewModel()
    @StateObject private var fullAccessStore = FullAccessStore()
    @AppStorage(AppStorageKeys.hasSeenOnboarding) private var hasSeenOnboarding = false
    @AppStorage(AppStorageKeys.callAndResponseEnabled) private var callAndResponseEnabled = false
    @AppStorage(AppStorageKeys.sensitivity) private var storedSensitivity = 0.035
    @AppStorage(AppStorageKeys.layout) private var storedLayout = HarmonicaLayout.diatonicC.rawValue
    @AppStorage(AppStorageKeys.selectedSongID) private var storedSelectedSongID = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppStorageKeys.reviewPromptedVersion) private var reviewPromptedVersion = ""

    @State private var activeSheet: ActiveSheet?
    @State private var pendingPostDismissAction: PendingPostDismissAction?
    @State private var pendingUnlockedImportAction: PendingPostDismissAction?
    @State private var showOnboarding = false
    @State private var onboardingStep = 0
    @State private var permissionAlertMessage: String?
    @State private var errorAlertMessage: String?
    @State private var showRemoveAudioConfirm = false
    @State private var pendingRemoveAudioID: UUID?
    @State private var showDeleteRecordingConfirm = false
    @State private var pendingDeleteRecordingID: UUID?
    @State private var showRenamePrompt = false
    @State private var pendingRenameRecordingID: UUID?
    @State private var isSongImporterPresented = false
    @State private var showSongLinkPrompt = false
    @State private var songLinkText = ""
    @State private var renameText = ""
    @State private var recordedSongTitle = ""
    @State private var microphoneRequestID: UUID?
    @State private var microphoneStartTask: Task<Void, Never>?
    @State private var musicLibraryRequestID: UUID?
    @State private var songRecordingRequestID: UUID?
    @State private var songRecordingStartTask: Task<Void, Never>?
    @State private var lastMissHapticDate = Date.distantPast
    @State private var hasRestoredPreferences = false
    @State private var showRecoveryAlert = false
    @State private var pendingReviewPromptTask: Task<Void, Never>?
    @State private var callAndResponseTask: Task<Void, Never>?
    #if DEBUG
    @State private var interceptedReviewRequestCount = 0
    #endif

    private var isStartingSongRecording: Bool { songRecordingRequestID != nil }

    var body: some View {
        practiceScreen
            .onAppear {
                restorePreferencesIfNeeded()
                showOnboarding = !hasSeenOnboarding
                viewModel.hasFullAccess = fullAccessStore.hasFullAccess
                #if DEBUG
                UITestFixtures.importChordIfRequested(into: viewModel)
                #endif
            }
            .onChange(of: fullAccessStore.hasFullAccess) { _, unlocked in
                viewModel.hasFullAccess = unlocked
                if unlocked {
                    viewModel.requiresImportUnlock = false
                    if activeSheet == .purchaseUnlock || pendingPostDismissAction == .showSheet(.purchaseUnlock) {
                        pendingPostDismissAction = pendingUnlockedImportAction
                        activeSheet = nil
                    }
                    pendingUnlockedImportAction = nil
                }
            }
            .onChange(of: viewModel.requiresImportUnlock) { _, required in
                if required {
                    guard !fullAccessStore.hasFullAccess,
                          pendingPostDismissAction != .showSheet(.purchaseUnlock) else { return }
                    presentSheet(.purchaseUnlock)
                } else if activeSheet == .purchaseUnlock {
                    activeSheet = nil
                }
            }
            .onChange(of: viewModel.isPracticeComplete) { _, completed in
                promptForReviewIfAppropriate(completed: completed)
            }
            .onChange(of: viewModel.lastSuccessfulSongImportID) { _, importID in
                guard importID != nil else { return }
                queueReviewRequest()
            }
            .onChange(of: viewModel.lastSuccessfulFreestyleRecordingID) { _, recordingID in
                guard recordingID != nil else { return }
                queueReviewRequest()
            }
            .onChange(of: showOnboarding) { _, presented in
                if presented {
                    pendingReviewPromptTask?.cancel()
                    pendingReviewPromptTask = nil
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background {
                    pendingReviewPromptTask?.cancel()
                    callAndResponseTask?.cancel()
                    cancelMicrophoneStart()
                    musicLibraryRequestID = nil
                    cancelPendingSongRecordingStart()
                    viewModel.handleAppDidEnterBackground()
                }
            }
            .onChange(of: viewModel.isRecordingSong) { _, recording in
                if !recording, activeSheet == .songRecorder, viewModel.recoverableSongTake != nil {
                    activeSheet = nil
                }
            }
            .onChange(of: availableRecoveryID, initial: true) { _, id in
                if id != nil { showRecoveryAlert = true }
            }
            .onDisappear {
                pendingReviewPromptTask?.cancel()
                pendingReviewPromptTask = nil
                callAndResponseTask?.cancel()
                callAndResponseTask = nil
                cancelMicrophoneStart()
                musicLibraryRequestID = nil
                cancelPendingSongRecordingStart()
            }
    }

    private var practiceScreen: some View {
        GeometryReader { proxy in
            let layout = AdaptivePracticeLayout.resolve(
                size: proxy.size,
                usesLargeText: dynamicTypeSize >= .xxLarge,
                usesAccessibilityText: dynamicTypeSize.isAccessibilitySize
            )

            ZStack {
                backgroundLayer

                VStack(spacing: layout.contentSpacing) {
                    if dynamicTypeSize.isAccessibilitySize {
                        ScrollView {
                            practiceContent(layout: layout)
                                .frame(maxWidth: layout.contentMaxWidth)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, layout.horizontalPadding)
                        }
                        .accessibilityIdentifier("accessible-practice-content")
                        .allowsHitTesting(!showOnboarding && !viewModel.isImportingSong)
                    } else {
                        practiceContent(layout: layout)
                            .frame(maxWidth: layout.contentMaxWidth)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.horizontal, layout.horizontalPadding)
                            .allowsHitTesting(!showOnboarding && !viewModel.isImportingSong)
                    }

                    controlsPanel(usesCompactLayout: layout.isCompactHeight)
                        .disabled(showOnboarding || viewModel.isImportingSong)
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(showOnboarding || viewModel.isImportingSong)

                if viewModel.isImportingSong {
                    importingOverlay
                }
            }
            .overlayPreferenceValue(OnboardingCoachTargetKey.self) { targets in
                GeometryReader { overlayProxy in
                    if showOnboarding {
                        onboardingOverlay(
                            targetFrame: targets[currentOnboardingTarget].map { overlayProxy[$0] }
                        )
                        .transition(.opacity)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: onboardingStep)
        }
        .overlay(alignment: .topLeading) {
            #if DEBUG
            if UITestFixtures.observesReviewRequests {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("review-request-status")
                    .accessibilityLabel("Review request status")
                    .accessibilityValue("\(reviewPromptedVersion.isEmpty ? "unrequested" : "requested"):\(interceptedReviewRequestCount)")
                    .allowsHitTesting(false)
            }
            #endif
        }
        .onChange(of: viewModel.acceptedNoteCount) { oldCount, newCount in
            guard newCount > oldCount else { return }
            triggerHapticFeedback(for: .hit)
        }
        .onChange(of: viewModel.matchState) { oldValue, newValue in
            if newValue == .miss && oldValue != .miss {
                triggerHapticFeedback(for: .miss)
            }
        }
        .onChange(of: viewModel.selectedSong) { oldValue, newValue in
            storedSelectedSongID = newValue?.id ?? ""
            if oldValue?.id != newValue?.id {
                playCallAndResponseReferenceIfNeeded()
            }
        }
        .onChange(of: viewModel.sensitivity) { _, newValue in
            storedSensitivity = newValue
        }
        .onChange(of: viewModel.selectedLayout) { _, newValue in
            storedLayout = newValue.rawValue
        }
        .onChange(of: viewModel.currentNoteIndex) { _, _ in
            playCallAndResponseReferenceIfNeeded()
        }
        .sheet(item: $activeSheet, onDismiss: handleActiveSheetDismiss) { sheet in
            sheetContent(for: sheet)
        }
        .alert(
            "Permission Needed",
            isPresented: Binding(
                get: { permissionAlertMessage != nil },
                set: { if !$0 { permissionAlertMessage = nil } }
            )
        ) {
            Button("Open Settings") {
                openAppSettings()
            }
            Button("OK", role: .cancel) { permissionAlertMessage = nil }
        } message: {
            Text(permissionAlertMessage ?? "")
        }
        .alert(
            "Harmonica Learner",
            isPresented: Binding(
                get: { errorAlertMessage != nil },
                set: { if !$0 { errorAlertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { errorAlertMessage = nil }
        } message: {
            Text(errorAlertMessage ?? "")
        }
        .alert("Paste Song Link", isPresented: $showSongLinkPrompt) {
            TextField("Spotify, YouTube, Apple Music, or audio URL", text: $songLinkText)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
            Button("Analyze") {
                viewModel.importSong(fromLink: songLinkText)
                songLinkText = ""
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Direct audio links work locally. Streaming-service links require an authorized transcription provider.")
        }
        .alert(
            "Song Link",
            isPresented: Binding(
                get: { viewModel.songLinkErrorMessage != nil },
                set: { if !$0 { viewModel.songLinkErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { viewModel.songLinkErrorMessage = nil }
        } message: {
            Text(viewModel.songLinkErrorMessage ?? "")
        }
        .alert("Rename Saved Song", isPresented: $showRenamePrompt) {
            TextField("Song name", text: $renameText)
            Button("Save") {
                defer { pendingRenameRecordingID = nil }
                guard let id = pendingRenameRecordingID else { return }
                do {
                    try viewModel.renameRecording(id: id, to: renameText)
                } catch {
                    errorAlertMessage = "Could not rename this song: \(error.localizedDescription)"
                }
            }
            Button("Cancel", role: .cancel) {
                pendingRenameRecordingID = nil
            }
        } message: {
            Text("This changes the name in your saved practice library.")
        }
        .alert("Keep Recorded Take?", isPresented: $showRecoveryAlert, presenting: viewModel.recoverableSongTake) { take in
            if !take.isFreestyle && take.capturedNotes.isEmpty {
                Button("Retry Analysis") {
                    viewModel.retryRecoverableSongTake(id: take.id)
                }
            }
            Button(take.capturedNotes.isEmpty ? "Save Audio Only" : "Save Recording") {
                viewModel.saveRecoverableSongTake(id: take.id)
            }
            Button("Discard Recording", role: .destructive) {
                viewModel.discardRecoverableSongTake(id: take.id)
            }
            Button("Later", role: .cancel) {}
        } message: { take in
            Text("\(take.title)\n\(take.failureMessage)")
        }
        .fileImporter(
            isPresented: $isSongImporterPresented,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    viewModel.importSong(from: url)
                }
            case .failure(let error):
                errorAlertMessage = "Could not open that song: \(error.localizedDescription)"
            }
        }
        .confirmationDialog(
            "Remove Background Audio?",
            isPresented: $showRemoveAudioConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove Audio", role: .destructive) {
                defer { pendingRemoveAudioID = nil }
                guard let id = pendingRemoveAudioID else { return }
                do {
                    try viewModel.removeFreestyleAudio(id: id)
                } catch {
                    errorAlertMessage = "Could not remove background audio: \(error.localizedDescription)"
                }
            }
            Button("Cancel", role: .cancel) { pendingRemoveAudioID = nil }
        } message: {
            Text("This keeps the note targets for practice, but deletes the saved playback audio.")
        }
        .confirmationDialog(
            "Delete Saved Song?",
            isPresented: $showDeleteRecordingConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                defer { pendingDeleteRecordingID = nil }
                guard let id = pendingDeleteRecordingID else { return }
                do {
                    try viewModel.deleteRecording(id: id)
                } catch {
                    errorAlertMessage = "Could not delete this song: \(error.localizedDescription)"
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteRecordingID = nil
            }
        } message: {
            Text("This permanently deletes the saved notes and audio from this device.")
        }
    }

    @ViewBuilder
    private func sheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .purchaseUnlock:
            purchaseOverlay
        case .setup:
            PracticeSetupSheet(
                selectedLayout: $viewModel.selectedLayout,
                sensitivity: $viewModel.sensitivity,
                callAndResponseEnabled: $callAndResponseEnabled,
                audioService: viewModel.audioService,
                fullAccessStore: fullAccessStore,
                isCalibrating: viewModel.isCalibratingSensitivity,
                onAutoCalibrate: autoCalibrateSensitivity,
                onShowQuickStart: {
                    if viewModel.isFreestyleRecording {
                        do {
                            try viewModel.stopFreestyleRecordingAndSave(selectSavedSong: false)
                        } catch {
                            activeSheet = nil
                            return
                        }
                    }
                    viewModel.exitFreestyleMode()
                    pendingPostDismissAction = .showOnboarding
                    activeSheet = nil
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(.ultraThinMaterial)
        case .musicLibraryPicker:
            MusicLibraryPicker { assetURL, title in
                activeSheet = nil
                viewModel.importSongFromMusicLibrary(assetURL: assetURL, title: title)
            } onFailure: { message in
                activeSheet = nil
                errorAlertMessage = message
            } onCancel: {
                activeSheet = nil
            }
        case .addSongOptions:
            AddPracticeSongSheet(
                libraryImportCount: viewModel.successfulSongImports,
                hasFullAccess: fullAccessStore.hasFullAccess,
                onChooseFile: { queueAfterAddSheet(.showFileImporter) },
                onChooseMusic: { queueAfterAddSheet(.requestMusicLibrary) },
                onRecordSong: {
                    recordedSongTitle = ""
                    queueAfterAddSheet(.showSheet(.songRecorder))
                },
                onPasteLink: { queueAfterAddSheet(.showSongLinkPrompt) }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        case .songRecorder:
            songRecorderSheet
                .interactiveDismissDisabled(viewModel.isRecordingSong || isStartingSongRecording)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
                .presentationBackground(.ultraThinMaterial)
                .onDisappear {
                    cancelPendingSongRecordingStart()
                    if viewModel.isRecordingSong {
                        viewModel.cancelSongRecording()
                    }
                }
        }
    }

    private func presentSheet(_ sheet: ActiveSheet) {
        musicLibraryRequestID = nil
        guard pendingPostDismissAction == nil else { return }
        if activeSheet == nil {
            activeSheet = sheet
        } else if activeSheet != sheet {
            pendingPostDismissAction = .showSheet(sheet)
            activeSheet = nil
        }
    }

    private func handleActiveSheetDismiss() {
        if viewModel.requiresImportUnlock && !fullAccessStore.hasFullAccess && pendingPostDismissAction == nil {
            viewModel.requiresImportUnlock = false
            pendingUnlockedImportAction = nil
        }

        guard let action = pendingPostDismissAction else { return }
        pendingPostDismissAction = nil
        runPostDismissAction(action)
    }

    private func runPostDismissAction(_ action: PendingPostDismissAction) {
        switch action {
        case .showSheet(let sheet):
            activeSheet = sheet
        case .showOnboarding:
            onboardingStep = 0
            showOnboarding = true
        case .showFileImporter:
            isSongImporterPresented = true
        case .requestMusicLibrary:
            requestMusicLibraryAccess()
        case .showSongLinkPrompt:
            showSongLinkPrompt = true
        case .showRenamePrompt:
            showRenamePrompt = true
        case .showDeleteConfirm:
            showDeleteRecordingConfirm = true
        }
    }

    private func queueAfterAddSheet(_ action: PendingPostDismissAction) {
        if viewModel.authorizeSongImport() {
            pendingPostDismissAction = action
            activeSheet = nil
        } else {
            pendingUnlockedImportAction = action
            pendingPostDismissAction = .showSheet(.purchaseUnlock)
            activeSheet = nil
        }
    }

    private func practiceContent(layout: AdaptivePracticeLayout) -> some View {
        VStack(spacing: layout.contentSpacing) {
            HeaderView(
                selectedSong: viewModel.selectedSong,
                songs: viewModel.songs,
                isFreestyleMode: viewModel.isFreestyleMode,
                selectedSongIsImported: viewModel.selectedRecordingIsImportedSong,
                usesCompactLayout: layout.usesCompactHeader,
                usesDenseLayout: layout.isCompactHeight,
                preferredTextSize: dynamicTypeSize,
                onToggleFreestyleMode: handleFreestyleModeToggle,
                onSelectSong: { _ = selectSongForPractice($0) },
                onShowSetup: { presentSheet(.setup) },
                onAddSong: { presentSheet(.addSongOptions) },
                onRenameSong: prepareRename,
                onDeleteSong: prepareDelete
            )
            .accessibilityHidden(showOnboarding || viewModel.isImportingSong)

            if let notice = viewModel.noticeMessage {
                noticeBanner(notice)
            }

            if viewModel.recoverableSongTake != nil {
                Button("Recover Recording") { showRecoveryAlert = true }
                    .buttonStyle(.bordered)
            }

            if viewModel.isFreestyleMode {
                freestyleContent(layout: layout)
            } else {
                guidedContent(layout: layout)
            }
        }
    }

    @ViewBuilder
    private func guidedContent(layout: AdaptivePracticeLayout) -> some View {
        if layout.usesTwoColumnPractice {
            HStack(spacing: layout.contentSpacing) {
                targetNoteContent(usesCompactLayout: layout.isCompactHeight, usesHorizontalLayout: layout.usesCompactHeader)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                pitchAndProgressContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            targetNoteContent(usesCompactLayout: layout.isCompactHeight)
                .frame(maxHeight: .infinity)
            pitchAndProgressContent
        }
    }

    @ViewBuilder
    private func freestyleContent(layout: AdaptivePracticeLayout) -> some View {
        if layout.usesTwoColumnPractice {
            freestyleLiveCard
                .frame(maxWidth: 760)
        } else {
            freestyleLiveCard
        }
    }

    private func targetNoteContent(usesCompactLayout: Bool, usesHorizontalLayout: Bool = false) -> some View {
        TargetNoteView(
            targetNote: viewModel.currentTargetNote,
            targetHole: viewModel.currentTargetHole,
            sourceNotes: viewModel.currentTargetEvent?.sourceNotes,
            hasUnrecoveredAudio: viewModel.selectedRecording?.notes.isEmpty == true,
            detectedPitch: viewModel.detectedPitch,
            matchState: viewModel.matchState,
            acceptedNoteCount: viewModel.acceptedNoteCount,
            isAudioRunning: viewModel.isAudioRunning,
            isReferenceNotePlaying: viewModel.isReferenceNotePlaying,
            canProgress: viewModel.selectedFreestyleHasPlayableNotes,
            isComplete: viewModel.isPracticeComplete,
            usesCompactLayout: usesCompactLayout,
            usesHorizontalLayout: usesHorizontalLayout,
            onRestart: viewModel.startNewAttempt,
            onSkip: viewModel.advanceNote,
            onToggleReferenceNote: handleReferenceNoteToggle
        )
        .accessibilityHidden(showOnboarding || viewModel.isImportingSong)
    }

    private var pitchAndProgressContent: some View {
        ProgressTrackView(
            song: viewModel.selectedSong,
            currentNoteIndex: viewModel.currentNoteIndex,
            matchState: viewModel.matchState,
            layout: viewModel.selectedLayout,
            isComplete: viewModel.isPracticeComplete,
            arrangementExplanation: viewModel.selectedRecording?.arrangement?.explanation
        )
        .accessibilityHidden(showOnboarding || viewModel.isImportingSong)
    }

    private var freestyleLiveCard: some View {
        VStack(spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(viewModel.isFreestyleRecording ? AppColors.missGradientStart : AppColors.textTertiary)
                        .frame(width: 9, height: 9)
                    Text(viewModel.isFreestyleRecording ? "REC" : "Ready")
                        .font(AppTypography.caption.weight(.semibold))
                        .foregroundStyle(AppColors.textSecondary)
                }

                Spacer()

                Text(formattedElapsed(viewModel.freestyleElapsed))
                    .font(AppTypography.mono.monospacedDigit())
                    .foregroundStyle(AppColors.textSecondary)
                    .accessibilityIdentifier("freestyleElapsedTime")
            }

            DetectedPitchView(
                pitch: viewModel.detectedPitch,
                matchState: viewModel.matchState,
                showsSurface: false
            )

            Text(viewModel.isFreestyleRecording
                 ? "Keep playing. Notes and audio are being saved on this device."
                 : "Start recording when you’re ready to capture notes and audio.")
                .font(AppTypography.caption)
                .foregroundStyle(AppColors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxHeight: .infinity)
        .liquidGlass(cornerRadius: 18, intensity: 0.03)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("freestyle-live-card")
    }

    private var importingOverlay: some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                if let progress = viewModel.importProgress {
                    ProgressView(value: progress)
                        .tint(AppColors.primaryGradientStart)
                        .frame(maxWidth: 260)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(AppTypography.mono.monospacedDigit())
                        .foregroundStyle(AppColors.textSecondary)
                } else {
                    ProgressView()
                        .tint(AppColors.primaryGradientStart)
                        .scaleEffect(1.15)
                }
                Text("Finding a playable harmonica line…")
                    .font(AppTypography.bodyStrong)
                    .foregroundStyle(AppColors.textPrimary)
                Text("Melody and chord tones become a playable arrangement. Dense mixes may be less accurate.")
                    .font(AppTypography.caption)
                    .foregroundStyle(AppColors.textSecondary)
                    .multilineTextAlignment(.center)
                if viewModel.canCancelSongImport {
                    Button("Cancel Analysis", role: .cancel) {
                        viewModel.cancelSongImport()
                    }
                    .buttonStyle(StudioControlButtonStyle())
                }
            }
            .padding(20)
            .liquidGlass(cornerRadius: 18, intensity: 0.04)
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
        }
    }

    private var songRecorderSheet: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    if isStartingSongRecording {
                        ProgressView()
                            .controlSize(.large)
                            .tint(AppColors.primaryGradientStart)
                            .frame(width: 48, height: 48)
                    } else {
                        Image(systemName: viewModel.isRecordingSong ? "waveform.circle.fill" : "mic.circle.fill")
                            .font(.system(size: 48))
                            .foregroundStyle(viewModel.isRecordingSong ? AppColors.missGradientStart : AppColors.primaryGradientStart)
                    }
                    Text(isStartingSongRecording ? "Preparing the recorder…" : (viewModel.isRecordingSong ? "Recording the song…" : "Record a Playing Song"))
                        .font(AppTypography.title)
                        .foregroundStyle(AppColors.textPrimary)
                    Text(viewModel.isRecordingSong
                         ? "Play the song near this device. The full recording is analyzed; clearer audio gives better note and chord estimates."
                         : "Play a song on another device or perform nearby. Audio stays on this device and becomes an approximate harmonica arrangement with chord tones played in sequence. Other apps’ internal audio is not captured.")
                        .font(AppTypography.caption)
                        .foregroundStyle(AppColors.textSecondary)
                        .multilineTextAlignment(.center)
                }

                TextField("Song name (optional)", text: $recordedSongTitle)
                    .textFieldStyle(.roundedBorder)
                    .disabled(viewModel.isRecordingSong || isStartingSongRecording)

                Text(formattedElapsed(viewModel.songRecordingElapsed))
                    .font(AppTypography.mono.monospacedDigit())
                    .foregroundStyle(AppColors.textPrimary)

                Button {
                    handleSongRecordingToggle()
                } label: {
                    Label(viewModel.isRecordingSong ? "Stop and Analyze" : "Start Recording",
                          systemImage: viewModel.isRecordingSong ? "stop.fill" : "record.circle")
                        .frame(maxWidth: .infinity, minHeight: 46)
                }
                .buttonStyle(StudioControlButtonStyle(isProminent: true, tint: viewModel.isRecordingSong ? AppGradients.miss : AppGradients.primary))
                .disabled(isStartingSongRecording)

                if viewModel.isRecordingSong {
                    Button("Discard Recording", role: .destructive) {
                        viewModel.cancelSongRecording()
                        activeSheet = nil
                    }
                } else {
                    Button("Cancel", role: .cancel) {
                        cancelPendingSongRecordingStart()
                        activeSheet = nil
                    }
                    .foregroundStyle(AppColors.textSecondary)
                }
            }
            .padding(22)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }

    private func noticeBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppColors.primaryGradientStart)
            Text(message)
                .font(AppTypography.caption)
                .foregroundStyle(AppColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.07))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Notice: \(message)")
    }

    private var currentOnboardingTarget: OnboardingCoachTarget {
        switch onboardingStep {
        case 0: return .songLibrary
        case 1: return .targetNote
        case 2: return .practiceStyle
        default: return .primaryAction
        }
    }

    private func onboardingOverlay(targetFrame: CGRect?) -> some View {
        OnboardingCoachOverlay(
            stepIndex: onboardingStep,
            targetFrame: targetFrame,
            onBack: { onboardingStep = max(0, onboardingStep - 1) },
            onNext: { onboardingStep = min(3, onboardingStep + 1) },
            onFinishWithMicrophone: requestMicPermissionFromOnboarding,
            onFinishWithoutMicrophone: finishOnboardingWithoutMicrophone
        )
    }

    private var purchaseOverlay: some View {
        ZStack {
            AppColors.backgroundDeep.ignoresSafeArea()
            BackgroundGradientView().opacity(0.45).ignoresSafeArea()

            if !fullAccessStore.hasCheckedEntitlement {
                ProgressView("Checking purchase…")
                    .tint(AppColors.cyanAccent)
                    .foregroundStyle(AppColors.textPrimary)
            } else {
                ScrollView {
                    VStack(spacing: 20) {
                        Image(systemName: "music.note.house.fill")
                            .font(.system(size: 54, weight: .light))
                            .foregroundStyle(AppColors.cyanAccent)
                            .padding(.top, 12)

                        Text("Keep the music going")
                            .font(AppTypography.hero)
                            .foregroundStyle(AppColors.textPrimary)
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.7)

                        Text("Your first five song imports are free. Unlock unlimited imports with a one-time purchase. You can keep practicing all your saved songs for free.")
                            .font(AppTypography.body)
                            .foregroundStyle(AppColors.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        VStack(alignment: .leading, spacing: 12) {
                            onboardingRow(icon: "checkmark.circle.fill", text: "Practice all your saved songs")
                            onboardingRow(icon: "checkmark.circle.fill", text: "Unlimited imports from Files, Music Library, recordings, and supported links")
                            onboardingRow(icon: "checkmark.circle.fill", text: "One-time purchase, no subscription")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .liquidGlass(cornerRadius: 20, intensity: 0.04)

                        Button {
                            Task { await fullAccessStore.purchase() }
                        } label: {
                            Text(fullAccessStore.product.map { "Unlock for \($0.displayPrice)" } ?? "Purchase unavailable")
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(StudioControlButtonStyle(isProminent: true, tint: AppGradients.primary))
                        .disabled(fullAccessStore.product == nil || fullAccessStore.isBusy)

                        Button("Continue Practicing") {
                            pendingUnlockedImportAction = nil
                            viewModel.requiresImportUnlock = false
                            activeSheet = nil
                        }
                        .frame(minHeight: 44)

                        Button("Restore Purchase") {
                            Task { await fullAccessStore.restore() }
                        }
                        .frame(minHeight: 44)
                        .disabled(fullAccessStore.isBusy)

                        if fullAccessStore.product == nil {
                            Button(fullAccessStore.isLoadingProduct ? "Loading Purchase…" : "Retry Purchase Loading") {
                                Task { await fullAccessStore.loadProduct(clearActionError: true) }
                            }
                            .frame(minHeight: 44)
                            .disabled(fullAccessStore.isBusy || fullAccessStore.isLoadingProduct)
                        }

                        if fullAccessStore.isBusy || fullAccessStore.isLoadingProduct {
                            ProgressView().tint(AppColors.cyanAccent)
                        }
                        if let error = fullAccessStore.errorMessage ?? fullAccessStore.productErrorMessage {
                            Text(error)
                                .font(AppTypography.caption)
                                .foregroundStyle(AppColors.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 24)
                }
            }
        }
        .accessibilityAddTraits(.isModal)
    }

    private func controlsPanel(usesCompactLayout: Bool) -> some View {
        controlsContent(usesCompactLayout: usesCompactLayout)
            .accessibilityHidden(showOnboarding || viewModel.isImportingSong)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
    }

    private func controlsContent(usesCompactLayout: Bool) -> some View {
        ControlsView(
            isAudioRunning: viewModel.isAudioRunning,
            isFreestyleMode: viewModel.isFreestyleMode,
            isFreestyleRecording: viewModel.isFreestyleRecording,
            canPlayFreestyleAudio: viewModel.selectedFreestyleHasAudio,
            isFreestylePlayingAudio: viewModel.isFreestylePlayingAudio,
            isFreestyleSong: viewModel.selectedSongIsFreestyle,
            isImportedSong: viewModel.selectedRecordingIsImportedSong,
            canPlaySynthesizedCover: viewModel.selectedSongHasPlayableNotes,
            isSynthesizedCoverPlaying: viewModel.isSynthesizedCoverPlaying,
            usesCompactLayout: usesCompactLayout,
            onPrimaryAction: {
                if viewModel.isFreestyleMode {
                    handleFreestyleRecordingToggle()
                } else {
                    handleControlsStartStop()
                }
            },
            onToggleFreestylePlayback: handleFreestylePlaybackToggle,
            onRemoveFreestyleAudio: handleRemoveFreestyleAudio,
            onDeleteRecording: handleDeleteSelectedRecording,
            onToggleSynthesizedCover: handleSynthesizedCoverToggle
        )
    }

    private func onboardingRow(icon: String, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppColors.primaryGradientStart)
                .frame(width: 16)

            Text(text)
                .font(AppTypography.caption)
                .foregroundStyle(AppColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var backgroundLayer: some View {
        ZStack {
            AppColors.backgroundDeep
            BackgroundGradientView().opacity(0.45)
        }
        .ignoresSafeArea()
    }

    private func requestMicPermissionFromOnboarding() {
        ensureAudioReady(
            permissionMessage: "Microphone access is required to detect notes. Enable it in Settings.",
            isStillRelevant: { showOnboarding }
        ) {
            hasSeenOnboarding = true
            showOnboarding = false
            playCallAndResponseReferenceIfNeeded()
        }
    }

    private func finishOnboardingWithoutMicrophone() {
        cancelMicrophoneStart()
        hasSeenOnboarding = true
        showOnboarding = false
    }

    private func handleAudioToggle(triggerCallAndResponse: Bool = false) {
        if viewModel.isAudioRunning || microphoneRequestID != nil {
            cancelMicrophoneStart()
            callAndResponseTask?.cancel()
            viewModel.stopCurrentReferenceNote()
            viewModel.audioService.stop()
            return
        }

        ensureAudioReady(permissionMessage: "Microphone access is required to start listening. Enable it in Settings.") {
            if triggerCallAndResponse { playCallAndResponseReferenceIfNeeded() }
        }
    }

    private func handleControlsStartStop() {
        handleAudioToggle(triggerCallAndResponse: true)
    }

    private func handleFreestyleModeToggle() {
        cancelMicrophoneStart()
        callAndResponseTask?.cancel()
        if viewModel.isFreestyleMode {
            if viewModel.isFreestyleRecording {
                do {
                    try viewModel.stopFreestyleRecordingAndSave()
                } catch {
                    errorAlertMessage = "Could not finish recording: \(error.localizedDescription)"
                }
            }
            viewModel.exitFreestyleMode()
        } else {
            viewModel.enterFreestyleMode()
        }
    }

    private func handleFreestyleRecordingToggle() {
        guard !showOnboarding else { return }

        if viewModel.isFreestyleRecording {
            do {
                try viewModel.stopFreestyleRecordingAndSave()
            } catch {
                errorAlertMessage = "Could not save freestyle recording: \(error.localizedDescription)"
            }
            return
        }

        ensureAudioReady(
            permissionMessage: "Microphone access is required to record freestyle sessions. Enable it in Settings.",
            isStillRelevant: { viewModel.isFreestyleMode }
        ) {
            do {
                try await viewModel.startFreestyleRecording()
            } catch is CancellationError {
                return
            } catch {
                errorAlertMessage = "Could not start freestyle recording: \(error.localizedDescription)"
            }
        }
    }

    private func requestMusicLibraryAccess() {
        guard !viewModel.requiresImportUnlock, scenePhase != .background else { return }
        let requestID = UUID()
        musicLibraryRequestID = requestID
        MPMediaLibrary.requestAuthorization { status in
            DispatchQueue.main.async {
                guard musicLibraryRequestID == requestID else { return }
                musicLibraryRequestID = nil
                guard !viewModel.requiresImportUnlock, scenePhase != .background,
                      activeSheet == nil, pendingPostDismissAction == nil else { return }
                if status == .authorized {
                    presentSheet(.musicLibraryPicker)
                } else {
                    permissionAlertMessage = "Music Library access is required to choose local songs. Enable it in Settings, or import an audio file from Files instead."
                }
            }
        }
    }

    private var availableRecoveryID: UUID? {
        guard scenePhase == .active, activeSheet == nil, !showOnboarding else { return nil }
        return viewModel.recoverableSongTake?.id
    }

    private func promptForReviewIfAppropriate(completed: Bool) {
        guard completed else { return }
        let songID = viewModel.selectedSong?.id
        queueReviewRequest(delay: .seconds(2)) {
            viewModel.isPracticeComplete && viewModel.selectedSong?.id == songID
        }
    }

    private func queueReviewRequest(
        delay: Duration = .milliseconds(650),
        isStillRelevant: @escaping @MainActor () -> Bool = { true }
    ) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        guard reviewPromptedVersion != version, hasSeenOnboarding, !showOnboarding else { return }

        pendingReviewPromptTask?.cancel()
        pendingReviewPromptTask = Task { @MainActor in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard scenePhase == .active,
                  !Task.isCancelled,
                  reviewPromptedVersion != version,
                  activeSheet == nil,
                  !showOnboarding,
                  !viewModel.requiresImportUnlock,
                  !viewModel.isImportingSong,
                  !viewModel.isFreestyleRecording,
                  !viewModel.isRecordingSong,
                  !showRecoveryAlert,
                  isStillRelevant() else { return }
            reviewPromptedVersion = version
            #if DEBUG
            if UITestFixtures.observesReviewRequests {
                interceptedReviewRequestCount += 1
                return
            }
            #endif
            requestReview()
        }
    }

    private func handleSongRecordingToggle() {
        guard !isStartingSongRecording else { return }

        if viewModel.isRecordingSong {
            do {
                try viewModel.stopSongRecordingAndAnalyze()
                activeSheet = nil
            } catch {
                errorAlertMessage = "Could not finish the song recording: \(error.localizedDescription)"
            }
            return
        }

        guard scenePhase != .background else { return }
        let requestID = UUID()
        songRecordingRequestID = requestID
        viewModel.audioService.requestPermission { granted in
            guard songRecordingRequestID == requestID else { return }
            guard activeSheet == .songRecorder, scenePhase != .background else {
                songRecordingRequestID = nil
                return
            }
            guard granted else {
                songRecordingRequestID = nil
                permissionAlertMessage = "Microphone access is required to record a playing song. Enable it in Settings."
                return
            }
            songRecordingStartTask = Task { @MainActor in
                defer {
                    if songRecordingRequestID == requestID {
                        songRecordingRequestID = nil
                        songRecordingStartTask = nil
                    }
                }
                do {
                    try Task.checkCancellation()
                    guard songRecordingRequestID == requestID, activeSheet == .songRecorder,
                          scenePhase != .background else { return }
                    try await viewModel.startSongRecording(title: recordedSongTitle)
                } catch is CancellationError {
                    return
                } catch {
                    guard songRecordingRequestID == requestID else { return }
                    errorAlertMessage = "Could not start song recording: \(error.localizedDescription)"
                }
            }
        }
    }

    private func cancelPendingSongRecordingStart() {
        songRecordingRequestID = nil
        songRecordingStartTask?.cancel()
        songRecordingStartTask = nil
    }

    private func handleFreestylePlaybackToggle() {
        if viewModel.isFreestylePlayingAudio {
            viewModel.stopSelectedFreestyleAudio()
            return
        }

        Task { @MainActor in
            do {
                try await viewModel.playSelectedFreestyleAudio()
            } catch {
                errorAlertMessage = "Could not play recording: \(error.localizedDescription)"
            }
        }
    }

    private func handleReferenceNoteToggle() {
        if viewModel.isReferenceNotePlaying {
            viewModel.stopCurrentReferenceNote()
            return
        }

        Task { @MainActor in
            do {
                try await viewModel.playCurrentReferenceNote()
            } catch {
                errorAlertMessage = "Could not play the reference note: \(error.localizedDescription)"
            }
        }
    }

    private func handleSynthesizedCoverToggle() {
        if viewModel.isSynthesizedCoverPlaying {
            viewModel.stopSelectedSynthesizedCover()
            return
        }

        Task { @MainActor in
            do {
                try await viewModel.playSelectedSynthesizedCover()
            } catch {
                errorAlertMessage = "Could not play the harmonica cover: \(error.localizedDescription)"
            }
        }
    }

    @discardableResult
    private func selectSongForPractice(_ song: HarmonicaSong) -> Bool {
        do {
            try viewModel.selectSongForGuidedPractice(song)
            return true
        } catch {
            errorAlertMessage = "Could not finish the freestyle recording: \(error.localizedDescription)"
            return false
        }
    }

    private func prepareRename(_ song: HarmonicaSong) {
        guard let recording = viewModel.recording(for: song) else { return }
        pendingRenameRecordingID = recording.id
        renameText = recording.title
        showRenamePrompt = true
    }

    private func prepareDelete(_ song: HarmonicaSong) {
        guard let recording = viewModel.recording(for: song) else { return }
        pendingDeleteRecordingID = recording.id
        showDeleteRecordingConfirm = true
    }

    private func handleDeleteSelectedRecording() {
        guard let recording = viewModel.selectedRecording else { return }
        pendingDeleteRecordingID = recording.id
        showDeleteRecordingConfirm = true
    }

    private func handleRemoveFreestyleAudio() {
        guard let id = viewModel.selectedRecording?.id else { return }
        pendingRemoveAudioID = id
        showRemoveAudioConfirm = true
    }

    private func ensureAudioReady(
        permissionMessage: String,
        isStillRelevant: @escaping @MainActor () -> Bool = { true },
        onReady: @escaping @MainActor () async -> Void
    ) {
        guard scenePhase != .background, microphoneRequestID == nil, isStillRelevant() else { return }
        let requestID = UUID()
        microphoneRequestID = requestID

        let resume: @MainActor @Sendable (Bool) -> Void = { granted in
            guard microphoneRequestID == requestID else { return }
            guard scenePhase != .background, isStillRelevant() else {
                microphoneRequestID = nil
                return
            }
            guard granted else {
                microphoneRequestID = nil
                permissionAlertMessage = permissionMessage
                return
            }

            let previousStartTask = microphoneStartTask
            microphoneStartTask = Task { @MainActor in
                defer {
                    if microphoneRequestID == requestID {
                        microphoneRequestID = nil
                        microphoneStartTask = nil
                    }
                }
                do {
                    if let previousStartTask {
                        await previousStartTask.value
                    }
                    try Task.checkCancellation()
                    guard microphoneRequestID == requestID, scenePhase != .background,
                          isStillRelevant() else { return }
                    try await viewModel.audioService.start()
                    guard microphoneRequestID == requestID, !Task.isCancelled,
                          scenePhase != .background, isStillRelevant() else { return }
                    await onReady()
                } catch is CancellationError {
                    return
                } catch {
                    guard microphoneRequestID == requestID else { return }
                    errorAlertMessage = "Could not start audio input: \(error.localizedDescription)"
                }
            }
        }
        if viewModel.isAudioRunning {
            resume(true)
        } else {
            viewModel.audioService.requestPermission(completion: resume)
        }
    }

    private func cancelMicrophoneStart() {
        microphoneRequestID = nil
        microphoneStartTask?.cancel()
    }

    private func autoCalibrateSensitivity() {
        ensureAudioReady(
            permissionMessage: "Microphone access is required to calibrate sensitivity. Enable it in Settings.",
            isStillRelevant: { activeSheet == .setup }
        ) {
            viewModel.startSensitivityCalibration()
        }
    }

    private func playCallAndResponseReferenceIfNeeded() {
        callAndResponseTask?.cancel()
        callAndResponseTask = nil
        guard callAndResponseEnabled, viewModel.isAudioRunning,
              !viewModel.isFreestyleMode, !viewModel.isPracticeComplete else { return }
        callAndResponseTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return
            }
            guard callAndResponseEnabled, viewModel.isAudioRunning,
                  !viewModel.isFreestyleMode, !viewModel.isPracticeComplete else { return }
            try? await viewModel.playCurrentReferenceNote()
        }
    }

    private func formattedElapsed(_ value: TimeInterval) -> String {
        let seconds = max(0, Int(value.rounded()))
        let minutes = seconds / 60
        let remainder = seconds % 60
        return String(format: "%02d:%02d", minutes, remainder)
    }

    private func restorePreferencesIfNeeded() {
        guard !hasRestoredPreferences else { return }
        hasRestoredPreferences = true

        viewModel.sensitivity = min(0.2, max(0.005, storedSensitivity))
        if let layout = HarmonicaLayout(rawValue: storedLayout) {
            viewModel.selectedLayout = layout
        }
        if let savedSong = viewModel.songs.first(where: { $0.id == storedSelectedSongID }) {
            viewModel.restoreSavedSongSelection(savedSong)
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func triggerHapticFeedback(for state: NoteMatchState) {
        switch state {
        case .hit:
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                generator.impactOccurred()
            }
        case .miss:
            guard Date().timeIntervalSince(lastMissHapticDate) >= 1.2 else { return }
            lastMissHapticDate = Date()
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.error)
        case .idle:
            break
        }
    }
}

private struct AddPracticeSongSheet: View {
    @Environment(\.dismiss) private var dismiss
    let libraryImportCount: Int
    let hasFullAccess: Bool
    let onChooseFile: () -> Void
    let onChooseMusic: () -> Void
    let onRecordSong: () -> Void
    let onPasteLink: () -> Void

    var body: some View {
        NavigationStack {
            List {
                sourceRow(
                    title: "Audio File",
                    detail: "Analyze an unprotected audio file from Files.",
                    icon: "doc.badge.plus",
                    action: onChooseFile
                )
                sourceRow(
                    title: "Music Library",
                    detail: "Choose downloaded, unprotected music owned by you.",
                    icon: "music.note.list",
                    action: onChooseMusic
                )
                sourceRow(
                    title: "Record a Playing Song",
                    detail: "Listen through the microphone and build a practice line locally.",
                    icon: "waveform.badge.mic",
                    action: onRecordSong
                )
                sourceRow(
                    title: "Song Link",
                    detail: "Direct audio works locally; streaming links need an authorized provider.",
                    icon: "link",
                    action: onPasteLink
                )
            }
            .safeAreaInset(edge: .bottom) {
                Text(hasFullAccess ? "Unlimited song imports unlocked" : "\(min(libraryImportCount, LibraryImportAllowance.freeSongCount)) of 5 free song imports used. More imports require a one-time purchase.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding()
            }
            .navigationTitle("Add Practice Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func sourceRow(title: String, detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(AppColors.primaryGradientStart)
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

private struct InputLevelCaptionView: View {
    @ObservedObject var audioService: AudioEngineService

    var body: some View {
        Text("Keep the room quiet while calibration samples 1.5 seconds. Current input level: \(String(format: "%.0f%%", min(1, audioService.amplitude / 0.2) * 100)).")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

private struct PracticeSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedLayout: HarmonicaLayout
    @Binding var sensitivity: Double
    @Binding var callAndResponseEnabled: Bool
    let audioService: AudioEngineService
    @ObservedObject var fullAccessStore: FullAccessStore
    let isCalibrating: Bool
    let onAutoCalibrate: () -> Void
    let onShowQuickStart: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Harmonica") {
                    LabeledContent("Key", value: "C")
                    Picker("Tuning", selection: $selectedLayout) {
                        Text("Standard Richter").tag(HarmonicaLayout.diatonicC)
                        Text("Lee Oskar").tag(HarmonicaLayout.leeOskarC)
                    }
                    Text("This version currently supports C harmonicas. Additional keys will appear here when transposition is available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Listening") {
                    Toggle("Call & Response", isOn: $callAndResponseEnabled)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Microphone sensitivity")
                            Spacer()
                            Text(String(format: "%.0f%%", normalizedSensitivity * 100))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $sensitivity, in: 0.005...0.2)
                    }
                    Button(action: onAutoCalibrate) {
                        Label(
                            isCalibrating ? "Listening to Room…" : "Auto-Calibrate to Room",
                            systemImage: "waveform.badge.magnifyingglass"
                        )
                    }
                    .disabled(isCalibrating)
                    InputLevelCaptionView(audioService: audioService)
                }

                Section("Full Access") {
                    if fullAccessStore.hasFullAccess {
                        Label("Unlimited song imports unlocked", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(AppColors.hitGradientStart)
                    } else {
                        Button {
                            Task { await fullAccessStore.restore() }
                        } label: {
                            Label(
                                fullAccessStore.isBusy ? "Restoring Purchase…" : "Restore Purchase",
                                systemImage: "arrow.clockwise"
                            )
                        }
                        .disabled(fullAccessStore.isBusy)

                        if let error = fullAccessStore.errorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Help") {
                    Button(action: onShowQuickStart) {
                        Label("Show Quick Start", systemImage: "questionmark.circle")
                    }
                }
            }
            .navigationTitle("Practice Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var normalizedSensitivity: Double {
        (sensitivity - 0.005) / (0.2 - 0.005)
    }
}

#Preview {
    PracticeView()
}
