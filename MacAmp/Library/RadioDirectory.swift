import Foundation

/// Radio catalog providers supported by MacAmp.
public enum RadioProviderID: String, CaseIterable, Codable, Identifiable {
    case radiobrowser
    case somafm
    case icecast
    case custom

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .radiobrowser: return "Radio Browser"
        case .somafm: return "SomaFM"
        case .icecast: return "Icecast / Xiph"
        case .custom: return "Custom URL"
        }
    }
    /// Directories that list a station's language; Preferred languages never hide the others' stations
    public var reportsLanguage: Bool { self != .custom } // Icecast's are guessed from the station's name (RadioProviders.guessedLanguage)
}

/// Library ▸ Internet Radio. Winamp 2.95 listed SHOUTcast stations; that directory is gone, so MacAmp uses
/// open directories (Radio Browser, SomaFM, Icecast/Xiph, or a custom M3U/PLS URL) cached in SQLite.
/// Requests honour Preferences ▸ Setup (offline, proxy).
public struct RadioStation: Codable, Identifiable, Hashable {
    public var id: String { Self.key(providerId: providerId, stationId: stationuuid) }
    public static func key(providerId: String, stationId: String) -> String { "\(providerId):\(stationId)" }
    public let providerId: String
    public let stationuuid: String
    public let name: String
    public let url_resolved: String
    public let tags: String
    public let bitrate: Int
    public let clickcount: Int
    public let codec: String
    public let country: String
    public let countrycode: String
    public let language: String
    public let votes: Int
    public let homepage: String

    /// First tag, as the station's genre
    public var genre: String { tags.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "" }
    /// Directories and remote lists are written by others: web addresses only
    public var streamURL: URL? { URL(string: url_resolved).flatMap { MacAmpNetwork.isWeb($0) ? $0 : nil } }
    public var providerTitle: String { RadioProviderID(rawValue: providerId)?.title ?? providerId }

    public init(
        providerId: String = RadioProviderID.radiobrowser.rawValue,
        stationuuid: String,
        name: String,
        url_resolved: String,
        tags: String = "",
        bitrate: Int = 0,
        clickcount: Int = 0,
        codec: String = "",
        country: String = "",
        countrycode: String = "",
        language: String = "",
        votes: Int = 0,
        homepage: String = ""
    ) {
        self.providerId = providerId
        self.stationuuid = stationuuid
        self.name = name
        self.url_resolved = url_resolved
        self.tags = tags
        self.bitrate = bitrate
        self.clickcount = clickcount
        self.codec = codec
        self.country = country
        self.countrycode = countrycode
        self.language = language
        self.votes = votes
        self.homepage = homepage
    }

    enum CodingKeys: String, CodingKey {
        case providerId, stationuuid, name, url_resolved, tags, bitrate, clickcount, codec, country, countrycode, language, votes, homepage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providerId = (try? c.decodeIfPresent(String.self, forKey: .providerId)) ?? RadioProviderID.radiobrowser.rawValue
        stationuuid = try c.decode(String.self, forKey: .stationuuid)
        name = try c.decode(String.self, forKey: .name)
        url_resolved = try c.decode(String.self, forKey: .url_resolved)
        tags = (try? c.decodeIfPresent(String.self, forKey: .tags)) ?? ""
        bitrate = (try? c.decodeIfPresent(Int.self, forKey: .bitrate)) ?? 0
        clickcount = (try? c.decodeIfPresent(Int.self, forKey: .clickcount)) ?? 0
        codec = (try? c.decodeIfPresent(String.self, forKey: .codec)) ?? ""
        country = (try? c.decodeIfPresent(String.self, forKey: .country)) ?? ""
        countrycode = (try? c.decodeIfPresent(String.self, forKey: .countrycode)) ?? ""
        language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? ""
        votes = (try? c.decodeIfPresent(Int.self, forKey: .votes)) ?? 0
        homepage = (try? c.decodeIfPresent(String.self, forKey: .homepage)) ?? ""
    }
}

public enum RadioDirectory {
    /// Winamp's Bandwidth filter
    public enum Bandwidth: String, CaseIterable {
        case any = "Any", broadband = "≥ 128 kbps", medium = "≥ 64 kbps", low = "< 64 kbps"
        /// Bitrate bounds in kbps (nil: open)
        public var minBitrate: Int? {
            switch self {
            case .broadband: return 128
            case .medium: return 64
            case .any, .low: return nil
            }
        }
        public var maxBitrate: Int? { self == .low ? 63 : nil }
    }

    /// Round-robin name first, then fixed mirrors when it doesn't answer
    static let servers = [
        "https://all.api.radio-browser.info",
        "https://de2.api.radio-browser.info",
        "https://fi1.api.radio-browser.info",
    ]
    static let requestTimeout: TimeInterval = 15

    /// The most popular stations (Library prefs: max streams to fetch); search and filters run on the local copy.
    public static func stations(limit: Int) async throws -> [RadioStation] {
        try await get("/json/stations/search", [URLQueryItem(name: "hidebroken", value: "true"), URLQueryItem(name: "order", value: "clickcount"),
                                                 URLQueryItem(name: "reverse", value: "true"), URLQueryItem(name: "limit", value: String(limit))])
    }

    static func get<T: Decodable>(_ path: String, _ query: [URLQueryItem]) async throws -> T {
        guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
        var lastError: Error = URLError(.cannotConnectToHost)
        for host in servers {
            var components = URLComponents(string: host + path)!
            components.queryItems = query
            var request = URLRequest(url: components.url!)
            request.timeoutInterval = requestTimeout
            request.setValue(AppConstants.App.apiUserAgent, forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await MacAmpNetwork.data(for: request, maximumBytes: 8 << 20)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    throw URLError(.badServerResponse)
                }
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
