import AppKit
import Darwin
import Foundation
import SwiftUI
import Vision

@main
struct LinnetSettingsAppearancePreviewTests {
  @MainActor static func main() {
    ZIMEAppearanceContractTests.run()
    testCloudThemeRecognition()
    testPairedCloudThemeRecognition()
    testBundledThemeSourceIsComplete()
    testCatalogOwnsThemePairs()
    testThemeProjectionReadsTheCanonicalSource()
    testThemeIdentityDoesNotDependOnDisplayName()
    testThemePairsRemainDistinctAndReadable()
    testTranslucentSelectionContrast()
    testMoonJadeAndNativeGlassVisualRoles()
    testThemesOnlyChangeColors()
    testSystemModeAndTypographyStayDraftDerived()
    testPreviewUsesSelectedPageSize()
    testPreviewUsesTheCanonicalBilingualFontCascade()
    testMalformedThemeDataFailsClosed()
    testThemeCardsShowReadableCandidates()
    print("LinnetSettingsAppearancePreviewTests: PASS")
  }

  @MainActor
  private static func testThemeCardsShowReadableCandidates() {
    _ = NSApplication.shared
    let originalAppearance = NSApp.appearance
    defer { NSApp.appearance = originalAppearance }
    var failures: [String] = []
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      NSApp.appearance = NSAppearance(named: name)
      failures += verifyThemeCards(appearance: name)
    }
    require(failures.isEmpty, failures.joined(separator: "\n"))
  }

  @MainActor
  private static func verifyThemeCards(appearance: NSAppearance.Name) -> [String] {
    var failures: [String] = []
    for width in [CGFloat(680), 900] {
      let view = NSHostingView(rootView: LinnetSettingsThemeFamilyPicker(
        selection: .constant(.nativeGlass), mode: .constant(.system))
        .padding(16).frame(width: width)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
      view.appearance = NSAppearance(named: appearance)
      view.frame.size = view.fittingSize
      view.layoutSubtreeIfNeeded()
      guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        fail("theme picker cannot render its actual view")
      }
      view.cacheDisplay(in: view.bounds, to: bitmap)
      guard let image = bitmap.cgImage else { fail("theme picker image is empty") }
      print("Theme picker render: \(appearance.rawValue) \(width)pt, \(bitmap.pixelsWide)x\(bitmap.pixelsHigh)px")
      guard let png = bitmap.representation(using: .png, properties: [:]) else {
        fail("cannot encode rendered theme evidence")
      }
      do {
        try png.write(to: URL(fileURLWithPath: "build/settings-theme-preview-\(appearance.rawValue)-\(Int(width)).png"))
      } catch { fail("cannot save rendered theme evidence: \(error)") }
      let missing = unreadableSamples(in: image, width: Int(width))
      if !missing.isEmpty {
        // Failed hosted jobs discard local files; retain the synthetic fixture
        // in their existing log without introducing another artifact uploader.
        print("LINNET_THEME_PREVIEW_FAILURE_PNG_BASE64=\(png.base64EncodedString())")
        failures.append("\(appearance) \(width)pt unreadable theme samples: \(missing)")
      }
    }
    return failures
  }

  // Fixed layout for the two tested widths, in points from the top left.
  // Include just the selected Chinese text, excluding the index, English
  // gloss and unselected row. Each of the 16 positions must pass on its own.
  private static func sampleRect(_ sample: Int, width: Int) -> CGRect {
    let columns = width == 680 ? 3 : 4
    let card = sample / 2
    let stride = Double(width - 48) / Double(columns)
    let x = 72 + Int((Double(card % columns) * stride).rounded())
    let y = 82 + 165 * (card / columns) + 62 * (sample % 2)
    return CGRect(x: x, y: y, width: 37, height: 22)
  }

  private static func readSample(_ sample: Int, in image: CGImage, width: Int) -> String {
    let scale = CGFloat(image.width) / CGFloat(width)
    let rect = sampleRect(sample, width: width)
      .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
    guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(rect),
      let crop = image.cropping(to: rect) else { return "<clipped>" }
    return recognize(crop, pixelWidth: 37 * 5, languages: ["zh-Hans"])
  }

  private static func unreadableSamples(in image: CGImage, width: Int) -> [String] {
    (0..<16).compactMap { sample in
      let text = readSample(sample, in: image, width: width)
      guard text != "输入" else { return nil }
      return "card \(sample / 2 + 1) \(sample.isMultiple(of: 2) ? "light" : "dark") '\(text)'"
    }
  }

  // Preserve the original seven-theme, single-line cloud regression.
  private static func themeCandidateText(in image: CGImage, widthInPoints: CGFloat) -> String {
    recognize(image, pixelWidth: Int((widthInPoints * 2).rounded()), languages: ["zh-Hans", "en-US"])
  }

  // One top result per observation, one pass per region. Do not inject the
  // expected word into Vision or retry with alternate recognition settings.
  private static func recognize(_ image: CGImage, pixelWidth width: Int, languages: [String]) -> String {
    let height = Int((CGFloat(image.height) * CGFloat(width) / CGFloat(image.width)).rounded())
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fail("cannot create fixed-density OCR image") }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let recognitionImage = context.makeImage() else { fail("OCR image is empty") }
    let request = VNRecognizeTextRequest()
    request.recognitionLanguages = languages
    request.recognitionLevel = .accurate
    do {
      try VNImageRequestHandler(cgImage: recognitionImage).perform([request])
    } catch { fail("theme preview OCR unavailable: \(error)") }
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined()
  }

  private static func testPairedCloudThemeRecognition() {
    // Original macOS 26 capture from run 52893987593. Whole-page OCR
    // misread the Clear Blue dark candidate as 葡入 despite intact pixels.
    let url = URL(fileURLWithPath: "tests/fixtures/settings-theme-cloud-light-680.png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width == 680, image.height == 651
    else { fail("cannot read the paired cloud theme fixture") }
    let missing = unreadableSamples(in: image, width: 680)
    require(missing.isEmpty, "cloud fixture has unreadable candidates: \(missing)")
    for sample in 0..<16 {
      // Alter only one character, alternating between the first and second.
      // The other 15 positions cannot compensate for the missing character.
      guard let context = CGContext(data: nil, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { fail("cannot create paired theme regression image") }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      let rect = sampleRect(sample, width: 680)
      context.setFillColor(CGColor(gray: 0, alpha: 1))
      context.fill(CGRect(x: rect.minX + (sample.isMultiple(of: 2) ? 0 : 17),
        y: CGFloat(image.height) - rect.maxY, width: 19, height: rect.height))
      guard let erased = context.makeImage() else { fail("empty missing-character image") }
      require(readSample(sample, in: erased, width: 680) != "输入",
        "OCR accepted a missing character at sample \(sample)")
    }
    guard let clipped = image.cropping(to: CGRect(x: 0, y: 0, width: 680, height: 480))
    else { fail("cannot clip paired cloud fixture") }
    require(unreadableSamples(in: clipped, width: 680).count == 2, "clipped last row was not rejected")
    print("Paired theme OCR: PASS (16 independent samples, 16 missing characters and clipped row rejected)")
  }

  private static func testCloudThemeRecognition() {
    // Exact unedited Action 33302408070 screenshot, including the Xuan dark
    // underline that whole-grid recognition previously mistook for missing text.
    let url = URL(fileURLWithPath: "tests/fixtures/settings-theme-cloud-dark-680.png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { fail("cannot read cloud theme regression image") }
    require(image.width == 680 && image.height == 501, "cloud regression image dimensions changed")
    let text = themeCandidateText(in: image, widthInPoints: 680)
    require(text.components(separatedBy: "输入").count - 1 == 14,
      "all fourteen visible cloud samples must be recognized: \(text)")
    testMissingCloudSamples(image)
  }

  private static func testMissingCloudSamples(_ image: CGImage) {
    // These rectangles describe the immutable cloud fixture, not inferred
    // production geometry. Erase each sample separately: none may be hidden
    // by recognition of its thirteen siblings. Also reject a blank grid.
    for sample in 0...14 {
      guard let context = CGContext(data: nil, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { fail("cannot create missing-sample regression image") }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      let family = sample / 2
      let top = 76 + (family / 3) * 115 + (sample % 2) * 37
      let region = sample == 14
        ? CGRect(x: 0, y: 0, width: image.width, height: image.height)
        : CGRect(x: 36 + (family % 3) * 210, y: image.height - top - 33, width: 188, height: 33)
      context.setFillColor(CGColor(gray: 0, alpha: 1))
      context.fill(region)
      guard let missing = context.makeImage() else { fail("missing-sample image is empty") }
      let text = themeCandidateText(in: missing, widthInPoints: 680)
      require(text.components(separatedBy: "输入").count - 1 < 14,
        "OCR accepted missing sample \(sample): \(text)")
    }
    guard let clipped = image.cropping(to: CGRect(x: 0, y: 0, width: 680, height: 335))
    else { fail("cannot create clipped cloud fixture") }
    require(themeCandidateText(in: clipped, widthInPoints: 680).components(separatedBy: "输入").count - 1 < 14,
      "OCR accepted a clipped theme grid")
    print("Cloud theme OCR regression: PASS (14 visible; each of 14 missing, blank and clipped rejected)")
  }

  private static func testBundledThemeSourceIsComplete() {
    let catalog = canonicalCatalog()
    require(
      Set(catalog.schemes.keys) == [
        "linnet_paper_light", "linnet_paper_dark",
        "linnet_moon_jade_light", "linnet_moon_jade_dark",
        "linnet_sidecar_light", "linnet_sidecar_dark",
        "linnet_clay_light", "linnet_clay_dark",
        "linnet_mist_jade_light", "linnet_mist_jade_dark",
        "linnet_glass_light", "linnet_glass_dark",
        "linnet_ink_cinnabar_light", "linnet_ink_cinnabar_dark",
        "linnet_macos_light", "linnet_macos_dark",
      ],
      "the canonical source must retain exactly eight paired Linnet theme families"
    )
  }

  private static func testCatalogOwnsThemePairs() {
    let catalog = canonicalCatalog()
    for family in LinnetSettingsDocument.ThemeFamily.allCases {
      guard let pair = catalog.pair(for: family) else {
        fail("the canonical Catalog did not expose both appearances for \(family)")
      }
      require(pair.light.identifier == family.schemeIdentifier(isDark: false),
              "the Catalog Light member diverged from the canonical family identity")
      require(pair.dark.identifier == family.schemeIdentifier(isDark: true),
              "the Catalog Dark member diverged from the canonical family identity")

      var appearance = LinnetSettingsDocument.Appearance.default
      appearance.themeFamily = family
      appearance.themeMode = .light
      require(catalog.scheme(for: appearance, systemIsDark: true) == pair.light,
              "the active Light projection bypassed the Catalog-owned pair")
      appearance.themeMode = .dark
      require(catalog.scheme(for: appearance, systemIsDark: false) == pair.dark,
              "the active Dark projection bypassed the Catalog-owned pair")
    }

    let missingDarkSource = canonicalSource().replacingOccurrences(
      of: "  linnet_paper_dark:", with: "  removed_paper_dark:")
    guard let partial = try? LinnetSettingsAppearancePreview.Catalog(contents: missingDarkSource)
    else { fail("the partial Catalog fixture itself was malformed") }
    require(partial.pair(for: .paperLedger) == nil,
            "a theme with a missing Dark member must fail closed instead of inventing a pair")
  }

  private static func testThemeProjectionReadsTheCanonicalSource() {
    let catalog = canonicalCatalog()
    require(
      LinnetSettingsDocument.CandidateLayout.allCases == [.horizontal, .vertical],
      "Settings preview regained the retired expanded layout"
    )
    for family in LinnetSettingsDocument.ThemeFamily.allCases {
      for mode in [LinnetSettingsDocument.ThemeMode.light, .dark] {
        var appearance = LinnetSettingsDocument.Appearance.default
        appearance.themeFamily = family
        appearance.themeMode = mode
        appearance.chineseCandidateLayout = .horizontal
        appearance.englishCandidateLayout = .horizontal
        let preview = projected(appearance, systemIsDark: mode == .dark, catalog: catalog)
        guard let source = catalog.scheme(for: appearance, systemIsDark: mode == .dark) else {
          fail("missing source projection for \(family) \(mode)")
        }
        require(preview.palette == source.palette, "preview colors must come from the canonical scheme")
        require(preview.chineseCandidateLayout == .horizontal && preview.englishCandidateLayout == .horizontal,
                "preview candidate flow must follow the current layout draft")
        require(preview.selectionStyle == .tile,
                "preview selection style must come from the draft")
        require(preview.cornerRadius == appearance.cornerStyle.windowRadius,
                "preview window radius must come from the draft")
        require(preview.highlightedCornerRadius == appearance.cornerStyle.selectionRadius,
                "preview selection radius must follow the window corners")
      }
    }

    for chineseLayout in LinnetSettingsDocument.CandidateLayout.allCases {
      for englishLayout in LinnetSettingsDocument.CandidateLayout.allCases {
        var appearance = LinnetSettingsDocument.Appearance.default
        appearance.chineseCandidateLayout = chineseLayout
        appearance.englishCandidateLayout = englishLayout
        let preview = projected(appearance, systemIsDark: false, catalog: catalog)
        require(
          preview.chineseCandidateLayout == chineseLayout,
          "Chinese preview candidate flow diverged from its layout")
        require(
          preview.englishCandidateLayout == englishLayout,
          "English preview candidate flow diverged from its layout")
      }
    }

    for family in LinnetSettingsDocument.ThemeFamily.allCases {
      var appearance = LinnetSettingsDocument.Appearance.default
      appearance.themeFamily = family
      appearance.themeMode = .light
      let preview = projected(appearance, systemIsDark: false, catalog: catalog)
      require(preview.cornerRadius == 8, "theme changed the default window radius")
      require(preview.highlightedCornerRadius == 5, "theme changed the default selection radius")
    }

    var glassAppearance = LinnetSettingsDocument.Appearance.default
    glassAppearance.themeFamily = .nativeGlass
    glassAppearance.themeMode = .light
    guard let glass = catalog.scheme(for: glassAppearance, systemIsDark: false) else {
      fail("the native Glass source is unavailable")
    }
    require(glass.palette.background.alpha == 255,
            "Soft Gray must remain legible independently of the app underneath")

  }

  private static func testThemePairsRemainDistinctAndReadable() {
    let catalog = canonicalCatalog()
    var lightPaletteKeys = Set<String>()
    var darkPaletteKeys = Set<String>()

    for family in LinnetSettingsDocument.ThemeFamily.allCases {
      var appearance = LinnetSettingsDocument.Appearance.default
      appearance.themeFamily = family

      appearance.themeMode = .light
      guard let light = catalog.scheme(for: appearance, systemIsDark: false) else {
        fail("missing Light source for \(family)")
      }
      appearance.themeMode = .dark
      guard let dark = catalog.scheme(for: appearance, systemIsDark: true) else {
        fail("missing Dark source for \(family)")
      }

      require(light.identifier.hasSuffix("_light") && dark.identifier.hasSuffix("_dark"),
              "a theme family lost its explicit Light/Dark twins")
      require(light.palette != dark.palette, "a theme family reused one palette for both appearances")
      lightPaletteKeys.insert(paletteKey(light.palette))
      darkPaletteKeys.insert(paletteKey(dark.palette))

      for scheme in [light, dark] {
        require(contrast(scheme.palette.primary, scheme.palette.background) >= 4.5,
                "opaque theme primary text fell below the product contrast floor")
        require(contrast(scheme.palette.secondary, scheme.palette.background) >= 3.0,
                "opaque theme supporting text fell below the product contrast floor")
        let selectedSurface = scheme.palette.selectedBackground
        require(contrast(scheme.palette.selectedPrimary, selectedSurface) >= 4.5,
                "opaque theme selected text fell below the product contrast floor")
        require(contrast(scheme.palette.selectionIndicator, scheme.palette.background) >= 3,
                "\(scheme.identifier) underline is not clearly visible")
      }
    }

    require(lightPaletteKeys.count == 8 && darkPaletteKeys.count == 8,
            "two named theme families collapsed to the same palette")
  }

  private static func testTranslucentSelectionContrast() {
    let catalog = canonicalCatalog()
    let materialBaselines: [(Bool, [LinnetSettingsAppearancePreview.ColorComponents])] = [
      (false, [.init(0xFFFFFF), .init(0xF4F4F4), .init(0xECECEC)]),
      (true, [.init(0x1C1C1E), .init(0x242426), .init(0x2C2C2E)]),
    ]
    for family in [
      LinnetSettingsDocument.ThemeFamily.mistJade,
      LinnetSettingsDocument.ThemeFamily.nativeGlass,
    ] {
      guard let pair = catalog.pair(for: family) else {
        fail("the translucent theme pair is unavailable")
      }
      for (isDark, baselines) in materialBaselines {
        let scheme = isDark ? pair.dark : pair.light
        for baseline in baselines {
          require(
            compositedContrast(
              foreground: scheme.palette.selectedPrimary,
              surface: scheme.palette.selectedBackground,
              over: baseline) >= 4.5,
            "\(scheme.identifier) selected text fell below 4.5:1 over material")
        }
      }
    }
  }

  private static func testMoonJadeAndNativeGlassVisualRoles() {
    let catalog = canonicalCatalog()

    var moon = LinnetSettingsDocument.Appearance.default
    moon.themeFamily = .moonJade
    moon.themeMode = .dark
    guard let moonDark = catalog.scheme(for: moon, systemIsDark: true) else {
      fail("the Moon Jade Dark source is unavailable")
    }
    let moonBackground = moonDark.palette.background
    let moonSpread = [moonBackground.red, moonBackground.green, moonBackground.blue]
      .map(Int.init).max()! - [moonBackground.red, moonBackground.green, moonBackground.blue]
      .map(Int.init).min()!
    require(moonSpread <= 12,
            "Moon Jade Dark must use moonlit neutral charcoal rather than a deep-green field")
    var native = LinnetSettingsDocument.Appearance.default
    native.themeFamily = .nativeGlass
    for mode in [LinnetSettingsDocument.ThemeMode.light, .dark] {
      native.themeMode = mode
      guard let scheme = catalog.scheme(for: native, systemIsDark: mode == .dark) else {
        fail("the standard Native Glass source is unavailable")
      }
      let background = scheme.palette.background
      let backgroundSpread = [background.red, background.green, background.blue]
        .map(Int.init).max()! - [background.red, background.green, background.blue]
        .map(Int.init).min()!
      require(backgroundSpread <= 12,
              "Soft Gray must remain close to neutral")
    }
  }

  private static func testThemesOnlyChangeColors() {
    let catalog = canonicalCatalog()
    for effect in LinnetSettingsDocument.CandidateSelectionEffect.allCases {
      for corners in LinnetSettingsDocument.CandidateCornerStyle.allCases {
        for family in LinnetSettingsDocument.ThemeFamily.allCases {
          for mode in [LinnetSettingsDocument.ThemeMode.light, .dark] {
            var appearance = LinnetSettingsDocument.Appearance.default
            appearance.selectionEffect = effect
            appearance.cornerStyle = corners
            appearance.themeFamily = family
            appearance.themeMode = mode
            let preview = projected(appearance, systemIsDark: false, catalog: catalog)
            require(preview.selectionStyle.rawValue == effect.projectedStyle,
                    "palette changed the chosen selection effect")
            require(preview.cornerRadius == corners.windowRadius
                      && preview.highlightedCornerRadius == corners.selectionRadius,
                    "palette changed window or selection corners")
            require(!preview.isTranslucent && !preview.isMutuallyExclusive,
                    "palette changed the surface material")
            let font = LinnetCandidatePresentation.platformFont(fontNames: [], size: 16)
            let line = LinnetSettingsAppearancePreview.candidateLine("1", "输入", selected: true,
              preview, fonts: (label: font, candidate: font))
            let range = (line.string as NSString).range(of: "输入")
            let actual = line.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
            let expected = effect == .fullRow ? preview.palette.selectedPrimary : preview.palette.primary
            require(actual == expected.nsColor, "underline text used tile-only foreground color")
            require(line.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont == font,
                    "candidate preview must preserve the selected regular font")
          }
        }
      }
    }
  }

  private static func testThemeIdentityDoesNotDependOnDisplayName() {
    let renamed = canonicalSource()
      .replacingOccurrences(of: "Paper Ledger Light", with: "Renamed Light")
      .replacingOccurrences(of: "Paper Ledger Dark", with: "Renamed Dark")
    let catalog: LinnetSettingsAppearancePreview.Catalog
    do {
      catalog = try LinnetSettingsAppearancePreview.Catalog(contents: renamed)
    } catch {
      fail("display-only theme names unexpectedly became required palette data")
    }
    var appearance = LinnetSettingsDocument.Appearance.default
    appearance.themeFamily = .paperLedger
    for (mode, expectedID) in [
      (LinnetSettingsDocument.ThemeMode.light, "linnet_paper_light"),
      (.dark, "linnet_paper_dark"),
    ] {
      appearance.themeMode = mode
      require(
        catalog.scheme(for: appearance, systemIsDark: mode == .dark)?.identifier == expectedID,
        "theme identity must use its canonical ID rather than its localized display name")
    }
  }

  private static func testSystemModeAndTypographyStayDraftDerived() {
    let catalog = canonicalCatalog()
    var appearance = LinnetSettingsDocument.Appearance.default
    appearance.themeFamily = .clayTiles
    appearance.themeMode = .system
    appearance.fontPreset = .editorial
    appearance.fontPoint = 22
    appearance.chineseCandidateLayout = .vertical
    appearance.englishCandidateLayout = .horizontal

    let light = projected(appearance, systemIsDark: false, catalog: catalog)
    let dark = projected(appearance, systemIsDark: true, catalog: catalog)
    guard let lightSource = catalog.scheme(for: appearance, systemIsDark: false),
      let darkSource = catalog.scheme(for: appearance, systemIsDark: true)
    else { fail("system mode source schemes are missing") }
    require(light.palette == lightSource.palette && dark.palette == darkSource.palette,
            "system mode must select the corresponding source palette")
    require(!light.isDark && dark.isDark, "system mode must follow the supplied system appearance")
    require(dark.fontPreset == .editorial, "preview must consume the draft typeface")
    require(dark.candidateFontPoint == 22, "preview must consume the draft candidate size")
    require(dark.labelFontPoint == 13.75, "preview must reuse label point derivation")
    require(dark.detailFontPoint == 16.5, "preview must reuse detail point derivation")
    require(dark.chineseCandidateLayout == .vertical,
            "preview must consume the draft Chinese layout")
    require(dark.englishCandidateLayout == .horizontal,
            "preview must consume the draft English layout")

    appearance.fontPoint = 48
    let clamped = projected(appearance, systemIsDark: true, catalog: catalog)
    require(clamped.candidateFontPoint == 32,
            "preview must clamp oversized candidate text to the product maximum")
  }

  private static func testPreviewUsesSelectedPageSize() {
    let catalog = canonicalCatalog()
    for pageSize in LinnetSettingsDocument.Appearance.pageSizeOptions {
      var appearance = LinnetSettingsDocument.Appearance.default
      appearance.pageSize = pageSize
      let preview = projected(appearance, systemIsDark: false, catalog: catalog)
      require(
        preview.pageSize == pageSize,
        "candidate preview ignored the selected page size \(pageSize)"
      )
    }
  }

  private static func testMalformedThemeDataFailsClosed() {
    do {
      _ = try LinnetSettingsAppearancePreview.Catalog(contents: "preset_color_schemes:\n  linnet_paper_light:\n")
      fail("an incomplete canonical theme source must be rejected")
    } catch {
      // Expected: no palette fallback is allowed for a malformed source.
    }
  }

  private static func testPreviewUsesTheCanonicalBilingualFontCascade() {
    for preset in LinnetSettingsDocument.FontPreset.allCases where preset != .system {
      let font = LinnetCandidatePresentation.platformFont(
        fontNames: preset.fontFamilies, size: 17)
      let cascade = font.fontDescriptor.fontAttributes[.cascadeList] as? [NSFontDescriptor]
      require(font.familyName == preset.fontFamilies[0],
              "preview Latin font must use the canonical first family")
      require(cascade?.first?.object(forKey: .family) as? String == preset.fontFamilies[1],
              "preview Chinese font must use the canonical second family")
    }
  }

  private static func canonicalCatalog() -> LinnetSettingsAppearancePreview.Catalog {
    do {
      return try LinnetSettingsAppearancePreview.Catalog(contents: canonicalSource())
    } catch {
      fail("the canonical squirrel theme source is malformed")
    }
  }

  private static func canonicalSource() -> String {
    source("data/squirrel.yaml")
  }

  private static func source(_ path: String) -> String {
    let source = URL(fileURLWithPath: path)
    guard let contents = try? String(contentsOf: source, encoding: .utf8) else {
      fail("the canonical squirrel theme source is unreadable")
    }
    return contents
  }

  private static func projected(
    _ appearance: LinnetSettingsDocument.Appearance,
    systemIsDark: Bool,
    catalog: LinnetSettingsAppearancePreview.Catalog
  ) -> LinnetSettingsAppearancePreview.Presentation {
    switch LinnetSettingsAppearancePreview.presentation(
      for: appearance,
      systemIsDark: systemIsDark,
      catalog: catalog
    ) {
    case .success(let preview): return preview
    case .failure: fail("a complete canonical source must render a preview")
    }
  }

  private static func paletteKey(_ palette: LinnetSettingsAppearancePreview.Palette) -> String {
    [palette.background, palette.border, palette.primary, palette.secondary,
     palette.selectedBackground, palette.selectedPrimary]
      .map { "\($0.red)-\($0.green)-\($0.blue)-\($0.alpha)" }
      .joined(separator: ":")
  }

  private static func contrast(
    _ lhs: LinnetSettingsAppearancePreview.ColorComponents,
    _ rhs: LinnetSettingsAppearancePreview.ColorComponents
  ) -> Double {
    let values = [relativeLuminance(lhs), relativeLuminance(rhs)].sorted()
    return (values[1] + 0.05) / (values[0] + 0.05)
  }

  private static func relativeLuminance(
    _ color: LinnetSettingsAppearancePreview.ColorComponents
  ) -> Double {
    func linear(_ byte: UInt8) -> Double {
      let value = Double(byte) / 255
      return value <= 0.03928
        ? value / 12.92
        : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.red)
      + 0.7152 * linear(color.green)
      + 0.0722 * linear(color.blue)
  }

  private static func compositedContrast(
    foreground: LinnetSettingsAppearancePreview.ColorComponents,
    surface: LinnetSettingsAppearancePreview.ColorComponents,
    over baseline: LinnetSettingsAppearancePreview.ColorComponents
  ) -> Double {
    func channel(_ foreground: UInt8, _ background: UInt8, alpha: UInt8) -> Double {
      let opacity = Double(alpha) / 255
      return (Double(foreground) * opacity + Double(background) * (1 - opacity)) / 255
    }
    func linear(_ value: Double) -> Double {
      value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    func luminance(red: Double, green: Double, blue: Double) -> Double {
      0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
    let surfaceRed = channel(surface.red, baseline.red, alpha: surface.alpha)
    let surfaceGreen = channel(surface.green, baseline.green, alpha: surface.alpha)
    let surfaceBlue = channel(surface.blue, baseline.blue, alpha: surface.alpha)
    let textRed = channel(foreground.red, UInt8(surfaceRed * 255), alpha: foreground.alpha)
    let textGreen = channel(foreground.green, UInt8(surfaceGreen * 255), alpha: foreground.alpha)
    let textBlue = channel(foreground.blue, UInt8(surfaceBlue * 255), alpha: foreground.alpha)
    let values = [
      luminance(red: surfaceRed, green: surfaceGreen, blue: surfaceBlue),
      luminance(red: textRed, green: textGreen, blue: textBlue),
    ].sorted()
    return (values[1] + 0.05) / (values[0] + 0.05)
  }

  private static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fail(message) }
  }

  private static func fail(_ message: String) -> Never {
    fputs("LinnetSettingsAppearancePreviewTests: FAIL: \(message)\n", stderr)
    exit(1)
  }
}
