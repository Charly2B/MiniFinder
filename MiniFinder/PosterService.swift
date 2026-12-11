import AppKit
import Foundation
import SwiftUI

// MARK: - Stockage credential TMDB (chiffré sur disque)
//
// Réécrit v3 (16/05/2026) : abandon du Keychain pour cause de prompts ACL.
// Le credential est stocké chiffré AES-256-GCM dans
// ~/Library/Application Support/MiniFinder/credentials.dat via
// EncryptedCredentialStore. Aucun prompt système possible.

struct TMDBSettings {
    private static let shared = TMDBSettings()
    private static let storeKey = "tmdb.credential"
    private static let legacyUserDefaultsKey = "tmdb.credential"
    private let database: EncryptedCredentialStore
    private let defaults: UserDefaults

    init(database: EncryptedCredentialStore = .shared, defaults: UserDefaults = .standard) {
        self.database = database
        self.defaults = defaults
    }

    static var credential: String {
        get { shared.credential }
        set { shared.credential = newValue }
    }

    var credential: String {
        get {
            migrateFromUserDefaultsIfNeeded()
            return database.load(key: Self.storeKey)?.secret
                ?? defaults.string(forKey: Self.legacyUserDefaultsKey) ?? ""
        }
        nonmutating set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let persisted = trimmed.isEmpty
                ? database.delete(key: Self.storeKey)
                : database.save(key: Self.storeKey, account: nil, secret: trimmed)
            guard persisted else { return }
            defaults.removeObject(forKey: Self.legacyUserDefaultsKey)
        }
    }

    private func migrateFromUserDefaultsIfNeeded() {
        guard let old = defaults.string(forKey: Self.legacyUserDefaultsKey),
              !old.isEmpty else { return }
        if database.load(key: Self.storeKey) == nil {
            guard database.save(key: Self.storeKey, account: nil, secret: old) else { return }
            NSLog("[TMDBSettings] Migration UserDefaults → EncryptedCredentialStore effectuée")
        }
        defaults.removeObject(forKey: Self.legacyUserDefaultsKey)
    }
}

private struct TMDBConfiguration: Sendable {
    let credential: String
}

enum MediaTitleParser {
    static func title(for url: URL) -> String {
        let raw = url.isDirectory ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        return clean(raw)
    }

    static func isLikelyMediaDirectory(_ url: URL) -> Bool {
        guard url.isDirectory else { return false }
        let path = url.path.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        let mediaFolders = ["film", "films", "movie", "movies", "serie", "series", "tv show", "tv shows", "anime", "video", "videos"]
        if mediaFolders.contains(where: { path.contains($0) }) { return true }
        let name = url.lastPathComponent
        return name.range(of: #"(19|20)\d{2}|s\d{1,2}|season|saison"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func clean(_ value: String) -> String {
        var s = value.replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")

        let cutPatterns = [
            #"\bS\d{1,2}E\d{1,2}\b.*"#,
            #"\bS\d{1,2}\b.*"#,
            #"\b\d{1,2}x\d{1,2}\b.*"#,
            #"\b(19|20)\d{2}\b.*"#,
            #"\b(2160p|1080p|720p|480p|4k|uhd|hdr|dv|bluray|brrip|webrip|web-dl|hdtv|x264|x265|hevc|aac|dts|truehd|multi|french|vostfr|proper|repack)\b.*"#
        ]
        for pattern in cutPatterns {
            s = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: #"\[[^\]]+\]|\([^\)]*\)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

actor TMDBPosterService {
    static let shared = TMDBPosterService()

    private let posterBaseURLString = "https://image.tmdb.org/t/p/w500"
    // NSCache : les NSImage des affiches 500px étaient conservées à vie dans un
    // dictionnaire non borné — éviction automatique sous pression mémoire.
    private let infoCache = NSCache<NSString, MediaInfoBox>()

    private final class MediaInfoBox {
        let info: TMDBMediaInfo
        init(_ info: TMDBMediaInfo) { self.info = info }
    }

    // MARK: Fiche média enrichie

    /// Récupère titre, synopsis, note, genres et casting depuis TMDB (avec cache).
    func mediaInfo(forTitle rawTitle: String) async -> TMDBMediaInfo? {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let cacheKey = title.lowercased()
        if let cached = infoCache.object(forKey: cacheKey as NSString) { return cached.info }

        let configuration = await MainActor.run {
            TMDBConfiguration(credential: TMDBSettings.credential)
        }
        guard !normalizedCredential(configuration.credential).isEmpty else { return nil }

        for language in ["fr-FR", "en-US"] {
            guard let match = await searchMatch(forTitle: title, language: language, configuration: configuration),
                  let detail = await fetchDetail(id: match.id, type: match.type, language: language, configuration: configuration)
            else { continue }

            var poster: NSImage? = nil
            if let path = detail.posterPath, let url = posterURL(for: path),
               let (data, response) = try? await URLSession.shared.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                poster = NSImage(data: data)
            }

            let resolvedTitle = detail.title ?? detail.name ?? title
            let dateString = detail.releaseDate ?? detail.firstAirDate
            let resolvedYear: String? = (dateString?.count ?? 0) >= 4 ? dateString.map { String($0.prefix(4)) } : nil

            let info = TMDBMediaInfo(
                title:    resolvedTitle,
                year:     resolvedYear,
                rating:   detail.voteAverage,
                genres:   detail.genres?.map(\.name) ?? [],
                overview: detail.overview ?? "",
                cast:     Array((detail.credits?.cast ?? []).prefix(5).map(\.name)),
                poster:   poster
            )
            infoCache.setObject(MediaInfoBox(info), forKey: cacheKey as NSString)
            return info
        }
        return nil
    }

    private func searchMatch(forTitle title: String, language: String, configuration: TMDBConfiguration) async -> (id: Int, type: String)? {
        guard let request = makeSearchRequest(title: title, language: language, configuration: configuration) else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            guard let search = try? JSONDecoder().decode(TMDBSearchResponse.self, from: data) else { return nil }
            guard let result = search.results.first(where: { $0.mediaType == "movie" || $0.mediaType == "tv" }) else { return nil }
            return (result.id, result.mediaType ?? "movie")
        } catch {
            return nil
        }
    }

    private func fetchDetail(id: Int, type: String, language: String, configuration: TMDBConfiguration) async -> TMDBDetailResponse? {
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(type)/\(id)")
        var queryItems = [
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "append_to_response", value: "credits")
        ]
        let credential = normalizedCredential(configuration.credential)
        let usesBearerToken = credential.hasPrefix("eyJ") || credential.contains(".")
        if !usesBearerToken {
            queryItems.append(URLQueryItem(name: "api_key", value: credential))
        }
        components?.queryItems = queryItems
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        if usesBearerToken {
            request.addValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try? JSONDecoder().decode(TMDBDetailResponse.self, from: data)
        } catch {
            return nil
        }
    }

    private func posterURL(for posterPath: String) -> URL? {
        let path = posterPath.hasPrefix("/") ? String(posterPath.dropFirst()) : posterPath
        return URL(string: posterBaseURLString)?.appendingPathComponent(path)
    }

    private nonisolated func normalizedCredential(_ credential: String) -> String {
        let trimmed = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: "Bearer ", options: [.anchored, .caseInsensitive]) != nil {
            return String(trimmed.dropFirst("Bearer ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private func makeSearchRequest(title: String, language: String, configuration: TMDBConfiguration) -> URLRequest? {
        var components = URLComponents(string: "https://api.themoviedb.org/3/search/multi")
        var queryItems = [
            URLQueryItem(name: "query", value: title),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "include_adult", value: "false"),
            URLQueryItem(name: "page", value: "1")
        ]

        let credential = normalizedCredential(configuration.credential)
        let usesBearerToken = credential.hasPrefix("eyJ") || credential.contains(".")
        if !usesBearerToken {
            queryItems.append(URLQueryItem(name: "api_key", value: credential))
        }

        components?.queryItems = queryItems
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        if usesBearerToken {
            request.addValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        }
        return request
    }
}

private struct TMDBSearchResponse: Decodable {
    let results: [TMDBSearchResult]
}

private struct TMDBSearchResult: Decodable {
    let id: Int
    let mediaType: String?
    let posterPath: String?

    enum CodingKeys: String, CodingKey {
        case id
        case mediaType = "media_type"
        case posterPath = "poster_path"
    }
}

// MARK: - Fiche média enrichie (TMDB)

/// Métadonnées complètes d'un film/série pour l'aperçu enrichi.
struct TMDBMediaInfo {
    let title: String
    let year: String?
    let rating: Double?
    let genres: [String]
    let overview: String
    let cast: [String]
    let poster: NSImage?
}

private struct TMDBDetailResponse: Decodable {
    let overview: String?
    let voteAverage: Double?
    let posterPath: String?
    let releaseDate: String?
    let firstAirDate: String?
    let title: String?
    let name: String?
    let genres: [Genre]?
    let credits: Credits?

    struct Genre: Decodable { let name: String }
    struct Credits: Decodable { let cast: [Cast] }
    struct Cast: Decodable { let name: String }

    enum CodingKeys: String, CodingKey {
        case overview, title, name, genres, credits
        case voteAverage  = "vote_average"
        case posterPath   = "poster_path"
        case releaseDate  = "release_date"
        case firstAirDate = "first_air_date"
    }
}

struct PosterSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    // Source de vérité = EncryptedCredentialStore. @State local synchronisé via onChange.
    @State private var tmdbCredential: String = TMDBSettings.credential

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Affiches").font(.app(size: 13, weight: .semibold))
            SecureField("Clé API ou token TMDB", text: $tmdbCredential)
                .textFieldStyle(.roundedBorder)
                .onChange(of: tmdbCredential) { _, newValue in
                    TMDBSettings.credential = newValue
                }

            HStack {
                Spacer()
                Button("Fermer") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}
