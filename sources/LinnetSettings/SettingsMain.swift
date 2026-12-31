//
//  SettingsMain.swift
//  Native, offline settings surface embedded in the input-method bundle.
//  The window has five tabs: Appearance, Input, Translation, Dictionary, and Local Data.
//  Smart English belongs to the Input tab.
//  Theme, typeface, and size are published immediately. Candidate count,
//  layouts, input, English, and personal-data changes remain explicit Apply
//  Changes operations.
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SettingsModel: ObservableObject {
  let translation: ZIMETranslationSettingsModel
  private var translationObservation: AnyCancellable?
  @Published var backupRetentionPolicy: LinnetSettingsContract.BackupRetentionPolicy
  @Published var configuration: SettingsConfigurationSession {
    didSet {
      if oldValue.personalDraft != configuration.personalDraft {
        schedulePersonalValidation()
      }
    }
  }
  @Published var exportCategories = Set(LinnetBackupStore.Category.allCases)
  @Published var status: SettingsPresentationStatus = .ready
  @Published private(set) var activeOperation: SettingsActiveOperation?
  @Published private(set) var backupHistory: SettingsBackupHistoryState
  @Published private(set) var legacyImportState: SettingsLegacyImportState
  @Published private(set) var personalValidation: LinnetPersonalDataValidation
  @Published private(set) var personalValidationPending = false
  @Published private(set) var diagnostics: SettingsDataCoordinator.Diagnostics?
  @Published var installedPacks: [LinnetDataRegistry.ActivePack]
  @Published var dataEdition: LinnetDataRegistry.Edition?
  @Published private(set) var appearancePublishActive = false

  let productName: String
  @Published private(set) var dataServicesAvailable: Bool
  let updateChecker: LinnetSettingsUpdateChecker

  let coordinator: SettingsDataCoordinator
  let dataRegistry: LinnetDataRegistry?
  let userDirectory: URL?
  private let backupsRoot: URL?
  private let hallelujahDatabase: URL?
  private let legacyRimeDirectory: URL?
  private var operationTask: Task<Void, Never>?
  private var appearanceDebounceTask: Task<Void, Never>?
  private var appearancePublishTask: Task<Void, Never>?
  private var backupRefreshTask: Task<Void, Never>?
  private var legacyInspectionTask: Task<Void, Never>?
  private var updateObservation: AnyCancellable?
  private let personalValidationExecutor = SettingsPersonalValidationExecutor()
  private var pendingAppearance: LinnetSettingsDocument.Appearance?
  private var initialStatePreparing = false

  init(
    bundle: Bundle = .main,
    dataRegistry registryOverride: LinnetDataRegistry? = nil,
    transactionRequester: LinnetSettingsTransactionRequesting? = nil,
    translation: ZIMETranslationSettingsModel? = nil
  ) {
    self.translation = translation ?? ZIMETranslationSettingsModel()
    let host = LinnetSettingsContract.hostBundle(startingAt: bundle)
    productName =
      host?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
      ?? "Input Method"
    let registry = registryOverride ?? LinnetSettingsContract.dataRegistry(startingAt: bundle)
    dataRegistry = registry
    installedPacks = []
    dataEdition = nil
    dataServicesAvailable = false
    updateChecker = LinnetSettingsUpdateChecker(bundle: bundle)
    backupRetentionPolicy = LinnetSettingsContract.backupRetentionPolicy(startingAt: bundle)
    coordinator = SettingsDataCoordinator(
      bundle: bundle, dataRegistry: registryOverride, transactionRequester: transactionRequester)
    userDirectory = registry?.userDataDirectory
    backupsRoot = registry?.backupsDirectory
    backupHistory = SettingsBackupHistoryState(rootAvailable: backupsRoot != nil)
    let personalSnapshot: LinnetPersonalDataStore.Snapshot?
    do {
      personalSnapshot =
        try userDirectory.map(LinnetPersonalDataStore.snapshot)
        ?? LinnetPersonalDataStore.Snapshot(
          data: .empty,
          revision: try LinnetPersonalDataStore.revision(for: .empty)
        )
    } catch {
      personalSnapshot = nil
      print("Personal settings could not be loaded: \(error.localizedDescription)")
    }
    hallelujahDatabase = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    ).first?
    .appending(path: "hallelujah", directoryHint: .isDirectory)
    .appending(path: "substitutions.sqlite3", directoryHint: .notDirectory)
    legacyRimeDirectory = FileManager.default.urls(
      for: .libraryDirectory,
      in: .userDomainMask
    ).first?.appending(path: "Rime", directoryHint: .isDirectory)
    let loadedDocument: LinnetSettingsDocumentStore.Snapshot?
    do {
      loadedDocument = try userDirectory.map(LinnetSettingsDocumentStore.snapshot)
        ?? LinnetSettingsDocumentStore.defaultSnapshot()
    } catch {
      loadedDocument = nil
      print("Settings document could not be loaded: \(error.localizedDescription)")
    }
    let initialConfiguration = SettingsConfigurationSession(
      document: loadedDocument,
      personal: personalSnapshot,
      servicesAvailable: false
    )
    configuration = initialConfiguration
    personalValidation = .valid(initialConfiguration.personalDraft)
    legacyImportState = .unavailable
    schedulePersonalValidation()
    updateObservation = updateChecker.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
    translationObservation = self.translation.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
  }
}

extension SettingsModel {
  func prepareInitialState() async {
    guard !dataServicesAvailable, !initialStatePreparing else { return }
    initialStatePreparing = true
    defer { initialStatePreparing = false }
    updateChecker.refreshInstalledIdentity()
    let registry = dataRegistry
    let snapshot = await Task.detached(priority: .userInitiated) {
      registry.flatMap { try? $0.runtimeSnapshot() }
    }.value
    dataServicesAvailable = snapshot != nil
    installedPacks = snapshot?.state.packs ?? []
    dataEdition = snapshot?.state.edition
    configuration.setServicesAvailable(dataServicesAvailable)
    legacyImportState = dataServicesAvailable ? .checking : .unavailable
  }

  private func schedulePersonalValidation() {
    let draft = configuration.personalDraft
    personalValidationPending = true
    personalValidationExecutor.submit(draft) { [weak self] result in
      guard let self, self.configuration.personalDraft == draft else { return }
      self.personalValidation = result
      self.personalValidationPending = false
    }
  }

  /// Coalesces continuous controls briefly, then publishes only the latest
  /// appearance through the existing lightweight Host refresh boundary.
  func publishAppearance(_ appearance: LinnetSettingsDocument.Appearance) {
    guard configuration.canPersist, let baseline = configuration.documentBaseline else { return }
    let projectedAppearance = appearance.livePanelProjection(over: baseline.appearance)
    guard projectedAppearance != baseline.appearance || appearancePublishActive else {
      cancelPendingAppearancePublish()
      return
    }
    pendingAppearance = projectedAppearance
    appearanceDebounceTask?.cancel()
    appearanceDebounceTask = Task { [weak self] in
      do {
        try await Task.sleep(nanoseconds: 75_000_000)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self?.startPendingAppearancePublish()
    }
  }

  /// Applies the pending document and personal data through one revision-
  /// checked coordinator, which selects live config reload or a staged data
  /// transaction from the authoritative change scope.
  func applyConfiguration(completion: (@MainActor (Bool) -> Void)? = nil) {
    guard canApplyChanges else { completion?(false); return }
    do { try translation.validate() } catch {
      status = .operationFailed(presentationFailure(error))
      completion?(false)
      return
    }
    if !configuration.pendingChanges {
      let applied = applyTranslationDraft()
      completion?(applied)
      return
    }
    guard
      let personalTicket = configuration.makePersonalTicket(),
      let documentTicket = configuration.makeDocumentTicket()
    else {
      completion?(false)
      return
    }
    let stagedDocument = documentTicket.submittedDraft
    run(
      .apply,
      operation: .applyConfiguration(
        personal: personalTicket.submittedDraft,
        document: stagedDocument,
        basePersonalRevision: personalTicket.baselineRevision,
        baseDocumentRevision: documentTicket.baselineRevision
      ),
      personalTicket: personalTicket,
      documentTicket: documentTicket,
      completion: { [weak self] accepted in
        guard let self else { completion?(false); return }
        let applied = accepted && self.applyTranslationDraft()
        completion?(applied && !self.pendingChanges)
      },
      success: { outcome in .applied(backupName: outcome.backupDirectory?.lastPathComponent) }
    )
  }

  func discardPendingChanges() {
    cancelPendingAppearancePublish()
    configuration.discardPendingChanges()
    translation.discard()
  }

  private func applyTranslationDraft() -> Bool {
    guard translation.pendingChanges else { return true }
    do {
      try translation.apply()
      status = .applied(backupName: nil)
      return true
    } catch {
      status = .operationFailed(presentationFailure(error))
      return false
    }
  }

  func refreshLegacyImportCandidate() {
    guard dataServicesAvailable else {
      legacyImportState = .unavailable
      return
    }
    legacyInspectionTask?.cancel()
    legacyImportState = .checking
    let hallelujahDatabase = hallelujahDatabase
    let legacyRimeDirectory = legacyRimeDirectory
    legacyInspectionTask = Task { [weak self] in
      guard let self else { return }
      do {
        let candidate = try await coordinator.inspectLegacy(
          hallelujahDatabase: hallelujahDatabase,
          legacyUserDirectory: legacyRimeDirectory
        )
        guard !Task.isCancelled else { return }
        legacyImportState = candidate.map(SettingsLegacyImportState.compatible) ?? .none
      } catch SettingsDataCoordinator.Failure.cancelled {
        return
      } catch {
        guard !Task.isCancelled else { return }
        legacyImportState = .failed
        logDiagnostic(error, context: "Legacy import inspection failed")
      }
      legacyInspectionTask = nil
    }
  }

  func importExistingData(_ candidate: SettingsDataCoordinator.LegacyImportCandidate) {
    guard configuration.canPersist, let ticket = configuration.makePersonalTicket() else { return }
    run(
      .legacy,
      operation: .importLegacy(candidate),
      personalTicket: ticket
    ) { outcome in
      let substitutions = outcome.importReport?.importedCount ?? 0
      return .legacyImported(
        substitutions: substitutions,
        learningRecords: outcome.legacyImportedCount
      )
    }
  }

  func choosePortableExport(locale: Locale) {
    guard !exportCategories.isEmpty, !operationActive else { return }
    let panel = NSSavePanel()
    panel.title = SettingsFilePanelTitle.portableExport.text(
      productName: productName, locale: locale)
    panel.nameFieldStringValue = "\(productName)-Data.linnet-data"
    panel.canCreateDirectories = true
    panel.allowedContentTypes = [
      UTType(filenameExtension: LinnetBackupStore.portableExtension) ?? .data
    ]
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    run(
      .portableExport,
      operation: .exportPortable(categories: exportCategories, destination: destination)
    ) { _ in .portableExported(productName: self.productName) }
  }

  func inspectPortableImport(
    _ source: URL,
    completion: @escaping @MainActor (SettingsDataCoordinator.PortableImportCandidate) -> Void
  ) {
    guard canReviewPortable, !operationActive else { return }
    startOperation(.archiveInspection, cancellable: true, work: { model -> SettingsDataCoordinator.PortableImportCandidate? in
      do {
        let candidate = try await model.coordinator.inspectPortable(source)
        try Task.checkCancellation()
        model.status = .ready
        return candidate
      } catch SettingsDataCoordinator.Failure.cancelled {
        model.status = .operationCancelled
      } catch {
        model.status = Task.isCancelled || error is CancellationError
          ? .operationCancelled : .operationFailed(.archiveUnreadable)
      }
      return nil
    }, completion: { candidate in
      if let candidate { completion(candidate) }
    })
  }

  func cancelArchiveInspection() -> Bool {
    guard activeOperation?.kind == .archiveInspection else { return false }
    cancelActiveOperation()
    return true
  }

  func importPortable(_ candidate: SettingsDataCoordinator.PortableImportCandidate) {
    guard !operationActive else { return }
    guard canImportPortable(candidate) else {
      status = .operationFailed(.invalidOperation)
      return
    }
    let ticket = configuration.makePersonalTicket()
    run(
      .portableImport,
      operation: .importPortable(candidate, baseRevision: ticket?.baselineRevision),
      personalTicket: ticket,
      recoveryAfterCommit: ticket == nil
    ) { _ in .portableImported }
  }

  func restore(_ record: LinnetBackupStore.BackupRecord) {
    guard case .verified = record.state, canRestoreBackup, !operationActive else { return }
    if let personalTicket = configuration.makePersonalTicket(),
      let documentTicket = configuration.makeDocumentTicket() {
      run(
        .restore,
        operation: .restoreBackup(record.backupDirectory),
        personalTicket: personalTicket,
        documentTicket: documentTicket
      ) { _ in
        .backupRestored
      }
      return
    }
    guard configuration.readiness == .sourceUnreadable else { return }
    run(
      .restore,
      operation: .restoreBackup(record.backupDirectory),
      recoveryAfterCommit: true
    ) { _ in
      .backupRestored
    }
  }

  func removeBackupRecord(_ record: LinnetBackupStore.BackupRecord) {
    guard !operationActive, record.transactionID != nil else { return }
    if case .verified = record.state { return }
    run(
      .removeBackup,
      operation: .removeBackupRecord(record)
    ) { _ in .backupRecordRemoved }
  }

  func clearLearning(_ domains: Set<SettingsDataCoordinator.LearningDomain>) {
    run(.clearLearning, operation: .clearLearning(domains)) { _ in .learningCleared }
  }

  func refreshDiagnostics() {
    guard !operationActive else { return }
    cancelBackupRefresh()
    backupHistory.beginLoading()
    run(.diagnostics, operation: .diagnose) { outcome in
      return outcome.diagnostics?.reachability == .unreachable ? .diagnosticsUnreachable : .diagnosticsRefreshed
    }
  }

  func cancelActiveOperation() {
    guard activeOperation?.cancellable == true else { return }
    activeOperation?.cancellationAvailable = false
    activeOperation?.cancellationRequested = true
    status = .cancellingOperation
    operationTask?.cancel()
  }

  private func run(
    _ kind: SettingsOperationKind,
    operation: SettingsDataCoordinator.DataOperation,
    personalTicket: SettingsConfigurationSession.PersonalTicket? = nil,
    documentTicket: SettingsConfigurationSession.DocumentTicket? = nil,
    recoveryAfterCommit: Bool = false,
    completion: (@MainActor (Bool) -> Void)? = nil,
    success: @escaping @MainActor (SettingsDataCoordinator.Outcome) -> SettingsPresentationStatus
  ) {
    let acceptance = SettingsOperationAcceptanceContext(
      personalTicket: personalTicket,
      documentTicket: documentTicket,
      recoveryAfterCommit: recoveryAfterCommit
    )
    startOperation(kind, work: { model in
      await model.perform(kind, operation: operation, acceptance: acceptance, success: success)
    }, completion: { completion?($0) })
  }

  private func startOperation<Result>(
    _ kind: SettingsOperationKind,
    cancellable: Bool = false,
    work: @escaping @MainActor (SettingsModel) async -> Result,
    completion: @escaping @MainActor (Result) -> Void
  ) {
    guard !operationActive else { return }
    activeOperation = .init(
      kind: kind, phase: .preflight, cancellationAvailable: cancellable, cancellationRequested: false)
    status = .operationProgress(kind, .preflight)
    operationTask = Task { [weak self] in
      guard let self else { return }
      let result = await work(self)
      activeOperation = nil
      operationTask = nil
      completion(result)
      startPendingAppearancePublish()
    }
  }

  private func perform(
    _ kind: SettingsOperationKind,
    operation: SettingsDataCoordinator.DataOperation,
    acceptance: SettingsOperationAcceptanceContext,
    success: @escaping @MainActor (SettingsDataCoordinator.Outcome) -> SettingsPresentationStatus
  ) async -> Bool {
    do {
      if kind == .diagnostics { await prepareInitialState() }
      let outcome = try await coordinator.run(operation) { [weak self] update in
        Task { @MainActor [weak self] in self?.setProgress(update, for: kind) }
      }
      if let records = outcome.backupRecords {
        cancelBackupRefresh()
        backupHistory.finishLoading(records)
      } else if outcome.backupDirectory != nil || kind == .removeBackup {
        refreshBackups()
      }
      return present(
        outcome,
        acceptance: acceptance,
        success: success
      )
    } catch is SettingsDataCoordinator.DiagnosticPersonalDataError {
      configuration.markSourceUnreadable()
      diagnostics = nil
      status = .settingsLoadFailed
      refreshBackups()
      return false
    } catch SettingsDataCoordinator.Failure.staleRevision {
      presentStaleOperation()
    } catch SettingsDataCoordinator.Failure.cancelled {
      status = .operationCancelled
    } catch {
      logDiagnostic(error, context: "Settings operation failed")
      status = kind == .removeBackup
        ? .backupRecordRemovalFailed
        : .operationFailed(presentationFailure(error, during: kind))
    }
    switch kind {
    case .diagnostics: backupHistory.failLoading()
    case .apply, .legacy, .portableImport, .restore, .removeBackup, .clearLearning:
      // A transaction may have captured the previous state before failing.
      refreshBackups()
    case .archiveInspection, .portableExport, .cloudBackup: break
    }
    return false
  }

  private func present(
    _ outcome: SettingsDataCoordinator.Outcome,
    acceptance: SettingsOperationAcceptanceContext,
    success: @escaping @MainActor (SettingsDataCoordinator.Outcome) -> SettingsPresentationStatus
  ) -> Bool {
    switch accept(
      outcome,
      personalTicket: acceptance.personalTicket,
      documentTicket: acceptance.documentTicket,
      recoveryAfterCommit: acceptance.recoveryAfterCommit
    ) {
    case .accepted:
      switch outcome.documentEffect {
      case .submittedDraft, .externalReplacement: reconcileAppearance()
      case .observed, .submittedAppearance: break
      }
      status = success(outcome)
      return true
    case .conflict:
      status = .configurationConflict
    case .rejected:
      status = configuration.readiness == .sourceUnreadable
        ? .settingsLoadFailed : .operationFailed(.invalidOperation)
    }
    return false
  }

  /// Discard invalidates the old debounce. A commit already in flight must
  /// still reconcile against the draft that survives it.
  private func cancelPendingAppearancePublish() {
    appearanceDebounceTask?.cancel()
    appearanceDebounceTask = nil
    pendingAppearance = nil
  }

  private func reconcileAppearance() {
    cancelPendingAppearancePublish()
    guard configuration.canPersist, let baseline = configuration.documentBaseline else { return }
    let latest = configuration.documentDraft.appearance.livePanelProjection(over: baseline.appearance)
    if latest != baseline.appearance { pendingAppearance = latest }
  }

  func startPendingAppearancePublish() {
    appearanceDebounceTask = nil
    guard let context = pendingAppearancePublishContext() else { return }

    pendingAppearance = nil
    appearancePublishActive = true
    status = .publishingAppearance
    appearancePublishTask = Task { [weak self] in
      guard let self else { return }
      do {
        let outcome = try await coordinator.run(
          .publishAppearance(
            appearance: context.appearance,
            basePersonalRevision: context.personalRevision,
            baseDocumentRevision: context.documentTicket.baselineRevision)
        )
        guard case .submittedAppearance(let snapshot) = outcome.documentEffect,
          configuration.acceptAppearanceCommit(snapshot, ticket: context.documentTicket)
        else {
          status = .configurationConflict
          appearancePublishActive = false
          appearancePublishTask = nil
          return
        }
        reconcileAppearance()
        if configuration.canPersist, pendingAppearance == nil {
          status = .appearanceLive
        }
      } catch SettingsDataCoordinator.Failure.staleRevision {
        presentStaleAppearancePublish()
      } catch SettingsDataCoordinator.Failure.cancelled {
        status = .operationCancelled
      } catch {
        logDiagnostic(error, context: "Candidate appearance publish failed")
        status = .appearanceFailed(presentationFailure(error))
      }
      appearancePublishActive = false
      appearancePublishTask = nil
      startPendingAppearancePublish()
    }
  }

  private func pendingAppearancePublishContext() -> (
    appearance: LinnetSettingsDocument.Appearance,
    personalRevision: String,
    documentTicket: SettingsConfigurationSession.DocumentTicket
  )? {
    guard appearancePublishTask == nil else { return nil }
    guard operationTask == nil else { return nil }
    guard configuration.canPersist else { return nil }
    guard let appearance = pendingAppearance else { return nil }
    guard let baseline = configuration.documentBaseline else { return nil }
    guard let personalRevision = configuration.personalBaselineRevision else { return nil }
    guard let documentTicket = configuration.makeDocumentTicket() else { return nil }
    guard appearance != baseline.appearance else {
      pendingAppearance = nil
      return nil
    }
    return (appearance, personalRevision, documentTicket)
  }

  private func presentStaleAppearancePublish() {
    let observation = observeCurrentConfiguration()
    if configuration.canPersist,
      observation == .reloaded || observation == .unchanged,
      let baseline = configuration.documentBaseline {
      pendingAppearance = configuration.documentDraft.appearance.livePanelProjection(
        over: baseline.appearance)
      status = .appearanceStaleRetry
    } else if observation == .conflict {
      status = .configurationConflict
    } else {
      status = .operationFailed(.invalidOperation)
    }
  }

  private func setProgress(
    _ update: SettingsDataCoordinator.OperationProgress,
    for kind: SettingsOperationKind
  ) {
    guard activeOperation?.kind == kind else { return }
    guard let presentationPhase = presentationPhase(update.phase) else { return }
    let cancellationRequested = activeOperation?.cancellationRequested ?? false
    activeOperation = .init(
      kind: kind,
      phase: presentationPhase,
      cancellationAvailable: update.cancellation == .available,
      cancellationRequested: cancellationRequested
    )
    if !cancellationRequested {
      status = .operationProgress(kind, presentationPhase)
    }
  }

  private func accept(
    _ outcome: SettingsDataCoordinator.Outcome,
    personalTicket: SettingsConfigurationSession.PersonalTicket?,
    documentTicket: SettingsConfigurationSession.DocumentTicket?,
    recoveryAfterCommit: Bool
  ) -> SettingsOutcomeAcceptance {
    guard let personal = outcome.personalSnapshot else {
      guard activeOperation?.kind == .removeBackup else { return .rejected }
      configuration.markSourceUnreadable()
      diagnostics = nil
      return .accepted
    }
    if let result = outcome.diagnostics {
      diagnostics = result
      return observeConfiguration(document: result.document, personal: personal)
    }
    if recoveryAfterCommit {
      guard case .externalReplacement = outcome.personalEffect else { return .rejected }
      if case .observed = outcome.documentEffect, let userDirectory {
        return observeConfiguration(
          document: try? LinnetSettingsDocumentStore.snapshot(from: userDirectory),
          personal: personal)
      }
      guard case .externalReplacement(let document) = outcome.documentEffect else { return .rejected }
      return observeConfiguration(document: document, personal: personal)
    }

    let personalAcceptance = acceptPersonalEffect(outcome.personalEffect, snapshot: personal, ticket: personalTicket)
    guard personalAcceptance != .rejected else { return .rejected }
    let documentAcceptance = acceptDocumentEffect(outcome, ticket: documentTicket)
    guard documentAcceptance != .rejected else { return .rejected }
    return personalAcceptance == .conflict || documentAcceptance == .conflict
      ? .conflict : .accepted
  }

  private func acceptPersonalEffect(
    _ effect: SettingsDataCoordinator.PersonalEffect,
    snapshot: LinnetPersonalDataStore.Snapshot,
    ticket: SettingsConfigurationSession.PersonalTicket?
  ) -> SettingsOutcomeAcceptance {
    switch effect {
    case .observed:
      return configuration.observePersonal(snapshot) == .conflict
        ? .conflict : .accepted
    case .submittedDraft:
      guard let ticket else { return .rejected }
      return personalCommitAcceptance(snapshot, kind: .submittedDraft, ticket: ticket)
    case .externalReplacement:
      guard let ticket else { return .rejected }
      return personalCommitAcceptance(snapshot, kind: .externalReplacement, ticket: ticket)
    }
  }

  private func personalCommitAcceptance(
    _ snapshot: LinnetPersonalDataStore.Snapshot,
    kind: SettingsConfigurationSession.PersonalCommitKind,
    ticket: SettingsConfigurationSession.PersonalTicket
  ) -> SettingsOutcomeAcceptance {
    switch configuration.acceptPersonalCommit(snapshot, kind: kind, ticket: ticket) {
    case .conflict: .conflict
    case .rejectedStaleTicket: .rejected
    case .accepted, .pendingEditsPreserved: .accepted
    }
  }

  private func acceptDocumentEffect(
    _ outcome: SettingsDataCoordinator.Outcome,
    ticket: SettingsConfigurationSession.DocumentTicket?
  ) -> SettingsOutcomeAcceptance {
    switch outcome.documentEffect {
    case .observed:
      return .accepted
    case .submittedDraft(let snapshot), .externalReplacement(let snapshot):
      guard let ticket else { return .rejected }
      let kind: SettingsConfigurationSession.DocumentCommitKind
      if case .externalReplacement = outcome.documentEffect {
        kind = .externalReplacement
      } else {
        kind = .submittedDraft
      }
      switch configuration.acceptDocumentCommit(
        snapshot, kind: kind, ticket: ticket
      ) {
      case .conflict: return .conflict
      case .rejectedStaleTicket: return .rejected
      case .accepted, .pendingEditsPreserved: return .accepted
      }
    case .submittedAppearance:
      return .rejected
    }
  }

  private func observeConfiguration(
    document: LinnetSettingsDocumentStore.Snapshot?,
    personal: LinnetPersonalDataStore.Snapshot
  ) -> SettingsOutcomeAcceptance {
    guard let document else {
      configuration.markSourceUnreadable()
      return .rejected
    }
    return configuration.observeSources(
      document: document, personal: personal, servicesAvailable: dataServicesAvailable
    ) == .conflict ? .conflict : .accepted
  }

  private func cancelBackupRefresh() {
    backupRefreshTask?.cancel()
    backupRefreshTask = nil
  }

  func refreshBackups() {
    guard let backupsRoot else {
      backupHistory = .unavailable
      return
    }
    cancelBackupRefresh()
    backupHistory.beginLoading()
    backupRefreshTask = Task { [weak self] in
      let work = Task.detached(priority: .utility) {
        Result { try LinnetBackupStore.listBackups(in: backupsRoot) }
      }
      let result = await withTaskCancellationHandler {
        await work.value
      } onCancel: {
        work.cancel()
      }
      guard !Task.isCancelled, let self else { return }
      switch result {
      case .success(let records):
        backupHistory.finishLoading(records)
      case .failure:
        // Preserve the last verified view. An unreadable or over-limit history
        // is unavailable, never authoritative evidence that no backups exist.
        backupHistory.failLoading()
        print("Backups could not be read within the bounded history contract.")
      }
      backupRefreshTask = nil
    }
  }

}
