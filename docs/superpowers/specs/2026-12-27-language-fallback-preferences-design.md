# Language Fallback Preferences — Design

## Intent
Let viewers choose a second-choice language independently for audio and subtitles when their primary language is unavailable.

## Approaches
1. **Separate fallbacks (chosen):** Add Audio fallback and Subtitle fallback pickers. This allows different language priorities for spoken audio and subtitles.
2. **One shared fallback:** Add one fallback picker used by both. This is more compact but forces audio and subtitles to share the same second choice.

## Design
- Keep the existing primary Audio language and Subtitle language pickers. Add an optional fallback picker beside each in Settings.
- For each media type, choose the first matching primary-language track; if none exists, try the configured fallback language; if neither matches, retain the existing server/default/first-track behavior. Subtitles retain the existing no-subtitle fallback when no default track applies.
- Apply this order to both initial track selection in item details and playback-engine track selection, including external subtitles.
- Store fallback choices locally with `@AppStorage`, matching the existing primary preferences. Leave them unset by default so existing behavior is unchanged.
- Reuse the existing language catalog and native SwiftUI picker style; do not add server-sync behavior or concurrent secondary tracks.

## Constraints and remaining decisions
- Match language tags using the existing language-matching rules.
- Add focused tests for primary precedence, fallback selection, and existing defaults when neither preference matches.
- Exact user-facing row labels and storage-key names are implementation details; keep the two fallbacks clearly associated with their media type.
