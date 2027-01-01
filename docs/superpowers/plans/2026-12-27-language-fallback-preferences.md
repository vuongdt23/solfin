# Language Fallback Preferences Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add independent optional fallback language choices for audio and subtitle tracks.

**Architecture:** A shared PlaybackEngine resolver will try the primary language before its fallback while retaining the existing case-insensitive base-language matching. AppState will persist and pass both fallback choices; SettingsView and ItemDetailView will expose and apply them, while PlaybackController applies the same order to embedded and external tracks.

**Tech Stack:** Swift 5, SwiftUI `@AppStorage`, PlaybackEngine, XCTest, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-27-language-fallback-preferences-design.md`

## Global Constraints

- Store preferences locally using `@AppStorage`; both new fallback choices are unset by default.
- Try the primary language first, then the corresponding fallback, then preserve the current server/default/first-track behavior.
- Preserve the existing case-insensitive language matching that compares the portion before `-` (for example, `en-US` to `en`).
- Apply subtitle priority across embedded and separately delivered external subtitles; do not select two tracks concurrently.
- Do not sync the new preferences to Jellyfin.

## Review Focus

1. Both languages are present: primary wins even if a fallback track appears earlier — `LanguagePreferenceResolverTests.testPrimaryLanguageWinsWhenBothMatch`.
2. Primary is unavailable: the configured fallback is selected for audio and subtitles — `SubtitleLoadingTests.testFallbackAudioLanguageIsSelected` and `SubtitleLoadingTests.testFallbackExternalSubtitleIsLoadedAndSelected`.
3. Neither preference matches: current server/default/first/off behavior is unchanged — `SubtitleLoadingTests.testUnmatchedPreferencesPreserveDefaultSelection`.
4. Language tags include a region suffix or use case differences — `LanguagePreferenceResolverTests.testLocaleSuffixMatchesBaseLanguage`.
5. External subtitle fallback is requested before its mpv ID exists, then selected after mapping — `SubtitleLoadingTests.testFallbackExternalSubtitleIsLoadedAndSelected`.

---

### Task 1: Add audio and subtitle fallback preferences end-to-end

**Files:**
- Create: `Sources/PlaybackEngine/LanguagePreferenceResolver.swift`
- Modify: `Sources/PlaybackEngine/PlaybackController.swift`
- Modify: `Sources/App/AppState.swift`
- Modify: `Sources/App/SettingsView.swift`
- Modify: `Sources/App/ItemDetailView.swift`
- Create: `Tests/LanguagePreferenceResolverTests.swift`
- Modify: `Tests/SubtitleLoadingTests.swift`
- Include in the PR: `docs/superpowers/specs/2026-12-27-language-fallback-preferences-design.md` and this plan.

**Interfaces:**
- `LanguagePreferenceResolver.firstMatchingTrack<Track>(primary:fallback:in:language:) -> Track?` receives a primary and fallback code, a track list, and a language accessor; it returns the first track matching the primary before trying the fallback.
- `PlaybackController.Config` gains `preferredAudioFallbackLanguage` and `preferredSubtitleFallbackLanguage`, both optional strings defaulting to `nil`.
- Extend the existing deterministic `PlaybackController` test initializer to accept a `Config`, so playback tests exercise the real selection path without launching mpv.
- `AppState` persists `solfin.preferredAudioFallbackLanguage` and `solfin.preferredSubtitleFallbackLanguage`, and passes them into `PlaybackController.Config`.
- `ItemDetailView` uses both primary and fallback values for its initial audio and subtitle track choice.

- [x] **Step 1: Write resolver tests**

Add tests named `testPrimaryLanguageWinsWhenBothMatch`, `testFallbackLanguageIsUsedWhenPrimaryDoesNotMatch`, `testLocaleSuffixMatchesBaseLanguage`, and `testNoMatchingPreferenceReturnsNil` to `Tests/LanguagePreferenceResolverTests.swift`. Use a small real track fixture with language and ID fields; place the fallback match before the primary match to prove preference order is not just track order.

- [x] **Step 2: Run the resolver tests to verify they fail**

Run: `xcodebuild test -scheme solfin -configuration Debug -destination 'platform=macOS' -only-testing:solfinTests/LanguagePreferenceResolverTests`
Expected: FAIL because `LanguagePreferenceResolver` does not exist yet.

- [x] **Step 3: Implement the shared resolver**

Add `LanguagePreferenceResolver.firstMatchingTrack(primary:fallback:in:language:)` in `Sources/PlaybackEngine/LanguagePreferenceResolver.swift`. Ignore empty preferences and keep the current lowercase base-tag comparison. Do not add a new language catalog or alter the existing match rules.

- [x] **Step 4: Run resolver tests to verify they pass**

Run: `xcodebuild test -scheme solfin -configuration Debug -destination 'platform=macOS' -only-testing:solfinTests/LanguagePreferenceResolverTests`
Expected: all four resolver tests pass.

- [x] **Step 5: Write playback fallback integration tests**

Add `testFallbackAudioLanguageIsSelected`, `testFallbackExternalSubtitleIsLoadedAndSelected`, and `testUnmatchedPreferencesPreserveDefaultSelection` to `Tests/SubtitleLoadingTests.swift`. Extend its fixture to pass `PlaybackController.Config` and a direct-play plan through the deterministic controller initializer. Omit the primary-language streams, make the fallback audio/subtitle compete with a different server default, and assert the fallback `aid` is selected and the external subtitle is added and selected after its mpv ID is mapped. When neither language matches, assert the existing default is selected.

- [x] **Step 6: Run the playback tests to verify they fail**

Run: `xcodebuild test -scheme solfin -configuration Debug -destination 'platform=macOS' -only-testing:solfinTests/SubtitleLoadingTests`
Expected: FAIL because the controller config and selection path do not yet accept fallback languages.

- [x] **Step 7: Implement PlaybackController fallback selection**

Add the two optional fallback fields to `PlaybackController.Config` and use the resolver for stream selection. Check each subtitle language preference across embedded and external subtitle candidates before moving to the next preference; if neither matches, leave the existing default-selection path in place.

- [x] **Step 8: Run playback tests to verify they pass**

Run: `xcodebuild test -scheme solfin -configuration Debug -destination 'platform=macOS' -only-testing:solfinTests/SubtitleLoadingTests`
Expected: fallback audio and external subtitle tests pass, along with existing subtitle-loading tests.

- [x] **Step 9: Wire local settings and initial detail selection**

Add the two `@AppStorage` properties to `AppState`; pass them through `makePlaybackConfig()`. Add “Audio fallback language” and “Subtitle fallback language” pickers to SettingsView using the existing language catalog and `Server default` empty value. Update `ItemDetailView` to use `LanguagePreferenceResolver` for primary-then-fallback selection before its existing default/first/off chain.

- [x] **Step 10: Regenerate, build, and run the complete test suite**

Run: `xcodegen generate && xcodebuild -scheme solfin -configuration Debug -destination 'platform=macOS' build`
Expected: `BUILD SUCCEEDED`.

Run: `xcodebuild test -scheme solfin -configuration Debug -destination 'platform=macOS'`
Expected: all tests pass, including the resolver and playback fallback tests. Run `git diff --check` as well.

- [x] **Step 11: Commit and update the existing PR**

Stage only the fallback preference implementation, its tests, the spec, and this plan. Commit with `feat: add audio and subtitle fallback languages`, then push the existing `feat/local/osc-subtitle-appearance` branch to update PR #56.
