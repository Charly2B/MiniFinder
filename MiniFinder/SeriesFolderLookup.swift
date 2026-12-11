import Foundation

/// Cherche le dossier d’une série dans les partages accessibles du Synology .37.
nonisolated enum SeriesFolderLookup {
    private static let host = "192.168.1.37"
    private static let systemDirectories: Set<String> = ["#recycle", "#snapshot", "@eadir"]

    static func episodeTitle(for url: URL) -> String? {
        guard url.isVideoFile, !url.hasDirectoryPath,
              let prefix = MediaRenamer.episodeTitlePrefix(fromFileName: url.deletingPathExtension().lastPathComponent) else {
            return nil
        }
        let title = titleKey(prefix)
        return title.isEmpty ? nil : title
    }

    struct SearchResult: Sendable {
        let folders: [URL]
        let seriesFound: Bool
    }

    static func findOnSynology(_ title: String, season: Int) async -> SearchResult {
        let lookup = Task.detached(priority: .userInitiated) { searchSynology(named: title, season: season) }
        return await withTaskCancellationHandler {
            await lookup.value
        } onCancel: {
            lookup.cancel()
        }
    }

    private static func searchSynology(named title: String, season: Int) -> SearchResult {
        let credentials = NASCredentialStore.findByHost(host)
        let entries = SMBMountInventory.matchingEntries(host: host, entries: SMBMountInventory.entries())
        let mounted = Dictionary(grouping: entries, by: { shareKey($0.share) }).compactMapValues { mounts in
            let accounts = Set(mounts.map { $0.user.map(shareKey) })
            let matching: [SMBMountInventory.Entry]
            if accounts.count == 1 {
                matching = mounts
            } else if let user = credentials?.user {
                matching = mounts.filter { $0.user.map(shareKey) == shareKey(user) }
            } else {
                return nil as URL?
            }
            return (matching.first { $0.host == host } ?? matching.first)?.mountURL
        }

        // Les partages déjà montés, archives comprises, sont explorés avant d’en ouvrir d’autres.
        let mountedResult = search(named: title, in: Array(mounted.values), season: season,
                                   includingSubdirectories: true)
        guard mountedResult.folders.isEmpty, !Task.isCancelled else { return mountedResult }

        var shareNames = NASSession.listSharesFromMountedSession(host: host)
        if shareNames.isEmpty, !Task.isCancelled, let credentials {
            shareNames = (try? NASSession.listShares(host: host, user: credentials.user,
                                                     password: credentials.password)) ?? []
        }

        var seen = Set(mounted.keys)
        var addedRoots: [URL] = []
        for share in shareNames + entries.map(\.share) {
            guard !Task.isCancelled else { return mountedResult }
            guard seen.insert(shareKey(share)).inserted else { continue }
            let root = NASSession.mountUsingExistingSession(host: host, share: share, user: credentials?.user)
                ?? credentials.flatMap {
                    NASSession.mountSMB(host: host, share: share, user: $0.user, password: $0.password)
                }
            if let root { addedRoots.append(root) }
        }

        let additional = search(named: title, in: addedRoots, season: season, includingSubdirectories: true)
        return SearchResult(folders: additional.folders,
                            seriesFound: mountedResult.seriesFound || additional.seriesFound)
    }

    static func search(named title: String, in roots: [URL], season: Int? = nil,
                       includingSubdirectories: Bool = false) -> SearchResult {
        let key = titleKey(title)
        guard !key.isEmpty else { return SearchResult(folders: [], seriesFound: false) }

        let titleWithoutYear = removingYear(from: key)
        let titleYear = key.dropFirst(titleWithoutYear.count)
        let titleWords = " " + titleWithoutYear + " "
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        var seriesFound = false
        var frontier = roots
        while !frontier.isEmpty {
            var nextLevel: [URL] = []
            var exact: [URL] = []
            var compatible: [URL] = []
            var abbreviated: [URL] = []
            for root in frontier {
                guard !Task.isCancelled else { return SearchResult(folders: [], seriesFound: seriesFound) }
                guard let entries = try? FileManager.default.contentsOfDirectory(
                    at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
                ) else { continue }

                for entry in entries {
                    guard !Task.isCancelled else { return SearchResult(folders: [], seriesFound: seriesFound) }
                    let name = entry.lastPathComponent
                    guard !systemDirectories.contains(name.lowercased()),
                          let properties = try? entry.resourceValues(forKeys: keys),
                          properties.isDirectory == true, properties.isSymbolicLink != true,
                          properties.isPackage != true else { continue }

                    let candidate = titleKey(name)
                    let candidateWithoutYear = removingYear(from: candidate)
                    if candidate == key {
                        exact.append(entry)
                    } else if candidateWithoutYear == titleWithoutYear,
                              key == titleWithoutYear || candidate == candidateWithoutYear {
                        compatible.append(entry)
                    } else {
                        if season != nil, !candidateWithoutYear.isEmpty,
                           candidateWithoutYear.count < titleWithoutYear.count,
                           titleWords.contains(" " + candidateWithoutYear + " ") {
                            let candidateYear = candidate.dropFirst(candidateWithoutYear.count)
                            if candidateYear.isEmpty || titleYear.isEmpty || candidateYear == titleYear {
                                abbreviated.append(entry)
                            }
                        }
                        if includingSubdirectories { nextLevel.append(entry) }
                    }
                }
            }

            seriesFound = seriesFound || !exact.isEmpty || !compatible.isEmpty
            var destinations = seasonDestinations(season, from: exact)
            if destinations.isEmpty { destinations = seasonDestinations(season, from: compatible) }
            if destinations.isEmpty, !abbreviated.isEmpty {
                // Un titre plus court peut aussi désigner une autre série de la même franchise.
                let verified = abbreviated.filter { containsEpisode(named: key, in: $0) }
                seriesFound = seriesFound || !verified.isEmpty
                destinations = seasonDestinations(season, from: verified)
            }
            if !destinations.isEmpty {
                return SearchResult(
                    folders: destinations.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                    seriesFound: true)
            }
            frontier = nextLevel
        }
        return SearchResult(folders: [], seriesFound: seriesFound)
    }

    private static func seasonDestinations(_ season: Int?, from seriesFolders: [URL]) -> [URL] {
        guard let season else { return seriesFolders }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        var matchingSeasons: [URL] = []
        var looseSeries: [URL] = []
        for series in seriesFolders {
            guard !Task.isCancelled else { return [] }
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: series, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { continue }

            var hasSeasonFolders = false
            for entry in entries {
                guard let number = SeasonFolders.seasonNumber(folderName: entry.lastPathComponent),
                      let properties = try? entry.resourceValues(forKeys: keys),
                      properties.isDirectory == true || properties.isSymbolicLink == true else { continue }
                hasSeasonFolders = true
                if number == season, properties.isDirectory == true, properties.isSymbolicLink != true {
                    matchingSeasons.append(entry)
                }
            }

            // Une série rangée à plat, ou une saison encore en vrac, reste à la racine.
            if !hasSeasonFolders || entries.contains(where: {
                $0.isVideoFile && !$0.hasDirectoryPath && SeasonFolders.seasonNumber(fileName: $0.lastPathComponent) == season
            }) {
                looseSeries.append(series)
            }
        }
        return matchingSeasons.isEmpty ? looseSeries : matchingSeasons
    }

    private static func containsEpisode(named title: String, in series: URL) -> Bool {
        let titleWithoutYear = removingYear(from: title)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        var folders = [series]
        while let folder = folders.popLast() {
            guard !Task.isCancelled else { return false }
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { continue }

            for entry in entries {
                guard !Task.isCancelled else { return false }
                if let existingTitle = episodeTitle(for: entry) {
                    let existingWithoutYear = removingYear(from: existingTitle)
                    if existingTitle == title || (existingWithoutYear == titleWithoutYear
                                                   && (existingTitle == existingWithoutYear || title == titleWithoutYear)) {
                        return true
                    }
                } else if folder == series, SeasonFolders.isSeasonFolder(entry),
                          let properties = try? entry.resourceValues(forKeys: keys),
                          properties.isDirectory == true, properties.isSymbolicLink != true {
                    folders.append(entry)
                }
            }
        }
        return false
    }

    private static func shareKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func titleKey(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func removingYear(from title: String) -> String {
        title.replacingOccurrences(of: #" (?:19|20)\d{2}$"#, with: "", options: .regularExpression)
    }
}
