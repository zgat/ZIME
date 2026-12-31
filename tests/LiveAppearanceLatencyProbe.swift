
// SPDX-License-Identifier: GPL-3.0-or-later
import Combine
import Foundation

// Both peers use the real registry with a short, private application support
// directory. Its usual "Library/Application Support" suffix can otherwise
// exceed Darwin's sockaddr_un limit on a long checkout path.
extension LinnetDataRegistry {
  init(productName: String, coreVersion: String) throws {
    try self.init(productName: productName, coreVersion: coreVersion,
      applicationSupportDirectory: Bundle.main.bundleURL.deletingLastPathComponent())
  }
}

// The temporary executable embeds this probe alongside the Host's fileprivate
// dispatcher. No IMK server, input client, NSApplication or window is created.
private struct ProbeFailure: Error, CustomStringConvertible {
  let description: String
  init(_ reason: String) { description = reason }
}

private func uptime() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
private let ms: UInt64 = 1_000_000
private func milliseconds(_ nanos: UInt64) -> NSDecimalNumber {
  NSDecimalNumber(mantissa: (nanos + 500) / 1000, exponent: -3, isNegative: false)
}

private enum Workload: String, CaseIterable {
  case idle, drag, intermittent

  var count: Int {
    switch self {
    case .idle: return 0
    case .drag: return 52
    case .intermittent: return 7
    }
  }
  var spacing: UInt64 { self == .drag ? 20 * ms : 170 * ms }
  var target: Double { self == .idle ? 16 : 26 }
}

private struct PublicationResult: Codable {
  let roundTrips: [UInt64]
  let settingsOperations: [UInt64]
  let lastEditToSettled: UInt64
}

private struct Handshake {
  let directory: URL
  var ready: URL { directory.appending(path: "ready") }
  var start: URL { directory.appending(path: "start") }
  var result: URL { directory.appending(path: "result.json") }
}

// Time the production requester including encoding, AF_UNIX, the main-queue
// publication and decoding its terminal reply. Never synthesize a Host reply.
@MainActor
private final class MeasuredClient: LinnetSettingsTransactionRequesting {
  let ipc = LinnetSettingsTransactionIPC.Client()
  var roundTrips: [UInt64] = []

  func request(
    _ request: LinnetSettingsContract.DataRequest, timeout: TimeInterval,
    onProgress: @escaping @Sendable (LinnetSettingsContract.RuntimeReply) -> Void
  ) async throws -> LinnetSettingsContract.RuntimeReply {
    guard request.command == .refresh else { throw ProbeFailure("unexpected Settings command") }
    let before = uptime()
    let response: LinnetSettingsContract.RuntimeReply
    do {
      response = try await ipc.request(request, timeout: timeout, onProgress: onProgress)
    } catch {
      print("Settings IPC refresh failed: \(error)")
      throw error
    }
    if response.status != .activated {
      print("Host rejected appearance: \(response.code), \(response.detail)")
    }
    roundTrips.append(uptime() - before)
    return response
  }

  func edit(_ workload: Workload, handshake: Handshake) async throws {
    let model = SettingsModel(
      bundle: .main, dataRegistry: SquirrelApp.dataRegistry, transactionRequester: self,
      translation: ZIMETranslationSettingsModel(configuration: .init()))
    await model.prepareInitialState()
    guard model.configuration.canPersist else { throw ProbeFailure("Settings registry unavailable") }
    func select(_ value: Double) {
      model.configuration.documentDraft.appearance.fontPoint = value
      model.publishAppearance(model.configuration.documentDraft.appearance)
    }
    func settle(_ value: Double) async throws {
      let deadline = uptime() + 15_000 * ms
      while model.operationActive || model.configuration.documentBaseline?.appearance.fontPoint != value {
        if case .appearanceFailed = model.status { throw ProbeFailure("refresh failed: \(model.status)") }
        guard uptime() < deadline else { throw ProbeFailure("Settings did not settle: \(model.status)") }
        try await Task.sleep(nanoseconds: 2 * ms)
      }
      guard model.status == .appearanceLive, model.configuration.documentDraft.appearance.fontPoint == value
      else { throw ProbeFailure("Settings rejected publication: \(model.status)") }
    }
    // Reset outside the measurement window, so every trial starts at 16 pt.
    if model.configuration.documentDraft.appearance.fontPoint != 16 {
      select(16)
      try await settle(16)
      roundTrips.removeAll()
    }
    // Include preparation, the mutation lease, IPC and final acceptance.
    // This excludes debounce, which lastEditToSettled includes.
    var began: UInt64?
    var operations: [UInt64] = []
    let observation = model.$appearancePublishActive.removeDuplicates().sink { active in
      if active {
        began = uptime()
      } else if let start = began {
        operations.append(uptime() - start)
        began = nil
      }
    }
    defer { observation.cancel() }
    try Data().write(to: handshake.ready)
    while !FileManager.default.fileExists(atPath: handshake.start.path) {
      try await Task.sleep(nanoseconds: 2 * ms)
    }
    let start = try JSONDecoder().decode(UInt64.self, from: Data(contentsOf: handshake.start))
    var lastEdit = start
    for index in 0..<workload.count {
      let planned = start + 130 * ms + UInt64(index) * workload.spacing
      let now = uptime()
      if planned > now { try await Task.sleep(nanoseconds: planned - now) }
      lastEdit = uptime()
      select(index == workload.count - 1 ? workload.target : Double(17 + index % 9))
    }
    if workload != .idle { try await settle(workload.target) }
    let result = PublicationResult(
      roundTrips: roundTrips, settingsOperations: operations,
      lastEditToSettled: workload == .idle ? 0 : uptime() - lastEdit)
    try JSONEncoder().encode(result).write(to: handshake.result, options: .atomic)
  }
}

@main @MainActor
private final class LiveAppearanceLatencyProbe {
  private let host = SquirrelApplicationDelegate()
  private var publicationQueue = [UInt64]()
  private var publicationTime = [UInt64]()
  private var keyQueue = [UInt64]()
  private var keyProcessing = [UInt64]()
  private var endToEnd = [UInt64]()
  private var candidates = 0
  private var keyFailure: Error?

  static func main() async {
    do {
      try checkIsolation()
      if CommandLine.arguments.count == 3, let workload = Workload(rawValue: CommandLine.arguments[1]) {
        try await MeasuredClient().edit(workload, handshake: Handshake(
          directory: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)))
      } else if CommandLine.arguments.count == 1 {
        try await LiveAppearanceLatencyProbe().run()
      } else {
        throw ProbeFailure("invalid test invocation")
      }
    } catch {
      FileHandle.standardError.write(Data("LiveAppearanceLatencyProbe: FAIL: \(error)\n".utf8))
      exit(EXIT_FAILURE)
    }
  }

  // Check Foundation's effective application support root before first use
  // of SquirrelApp.dataRegistry, even if a launcher ignored CFFIXED_USER_HOME.
  static func checkIsolation() throws {
    guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
      home == Bundle.main.bundleURL.deletingLastPathComponent().path,
      Bundle.main.bundleURL.lastPathComponent == "ZP.app", SquirrelApp.productName == "ZP"
    else { throw ProbeFailure("unexpected probe bundle or home") }
    let root = URL(fileURLWithPath: home, isDirectory: true)
    let support = try LinnetDataRegistry.applicationSupportDirectory()
    var expected = stat()
    var actual = stat()
    guard root.lastPathComponent.hasPrefix("zp."), root.resolvingSymlinksInPath().path == root.path,
      stat(root.appending(path: "Library/Application Support").path, &expected) == 0,
      stat(support.path, &actual) == 0, expected.st_dev == actual.st_dev,
      expected.st_ino == actual.st_ino
    else { throw ProbeFailure("refusing non-isolated settings paths") }
    guard SquirrelApp.dataRegistry.rootDirectory.path == root.appending(path: "ZP").path
    else { throw ProbeFailure("unexpected registry path") }
  }

  func run() async throws {
    let registry = SquirrelApp.dataRegistry
    try SettingsRegistryFixture.makeRegistryFixture(registry, useRealLanguageModel: true)
    guard host.setupRime() else { throw ProbeFailure("Rime setup failed") }
    // Suppress macOS notifications and keep all deployed data in the fixture.
    host.rimeAPI.set_notification_handler(nil, nil)
    guard host.startReadyRuntime(fullCheck: false), host.runtimeHealth().state == .running
    else { throw ProbeFailure("Host not ready") }
    defer { host.shutdownRime() }
    // A running panel would have loaded both themes at startup. Warm them
    // before measuring to keep one-time font initialization out of trial 1.
    loadThemes()

    let ipc = try LinnetSettingsTransactionIPC.Host { [self] request, reply in
      let queued = uptime()
      DispatchQueue.main.async {
        guard request.command == .refresh else { return }
        let began = uptime()
        self.host.dataRequested(request) { response in
          // With no NSPanel, theme loading would otherwise be skipped. Load
          // the production light/dark pair headlessly before acknowledging.
          self.loadThemes()
          self.publicationQueue.append(began - queued)
          self.publicationTime.append(uptime() - began)
          reply(response)
        }
      }
    }
    do {
      try ipc.start()
    } catch {
      throw ProbeFailure("cannot start isolated Host AF_UNIX endpoint: \(error) (errno \(errno))")
    }
    defer { ipc.stop() }
    let chinese = LinnetSettingsContract.ChineseProfile.fullPinyin.schemaID
    for (schema, word) in [(chinese, "nihao"), ("linnet_en", "world")] {
      for workload in Workload.allCases {
        try await trial(schema: schema, word: word, workload: workload)
      }
    }
    print("LiveAppearanceLatencyProbe: PASS (six isolated trials; times are descriptive)")
  }

  private func loadThemes() {
    guard let config = host.config else { return }
    for dark in [false, true] { SquirrelTheme().load(config: config, dark: dark) }
  }

  private func trial(schema: String, word: String, workload: Workload) async throws {
    let api = host.rimeAPI
    let session = api.create_session()
    guard session != 0 else { throw ProbeFailure("no Rime session") }
    defer { _ = api.destroy_session(session) }
    guard schema.withCString({ api.select_schema(session, $0) })
    else { throw ProbeFailure("cannot select \(schema)") }
    host.loadSettings(for: schema)
    let keys = Array(word.utf8)
    for index in 0..<(keys.count * 3) {
      _ = try key(session, keys: keys, index: index, english: schema == "linnet_en")
    }

    let handshake = Handshake(directory: SquirrelApp.dataRegistry.rootDirectory.appending(
      path: "\(schema)-\(workload.rawValue)", directoryHint: .isDirectory))
    try FileManager.default.createDirectory(at: handshake.directory, withIntermediateDirectories: false)
    let child = Process()
    child.executableURL = Bundle.main.executableURL
    child.environment = ProcessInfo.processInfo.environment
    child.arguments = [workload.rawValue, handshake.directory.path]
    try child.run()
    defer {
      if child.isRunning {
        child.terminate()
        child.waitUntilExit()
      }
    }
    while !FileManager.default.fileExists(atPath: handshake.ready.path) {
      guard child.isRunning else { throw ProbeFailure("Settings preparation failed") }
      try await Task.sleep(nanoseconds: 2 * ms)
    }
    try verifyConvergence(font: 16)
    publicationTime.removeAll()
    publicationQueue.removeAll()
    keyProcessing.removeAll()
    keyQueue.removeAll()
    endToEnd.removeAll()
    candidates = 0
    keyFailure = nil
    let start = uptime() + 60 * ms
    try JSONEncoder().encode(start).write(to: handshake.start, options: .atomic)
    await produceKeys(
      start: start, session: session, keys: keys, english: schema == "linnet_en", child: child)
    if let keyFailure { throw keyFailure }
    guard child.terminationReason == .exit, child.terminationStatus == 0
    else { throw ProbeFailure("Settings publication failed") }
    let result = try JSONDecoder().decode(PublicationResult.self, from: Data(contentsOf: handshake.result))
    guard result.roundTrips.count == publicationTime.count,
      result.settingsOperations.count == publicationTime.count,
      workload == .idle ? publicationTime.isEmpty : !publicationTime.isEmpty,
      workload != .intermittent || publicationTime.count > 1,
      candidates > 0, keyProcessing.count >= 120
    else { throw ProbeFailure("missing input or publication samples for \(workload)") }
    try verifyConvergence(font: workload.target)
    let report: [String: Any] = [
      "schema": schema, "workload": workload.rawValue, "edits": workload.count,
      "key_interval_ms": 15, "edit_interval_ms": workload == .idle ? 0 : workload.spacing / ms,
      "candidates": candidates, "key_queue_ms": stats(keyQueue),
      "key_processing_ms": stats(keyProcessing), "key_total_ms": stats(endToEnd),
      "publish_queue_ms": stats(publicationQueue), "publish_main_ms": stats(publicationTime),
      "publish_ipc_ms": stats(result.roundTrips),
      "publish_settings_ms": stats(result.settingsOperations),
      "last_edit_to_settled_ms": milliseconds(result.lastEditToSettled),
      "converged_font_pt": workload.target
    ]
    let bytes = try JSONSerialization.data(withJSONObject: report, options: .sortedKeys)
    print("ZIME_LATENCY " + String(decoding: bytes, as: UTF8.self))
  }

  // Independent, monotonic producer: a blocked main queue must accumulate
  // real pending work. Keep sampling until both peers complete the trial.
  private func produceKeys(
    start: UInt64, session: RimeSessionId, keys: [UInt8], english: Bool, child: Process
  ) async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      DispatchQueue.global(qos: .userInitiated).async {
        let timer = DispatchSemaphore(value: 0)
        var index = 0
        while index < 120 || child.isRunning {
          let due = start + UInt64(index) * 15 * ms
          _ = timer.wait(timeout: DispatchTime(uptimeNanoseconds: due))
          let number = index
          let queued = uptime()
          DispatchQueue.main.async {
            let began = uptime()
            do {
              self.candidates += try self.key(session, keys: keys, index: number, english: english)
            } catch {
              self.keyFailure = error
            }
            let finished = uptime()
            self.keyQueue.append(began - queued)
            self.keyProcessing.append(finished - began)
            self.endToEnd.append(finished - due)
          }
          index += 1
        }
        DispatchQueue.main.async { done.resume() }
      }
    }
  }

  private func key(
    _ session: RimeSessionId, keys: [UInt8], index: Int, english: Bool
  ) throws -> Int {
    dispatchPrecondition(condition: .onQueue(.main))
    let api = host.rimeAPI
    let offset = index % keys.count
    if offset == 0 { api.clear_composition(session) }
    var context = RimeContext_stdbool.rimeStructInit()
    guard host.canAcceptRimeInput, api.process_key(session, Int32(keys[offset]), 0),
      api.get_context(session, &context)
    else { throw ProbeFailure("Rime did not accept key \(index)") }
    defer { _ = api.free_context(&context) }
    guard let page = LinnetRimeCandidateSnapshotBuilder.build(context: context, labels: [])
    else { throw ProbeFailure("candidate snapshot missing at key \(index)") }
    if offset == keys.count - 1 {
      let expected = english ? "world" : "你好"
      guard page.items.contains(where: { $0.text.lowercased() == expected })
      else { throw ProbeFailure("missing \(expected) at key \(index)") }
    }
    return page.items.count
  }

  private func verifyConvergence(font: Double) throws {
    let live = SquirrelApp.dataRegistry.userDataDirectory
    let snapshot = try LinnetSettingsDocumentStore.snapshot(from: live)
    let projected = LinnetSettingsProjectionRenderer.renderProjections(document: snapshot.document)
    let name = LinnetSettingsProjectionRenderer.squirrelCustomFile
    let yaml = live.appending(path: name)
    let rendered = FileManager.default.fileExists(atPath: yaml.path)
      ? try String(contentsOf: yaml, encoding: .utf8) : nil
    guard snapshot.document.appearance.fontPoint == font,
      host.activeSettingsRevision == snapshot.revision,
      host.activeSettingsDocument == snapshot.document,
      projected[name] == rendered, host.config?.getDouble("style/font_point") == CGFloat(font),
      host.runtimeHealth().state == .running
    else { throw ProbeFailure("JSON, YAML and active Host did not converge to \(font) pt") }
  }

  // Nearest-rank percentiles. Keep empty idle sets explicit (no fake zeros).
  private func stats(_ values: [UInt64]) -> [String: Any] {
    guard !values.isEmpty else { return ["n": 0] }
    let ordered = values.sorted()
    func percentile(_ p: Int) -> NSDecimalNumber {
      milliseconds(ordered[(ordered.count * p - 1) / 100])
    }
    return [
      "n": values.count, "p50": percentile(50), "p95": percentile(95),
      "p99": percentile(99), "max": percentile(100)
    ]
  }
}
