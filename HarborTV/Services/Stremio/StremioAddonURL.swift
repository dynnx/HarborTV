import Foundation

/// URL handling for the Stremio addon protocol: transport URLs, resource paths and extra-argument encoding.
enum StremioAddonURL {
    struct Invalid: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Normalises what a user pastes (https://…, stremio://…, a /configure page) into a manifest URL.
    static func manifestURL(from input: String) throws -> String {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw Invalid(message: "Paste a manifest URL or stremio:// link.") }
        if raw.lowercased().hasPrefix("stremio://") { raw = "https://" + raw.dropFirst("stremio://".count) }
        raw = raw.replacingOccurrences(of: #"/#/configure/?$"#, with: "", options: .regularExpression)
        raw = raw.replacingOccurrences(of: #"/configure/?$"#, with: "", options: .regularExpression)
        raw = raw.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        guard raw.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) != nil else {
            throw Invalid(message: "URL must start with https:// or stremio://")
        }
        if raw.range(of: #"manifest\.json(\?.*)?$"#, options: [.regularExpression, .caseInsensitive]) == nil {
            raw += "/manifest.json"
        }
        guard let url = URL(string: raw), url.host != nil else { throw Invalid(message: "That doesn't look like a valid URL.") }
        return raw
    }

    /// The transport URL without "/manifest.json"; query parameters are kept apart from the path.
    static func base(_ transportUrl: String) -> String {
        guard var parts = URLComponents(string: transportUrl) else { return transportUrl }
        var path = parts.percentEncodedPath
        path = path.replacingOccurrences(of: #"/manifest\.json/?$"#, with: "", options: [.regularExpression, .caseInsensitive])
        path = path.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        parts.percentEncodedPath = path
        parts.fragment = nil
        return parts.string ?? transportUrl
    }

    /// `resourcePath` is an already encoded, relative resource path such as "catalog/movie/top.json".
    static func resource(_ transportUrl: String, _ resourcePath: String) -> String {
        guard var parts = URLComponents(string: base(transportUrl)) else { return transportUrl }
        var path = parts.percentEncodedPath
        if path.hasSuffix("/") { path.removeLast() }
        parts.percentEncodedPath = path + "/" + resourcePath.drop { $0 == "/" }
        return parts.string ?? transportUrl
    }

    /// Host plus base path, ignoring manifest.json / configure suffixes and the query: identifies one addon instance.
    static func instanceKey(_ url: String) -> String? {
        guard let parts = URLComponents(string: url), let host = parts.host else { return nil }
        var path = parts.percentEncodedPath
        path = path.replacingOccurrences(of: #"/manifest\.json$"#, with: "", options: [.regularExpression, .caseInsensitive])
        path = path.replacingOccurrences(of: #"/configure$"#, with: "", options: [.regularExpression, .caseInsensitive])
        path = path.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        let port = parts.port.map { ":\($0)" } ?? ""
        return host.lowercased() + port + path
    }

    static func configureURL(_ transportUrl: String) -> String {
        transportUrl.replacingOccurrences(of: #"manifest\.json(\?.*)?$"#, with: "configure", options: [.regularExpression, .caseInsensitive])
    }

    private static let componentAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-_.!~*'()")
        return set
    }()
    private static let idAllowed: CharacterSet = {
        var set = componentAllowed
        set.insert(charactersIn: ":,@=+$")
        return set
    }()

    /// JavaScript's `encodeURIComponent`, which the protocol uses for extra names and values.
    static func encodeComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: componentAllowed) ?? value
    }

    /// Ids go into the path as addons expect them ("tt0944947:1:2" keeps its colons); only characters that would break the path are escaped.
    static func encodeID(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: idAllowed) ?? id
    }

    /// "/genre=Action&skip=20" or "" when there is nothing to send. `skip` goes last and is omitted at 0.
    static func extraSegment(_ extra: [String: String]) -> String {
        var parts: [String] = []
        let order = ["genre", "search"]
        let names = extra.keys.sorted { a, b in
            let ia = order.firstIndex(of: a) ?? order.count, ib = order.firstIndex(of: b) ?? order.count
            return ia != ib ? ia < ib : a < b
        }
        for name in names where name != "skip" {
            guard let value = extra[name], !value.isEmpty else { continue }
            parts.append("\(encodeComponent(name))=\(encodeComponent(value))")
        }
        if let skip = extra["skip"].flatMap(Int.init), skip > 0 { parts.append("skip=\(skip)") }
        return parts.isEmpty ? "" : "/" + parts.joined(separator: "&")
    }

    /// Region-gated addons pick what to serve from the request language, so send the one the user chose.
    static func acceptLanguage() -> String? {
        let region = AppSettings.shared[.region].trimmingCharacters(in: .whitespaces).uppercased()
        let language = AppSettings.shared[.metadataLanguage].trimmingCharacters(in: .whitespaces).lowercased()
            .split(separator: "-").first.map(String.init) ?? "en"
        guard language.range(of: #"^[a-z]{2,3}$"#, options: .regularExpression) != nil else { return nil }
        guard region.range(of: #"^[A-Z]{2}$"#, options: .regularExpression) != nil else { return "\(language),en;q=0.8" }
        return language == "en" ? "en-\(region),en;q=0.8" : "\(language)-\(region),\(language);q=0.9,en;q=0.8"
    }
}

/// Manifest decoding that tolerates the sloppiness of real addons.
enum StremioManifestParsing {
    /// Decodes a manifest after dropping the parts that would fail strict decoding (catalogs without type/id, non-string options).
    static func manifest(from raw: JSONValue) -> AddonManifest? {
        guard var object = raw.object,
              let id = object["id"]?.string, !id.isEmpty, let name = object["name"]?.string, !name.isEmpty else { return nil }
        object["id"] = .string(id)
        object["name"] = .string(name)
        for key in ["version", "description", "logo", "background"] {
            if let value = object[key] { object[key] = value.string.map { .string($0) } }
        }
        for key in ["types", "idPrefixes"] {
            if let list = object[key]?.array { object[key] = .array(list.compactMap { $0.string.map { .string($0) } }) } else { object[key] = nil }
        }
        if let resources = object["resources"]?.array {
            object["resources"] = .array(resources.compactMap(resource))
        } else { object["resources"] = nil }
        if let catalogs = object["catalogs"]?.array {
            object["catalogs"] = .array(catalogs.compactMap(catalog))
        } else { object["catalogs"] = nil }
        if let hints = object["behaviorHints"]?.object {
            var clean: [String: JSONValue] = [:]
            for key in ["adult", "p2p", "configurable", "configurationRequired"] {
                if let flag = hints[key]?.bool { clean[key] = .bool(flag) }
            }
            object["behaviorHints"] = .object(clean)
        } else { object["behaviorHints"] = nil }
        guard let data = try? JSONEncoder().encode(JSONValue.object(object)) else { return nil }
        return try? JSONDecoder().decode(AddonManifest.self, from: data)
    }

    private static func strings(_ value: JSONValue?) -> JSONValue? {
        value?.array.map { .array($0.compactMap { $0.string.map { .string($0) } }) }
    }

    private static func resource(_ value: JSONValue) -> JSONValue? {
        if case .string = value { return value }
        guard let object = value.object, let name = object["name"]?.string else { return nil }
        var clean: [String: JSONValue] = ["name": .string(name)]
        clean["types"] = strings(object["types"])
        clean["idPrefixes"] = strings(object["idPrefixes"])
        return .object(clean)
    }

    private static func catalog(_ value: JSONValue) -> JSONValue? {
        guard let object = value.object, let type = object["type"]?.string, !type.isEmpty,
              let id = object["id"]?.string, !id.isEmpty else { return nil }
        var clean: [String: JSONValue] = ["type": .string(type), "id": .string(id)]
        clean["name"] = object["name"]?.string.map { .string($0) }
        clean["extraSupported"] = strings(object["extraSupported"])
        clean["extraRequired"] = strings(object["extraRequired"])
        if let extra = object["extra"]?.array {
            clean["extra"] = .array(extra.compactMap { entry in
                guard let name = entry["name"]?.string else { return nil }
                var item: [String: JSONValue] = ["name": .string(name)]
                if let required = entry["isRequired"]?.bool { item["isRequired"] = .bool(required) }
                item["options"] = strings(entry["options"])
                if let limit = entry["optionsLimit"]?.int { item["optionsLimit"] = .number(Double(limit)) }
                return .object(item)
            })
        }
        return .object(clean)
    }

    /// What is kept on disk: long descriptions cut and inline data: images dropped, like upstream's slim manifest.
    static func slim(_ manifest: AddonManifest) -> AddonManifest {
        var copy = manifest
        if let description = copy.description, description.count > 400 { copy.description = String(description.prefix(400)) }
        if copy.logo?.hasPrefix("data:") == true { copy.logo = nil }
        if copy.background?.hasPrefix("data:") == true { copy.background = nil }
        return copy
    }
}

/// Which addon answers which request, as the manifest declares it.
enum StremioAddonMatch {
    /// A resource object decides with its own types and prefixes; a bare resource name falls back to the manifest's.
    /// `id == nil` skips the prefix check.
    static func accepts(_ addon: InstalledAddon, resource: String, type: String, id: String?) -> Bool {
        let manifest = addon.manifest
        let resources = manifest.resources ?? []
        func idOK(_ prefixes: [String]?) -> Bool {
            guard let id, let prefixes, !prefixes.isEmpty else { return true }
            return prefixes.contains { id.hasPrefix($0) }
        }
        let specific = resources.filter { $0.name == resource && ($0.types != nil || $0.idPrefixes != nil) }
        if !specific.isEmpty {
            return specific.contains { entry in
                (entry.types ?? manifest.types ?? []).contains(type) && idOK(entry.idPrefixes ?? manifest.idPrefixes)
            }
        }
        guard resources.contains(where: { $0.name == resource }) else { return false }
        guard let types = manifest.types, types.contains(type) else { return false }
        return idOK(manifest.idPrefixes)
    }

    static func declares(_ addon: InstalledAddon, resource: String) -> Bool {
        addon.manifest.resources?.contains { $0.name == resource } == true
    }

    /// Catalogs that hold titles (the "addon_catalog" type lists other addons).
    static func contentCatalogs(_ addon: InstalledAddon) -> [AddonCatalog] {
        (addon.manifest.catalogs ?? []).filter {
            $0.name?.nilIfEmpty != nil && !$0.type.isEmpty && !$0.id.isEmpty && $0.type.lowercased() != "addon_catalog"
        }
    }

    /// The extras a catalog needs before it answers, each set to its first option.
    /// Nil when it cannot be browsed without input (a required search, or a required extra with no options).
    static func requiredExtras(_ catalog: AddonCatalog) -> [String: String]? {
        var out: [String: String] = [:]
        var required = (catalog.extra ?? []).filter { $0.isRequired == true }.map(\.name)
        for name in catalog.extraRequired ?? [] where !required.contains(name) { required.append(name) }
        for name in required {
            if name == "search" { return nil }
            guard let option = catalog.extra?.first(where: { $0.name == name })?.options?.first else { return nil }
            out[name] = option
        }
        return out
    }

    static func isSearchable(_ catalog: AddonCatalog) -> Bool {
        !catalog.type.isEmpty && !catalog.id.isEmpty && catalog.type.lowercased() != "addon_catalog" && catalog.supportsSearch
    }

    static func isCollectionCatalog(_ catalog: AddonCatalog) -> Bool {
        "\(catalog.type) \(catalog.id) \(catalog.name ?? "")".range(of: #"\bcollections\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
