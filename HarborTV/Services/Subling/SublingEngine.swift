import Foundation
import JavaScriptCore

/// Runs Subling's own background code (translation, dictionaries, word lists, cards) in JavaScriptCore.
/// Nothing is loaded until the first call, and everything JavaScript touches stays on one serial queue.
final class SublingEngine: NSObject, @unchecked Sendable {
    static let shared = SublingEngine(profileID: { AppSettings.shared.activeProfileID })

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let queue = DispatchQueue(label: "harbor.subling", qos: .userInitiated)
    private var context: JSContext?
    private var storage: SublingStorage?
    private var waiting: [Int: CheckedContinuation<String, Error>] = [:]
    private var lastCall = 0
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var flushScheduled = false
    /// For tests: where the scripts and the files are.
    private let resources: URL?
    private let profileID: () -> String
    private let storageDirectory: URL?
    private let secrets: SublingSecrets
    /// Called, on the engine's queue, when a sync ended or the sign-in changed.
    var onSync: (@Sendable () -> Void)?

    /// No cookies and no cache, as Subling's own apps fetch.
    private let network: URLSession

    private static func session(_ protocols: [AnyClass]?) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        if let protocols { config.protocolClasses = protocols }
        return URLSession(configuration: config)
    }

    init(resources: URL? = Bundle.main.url(forResource: "Subling", withExtension: nil), storageDirectory: URL? = nil,
         secrets: SublingSecrets = .keychain, protocols: [AnyClass]? = nil, profileID: @escaping () -> String = { "default" }) {
        self.resources = resources
        self.storageDirectory = storageDirectory
        self.secrets = secrets
        network = SublingEngine.session(protocols)
        self.profileID = profileID
    }

    // MARK: Calls

    /// Asks for `type` and decodes the answer.
    func call<T: Decodable>(_ type: String, _ arguments: [String: Any] = [:], as: T.Type = T.self, timeout: Double = 45) async throws -> T {
        var message = arguments
        message["type"] = type
        let json = String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self)
        let answer: String = try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    let context = try loaded()
                    lastCall += 1
                    let id = lastCall
                    waiting[id] = continuation
                    context.objectForKeyedSubscript("__sl").invokeMethod("call", withArguments: [id, json])
                    // An answer that never comes must not leave the screen waiting.
                    queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                        self?.waiting.removeValue(forKey: id)?.resume(throwing: Failure(message: "This took too long. Try again."))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        return try JSONDecoder().decode(T.self, from: Data(answer.utf8))
    }

    /// Drops everything in memory; the next call starts again with the active profile's words and cards.
    func reset() {
        queue.async { [self] in
            storage?.flush()
            storage = nil
            context = nil
            for task in tasks.values { task.cancel() }
            tasks.removeAll()
            let open = waiting
            waiting.removeAll()
            for continuation in open.values { continuation.resume(throwing: CancellationError()) }
        }
    }

    /// Writes unsaved words and cards now (the app is leaving the screen).
    func flush() { queue.sync { storage?.flush() } }

    // MARK: Loading

    private func loaded() throws -> JSContext {
        if let context { return context }
        guard let resources, let context = JSContext() else { throw Failure(message: "Subling is missing from this build.") }
        var problem: String?
        context.exceptionHandler = { _, error in
            let text = error?.toString() ?? "unknown"
            if problem == nil { problem = text }
            #if DEBUG
            print("[Subling] \(text) line \(error?.objectForKeyedSubscript("line")?.toString() ?? "?")")
            #endif
        }
        storage = SublingStorage(profile: profileID(), directory: storageDirectory, secrets: secrets)
        install(into: context)
        // Which scripts, and in which order: written by scripts/update-subling.sh.
        let order = try String(contentsOf: resources.appendingPathComponent("load.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
        for script in order {
            let file = resources.appendingPathComponent(script + ".js")
            let source = try String(contentsOf: file, encoding: .utf8)
            context.evaluateScript(source, withSourceURL: file)
            if let problem { throw Failure(message: "Subling could not start: \(problem)") }
        }
        self.context = context
        return context
    }

    private func install(into context: JSContext) {
        let native = JSValue(newObjectIn: context)!
        func set(_ name: String, _ block: Any) { native.setObject(block, forKeyedSubscript: name as NSString) }

        let language: @convention(block) () -> String = { Locale.preferredLanguages.first ?? "en" }
        let log: @convention(block) (String) -> Void = { text in
            #if DEBUG
            print("[Subling] \(text)")
            #endif
        }
        let timer: @convention(block) (Int, Double) -> Void = { [weak self, weak context] id, ms in
            self?.queue.asyncAfter(deadline: .now() + ms / 1000) {
                // A timer of a context that was reset has nowhere to go.
                guard let self, let context, context === self.context else { return }
                context.objectForKeyedSubscript("__sl").invokeMethod("fire", withArguments: [id])
            }
        }
        let load: @convention(block) (String, String) -> Any = { [weak self] area, key in self?.storage?.load(area, key) ?? NSNull() }
        let save: @convention(block) (String, String, String) -> Void = { [weak self] area, key, value in
            self?.storage?.save(area, key, value)
            self?.scheduleFlush()
        }
        let remove: @convention(block) (String, String) -> Void = { [weak self] area, key in self?.storage?.remove(area, key) }
        let keys: @convention(block) (String) -> String = { [weak self] area in
            let keys = self?.storage?.keys(area) ?? []
            return (try? JSONSerialization.data(withJSONObject: keys)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        }
        let done: @convention(block) (Int, Bool, String) -> Void = { [weak self] id, ok, text in
            guard let continuation = self?.waiting.removeValue(forKey: id) else { return }
            if ok { continuation.resume(returning: text) } else { continuation.resume(throwing: Failure(message: text)) }
        }
        let fetch: @convention(block) (Int, String) -> Void = { [weak self, weak context] id, json in
            guard let self, let context else { return }
            self.fetch(id, json, for: context)
        }
        let abort: @convention(block) (Int) -> Void = { [weak self] id in self?.tasks.removeValue(forKey: id)?.cancel() }
        let words: @convention(block) (String, String, String) -> String = SublingEngine.segments
        let event: @convention(block) (String) -> Void = { [weak self] name in if name == "sync" { self?.onSync?() } }
        set("event", event)
        set("language", language); set("log", log); set("timer", timer)
        set("load", load); set("save", save); set("remove", remove); set("keys", keys)
        set("done", done); set("fetch", fetch); set("abort", abort); set("segments", words)
        context.setObject(native, forKeyedSubscript: "__native" as NSString)
    }

    /// Where the pieces of a text end, for a JavaScriptCore without `Intl.Segmenter` (tv-shim.js): flat JSON of
    /// [end in UTF-16 units, 1 for a word or 0, …].
    static func segments(_ text: String, _ language: String, _ granularity: String) -> String {
        let source = text as NSString
        let whole = CFRange(location: 0, length: source.length)
        let locale = Locale(identifier: language) as CFLocale
        let unit = granularity == "sentence" ? kCFStringTokenizerUnitSentence : kCFStringTokenizerUnitWordBoundary
        var out: [Int] = []
        if granularity == "grapheme" {
            var at = 0
            for character in text { at += character.utf16.count; out += [at, 0] }
        } else if let tokenizer = CFStringTokenizerCreate(nil, source, whole, unit, locale) {
            var at = 0
            while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
                let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if range.location > at { out += [range.location, 0] }
                at = range.location + range.length
                let isWord = source.substring(with: NSRange(location: range.location, length: range.length)).contains { $0.isLetter || $0.isNumber }
                out += [at, isWord ? 1 : 0]
            }
            if at < source.length { out += [source.length, 0] }
        }
        return "[" + out.map(String.init).joined(separator: ",") + "]"
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.flushScheduled = false
            self?.storage?.flush()
        }
    }

    // MARK: Network

    private struct Request: Decodable {
        var url: String
        var method: String
        var headers: [String: String]
        var body: String?
        var redirect: String
    }

    private func fetch(_ id: Int, _ json: String, for context: JSContext) {
        func answer(_ response: [String: Any], _ data: Data? = nil) {
            let json = String(decoding: (try? JSONSerialization.data(withJSONObject: response)) ?? Data("{\"error\":\"Bad response\"}".utf8), as: UTF8.self)
            let text = data.flatMap { String(data: $0, encoding: .utf8) }
            let binary = text == nil ? data?.base64EncodedString() : nil
            queue.async { [weak self] in
                guard let self, context === self.context else { return }
                self.tasks[id] = nil
                context.objectForKeyedSubscript("__sl").invokeMethod("fetched", withArguments: [id, json, text ?? NSNull(), binary ?? NSNull()])
            }
        }
        guard let request = try? JSONDecoder().decode(Request.self, from: Data(json.utf8)),
              let url = URL(string: request.url), url.scheme == "https" else {
            answer(["error": "Bad address"])
            return
        }
        var outgoing = URLRequest(url: url)
        outgoing.httpMethod = request.method
        for (name, value) in request.headers { outgoing.setValue(value, forHTTPHeaderField: name) }
        if outgoing.value(forHTTPHeaderField: "User-Agent") == nil {
            outgoing.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
                              forHTTPHeaderField: "User-Agent")
        }
        outgoing.httpBody = request.body.map { Data($0.utf8) }
        let redirects = RedirectRule(follow: request.redirect != "manual")
        tasks[id] = Task { [network] in
            do {
                let (data, response) = try await network.data(for: outgoing, delegate: redirects)
                guard let http = response as? HTTPURLResponse else { return answer(["error": "Not a web answer"]) }
                var headers: [String: String] = [:]
                for (name, value) in http.allHeaderFields { headers[String(describing: name).lowercased()] = String(describing: value) }
                answer(["status": http.statusCode, "url": http.url?.absoluteString ?? request.url, "headers": headers], data)
            } catch {
                answer(["error": (error as NSError).localizedDescription])
            }
        }
    }

    private final class RedirectRule: NSObject, URLSessionTaskDelegate {
        let follow: Bool
        init(follow: Bool) { self.follow = follow }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(follow && request.url?.scheme == "https" ? request : nil)
        }
    }
}
