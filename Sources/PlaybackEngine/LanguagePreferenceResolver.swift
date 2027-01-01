import Foundation

/// Resolves a track using primary language first and fallback language second.
public enum LanguagePreferenceResolver {
    public static func firstMatchingTrack<Track>(
        primary: String?,
        fallback: String?,
        in tracks: [Track],
        language: (Track) -> String?
    ) -> Track? {
        for preference in [primary, fallback] {
            guard let preferredBase = baseLanguage(preference) else { continue }
            if let track = tracks.first(where: { baseLanguage(language($0)) == preferredBase }) {
                return track
            }
        }
        return nil
    }

    private static func baseLanguage(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = trimmed.split(separator: "-", maxSplits: 1).first,
              !base.isEmpty else { return nil }
        return base.lowercased()
    }
}
