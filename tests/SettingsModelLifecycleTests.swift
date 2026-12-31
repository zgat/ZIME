// SPDX-License-Identifier: GPL-3.0-or-later
import Combine
import Foundation

/// Drives the real SettingsModel and coordinator against the coordinator test's
/// isolated registry. Only the Host reply timing and translation store are fakes.
@MainActor
private final class SettingsLifecycleHost: LinnetSettingsTransactionRequesting {
  typealias Contract = LinnetSettingsContract
  let live: URL
  var held: Contract.DataCommand?
  var rejectNext = false
  var active: LinnetSettingsDocument?
  var publications = 0

  init(live: URL) { self.live = live }

  func request(
    _ request: Contract.DataRequest, timeout: TimeInterval,
    onProgress: @escaping @Sendable (Contract.RuntimeReply) -> Void
  ) async throws -> Contract.RuntimeReply {
    if request.command == .diagnose {
      return .init(transactionID: request.transactionID, status: .running,
        code: .diagnosticsReady, detail: "diagnostic fixture", health: nil)
    }
    guard request.command == .refresh || request.command == .reloadConfiguration,
      let candidate = request.candidate, held == nil
    else { throw LifecycleFailure("unexpected Settings request \(request.command)") }
    held = request.command
    try await waitForSettings("unreleased Settings request") { self.held == nil }
    if rejectNext {
      rejectNext = false
      return .init(transactionID: request.transactionID, status: .failed,
        code: .appearanceDeployFailed, detail: "intentional rejection", health: nil)
    }
    let document = try LinnetSettingsDocumentStore.load(from: candidate)
    try LinnetSettingsDocumentStore.write(document, to: live)
    let health = Contract.RuntimeHealth(
      productIdentity: nil, state: .running, phase: .running, rimeVersion: "fixture",
      smartEnglishAvailable: true, octagramAvailable: true, availableSchemaCount: 9,
      requiredSchemaCount: 9, activeTransactionID: nil,
      activeSettingsRevision: try LinnetSettingsDocumentStore.snapshot(from: live).revision)
    active = document
    publications += 1
    return .init(transactionID: request.transactionID, status: .activated,
      code: .activationVerified, detail: "accepted", health: health)
  }
}

private struct LifecycleFailure: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

@MainActor
private func waitForSettings(_ message: String, until ready: () -> Bool) async throws {
  let deadline = ContinuousClock.now.advanced(by: .seconds(10))
  while !ready() {
    guard ContinuousClock.now < deadline else { throw LifecycleFailure(message) }
    try await Task.sleep(nanoseconds: 2_000_000)
  }
}

extension SettingsDataCoordinatorTests {
  @MainActor
  static func verifySettingsModelLifecycle(
    fixtureRoot: URL, bundle: Bundle, registry: LinnetDataRegistry
  ) async throws {
    let files = FileManager.default
    let live = registry.userDataDirectory
    let personal = live.appending(path: LinnetPersonalDataStore.customWordsFile)
    let settings = live.appending(path: LinnetSettingsDocumentStore.fileName)
    guard live.standardizedFileURL.path.hasPrefix(fixtureRoot.standardizedFileURL.path + "/"),
      !files.fileExists(atPath: personal.path), !files.fileExists(atPath: settings.path)
    else { throw LifecycleFailure("Settings lifecycle requires an empty isolated source") }
    let host = SettingsLifecycleHost(live: live)
    var translated = false
    func makeModel() -> SettingsModel {
      let translation = ZIMETranslationSettingsModel(
        configuration: .init(), saveConfiguration: { translated = $0.showFullAnnotations })
      return SettingsModel(
        bundle: bundle, dataRegistry: registry, transactionRequester: host, translation: translation)
    }
    try LinnetSettingsDocumentStore.write(.default, to: live)
    let initialDocument = try Data(contentsOf: settings)
    let activation = registry.activeSharedDataDirectory.appending(path: "activation.json")
    let unavailable = fixtureRoot.appending(path: "temporarily-unavailable.json")
    let retried = makeModel()
    try files.moveItem(at: activation, to: unavailable)
    await retried.prepareInitialState()
    try files.moveItem(at: unavailable, to: activation)
    guard !retried.configuration.canEdit else { throw LifecycleFailure("missing registry allowed edits") }
    var scans = 0
    let monitor = retried.$backupHistory.dropFirst().sink { if case .loading = $0 { scans += 1 } }
    retried.refreshDiagnostics()
    try await waitForSettings("diagnostics did not re-open the registry") { !retried.operationActive }
    monitor.cancel()
    guard retried.configuration.canPersist, retried.dataServicesAvailable, !retried.installedPacks.isEmpty,
      case .loaded = retried.backupHistory, scans == 1
    else { throw LifecycleFailure("diagnostics did not reuse its one backup scan or restore the registry") }

    let damaged = Data("broken row without code\n".utf8)
    try damaged.write(to: personal)
    let recovering = makeModel()
    recovering.refreshDiagnostics()
    try await waitForSettings("broken personal table hid backup history") {
      if case .loaded = recovering.backupHistory { return !recovering.operationActive }
      return false
    }
    guard recovering.canRestoreBackup, !recovering.configuration.canEdit,
      recovering.displayedStatus == .settingsLoadFailed, recovering.diagnostics == nil
    else { throw LifecycleFailure("broken source did not permit read-only recovery") }
    try await reviewArchives(recovering, in: fixtureRoot)
    guard try Data(contentsOf: personal) == damaged else { throw LifecycleFailure("review changed live data") }

    let saved = Data("Saved\tsaved\n".utf8)
    try saved.write(to: personal)
    try Data("{".utf8).write(to: settings)
    recovering.refreshDiagnostics()
    try await waitForSettings("broken document diagnosis stalled") { !recovering.operationActive }
    guard !recovering.configuration.canEdit, recovering.displayedStatus == .settingsLoadFailed
    else { throw LifecycleFailure("unreadable document was treated as a valid default") }
    try initialDocument.write(to: settings)
    recovering.refreshDiagnostics()
    try await waitForSettings("diagnosis did not repair the missing baseline") {
      !recovering.operationActive && recovering.configuration.canPersist
    }
    guard recovering.configuration.personalDraft.customWords.first?.value == "Saved"
    else { throw LifecycleFailure("repaired personal table was replaced with an empty draft") }
    recovering.configuration.personalDraft.customWords.append(.init(value: "Draft", code: "draft"))
    let draft = recovering.configuration.personalDraft
    for changed in [false, true] {
      try damaged.write(to: personal)
      recovering.refreshDiagnostics()
      try await waitForSettings("warm session did not detect damaged personal data") {
        !recovering.operationActive && !recovering.configuration.canEdit
      }
      guard recovering.displayedStatus == .settingsLoadFailed
      else { throw LifecycleFailure("old operation result hid new damage") }
      try (changed ? Data("Remote\tremote\n".utf8) : saved).write(to: personal)
      recovering.refreshDiagnostics()
      try await waitForSettings("warm configuration did not recover") {
        !recovering.operationActive && recovering.configuration.canEdit && !recovering.personalValidationPending
      }
      guard recovering.configuration.personalDraft == draft,
        recovering.configuration.hasExternalConflict == changed, recovering.canApplyChanges == !changed
      else { throw LifecycleFailure("recovery lost a draft or mishandled its revision") }
    }
    try files.removeItem(at: personal)
    let model = makeModel()
    await model.prepareInitialState()
    try await waitForSettings("ready model did not validate") { !model.personalValidationPending }
    try await reviewArchives(model, in: fixtureRoot)
    try await exerciseAppearance(model, host: host)
    guard translated else { throw LifecycleFailure("combined Apply skipped the translation draft") }
    try files.removeItem(at: settings)
    print("SettingsModelLifecycleTests: PASS")
  }

  @MainActor
  static func verifyRecoveryAtHistoryLimit(
    bundle: Bundle, registry: LinnetDataRegistry, host: LinnetSettingsTransactionRequesting, source: URL
  ) async throws {
    let files = FileManager.default
    let root = registry.backupsDirectory
    let live = registry.userDataDirectory
    let personal = live.appending(path: LinnetPersonalDataStore.customWordsFile)
    let manifest = try LinnetBackupStore.verifyBackup(at: source)
    let original = try LinnetBackupStore.listBackups(in: root)
    let limit = LinnetBackupStore.maximumHistoryEntries
    guard let verified = original.first(where: { $0.backupDirectory == source }),
      case .verified = verified.state, original.count < limit
    else { throw LifecycleFailure("missing verified restore fixture") }

    // Open a valid session whose saved settings and words both differ from
    // the selected backup, then edit them before the personal table breaks.
    var previous = try LinnetSettingsDocumentStore.load(from: live)
    previous.english.sentenceCapitalization.toggle()
    try LinnetSettingsDocumentStore.write(previous, to: live)
    try Data("Previous\tprevious\n".utf8).write(to: personal, options: .atomic)
    let model = SettingsModel(
      bundle: bundle, dataRegistry: registry, transactionRequester: host,
      translation: ZIMETranslationSettingsModel(configuration: .init(), saveConfiguration: { _ in }))
    await model.prepareInitialState()
    guard model.configuration.canPersist else { throw LifecycleFailure("missing warm baseline") }
    model.configuration.documentDraft.appearance.fontPoint += 1
    model.configuration.personalDraft.customWords.append(.init(value: "Draft", code: "draft"))
    let drafts = model.configuration
    let damaged = Data("damaged after editing\n".utf8)
    try damaged.write(to: personal, options: .atomic)

    var fillers = [URL]()
    defer { for directory in fillers { try? files.removeItem(at: directory) } }
    for _ in original.count..<limit {
      let directory = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
      try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      fillers.append(directory)
    }
    func settled(_ count: Int) -> Bool {
      guard !model.operationActive, case .loaded(let records) = model.backupHistory else { return false }
      return records.count == count
    }
    model.refreshDiagnostics()
    try await waitForSettings("damaged history never loaded") { settled(limit) }
    guard model.canRestoreBackup, !model.configuration.canEdit,
      case .loaded(let records) = model.backupHistory,
      let removable = records.first(where: { $0.transactionDirectory == fillers.first }),
      let transactionID = removable.transactionID
    else { throw LifecycleFailure("no history-only recovery option") }
    model.restore(verified)
    try await waitForSettings("full recovery history stranded an extra entry") { settled(limit) }
    guard case .operationFailed = model.displayedStatus, try Data(contentsOf: personal) == damaged
    else { throw LifecycleFailure("full history allowed an unprotected repair") }

    let active = registry.transactionsDirectory.appending(path: transactionID.uuidString, directoryHint: .isDirectory)
    try files.createDirectory(at: active, withIntermediateDirectories: false)
    model.removeBackupRecord(removable)
    try await waitForSettings("active backup removal did not settle") { settled(limit) }
    guard model.displayedStatus == .backupRecordRemovalFailed, files.fileExists(atPath: removable.transactionDirectory.path)
    else { throw LifecycleFailure("unreadable data allowed removal of an active transaction") }
    try files.removeItem(at: active)
    model.removeBackupRecord(removable)
    try await waitForSettings("damaged personal table prevented freeing a slot") { settled(limit - 1) }
    guard model.displayedStatus == .backupRecordRemoved, model.configuration.readiness == .sourceUnreadable,
      !files.fileExists(atPath: removable.transactionDirectory.path), try Data(contentsOf: personal) == damaged,
      model.configuration.personalDraft == drafts.personalDraft,
      model.configuration.documentDraft == drafts.documentDraft
    else { throw LifecycleFailure("history-only removal changed the damaged source or pending drafts") }

    model.restore(verified)
    try await waitForSettings("restore after freeing a slot failed") { settled(limit) }
    guard model.displayedStatus == .configurationConflict, model.configuration.canEdit,
      model.configuration.externalPersonalConflict?.revision == manifest.personalRevision,
      model.configuration.externalDocumentConflict == (try LinnetSettingsDocumentStore.snapshot(from: live)),
      model.configuration.personalDraft == drafts.personalDraft, model.configuration.documentDraft == drafts.documentDraft,
      try LinnetPersonalDataStore.snapshot(from: live).revision == manifest.personalRevision,
      case .loaded(let final) = model.backupHistory, original.allSatisfy(final.contains),
      let raw = final.first(where: { !records.contains($0) }), raw.state == .incomplete,
      try Data(contentsOf: raw.backupDirectory.appending(path: "unreadable-source").appending(path: personal.lastPathComponent)) == damaged
    else { throw LifecycleFailure("restore lost pending drafts, recovery bytes or pre-existing backups") }
    print("Settings full history and recovery draft conflicts: PASS")
  }

  @MainActor
  private static func reviewArchives(_ model: SettingsModel, in root: URL) async throws {
    let damaged = model.configuration.readiness == .sourceUnreadable
    if !damaged { model.configuration.documentDraft.input.capsLockUppercase.toggle() }
    let file = root.appending(path: "review.linnet-data")
    var result: SettingsDataCoordinator.PortableImportCandidate?
    try Data("not an archive".utf8).write(to: file)
    model.inspectPortableImport(file) { result = $0 }
    try await waitForSettings("unreadable archive stalled") { !model.operationActive }
    guard result == nil, model.displayedStatus == .operationFailed(.archiveUnreadable)
    else { throw LifecycleFailure("archive failure was hidden") }
    var firstTime = [String]()
    for complete in [false, true] {
      let categories: Set<LinnetBackupStore.Category> = complete
        ? [.customWords, .disabledWords, .textExpander] : [.customWords]
      let timestamp = Date(timeIntervalSince1970: complete ? 1_700_000_000 : 1_675_000_000)
      try LinnetBackupStore.encodePortable(
        personalData: .empty, learning: [:], categories: categories,
        createdAt: timestamp, appVersion: "fixture", dataVersion: "fixture"
      ).write(to: file)
      result = nil
      model.inspectPortableImport(file) { result = $0 }
      model.refreshDiagnostics()
      guard model.activeOperation?.kind == .archiveInspection, model.activeOperation?.cancellable == true,
        !model.canApplyChanges, model.cancelArchiveInspection()
      else { throw LifecycleFailure("archive checks did not own the operation lifecycle") }
      try await waitForSettings("cancelled review stalled") { !model.operationActive }
      guard model.displayedStatus == .operationCancelled, result == nil,
        model.canApplyChanges == !damaged, model.configuration.canPersist == !damaged
      else { throw LifecycleFailure("cancelled review showed confirmation or lost its draft") }
      var busyAtConfirmation = false
      model.inspectPortableImport(file) {
        busyAtConfirmation = model.operationActive
        result = $0
      }
      try await waitForSettings("archive review did not finish") { !model.operationActive }
      guard let reviewed = result, !busyAtConfirmation,
        model.canImportPortable(reviewed) == (!damaged || complete)
      else { throw LifecycleFailure("archive confirmation lost its candidate or allowed partial repair") }
      for (index, language) in ["en", "zh-Hans"].enumerated() {
        let locale = Locale(identifier: language)
        let time = timestamp.formatted(Date.FormatStyle(date: .long, time: .complete).locale(locale))
        let summary = model.portableImportSummary(reviewed, locale: locale)
        if !complete { firstTime.append(time) }
        guard summary.contains(time), !complete || !summary.contains(firstTime[index])
        else { throw LifecycleFailure("confirmation omitted the actual archive date in \(language)") }
      }
    }
    if !damaged { model.discardPendingChanges() }
  }

  @MainActor
  private static func exerciseAppearance(_ model: SettingsModel, host: SettingsLifecycleHost) async throws {
    var prematureSuccess = false
    let token = model.$status.sink { state in
      guard state == .appearanceLive, let baseline = model.configuration.documentBaseline else { return }
      if model.configuration.documentDraft.appearance.livePanelProjection(over: baseline.appearance)
        != baseline.appearance { prematureSuccess = true }
    }
    defer { token.cancel() }
    func select(_ size: Double) {
      model.configuration.documentDraft.appearance.fontPoint = size
      model.publishAppearance(model.configuration.documentDraft.appearance)
    }
    func next(_ command: LinnetSettingsContract.DataCommand) async throws {
      try await waitForSettings("missing fixture request \(command), status \(model.status)") {
        host.held == command
      }
    }
    func settle(_ size: Double) async throws {
      host.held = nil
      try await waitForSettings("appearance did not settle at \(size)") { !model.operationActive }
      let document = try LinnetSettingsDocumentStore.load(from: host.live)
      guard model.status == .appearanceLive, !prematureSuccess,
        model.configuration.documentDraft.appearance.fontPoint == size,
        model.configuration.documentBaseline?.appearance.fontPoint == size,
        host.active?.appearance.fontPoint == size, document.appearance.fontPoint == size
      else { throw LifecycleFailure("draft, baseline, disk and fixture host diverged") }
    }
    let initial = model.configuration.documentDraft.appearance.fontPoint
    let nextSize = initial == 23 ? 24.0 : 23.0
    select(nextSize)
    try await next(.refresh)
    select(initial)
    host.held = nil
    try await next(.refresh)
    try await settle(initial)
    select(nextSize)
    try await next(.refresh)
    select(22)
    select(27)
    host.held = nil
    try await next(.refresh)
    try await settle(27)

    let page = model.configuration.documentDraft.appearance.pageSize
    model.configuration.documentDraft.input.capsLockUppercase.toggle()
    model.translation.configuration.showFullAnnotations = true
    let input = model.configuration.documentDraft.input
    model.applyConfiguration()
    try await next(.reloadConfiguration)
    model.configuration.documentDraft.appearance.pageSize = page == 9 ? 8 : 9
    model.configuration.documentDraft.input.capsLockUppercase.toggle()
    select(nextSize)
    host.held = nil
    try await next(.refresh)
    try await settle(nextSize)
    guard host.active?.input == input, host.active?.appearance.pageSize == page,
      model.configuration.pendingChanges, !model.translation.pendingChanges
    else { throw LifecycleFailure("live publication leaked or discarded an Apply-only draft") }
    model.discardPendingChanges()
    let count = host.publications
    select(27)
    model.discardPendingChanges()
    try await Task.sleep(nanoseconds: 150_000_000)
    guard host.held == nil, host.publications == count
    else { throw LifecycleFailure("discarded debounce still published") }
    select(27)
    try await next(.refresh)
    model.discardPendingChanges()
    host.held = nil
    try await next(.refresh)
    try await settle(nextSize)

    select(27)
    try await next(.refresh)
    host.rejectNext = true
    host.held = nil
    try await next(.reloadConfiguration)
    host.held = nil
    try await waitForSettings("failed publication retried forever") { !model.operationActive }
    guard case .appearanceFailed = model.status, host.active?.appearance.fontPoint == nextSize
    else { throw LifecycleFailure("rejected publication hid its failure or changed the baseline") }
  }
}
