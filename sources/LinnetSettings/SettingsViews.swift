//
//  SettingsViews.swift
//  Tab views for the embedded Linnet Settings application. All views bind to
//  the shared SettingsModel. Panel-only appearance publishes live; page size,
//  candidate layouts, and other session-backed values wait for Apply Changes.
//

import AppKit
import SwiftUI

// MARK: - Appearance

struct AppearanceTabView: View {
  @ObservedObject var model: SettingsModel

  var body: some View {
    LinnetSettingsPage(
      "Appearance",
      summary: "Choose a candidate-window theme and refine it before typing.",
      systemImage: "paintbrush.pointed"
    ) {
      LinnetSettingsTwoColumnLayout {
        appearanceControls
      } trailing: {
        appearancePreview
      }
      .disabled(!model.configuration.canPersist)
    }
    .onChange(of: model.configuration.documentDraft.appearance) { appearance in
      model.publishAppearance(appearance)
    }
  }

  private var appearanceControls: some View {
    GroupBox("Candidate window") {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Candidate font size")
          Spacer()
          Text(fontPointLabel(model.configuration.documentDraft.appearance.fontPoint))
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Slider(
          value: $model.configuration.documentDraft.appearance.fontPoint,
          in: LinnetSettingsDocument.Appearance.minimumFontPoint
            ... LinnetSettingsDocument.Appearance.maximumFontPoint,
          step: LinnetSettingsDocument.Appearance.fontPointStep
        )
        .accessibilityLabel("Candidate font size")
        .accessibilityIdentifier("settings.appearance.fontSize")
        .accessibilityValue(fontPointLabel(model.configuration.documentDraft.appearance.fontPoint))
        Text(
          "12–32 pt. The local visual preview updates immediately; the live candidate window follows the appearance setting."
        )
        .font(.caption)
        .foregroundStyle(.secondary)

        Divider()

        Picker("Typeface", selection: $model.configuration.documentDraft.appearance.fontPreset) {
          ForEach(LinnetSettingsDocument.FontPreset.allCases, id: \.self) { preset in
            if preset == .system {
              Text("System Default").tag(preset)
            } else {
              Text(verbatim: preset.displayPair).tag(preset)
            }
          }
        }
        .accessibilityIdentifier("settings.appearance.typeface")
        HStack(spacing: 10) {
          Text("ZIME")
            .font(Font(LinnetCandidatePresentation.platformFont(
              fontNames: model.configuration.documentDraft.appearance.fontPreset.fontFamilies,
              size: 17)))
          if model.configuration.documentDraft.appearance.fontPreset == .system {
            Text("Selected automatically by macOS")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            Text(verbatim: model.configuration.documentDraft.appearance.fontPreset.displayPair)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        Text(
          "Candidates and IPA share the Latin face; Chinese candidates and definitions share the Chinese face. All presets use built-in macOS fonts."
        )
        .font(.caption)
        .foregroundStyle(.secondary)

        Divider()

        Picker("Candidates per page", selection: $model.configuration.documentDraft.appearance.pageSize) {
          ForEach(LinnetSettingsDocument.Appearance.pageSizeOptions, id: \.self) { size in
            Text("\(size)").tag(size)
          }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("settings.appearance.pageSize")
        Text("Candidate count is applied with the schema after you press Apply Changes.")
          .font(.caption)
          .foregroundStyle(.secondary)

        Divider()

        Picker("Selection effect", selection: $model.configuration.documentDraft.appearance.selectionEffect) {
          Text("Full-row highlight").tag(LinnetSettingsDocument.CandidateSelectionEffect.fullRow)
          Text("Underline").tag(LinnetSettingsDocument.CandidateSelectionEffect.underline)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("settings.appearance.selectionEffect")
        Picker("Window corners", selection: $model.configuration.documentDraft.appearance.cornerStyle) {
          Text("Rounded").tag(LinnetSettingsDocument.CandidateCornerStyle.rounded)
          Text("Square").tag(LinnetSettingsDocument.CandidateCornerStyle.square)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("settings.appearance.cornerStyle")
        Text("Themes change colors only. Full-row highlighting follows the window corners.")
          .font(.caption)
          .foregroundStyle(.secondary)

        Divider()

        Picker("Chinese candidates", selection: $model.configuration.documentDraft.appearance.chineseCandidateLayout) {
          Text("Horizontal").tag(LinnetSettingsDocument.CandidateLayout.horizontal)
          Text("Vertical").tag(LinnetSettingsDocument.CandidateLayout.vertical)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("settings.appearance.chineseLayout")
        Picker("English candidates", selection: $model.configuration.documentDraft.appearance.englishCandidateLayout) {
          Text("Horizontal").tag(LinnetSettingsDocument.CandidateLayout.horizontal)
          Text("Vertical").tag(LinnetSettingsDocument.CandidateLayout.vertical)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("settings.appearance.englishLayout")

        Text(
          "Chinese and English keep independent horizontal or vertical layouts. Layout changes take effect after Apply Changes."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .padding(8)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var appearancePreview: some View {
    VStack(alignment: .leading, spacing: 16) {
      LinnetSettingsThemeFamilyPicker(
        selection: $model.configuration.documentDraft.appearance.themeFamily,
        mode: $model.configuration.documentDraft.appearance.themeMode,
        selectionEffect: model.configuration.documentDraft.appearance.selectionEffect,
        cornerStyle: model.configuration.documentDraft.appearance.cornerStyle
      )
      LinnetSettingsAppearancePreviewView(appearance: model.configuration.documentDraft.appearance)
      Text(
        "The preview and candidate window use this theme. Settings keeps the native macOS appearance."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private func fontPointLabel(_ value: Double) -> String {
    value == value.rounded()
      ? "\(Int(value)) pt"
      : String(format: "%.1f pt", value)
  }

}

// MARK: - Input

struct InputTabView: View {
  @ObservedObject var model: SettingsModel

  var body: some View {
    LinnetSettingsPage(
      "Input",
      summary: "Configure Chinese and Smart English behavior in one place.",
      systemImage: "keyboard"
    ) {
      VStack(alignment: .leading, spacing: 16) {
        if inputChangesPending {
          Label(
            "Input changes are pending. Choose Apply Changes before testing them.",
            systemImage: "clock.badge.exclamationmark"
          )
          .font(.callout.weight(.medium))
          .foregroundStyle(.orange)
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
        LinnetSettingsTwoColumnLayout {
          VStack(alignment: .leading, spacing: 16) {
            schemeSection
            learningSection
            modeSection
          }
        } trailing: {
          VStack(alignment: .leading, spacing: 16) {
            optionsSection
            reverseLookupSection
          }
        }
        GroupBox {
          ZIMEKeyboardShortcutSettings(shortcuts: $model.configuration.documentDraft.shortcuts)
            .padding(8)
        }
        .disabled(!model.configuration.canEdit)
        GroupBox("Smart English") {
          LinnetSettingsTwoColumnLayout {
            englishCandidateSuggestions
          } trailing: {
            englishTypingBehavior
          }
          .padding(8)
        }
        .disabled(!model.configuration.canEdit)
      }
    }
  }

  private var schemeSection: some View {
    GroupBox("Chinese scheme") {
      VStack(alignment: .leading, spacing: 10) {
        LabeledContent("Chinese scheme", value: "Full Pinyin")
        Text(
          "ZIME uses full pinyin for Chinese input and pinyin-to-English lookup."
        )
        .font(.callout)
        .foregroundStyle(.secondary)
      }
      .padding(8)
    }
    .disabled(!model.configuration.canEdit)
  }

  private var reverseLookupSection: some View {
    GroupBox("Pinyin reverse lookup") {
      VStack(alignment: .leading, spacing: 10) {
        Picker(
          "Reverse lookup trigger",
          selection: $model.configuration.documentDraft.input.pinyinReverseTrigger
        ) {
          ForEach(LinnetSettingsDocument.PinyinReverseTrigger.allCases, id: \.self) {
            Text(pinyinReverseTriggerName($0)).tag($0)
          }
        }
        .pickerStyle(.menu)
        .accessibilityHint(
          Text("Type the selected key before the chosen scheme's code in Chinese mode.")
        )

        Text(
          "Type the selected key before the chosen scheme's code in Chinese mode."
        )
        .font(.callout)
        .foregroundStyle(.secondary)

        Text(
          "Smart English recognizes the selected full- or double-pinyin scheme automatically; semicolon and other punctuation go directly to the current app."
        )
          .font(.caption)
          .foregroundStyle(.secondary)

        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text("Example")
            .font(.callout.weight(.medium))
          Text(verbatim: reverseLookupExample)
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
        }
        Text("The example follows the selected Chinese scheme and trigger key.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .padding(8)
    }
    .disabled(!model.configuration.canEdit)
  }

  private var learningSection: some View {
    GroupBox("Chinese learning strategy") {
      VStack(alignment: .leading, spacing: 10) {
        Picker("Learning strategy", selection: $model.configuration.documentDraft.input.chineseLearningPolicy) {
          ForEach(LinnetSettingsDocument.ChineseLearningPolicy.allCases, id: \.self) {
            Text(chineseLearningPolicyName($0)).tag($0)
          }
        }
        .pickerStyle(.menu)
        .accessibilityLabel("Chinese learning strategy")
        .accessibilityValue(
          Text(chineseLearningPolicyName(model.configuration.documentDraft.input.chineseLearningPolicy))
        )
        .accessibilityHint(
          Text(
            "Takes effect after Apply Changes. Switching strategies never deletes learning data."
          )
        )

        Text(chineseLearningPolicyDescription(model.configuration.documentDraft.input.chineseLearningPolicy))
          .font(.callout)
          .foregroundStyle(.secondary)
        Text("Chinese mode learns Chinese and English candidates together. Smart English keeps separate learning history.")
          .font(.caption).foregroundStyle(.secondary)

        if model.configuration.documentDraft.input.chineseLearningPolicy
          != model.configuration.documentBaseline?.input.chineseLearningPolicy {
          Text("Changes pending — use Apply Changes to activate this strategy.")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          Text(
            "Changing this setting never deletes learning data. Use Clear Learning in Data to remove it."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
      }
      .padding(8)
    }
    .disabled(!model.configuration.canEdit)
  }

  private var optionsSection: some View {
    GroupBox("Chinese options") {
      VStack(alignment: .leading, spacing: 10) {
        Toggle("Suggest emoji candidates", isOn: $model.configuration.documentDraft.input.emojiEnabled)
        Text("Choose ZIME Simplified Chinese or ZIME Traditional Chinese from the macOS input menu.")
          .font(.callout)
        Toggle(
          "Use English punctuation by default",
          isOn: $model.configuration.documentDraft.input.asciiPunctuationDefault
        )
        Toggle(
          "Prefer single characters in auxiliary-code lookup by default",
          isOn: $model.configuration.documentDraft.input.singleCharacterSearchDefault
        )
        Text(
          "These options are applied from Settings to each new input session; no keyboard shortcut changes them."
        )
        .font(.caption).foregroundStyle(.secondary)
      }.padding(8)
    }
    .disabled(!model.configuration.canEdit)
  }

  private var modeSection: some View {
    GroupBox("Mode switching") {
      VStack(alignment: .leading, spacing: 10) {
        Text("Tap Shift to switch between Chinese and Smart English. Caps Lock toggles raw ASCII when macOS is not using it to switch input sources.")
        Toggle(
          "Caps Lock also locks uppercase",
          isOn: $model.configuration.documentDraft.input.capsLockUppercase
        )
        Text("Turn this off to type lowercase letters in raw ASCII and hold Shift for uppercase. This only affects ZIME.")
          .font(.caption).foregroundStyle(.secondary)
        Text("The menu-bar label comes from Rime: 双 or 中 for Chinese, A for raw ASCII, and En for Smart English.")
          .font(.callout).foregroundStyle(.secondary)
      }.padding(8)
    }
    .disabled(!model.configuration.canEdit)
  }

  private var englishCandidateSuggestions: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Candidate suggestions").font(.headline)
      Toggle("Show IPA pronunciation", isOn: $model.configuration.documentDraft.english.showIPA)
      Toggle(
        "Show bilingual candidate translations",
        isOn: $model.configuration.documentDraft.english.showTranslation
      )
      Toggle(
        "Show Smart English context suggestions",
        isOn: $model.configuration.documentDraft.english.predictionEnabled
      )
      Text(
        "Chinese candidates show English glosses; English candidates show Chinese definitions. IPA and context suggestions can be hidden independently. Changes take effect after Apply Changes."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private var englishTypingBehavior: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Typing behavior").font(.headline)
      Toggle(
        "Capitalize sentence starts",
        isOn: $model.configuration.documentDraft.english.sentenceCapitalization
      )
      Toggle(
        "Learn from English selections",
        isOn: $model.configuration.documentDraft.english.learnFromSelections
      )
      Text("This switch affects Smart English only. Chinese-mode candidates follow the Chinese learning strategy.")
        .font(.caption).foregroundStyle(.secondary)
      Toggle(
        "Add a trailing space when Space selects an English candidate",
        isOn: $model.configuration.documentDraft.english.spaceAddsTrailingSpace
      )
      Text(
        "Turning off learning stops reading and updating English learning data. Existing data returns when learning is enabled again; static context suggestions and spacing remain available."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private func chineseLearningPolicyName(
    _ policy: LinnetSettingsDocument.ChineseLearningPolicy
  ) -> LocalizedStringKey {
    switch policy {
    case .enhanced: "Enhanced learning (Recommended)"
    case .standard: "Standard learning"
    case .disabled: "Turn off learning"
    }
  }

  private func pinyinReverseTriggerName(
    _ trigger: LinnetSettingsDocument.PinyinReverseTrigger
  ) -> LocalizedStringKey {
    switch trigger {
    case .semicolon: "Semicolon (;)"
    case .verticalBar: "Vertical bar (|)"
    }
  }

  private func chineseLearningPolicyDescription(
    _ policy: LinnetSettingsDocument.ChineseLearningPolicy
  ) -> LocalizedStringKey {
    switch policy {
    case .enhanced:
      "Uses Rime's native learning and adds Linnet's extra phrase reinforcement for unfamiliar character-by-character compositions."
    case .standard:
      "Uses only Rime's native learning. It still remembers selected candidates and may learn short phrases assembled from segments."
    case .disabled:
      "Stops reading and updating Chinese learning data. Existing data returns when learning is enabled again."
    }
  }

  private var inputChangesPending: Bool {
    guard let baseline = model.configuration.documentBaseline else { return false }
    return model.configuration.documentDraft.input != baseline.input ||
      model.configuration.documentDraft.english != baseline.english ||
      model.configuration.documentDraft.shortcuts != baseline.shortcuts
  }

  private var reverseLookupExample: String {
    let input = model.configuration.documentDraft.input
    return "\(input.pinyinReverseTrigger.prefix)\(input.chineseProfile.reverseLookupExampleCode) → algorithm"
  }

}

// MARK: - Dictionary

struct DictionaryTabView: View {
  @Environment(\.locale) private var locale
  @ObservedObject var model: SettingsModel

  @State private var pendingFocusID: UUID?
  @FocusState private var focusedID: UUID?

  private func entryField(_ title: LocalizedStringKey, text: Binding<String>, id: UUID) -> some View {
    TextField(title, text: text)
      .focused($focusedID, equals: id)
      .task(id: pendingFocusID == id) { @MainActor in
        guard pendingFocusID == id else { return }
        // Lazy rows appear during layout. Wait for the field to join the
        // window's responder chain before requesting keyboard focus.
        await withCheckedContinuation { continuation in
          DispatchQueue.main.async { continuation.resume() }
        }
        guard !Task.isCancelled, pendingFocusID == id, model.configuration.canEdit else { return }
        focusedID = id
        pendingFocusID = nil
      }
  }

  private var dictionaryHeader: some View {
    HStack(spacing: 10) {
      Text("Personal dictionary")
        .fixedSize()
      // Keep the editor in place while the draft is being validated.
      if let message = model.personalValidationMessage(locale: locale) {
        Label(message, systemImage: "exclamationmark.triangle.fill")
          .font(.callout)
          .foregroundStyle(.red)
          .accessibilityLabel(message)
      } else {
        Label("Checking personal dictionary…", systemImage: "hourglass")
          .font(.callout)
          .foregroundStyle(.secondary)
          .opacity(model.personalValidationPending ? 1 : 0)
          .accessibilityHidden(!model.personalValidationPending)
      }
    }
  }

  var body: some View {
    ScrollViewReader { scroll in
      LinnetSettingsPage(
        "Dictionary",
        summary: "Keep personal words, exclusions, and text expansions in one place.",
        systemImage: "text.book.closed"
      ) {
        GroupBox {
          VStack(alignment: .leading, spacing: 12) {
            sectionHeader(
              "Custom words", help: "Value and lowercase Rime code", add: { pendingFocusID = model.addCustomWord() })
            LazyVStack(alignment: .leading, spacing: 8) {
              ForEach(model.configuration.personalDraft.customWords) { row in
                HStack {
                  entryField("Value", text: model.customWordValueBinding(row), id: row.id)
                  TextField("code", text: model.customWordCodeBinding(row)).frame(width: 170)
                  removeButton("Remove custom word") { model.removeCustomWord(id: row.id) }
                }
                .id(row.id)
              }
            }
            Divider()
            sectionHeader(
              "Disabled English words", help: "Case-insensitive exact words",
              add: { pendingFocusID = model.addDisabledWord() }
            )
            LazyVStack(alignment: .leading, spacing: 8) {
              ForEach(model.configuration.personalDraft.disabledWords, id: \.identifier) { row in
                HStack {
                  entryField("word", text: model.disabledWordBinding(row), id: row.identifier)
                  removeButton("Remove disabled word") {
                    model.removeDisabledWord(id: row.identifier)
                  }
                }
                .id(row.identifier)
              }
            }
            Divider()
            sectionHeader(
              "Text Expander", help: "Explicit triggers begin with x;", add: { pendingFocusID = model.addExpansion() })
            LazyVStack(alignment: .leading, spacing: 8) {
              ForEach(model.configuration.personalDraft.expansions) { row in
                HStack {
                  entryField("Expansion", text: model.expansionValueBinding(row), id: row.id)
                  TextField("x;trigger", text: model.expansionTriggerBinding(row)).frame(width: 170)
                  removeButton("Remove text expansion") { model.removeExpansion(id: row.id) }
                }
                .id(row.id)
              }
            }
            Text("Apply Changes is revision-checked and creates an automatic backup.")
              .font(.callout).foregroundStyle(.secondary)
          }.padding(8)
        } label: {
          dictionaryHeader
        }
        .disabled(!model.configuration.canEdit)
      }
      .onChange(of: pendingFocusID) { id in
        guard let id else { return }
        scroll.scrollTo(id, anchor: .center)
      }
    }
  }

}

// MARK: - Data

struct DataTabView: View {
  @Environment(\.locale) var locale
  @ObservedObject var model: SettingsModel
  @ObservedObject var updateChecker: LinnetSettingsUpdateChecker
  @Binding var pendingClear: Set<SettingsDataCoordinator.LearningDomain>?
  @Binding var pendingPortableImport: SettingsDataCoordinator.PortableImportCandidate?
  @Binding var pendingRestore: LinnetBackupStore.BackupRecord?
  @Binding var pendingBackupRemoval: LinnetBackupStore.BackupRecord?
  @Binding var pendingLegacyImport: SettingsDataCoordinator.LegacyImportCandidate?

  var body: some View {
    LinnetSettingsPage(
      "Local Data",
      summary: "Manage local learning data, backups, transfer, and diagnostics.",
      systemImage: "internaldrive"
    ) {
      VStack(alignment: .leading, spacing: 16) {
        versionSection
        GroupBox("Offline translation") {
          Text(
            """
            Dictionaries and learning stay on this Mac. Cloud translation is off by default; \
            when explicitly enabled in Translation settings, missing candidate definitions are requested from your selected provider.
            """
          )
          .font(.callout)
          .foregroundStyle(.secondary)
          .padding(8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        GroupBox {
          DisclosureGroup("Manual recovery & transfer") {
            VStack(alignment: .leading, spacing: 16) {
              personalDataSection
              backupSection
            }
            .padding(.top, 8)
          }
          .accessibilityIdentifier("settings.data.manualDisclosure")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        GroupBox {
          DisclosureGroup("Diagnostics") {
            diagnosticsSection
              .padding(.top, 8)
          }
          .accessibilityIdentifier("settings.data.diagnosticsDisclosure")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .disclosureGroupStyle(LinnetSettingsDisclosureStyle())
  }

  private var personalDataSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        VStack(alignment: .leading) {
          Text("Existing Rime / Hallelujah data").font(.callout.weight(.medium))
          Text(legacyDataDescription)
          .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Import Existing") {
          pendingLegacyImport = model.legacyImportCandidate
        }
          .disabled(
            !model.configuration.canPersist || !model.migrationAvailable
              || model.operationActive)
      }
      Divider()
      HStack {
        Text("Reset learning data").font(.callout.weight(.medium))
        Spacer()
        Menu("Clear Learning") {
          Button("Chinese…") { pendingClear = [.chinese] }
          Button("English…") { pendingClear = [.english] }
          Button("Chinese and English…") { pendingClear = [.chinese, .english] }
        }
        .accessibilityLabel("Clear Learning")
        .disabled(!model.dataServicesAvailable || model.operationActive)
      }
      Divider()
      Text("Data to export").font(.callout.weight(.medium))
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 170))], alignment: .leading) {
        ForEach(LinnetBackupStore.Category.allCases, id: \.self) { category in
          Toggle(categoryName(category), isOn: model.categorySelected(category))
        }
      }
      HStack {
        Button("Export…") { model.choosePortableExport(locale: locale) }
          .disabled(
            !model.dataServicesAvailable || model.exportCategories.isEmpty
              || model.operationActive)
        Button("Import…") {
          guard let source = model.choosePortableImportSource(locale: locale) else { return }
          model.inspectPortableImport(source) { pendingPortableImport = $0 }
        }
          .disabled(!model.canReviewPortable || model.operationActive)
        Spacer()
        Button("Open Data Folder") { model.openDataFolder() }
          .disabled(!model.dataServicesAvailable)
      }
    }
  }

}

// MARK: - Shared Settings controls

func sectionHeader(
  _ title: LocalizedStringKey,
  help: LocalizedStringKey,
  add: @escaping () -> Void
) -> some View {
  HStack {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).font(.callout.weight(.medium))
      Text(help).font(.caption).foregroundStyle(.secondary)
    }
    Spacer()
    Button(action: add) { Image(systemName: "plus") }
      .accessibilityLabel(Text("Add") + Text(" ") + Text(title))
      .help(Text("Add") + Text(" ") + Text(title))
  }
}

func removeButton(
  _ label: LocalizedStringKey,
  action: @escaping () -> Void
) -> some View {
  Button(role: .destructive, action: action) { Image(systemName: "minus.circle") }
    .buttonStyle(.borderless)
    .accessibilityLabel(Text(label))
    .help(Text(label))
}

func categoryName(_ category: LinnetBackupStore.Category) -> LocalizedStringKey {
  switch category {
  case .customWords: "Custom words"
  case .disabledWords: "Disabled words"
  case .textExpander: "Text Expander"
  case .chineseLearning: "Chinese learning"
  case .chineseModeEnglishLearning: "English words learned in Chinese mode"
  case .englishLearning: "English learning"
  }
}
