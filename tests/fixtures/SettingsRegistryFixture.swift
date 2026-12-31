// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// An isolated Standard registry. Coordinator tests only need a valid LTS
/// manifest. The live Host probe also loads the real language model.
enum SettingsRegistryFixture {
  private static func makeDirectory(_ url: URL) throws {
    if FileManager.default.fileExists(atPath: url.path) { return }
    try FileManager.default.createDirectory(
      at: url,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
  }

  static func writeLanguagePackManifest(
    kind: LinnetPackContract.Kind,
    version: String,
    sequence: UInt64,
    directory: URL,
    files: [String]
  ) throws -> LinnetDataRegistry.ActivePack {
    let entries = try files.sorted().map { path in
      let data = try Data(contentsOf: directory.appending(path: path))
      return LinnetPackContract.FileEntry(
        path: path, bytes: UInt64(data.count), sha256: LinnetPackContract.sha256(data))
    }
    let marker: Character = switch kind {
    case .chinese: "a"
    case .english: "b"
    case .lts: "c"
    case .extended: "d"
    }
    let contentSHA256 = String(repeating: marker, count: 64)
    let requirements: [LinnetPackContract.Requirement] =
      kind == .lts || kind == .extended ? [.init(kind: .chinese, dataABI: 1)] : []
    let manifest = LinnetPackContract.Manifest(
      format: LinnetPackContract.manifestFormat,
      product: LinnetPackContract.productIdentifier,
      packID: kind.packID,
      kind: kind,
      version: version,
      sequence: sequence,
      dataABI: 1,
      minCore: "1.0.0",
      contentSHA256: contentSHA256,
      requires: requirements,
      files: entries)
    let manifestData = try LinnetPackContract.canonicalManifestData(manifest)
    try manifestData.write(to: directory.appending(path: "manifest.json"), options: .atomic)
    return LinnetDataRegistry.ActivePack(
      packID: manifest.packID,
      kind: kind,
      version: version,
      sequence: sequence,
      dataABI: 1,
      contentSHA256: contentSHA256,
      minCore: manifest.minCore,
      requirements: requirements,
      relativePath: "Data/Packs/\(kind.rawValue)/\(sequence)-\(version)",
      manifestSHA256: LinnetPackContract.sha256(manifestData))
  }

  static func makeRegistryFixture(
    _ registry: LinnetDataRegistry, useRealLanguageModel: Bool = false
  ) throws {
    let plumRoot = URL(fileURLWithPath: "data/plum", isDirectory: true)
    let plumBuild = ProcessInfo.processInfo.environment["LINNET_SETTINGS_TEST_PLUM_BUILD"]
      .map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? plumRoot.appending(path: "build", directoryHint: .isDirectory)
    let active = registry.activeSharedDataDirectory
    try makeDirectory(active)
    for source in try FileManager.default.contentsOfDirectory(
      at: plumRoot,
      includingPropertiesForKeys: nil
    ) where !["build", "wanxiang-lts-zh-hans.gram"].contains(source.lastPathComponent) {
      try FileManager.default.copyItem(
        at: source,
        to: active.appending(path: source.lastPathComponent)
      )
    }
    let activeBuild = active.appending(path: "build", directoryHint: .isDirectory)
    try makeDirectory(activeBuild)
    for artifact in try FileManager.default.contentsOfDirectory(
      at: plumBuild,
      includingPropertiesForKeys: nil
    ) {
      try FileManager.default.createSymbolicLink(
        at: activeBuild.appending(path: artifact.lastPathComponent),
        withDestinationURL: artifact.absoluteURL
      )
    }
    // data/plum is the Complete source-build view. The Standard runtime fixture
    // must consume the same explicit root as the Chinese pack projector; mixing
    // the Complete root with a Standard pack makes deploy demand absent L3 data.
    for file in [
      "default.yaml", "linnet_en.schema.yaml", "linnet_zh.schema.yaml", "linnet_zh.dict.yaml",
      "linnet_grammar_active.yaml",
    ] {
      let destination = active.appending(path: file)
      try? FileManager.default.removeItem(at: destination)
      try FileManager.default.copyItem(
        at: URL(fileURLWithPath: "data/linnet/\(file)"),
        to: destination
      )
    }
    try FileManager.default.copyItem(
      at: URL(fileURLWithPath: "data/opencc", isDirectory: true),
      to: active.appending(path: "opencc", directoryHint: .isDirectory)
    )
    try FileManager.default.copyItem(
      at: URL(fileURLWithPath: "data/squirrel.yaml"),
      to: active.appending(path: "squirrel.yaml")
    )
    let chinesePack = registry.packsDirectory.appending(
      path: "chinese/1-settings-tests", directoryHint: .isDirectory)
    let englishPack = registry.packsDirectory.appending(
      path: "english/1-settings-tests", directoryHint: .isDirectory)
    let ltsPack = registry.packsDirectory.appending(
      path: "lts/1-settings-tests", directoryHint: .isDirectory)
    try makeDirectory(chinesePack)
    try makeDirectory(englishPack)
    try makeDirectory(ltsPack)
    let extendedOnly = Set([
      "linnet_zh_full.dict.yaml", "dicts/fangyan.dict.yaml",
      "dicts/shici.dict.yaml", "dicts/legacy_names.dict.yaml",
      "dicts/huaxue.dict.yaml", "dicts/mingren.dict.yaml",
      "dicts/renming.dict.yaml", "dicts/taifeng.dict.yaml",
      "dicts/wuzhong.dict.yaml", "dicts/yaopin.dict.yaml",
      "dicts/yiren.dict.yaml", "dicts/yixue.dict.yaml",
    ])
    var chineseFiles: [String] = []
    var englishFiles: [String] = []
    guard let enumerator = FileManager.default.enumerator(
      at: active,
      includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
    else { throw CocoaError(.fileReadUnknown) }
    let activePrefix = active.standardizedFileURL.path + "/"
    for case let source as URL in enumerator {
      let values = try source.resourceValues(
        forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
      if values.isDirectory == true && values.isSymbolicLink != true { continue }
      let relative = String(source.standardizedFileURL.path.dropFirst(activePrefix.count))
      if relative == "linnet_grammar_active.yaml" || extendedOnly.contains(relative) { continue }
      let isEnglish = relative == "linnet.smart.db"
        || relative == "linnet.english-data-manifest.json"
        || relative == "linnet_english_entities.dict.yaml"
        || relative.hasPrefix("linnet_en.")
        || relative.hasPrefix("build/linnet_en.")
      let destinationRoot = isEnglish ? englishPack : chinesePack
      let destination = destinationRoot.appending(path: relative)
      try makeDirectory(destination.deletingLastPathComponent())
      try Data(contentsOf: source).write(to: destination)
      if isEnglish { englishFiles.append(relative) } else { chineseFiles.append(relative) }
    }
    let ltsModel = ltsPack.appending(path: "wanxiang-lts-zh-hans.gram")
    if useRealLanguageModel {
      try FileManager.default.copyItem(at: plumRoot.appending(path: ltsModel.lastPathComponent), to: ltsModel)
    } else {
      try Data("settings fixture\n".utf8).write(to: ltsModel)
    }
    let packs = try [
      writeLanguagePackManifest(
        kind: .chinese, version: "settings-tests", sequence: 1,
        directory: chinesePack, files: chineseFiles),
      writeLanguagePackManifest(
        kind: .english, version: "settings-tests", sequence: 1,
        directory: englishPack, files: englishFiles),
      writeLanguagePackManifest(
        kind: .lts, version: "settings-tests", sequence: 1,
        directory: ltsPack, files: ["wanxiang-lts-zh-hans.gram"]),
    ]
    try FileManager.default.removeItem(at: active)
    try makeDirectory(active.appending(path: "build", directoryHint: .isDirectory))
    for (root, files) in [
      (chinesePack, chineseFiles), (englishPack, englishFiles),
      (ltsPack, ["wanxiang-lts-zh-hans.gram"]),
    ] {
      for relative in files where relative != "linnet_zh.dict.yaml" {
        let projection = active.appending(path: relative)
        try makeDirectory(projection.deletingLastPathComponent())
        try FileManager.default.createSymbolicLink(
          at: projection, withDestinationURL: root.appending(path: relative))
      }
    }
    try FileManager.default.createSymbolicLink(
      at: active.appending(path: "linnet_zh.dict.yaml"),
      withDestinationURL: chinesePack.appending(path: "linnet_zh.dict.yaml"))
    try Data("grammar:\n  language: wanxiang-lts-zh-hans\n".utf8).write(
      to: active.appending(path: "linnet_grammar_active.yaml"))
    let state = LinnetDataRegistry.ActiveState(
      format: LinnetDataRegistry.stateFormat,
      edition: .standard,
      generation: 1,
      activeView: "Runtime/Active",
      packs: packs
    )
    try JSONEncoder().encode(state).write(
      to: active.appending(path: "activation.json"), options: .atomic)
  }
}
