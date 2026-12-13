import Foundation

public enum PluginSettingValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case string(String)
    case int(Int)

    var jsonValue: Any {
        switch self {
        case .bool(let value): value
        case .string(let value): value
        case .int(let value): value
        }
    }
}

extension PluginManager {
    enum Constants {
        static let bundleExtension = "macampplugin"
        static let converterKind = "converter"
        static let generalKind = "general"
        /// A DSP/Effect plug-in: a `general` one that may also process the sound (`audio.process`)
        static let dspKind = "dsp"
        static let toolKey = "MacAmpPluginTool"
        static let apiKey = "MacAmpPluginAPI"
        static let networkKey = "MacAmpPluginNetwork"
        static let settingsKey = "MacAmpPluginSettings"
        static let requiresKey = "MacAmpPluginRequires"
        static let bundleIdentifierKey = "CFBundleIdentifier"
        static let bundleVersionKey = "CFBundleShortVersionString"
        /// One API for now: new features arrive as named capabilities (`hello.supports`), not as API numbers
        static let supportedGeneralAPI = 1...2
    }

    struct GeneralSetting: Equatable {
        /// `qr` is read-only: the plug-in sets it (a link), Configure shows it as selectable text and a QR code
        enum Kind: String, CaseIterable { case checkbox, text, choice, number, qr }

        let key: String
        let title: String
        let kind: Kind
        let defaultValue: PluginSettingValue
        let choices: [String]
        let range: ClosedRange<Int>?

        func accepts(_ value: PluginSettingValue) -> Bool {
            switch (kind, value) {
            case (.checkbox, .bool): true
            case (.text, .string), (.qr, .string): true
            case (.choice, .string(let value)): choices.contains(value)
            case (.number, .int(let value)): range?.contains(value) == true
            default: false
            }
        }
    }

    /// A `general` plug-in is a child process speaking one UTF-8 JSON object per line over stdin/stdout.
    struct General {
        let bundle: URL
        let id: String
        let title: String
        let version: String
        let tool: URL
        let api: Int
        let usesNetwork: Bool
        let settings: [GeneralSetting]
        let requires: [String]
        /// `dsp` ones are listed under DSP/Effect, one active at a time, and may get the sound
        var kind: PluginKind = .general

        /// API version above supported or capability names missing from this MacAmp (in declaration order).
        var missingRequirements: [String] {
            var missing: [String] = []
            if api > Constants.supportedGeneralAPI.upperBound {
                missing.append("API \(api)")
            }
            for name in requires where !PluginCapability.isSupported(name, for: kind) {
                missing.append(name)
            }
            return missing
        }

        var isCompatible: Bool { missingRequirements.isEmpty }
        var incompatibilityReason: String? {
            missingRequirements.isEmpty ? nil : missingRequirements.joined(separator: ", ")
        }
    }

    enum Package {
        case converter(Converter)
        case general(General)

        var title: String {
            switch self {
            case .converter(let value): value.title
            case .general(let value): value.title
            }
        }

        var converter: Converter? {
            guard case .converter(let value) = self else { return nil }
            return value
        }

        var general: General? {
            guard case .general(let value) = self else { return nil }
            return value
        }

        var renderer: URL? { converter?.renderer }
        var extensions: Set<String> { converter?.extensions ?? [] }
        var encoders: Set<String> { converter?.encoders ?? [] }
    }

    static var packages: [Package] {
        lock.lock(); defer { lock.unlock() }
        return packagesLocked
    }

    static var packagesLocked: [Package] {
        if let packageCache { return packageCache }
        let found = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == Constants.bundleExtension }
            .compactMap(readPackage)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        // Ambiguous IDs would share settings, windows and a process. Leave both packages inactive.
        let byID = Dictionary(grouping: found.compactMap(\.general), by: \.id)
        let installed = found.filter { package in
            guard let plugin = package.general else { return true }
            return byID[plugin.id]?.count == 1
        }
        packageCache = installed
        return installed
    }

    static var general: [General] {
        lock.lock(); defer { lock.unlock() }
        return packagesLocked.compactMap(\.general)
    }

    static func readPackage(_ bundle: URL) -> Package? {
        if let converter = read(bundle) { return .converter(converter) }
        if let general = readGeneral(bundle) { return .general(general) }
        return nil
    }

    static func readGeneral(_ bundle: URL) -> General? {
        let dsp = info(bundle, kind: Constants.dspKind)
        guard let info = dsp ?? info(bundle, kind: Constants.generalKind),
              let name = safeToolName(info[Constants.toolKey]),
              let tool = executable(name, in: bundle),
              let api = strictInt(info[Constants.apiKey]),
              api >= Constants.supportedGeneralAPI.lowerBound,
              info[Constants.networkKey] == nil || strictBool(info[Constants.networkKey]) != nil,
              let requires = readRequires(info[Constants.requiresKey]),
              let settings = readSettings(info[Constants.settingsKey]) else { return nil }
        return General(bundle: bundle, id: identifier(info, bundle), title: title(info, bundle),
                       version: info[Constants.bundleVersionKey] as? String ?? "",
                       tool: tool,
                       api: api, usesNetwork: strictBool(info[Constants.networkKey]) ?? false,
                       settings: settings, requires: requires, kind: dsp == nil ? .general : .dsp)
    }

    private static func readRequires(_ value: Any?) -> [String]? {
        guard let value else { return [] }
        guard let array = value as? [String], array.allSatisfy({ !$0.isEmpty }) else { return nil }
        return array
    }

    static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// `Int(exactly:)`: 2^63 passes a `<= Double(Int.max)` check and would trap in `Int(_:)`
    static func strictInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number.doubleValue)
    }

    private static func safeToolName(_ value: Any?) -> String? {
        guard let name = value as? String, !name.isEmpty, !name.contains("/") else { return nil }
        return name
    }

    private static func executable(_ name: String, in bundle: URL) -> URL? {
        let tool = bundle.appendingPathComponent("Contents/MacOS").appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: tool.path) ? tool : nil
    }

    private static func identifier(_ info: [String: Any], _ bundle: URL) -> String {
        info[Constants.bundleIdentifierKey] as? String ?? bundle.deletingPathExtension().lastPathComponent
    }

    private static func readSettings(_ value: Any?) -> [GeneralSetting]? {
        guard let rows = value as? [[String: Any]] else { return value == nil ? [] : nil }
        var keys = Set<String>()
        var result: [GeneralSetting] = []
        for row in rows {
            guard let key = row["key"] as? String, !key.isEmpty, keys.insert(key).inserted,
                  let title = row["title"] as? String, !title.isEmpty,
                  let rawType = row["type"] as? String, let kind = GeneralSetting.Kind(rawValue: rawType) else { return nil }
            let choices = row["choices"] as? [String] ?? []
            var range: ClosedRange<Int>? = nil
            let defaultValue: PluginSettingValue
            switch kind {
            case .checkbox:
                guard let value = strictBool(row["default"]) else { return nil }
                defaultValue = .bool(value)
            case .text, .qr:
                guard let value = row["default"] as? String else { return nil }
                defaultValue = .string(value)
            case .choice:
                guard let value = row["default"] as? String, !choices.isEmpty, choices.contains(value) else { return nil }
                defaultValue = .string(value)
            case .number:
                guard let min = strictInt(row["min"]), let max = strictInt(row["max"]), min <= max,
                      let value = strictInt(row["default"]), (min...max).contains(value) else { return nil }
                range = min...max
                defaultValue = .int(value)
            }
            result.append(GeneralSetting(key: key, title: title, kind: kind, defaultValue: defaultValue, choices: choices, range: range))
        }
        return result
    }
}
