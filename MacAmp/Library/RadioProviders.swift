import Foundation
import NaturalLanguage

/// Multi-source radio directory fetchers (Radio Browser, SomaFM, Icecast/Xiph yp.xml, Custom M3U/PLS URL)
/// that populate LibraryDatabase for instant local search, filtering, and sorting.
public enum RadioProviders {
    static let somaFMURL = URL(string: "https://somafm.com/channels.json")!
    static let icecastURL = URL(string: "https://dir.xiph.org/yp.xml")!
    static let requestTimeout: TimeInterval = 15
    /// yp.xml is several MB
    static let icecastTimeout: TimeInterval = 30
    /// SomaFM: listener-supported, San Francisco, English-speaking hosts; its JSON names quality, not kbps
    enum SomaFM {
        static let country = "United States", countryCode = "US", language = "english"
        static let namePrefix = "SomaFM: "
        static let homepage = "https://somafm.com/"
        static let highBitrate = 128, lowBitrate = 64
    }

    /// Parses comma-separated preferred languages from Preferences (e.g. "russian, english").
    public static func parsePreferredLanguages(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// Enabled providers according to current Preferences.
    @MainActor
    public static func enabledProviders(state: AppState = PersistenceManager.shared.state) -> [RadioProviderID] {
        var list: [RadioProviderID] = []
        if state.radioEnableRadioBrowser { list.append(.radiobrowser) }
        if state.radioEnableSomaFM { list.append(.somafm) }
        if state.radioEnableIcecast { list.append(.icecast) }
        if !state.radioCustomURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { list.append(.custom) }
        return list
    }

    public struct SyncSummary {
        public let synced: [RadioProviderID]
        public let errors: [RadioProviderID: String]
    }

    /// Syncs enabled providers whose SQLite cache is older than `maxAgeHours` (or all when `force == true`).
    public static func sync(
        providers: [RadioProviderID],
        customURL: String,
        limit: Int,
        maxAgeHours: Int,
        force: Bool,
        database: LibraryDatabase = .shared
    ) async -> SyncSummary {
        var synced: [RadioProviderID] = []
        var errors: [RadioProviderID: String] = [:]
        let now = Date()

        for provider in providers {
            // Icecast lists saved before languages were guessed (0.15) are fetched again once
            let unguessed = provider == .icecast && !database.hasLanguages(forProvider: provider.rawValue)
            if !force, !unguessed, let meta = database.sourceMeta(for: provider.rawValue), meta.stationCount > 0 {
                let fresh = maxAgeHours == 0 || now.timeIntervalSince(meta.updatedAt) < Double(maxAgeHours) * 3600
                if fresh { continue }
            }
            do {
                let stations = try await fetch(provider: provider, customURL: customURL, limit: limit)
                database.replaceStations(stations, forProvider: provider.rawValue, updatedAt: Date())
                synced.append(provider)
            } catch {
                database.recordSourceError(error.localizedDescription, forProvider: provider.rawValue)
                errors[provider] = error.localizedDescription
            }
        }
        return SyncSummary(synced: synced, errors: errors)
    }

    public static func fetch(provider: RadioProviderID, customURL: String = "", limit: Int) async throws -> [RadioStation] {
        guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
        switch provider {
        case .radiobrowser:
            return try await RadioDirectory.stations(limit: limit)
        case .somafm:
            let data = try await fetchData(somaFMURL, timeout: requestTimeout, maximumBytes: 1 << 20)
            return try parseSomaFMJSON(data)
        case .icecast:
            let data = try await fetchData(icecastURL, timeout: icecastTimeout, maximumBytes: 16 << 20)
            return parseIcecastXML(data, limit: limit)
        case .custom:
            let trimmed = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                throw URLError(.badURL)
            }
            let data = try await fetchData(url, timeout: requestTimeout, maximumBytes: MacAmpNetwork.maxPlaylistBytes)
            return parseCustomPlaylist(data, sourceURL: url)
        }
    }

    private static func fetchData(_ url: URL, timeout: TimeInterval, maximumBytes: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(AppConstants.App.apiUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await MacAmpNetwork.data(for: request, maximumBytes: maximumBytes)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw URLError(.badServerResponse)
        }
        return data
    }

    // MARK: - Parsers

    /// Parses SomaFM's https://somafm.com/channels.json
    public static func parseSomaFMJSON(_ data: Data) throws -> [RadioStation] {
        struct Root: Decodable { let channels: [Channel] }
        struct Channel: Decodable {
            let id: String
            let title: String
            let genre: String?
            let listeners: String?
            let playlists: [PL]?
            struct PL: Decodable { let url: String; let format: String; let quality: String }
        }
        let root = try JSONDecoder().decode(Root.self, from: data)
        return root.channels.compactMap { ch in
            let pls = ch.playlists ?? []
            let chosen = pls.first { $0.format == "mp3" && $0.quality == "highest" }
                ?? pls.first { $0.format == "mp3" }
                ?? pls.first { $0.format == "aac" }
                ?? pls.first
            guard let chosen else { return nil }
            let bitrate = ["highest", "high"].contains(chosen.quality) ? SomaFM.highBitrate : SomaFM.lowBitrate
            return RadioStation(
                providerId: RadioProviderID.somafm.rawValue,
                stationuuid: ch.id,
                name: SomaFM.namePrefix + ch.title,
                url_resolved: chosen.url,
                tags: (ch.genre ?? "").replacingOccurrences(of: "|", with: ", "),
                bitrate: bitrate,
                clickcount: Int(ch.listeners ?? "") ?? 0,
                codec: chosen.format.uppercased(),
                country: SomaFM.country,
                countrycode: SomaFM.countryCode,
                language: SomaFM.language,
                homepage: SomaFM.homepage + ch.id + "/"
            )
        }
    }

    /// Least confidence for a guessed station language; below it the station has none (0.6 let placeholder names such
    /// as "Genre1" or "Unspecified name" through as French and English, measured on dir.xiph.org's 5000 stations)
    static let languageConfidence = 0.8

    /// The language a station's name is written in, as Radio Browser names languages ("russian", "korean"), or "" when
    /// unsure. Icecast's directory reports none: the name tells the name's language, not always the broadcast's. The
    /// genre helps only when it isn't plain ASCII: "Pop", "Rock", "Various" are the same everywhere and pull to English
    static func guessedLanguage(name: String, genre: String, recognizer: NLLanguageRecognizer = NLLanguageRecognizer()) -> String {
        // A station that names its language ("KissFM RUSSIAN BEATS") says more than how its name is written
        let named = namedLanguages("\(name) \(genre)")
        if !named.isEmpty { return named.joined(separator: ",") }
        recognizer.reset()
        recognizer.processString(genre.unicodeScalars.allSatisfy(\.isASCII) ? name : "\(name). \(genre)")
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= languageConfidence else { return "" }
        return Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue)?.lowercased() ?? ""
    }

    /// Language names that are music or plain words in station names: Latin music, gothic rock, "El Tigre", Caribbean
    static let notLanguageWords: Set<String> = ["latin", "gothic", "tigre", "carib"]

    /// Every language macOS knows by its one-word English name, as Radio Browser names them ("russian", "korean")
    static let languageNames: Set<String> = {
        let english = Locale(identifier: "en")
        return Set(Locale.LanguageCode.isoLanguageCodes.compactMap { code -> String? in
            guard let name = english.localizedString(forLanguageCode: code.identifier)?.lowercased(), name.count >= 4,
                  name.allSatisfy(\.isLetter) else { return nil }
            return name
        }).subtracting(notLanguageWords)
    }()

    /// The languages a text names, in order ("Malayalam English Christian Radio": malayalam, english)
    static func namedLanguages(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            .filter { languageNames.contains($0) && seen.insert($0).inserted }
    }

    /// Parses Icecast / Xiph directory XML (https://dir.xiph.org/yp.xml)
    public static func parseIcecastXML(_ data: Data, limit: Int) -> [RadioStation] {
        let delegate = IcecastXMLDelegate(limit: limit)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.stations
    }

    /// Parses a user-supplied .m3u / .m3u8 / .pls radio list into RadioStations
    public static func parseCustomPlaylist(_ data: Data, sourceURL: URL) -> [RadioStation] {
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let lower = sourceURL.pathExtension.lowercased()
        let tracks: [TrackItem]
        if lower == "pls" || text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("[playlist]") {
            tracks = PlaylistIO.parsePLS(content: text, baseURL: sourceURL.deletingLastPathComponent())
        } else {
            tracks = PlaylistIO.parseM3U(content: text, baseURL: sourceURL.deletingLastPathComponent())
        }
        // The stream URL is the station's id: stable across refreshes, so favorites survive them
        return tracks.map { t in
            RadioStation(providerId: RadioProviderID.custom.rawValue, stationuuid: t.url.absoluteString,
                         name: t.title.isEmpty ? t.url.lastPathComponent : t.title, url_resolved: t.url.absoluteString)
        }
    }
}

private final class IcecastXMLDelegate: NSObject, XMLParserDelegate {
    let limit: Int
    var stations: [RadioStation] = []
    private var inEntry = false
    private var currentTag = ""
    private var fields: [String: String] = [:]
    private let recognizer = NLLanguageRecognizer()

    init(limit: Int) { self.limit = limit }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "entry" {
            inEntry = true
            fields.removeAll(keepingCapacity: true)
        } else if inEntry {
            currentTag = elementName
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inEntry, !currentTag.isEmpty else { return }
        fields[currentTag, default: ""] += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "entry", inEntry {
            inEntry = false
            let name = (fields["server_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let url = (fields["listen_url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, !url.isEmpty, url.hasPrefix("http") {
                let genre = (fields["genre"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let bitrate = Int((fields["bitrate"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                let mime = (fields["server_type"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let codec = mime.contains("mpeg") ? "MP3" : mime.contains("aac") ? "AAC" : mime.contains("ogg") ? "OGG" : mime.contains("opus") ? "OPUS" : ""
                stations.append(RadioStation(
                    providerId: RadioProviderID.icecast.rawValue,
                    stationuuid: url,
                    name: name,
                    url_resolved: url,
                    tags: genre.replacingOccurrences(of: " ", with: ", "),
                    bitrate: bitrate,
                    codec: codec,
                    language: RadioProviders.guessedLanguage(name: name, genre: genre, recognizer: recognizer)
                ))
                if stations.count >= limit { parser.abortParsing() }
            }
        } else if elementName == currentTag {
            currentTag = ""
        }
    }
}
