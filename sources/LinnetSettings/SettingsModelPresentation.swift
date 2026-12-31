import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsActiveOperation: Equatable {
  let kind: SettingsOperationKind
  var phase: SettingsOperationPhase
  var cancellationAvailable: Bool
  var cancellationRequested: Bool

  var cancellable: Bool { cancellationAvailable && !cancellationRequested }
}

enum SettingsLegacyImportState {
  case unavailable
  case checking
  case none
  case compatible(SettingsDataCoordinator.LegacyImportCandidate)
  case failed
}

enum SettingsOutcomeAcceptance {
  case accepted, conflict, rejected
}

struct SettingsOperationAcceptanceContext {
  let personalTicket: SettingsConfigurationSession.PersonalTicket?
  let documentTicket: SettingsConfigurationSession.DocumentTicket?
  let recoveryAfterCommit: Bool
}

@MainActor
extension SettingsModel {
  func observeCurrentConfiguration() -> SettingsConfigurationSession.ObservationResult? {
    guard let userDirectory else { return nil }
    do {
      let personalSnapshot = try LinnetPersonalDataStore.snapshot(from: userDirectory)
      let documentSnapshot = try LinnetSettingsDocumentStore.snapshot(from: userDirectory)
      return configuration.observeSources(
        document: documentSnapshot, personal: personalSnapshot, servicesAvailable: dataServicesAvailable)
    } catch {
      configuration.markSourceUnreadable()
      logDiagnostic(error, context: "Personal data could not be reloaded")
      return nil
    }
  }

  func presentStaleOperation() {
    switch observeCurrentConfiguration() {
    case .reloaded:
      status = .staleDataReloaded
    case .conflict:
      status = .configurationConflict
    default:
      status = .operationFailed(.invalidOperation)
    }
  }

  func presentationPhase(
    _ phase: SettingsDataCoordinator.Phase
  ) -> SettingsOperationPhase? {
    switch phase {
    case .preflight: .preflight
    case .pausing: .pausing
    case .snapshotting: .snapshotting
    case .staging: .staging
    case .deploying: .deploying
    case .activating: .activating
    case .verifying: .verifying
    case .cancelling: .cancelling
    case .resuming: .resuming
    case .completed, .cancelled, .failed: nil
    }
  }

  func presentationFailure(
    _ error: Error, during operation: SettingsOperationKind? = nil
  ) -> SettingsPresentationFailure {
    if error is LinnetBackupStore.Failure {
      return operation == .portableImport || operation == .restore ? .recoveryFailed : .incrementalBackupFailed
    }
    guard let failure = error as? SettingsDataCoordinator.Failure else { return .unknown }
    return switch failure {
    case .unavailable: .unavailable
    case .invalidOperation: .invalidOperation
    case .staleRevision: .staleHostState
    case .unsafePath: .unsafePath
    case .requestFailed(let code): presentationFailure(code)
    case .appearanceRestoreFailed: .appearanceRecoveryFailed
    case .configurationRestoreFailed: .configurationRecoveryFailed
    case .timedOut: .timedOut
    case .cancelled: .unknown
    }
  }

  private func presentationFailure(
    _ code: LinnetSettingsContract.RuntimeReplyCode
  ) -> SettingsPresentationFailure {
    return switch code {
    case .transactionBusy: .hostBusy
    case .appearanceDeployFailed: .deploymentFailed
    case .staleCandidate: .staleHostState
    default: .hostRejected
    }
  }

  func logDiagnostic(_ error: Error, context: String) {
    print("\(context): \(error.localizedDescription)")
  }

  var operationActive: Bool {
    activeOperation != nil || appearancePublishActive
  }

  var migrationAvailable: Bool {
    if case .compatible = legacyImportState { return true }
    return false
  }

  var pendingChanges: Bool { configuration.pendingChanges || translation.pendingChanges }
  var canApplyChanges: Bool {
    let mainDraftIsReady = !configuration.pendingChanges ||
      (configuration.canPersist && !personalValidationPending && personalValidation.isValid)
    return mainDraftIsReady && !operationActive && pendingChanges
  }

  var displayedStatus: SettingsPresentationStatus {
    // A read failure protects the draft. It must not hide the result of a
    // subsequent, explicitly requested recovery or its cancellation.
    switch status {
    case .operationProgress, .cancellingOperation, .operationCancelled, .operationFailed,
      .backupRecordRemoved, .backupRecordRemovalFailed, .configurationConflict:
      return status
    default: break
    }
    return switch configuration.readiness {
    case .ready: status
    case .sourceUnreadable: .settingsLoadFailed
    case .servicesUnavailable: .operationFailed(.unavailable)
    }
  }

  var canReviewPortable: Bool {
    dataServicesAvailable && !configuration.hasExternalConflict
      && (configuration.canPersist || configuration.readiness == .sourceUnreadable)
  }

  func canImportPortable(_ candidate: SettingsDataCoordinator.PortableImportCandidate) -> Bool {
    canReviewPortable && (configuration.canPersist ||
      (configuration.documentBaseline != nil && candidate.archive.coversAllPersonalData))
  }

  var canRestoreBackup: Bool {
    dataServicesAvailable
      && (configuration.canPersist || configuration.readiness == .sourceUnreadable)
  }

  func saveBackupRetentionPolicy() {
    status = LinnetSettingsContract.setBackupRetentionPolicy(backupRetentionPolicy)
      ? .backupRetentionSaved
      : .hostUnavailable
  }

  func openDataFolder() {
    guard let directory = userDirectory else {
      status = .dataFolderUnavailable
      return
    }
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      NSWorkspace.shared.open(directory)
    } catch {
      status = .dataFolderOpenFailed
    }
  }

  func addCustomWord() -> UUID {
    let row = LinnetPersonalData.CustomWord(value: "", code: "")
    configuration.personalDraft.customWords.append(row)
    return row.id
  }

  func customWordValueBinding(_ row: LinnetPersonalData.CustomWord) -> Binding<String> {
    LinnetStableRowTextBinding.make(
      draft: personalDraftBinding,
      rowIdentifier: row.id,
      fallback: row.value,
      field: .init(rows: \.customWords, identifier: \.id, value: \.value)
    )
  }

  func customWordCodeBinding(_ row: LinnetPersonalData.CustomWord) -> Binding<String> {
    LinnetStableRowTextBinding.make(
      draft: personalDraftBinding,
      rowIdentifier: row.id,
      fallback: row.code,
      field: .init(rows: \.customWords, identifier: \.id, value: \.code)
    )
  }

  func removeCustomWord(id wordID: UUID) {
    configuration.personalDraft.customWords.removeAll { $0.id == wordID }
  }

  func addDisabledWord() -> UUID {
    let row = LinnetPersonalData.DisabledWord(value: "")
    configuration.personalDraft.disabledWords.append(row)
    return row.identifier
  }

  func disabledWordBinding(_ row: LinnetPersonalData.DisabledWord) -> Binding<String> {
    LinnetStableRowTextBinding.make(
      draft: personalDraftBinding,
      rowIdentifier: row.identifier,
      fallback: row.value,
      field: .init(rows: \.disabledWords, identifier: \.identifier, value: \.value)
    )
  }

  func removeDisabledWord(id wordID: UUID) {
    configuration.personalDraft.disabledWords.removeAll { $0.identifier == wordID }
  }

  func addExpansion() -> UUID {
    let row = LinnetPersonalData.Expansion(value: "", trigger: "x;")
    configuration.personalDraft.expansions.append(row)
    return row.id
  }

  func expansionValueBinding(_ row: LinnetPersonalData.Expansion) -> Binding<String> {
    LinnetStableRowTextBinding.make(
      draft: personalDraftBinding,
      rowIdentifier: row.id,
      fallback: row.value,
      field: .init(rows: \.expansions, identifier: \.id, value: \.value)
    )
  }

  func expansionTriggerBinding(_ row: LinnetPersonalData.Expansion) -> Binding<String> {
    LinnetStableRowTextBinding.make(
      draft: personalDraftBinding,
      rowIdentifier: row.id,
      fallback: row.trigger,
      field: .init(rows: \.expansions, identifier: \.id, value: \.trigger)
    )
  }

  func removeExpansion(id expansionID: UUID) {
    configuration.personalDraft.expansions.removeAll { $0.id == expansionID }
  }

  private var personalDraftBinding: Binding<LinnetPersonalData> {
    Binding(
      get: { self.configuration.personalDraft },
      set: { self.configuration.personalDraft = $0 }
    )
  }

  func reloadExternalChanges() {
    guard configuration.resolveExternalConflictByReloading() else { return }
    status = .ready
  }

  func keepPendingDrafts() {
    guard configuration.resolveExternalConflictKeepingPending() else { return }
    status = .ready
  }

  func personalValidationMessage(locale: Locale) -> String? {
    guard let issue = personalValidation.firstIssue else { return nil }
    let chinese = locale.usesSimplifiedChineseSettingsCopy
    let location = personalValidationLocation(issue.location, chinese: chinese)
    if issue.reason == .duplicate, case .customWord = issue.location {
      return chinese ? "\(location)和词条均与另一行重复。" : "\(location) and value duplicate another row."
    }
    let reason = switch issue.reason {
    case .missing: chinese ? "不能为空。" : "is required."
    case .invalid: chinese ? "格式无效。" : "has an invalid format."
    case .tooLarge: chinese ? "超过安全大小限制。" : "exceeds the safe size limit."
    case .duplicate: chinese ? "与另一行重复。" : "duplicates another row."
    case .tooMany: chinese ? "超过允许的行数。" : "has too many rows."
    }
    return chinese ? "\(location)\(reason)" : "\(location) \(reason)"
  }

  private func personalValidationLocation(
    _ issue: LinnetPersonalDataValidation.Location,
    chinese: Bool
  ) -> String {
    switch issue {
    case .customWord(let wordID, let field):
      return customWordLocation(wordID: wordID, field: field, chinese: chinese)
    case .disabledWord(let wordID):
      let row = configuration.personalDraft.disabledWords.firstIndex {
        $0.identifier == wordID
      }.map { $0 + 1 }
      return chinese ? "禁用词第 \(row ?? 0) 行" : "Disabled word row \(row ?? 0)"
    case .expansion(let expansionID, let field):
      return expansionLocation(expansionID: expansionID, field: field, chinese: chinese)
    case .collection(let collection):
      return collectionLocation(collection, chinese: chinese)
    }
  }

  private func customWordLocation(
    wordID: UUID,
    field: LinnetPersonalDataValidation.CustomField,
    chinese: Bool
  ) -> String {
    let row = configuration.personalDraft.customWords.firstIndex {
      $0.id == wordID
    }.map { $0 + 1 }
    let fieldName = switch field {
    case .value: chinese ? "词条" : "value"
    case .code: chinese ? "编码" : "code"
    }
    return chinese
      ? "自定义词第 \(row ?? 0) 行的\(fieldName)"
      : "Custom word row \(row ?? 0) \(fieldName)"
  }

  private func expansionLocation(
    expansionID: UUID,
    field: LinnetPersonalDataValidation.ExpansionField,
    chinese: Bool
  ) -> String {
    let row = configuration.personalDraft.expansions.firstIndex {
      $0.id == expansionID
    }.map { $0 + 1 }
    let fieldName = switch field {
    case .value: chinese ? "展开内容" : "expansion"
    case .trigger: chinese ? "触发码" : "trigger"
    }
    return chinese
      ? "文本展开第 \(row ?? 0) 行的\(fieldName)"
      : "Text Expander row \(row ?? 0) \(fieldName)"
  }

  private func collectionLocation(
    _ collection: LinnetPersonalDataValidation.Collection,
    chinese: Bool
  ) -> String {
    switch collection {
    case .customWords: chinese ? "自定义词" : "Custom words"
    case .disabledWords: chinese ? "禁用词" : "Disabled words"
    case .expansions: chinese ? "文本展开" : "Text Expander"
    }
  }

  func legacyImportSummary(
    _ candidate: SettingsDataCoordinator.LegacyImportCandidate,
    locale: Locale
  ) -> String {
    let chinese = locale.usesSimplifiedChineseSettingsCopy
    let sourceNames = candidate.sources.map {
      switch $0 {
      case .hallelujah: "Hallelujah"
      case .rime: chinese ? "旧 Rime 用户词典" : "legacy Rime user dictionaries"
      }
    }.joined(separator: chinese ? "、" : ", ")
    if chinese {
      return "已验证来源：\(sourceNames)。将合并 \(candidate.substitutionCount) 条替换规则和 "
        + "\(candidate.recognizedLearningDictionaryCount) 个已识别学习词典；操作前会自动备份当前状态。"
    }
    return "Verified sources: \(sourceNames). This will merge \(candidate.substitutionCount) "
      + "substitutions and \(candidate.recognizedLearningDictionaryCount) recognized learning "
      + "dictionaries after backing up the current state."
  }

  func portableImportSummary(
    _ candidate: SettingsDataCoordinator.PortableImportCandidate,
    locale: Locale
  ) -> String {
    let chinese = locale.usesSimplifiedChineseSettingsCopy
    let createdAt = archiveTime(candidate.archive.createdAt, locale: locale)
    let categories = candidate.categories.map { category in
      switch category {
      case .customWords: chinese ? "自定义词" : "Custom words"
      case .disabledWords: chinese ? "禁用词" : "Disabled words"
      case .textExpander: chinese ? "文本展开" : "Text Expander"
      case .chineseLearning: chinese ? "中文学习" : "Chinese learning"
      case .chineseModeEnglishLearning: chinese ? "中文模式内的英文学习" : "English words learned in Chinese mode"
      case .englishLearning: chinese ? "英文学习" : "English learning"
      }
    }.joined(separator: chinese ? "、" : ", ")
    let summary = chinese
      ? "归档创建于 \(createdAt)。应用版本 \(candidate.appVersion)，数据版本 \(candidate.dataVersion)。包含\(categories)，共 \(candidate.recordCount) 条记录。"
      : "Created \(createdAt). App \(candidate.appVersion), data \(candidate.dataVersion). Includes \(categories) (\(candidate.recordCount) records). "
    if configuration.readiness == .sourceUnreadable {
      guard configuration.documentBaseline != nil else {
        return summary + (chinese
          ? "请先修复设置文件并刷新诊断，或从已验证的本机备份恢复。"
          : "Repair the settings file and refresh diagnostics, or restore a verified local backup.")
      }
      guard candidate.archive.coversAllPersonalData else {
        return summary + (chinese
          ? "本机数据无法读取。请选择同时包含自定义词、禁用词和文本展开的归档。"
          : "Local data is unreadable. Choose an archive with custom words, disabled words and Text Expander.")
      }
      return summary + (chinese
        ? "将保留原始文件并替换所列类别。原始文件未经验证，无法直接用作恢复点。"
        : "This replaces the listed categories. Original files will be kept as unverified copies.")
    }
    return summary + (chinese
      ? "将先自动备份，再替换所列类别，其他类别保持不变。"
      : "A backup will be created before replacing the listed categories. Other categories stay unchanged.")
  }

  func archiveTime(_ date: Date, locale: Locale) -> String {
    date.formatted(Date.FormatStyle(date: .long, time: .complete).locale(locale))
  }

  var legacyImportCandidate: SettingsDataCoordinator.LegacyImportCandidate? {
    guard case .compatible(let candidate) = legacyImportState else { return nil }
    return candidate
  }

  func choosePortableImportSource(locale: Locale) -> URL? {
    guard !operationActive else { return nil }
    let panel = NSOpenPanel()
    panel.title = SettingsFilePanelTitle.portableImport.text(
      productName: productName, locale: locale)
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [
      UTType(filenameExtension: LinnetBackupStore.portableExtension) ?? .data
    ]
    guard panel.runModal() == .OK else { return nil }
    return panel.url
  }

  func reveal(_ record: LinnetBackupStore.BackupRecord) {
    let target = FileManager.default.fileExists(atPath: record.backupDirectory.path)
      ? record.backupDirectory : record.transactionDirectory
    NSWorkspace.shared.activateFileViewerSelecting([target])
  }

  func copyDiagnostics() {
    guard let report = diagnostics?.redactedReport else { return }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(report, forType: .string)
    status = .diagnosticsCopied
  }

  func saveDiagnostics(locale: Locale) {
    guard let report = diagnostics?.redactedReport else { return }
    let panel = NSSavePanel()
    panel.title = SettingsFilePanelTitle.diagnosticsExport.text(
      productName: productName, locale: locale)
    panel.nameFieldStringValue = "\(productName)-diagnostics.txt"
    panel.canCreateDirectories = true
    panel.allowedContentTypes = [.plainText]
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    do {
      try report.write(to: destination, atomically: true, encoding: .utf8)
      status = .diagnosticsSaved
    } catch {
      status = .diagnosticsSaveFailed
    }
  }

  func categorySelected(_ category: LinnetBackupStore.Category) -> Binding<Bool> {
    Binding(
      get: { self.exportCategories.contains(category) },
      set: { selected in
        if selected {
          self.exportCategories.insert(category)
        } else {
          self.exportCategories.remove(category)
        }
      }
    )
  }

}
