import Foundation
import JavaScriptCore

/// Stops JavaScript that won't stop by itself. JavaScriptCore asks `foreignWatch` four times a second while code runs;
/// answering true ends it, even inside `while (true) {}` or an endless chain of promises.
private final class ForeignWatch: @unchecked Sendable {
    /// One stretch of code may add this much to the app's memory.
    private static let growth: UInt64 = 350 * 1024 * 1024

    private let lock = NSLock()
    private var until = Date.distantFuture
    private var memory: UInt64 = 0
    private var ended: String?

    func begin(_ limit: TimeInterval) { lock.withLock { until = Date().addingTimeInterval(limit); memory = Self.footprint() } }
    /// Waiting for a site isn't running. `resume` goes on with what was left.
    func pause() -> TimeInterval { lock.withLock { defer { until = .distantFuture }; return until.timeIntervalSinceNow } }
    func resume(_ left: TimeInterval) { lock.withLock { until = Date().addingTimeInterval(left) } }
    func rest() { lock.withLock { until = .distantFuture } }
    func kill(_ reason: String) { lock.withLock { if ended == nil { ended = reason } } }
    var reason: String? { lock.withLock { ended } }

    func shouldStop() -> Bool {
        lock.withLock {
            if ended != nil { return true }
            if Date() > until { ended = "it kept running without an end" }
            else if memory > 0, Self.footprint() > memory + Self.growth { ended = "it used too much memory" }
            return ended != nil
        }
    }

    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    // JavaScriptCore exports this without listing it in its headers, so it is looked up by name. Where it is missing,
    // an endless loop only keeps its own thread: calls still end on time and the add-on isn't started again.
    private typealias Callback = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, Callback?, UnsafeMutableRawPointer?) -> Void
    private static let setLimit = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit").map { unsafeBitCast($0, to: SetLimit.self) }
    static var canStopCode: Bool { setLimit != nil }

    static func arm(_ context: JSContextRef?, _ watch: UnsafeMutableRawPointer?) {
        guard let context else { return }
        setLimit?(JSContextGetGroup(context), 0.25, { foreignWatch($0, $1) }, watch)
    }
}

private func foreignWatch(_ context: JSContextRef?, _ info: UnsafeMutableRawPointer?) -> Bool {
    guard let info else { return false }
    if Unmanaged<ForeignWatch>.fromOpaque(info).takeUnretainedValue().shouldStop() { return true }
    ForeignWatch.arm(context, info)     // a limit that has been reached once is used up
    return false
}

/// A JavaScript engine of its own, on a queue of its own.
final class ForeignEngine: @unchecked Sendable {
    let queue: DispatchQueue
    private let watch = ForeignWatch()
    private var machine: JSVirtualMachine?
    private var held: JSContext?
    private let lock = NSLock()
    private var isRunning = false

    static var canStopCode: Bool { ForeignWatch.canStopCode }

    init(name: String) {
        queue = DispatchQueue(label: "harbor.foreign." + name, qos: .userInitiated)
        machine = JSVirtualMachine()
        held = machine.flatMap { JSContext(virtualMachine: $0) }
        held?.name = name
        ForeignWatch.arm(held?.jsGlobalContextRef, Unmanaged.passUnretained(watch).toOpaque())
    }

    /// Why it can't be used any more.
    var reason: String? { watch.reason }
    /// Told to stop, and still busy: nothing can interrupt what it is doing.
    var isStuck: Bool { watch.reason != nil && lock.withLock { isRunning } }

    /// Ends whatever runs now and everything after it.
    func kill(_ reason: String) {
        watch.kill(reason)
        queue.async { self.held = nil; self.machine = nil }
    }

    /// Only on `queue`. Throws what the code threw, or that it was stopped.
    func run<T>(limit: TimeInterval, _ work: (JSContext) throws -> T) throws -> T {
        guard watch.reason == nil, let context = held else { throw stopped }
        lock.withLock { isRunning = true }
        watch.begin(limit)
        context.exception = nil
        defer {
            watch.rest()
            lock.withLock { isRunning = false }
        }
        let value = try work(context)
        if watch.reason != nil { throw stopped }
        if let e = context.exception {
            context.exception = nil
            let said = e.toString() ?? "unknown error"
            throw ForeignError(message: String((said.hasPrefix("Error: ") ? said.dropFirst(7) : said[...]).prefix(300)))
        }
        return value
    }

    /// Only on `queue`, inside `run`: what takes place in `work` isn't the code's own time.
    func waiting(_ work: () -> Void) {
        let left = watch.pause()
        work()
        watch.resume(left)
    }

    var stopped: ForeignError { ForeignError(message: "stopped because " + (watch.reason ?? "it is closed"), timedOut: true) }

    /// A second, separate set of globals that can hand objects to the first one.
    func sibling() -> JSContext? { machine.flatMap { JSContext(virtualMachine: $0) } }
}

/// One add-on, running. `script` is what `HarborFormats.compose` made; all it can reach is `harbor`.
final class ForeignScript: @unchecked Sendable {
    /// What an add-on of one kind needs beyond the usual.
    struct Rules: Sendable {
        /// One stretch of code without waiting for anything, in seconds.
        var stretch: TimeInterval = 15
        /// The longest answer of one method, in letters.
        var answer = 8 * 1024 * 1024
        /// Gives it `harbor.httpSync`, which answers before the next line runs, for the addresses this says yes to.
        var allows: (@Sendable (String) async -> Bool)?

        /// An Aidoku source is a program that takes a call again from its start after each page it asked for.
        static func of(_ format: String) -> Rules { format == "aidoku" ? Rules(stretch: 45, answer: 64 * 1024 * 1024) : Rules() }
    }
    /// How long one call may go on asking for pages with `httpSync`.
    private static let patience: TimeInterval = 60

    private let rules: Rules
    private let engine: ForeignEngine
    private let web: ForeignWeb
    private let name: String
    private let log: @Sendable (String) -> Void
    /// Harbor's own page reader (runtime.js), asked for only when an add-on reads a page through Harbor.
    private let reader: @Sendable () -> String?
    private var bridge: JSValue?            // `engine.queue` only
    private var parse: JSValue?             // `engine.queue` only

    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Data, Error>] = [:]
    private var requests: [Int: Task<Void, Never>] = [:]
    private var next = 0
    private var answers = 0, offline = 0
    private var quiet = Date.distantFuture, held = 0       // `engine.queue` only

    init(name: String, script: String, web: ForeignWeb, rules: Rules = Rules(), reader: @escaping @Sendable () -> String? = { nil },
         log: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        self.name = name
        self.web = web
        self.rules = rules
        self.log = log
        self.reader = reader
        engine = ForeignEngine(name: name)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let answer = Once(c)
            engine.queue.async { answer.give(Result { try self.start(script) }) }
            // For code that nothing could stop.
            DispatchQueue.global().asyncAfter(deadline: .now() + rules.stretch + 5) { [engine] in
                if answer.give(.failure(ForeignError(message: "took too long to start", timedOut: true))) { engine.kill("it took too long") }
            }
        }
    }
    deinit {
        for r in requests.values { r.cancel() }
        engine.kill("it was closed")
        // Letting go of a value waits for the engine, so that is left to its own queue too.
        let held = [bridge, parse]
        engine.queue.async { withExtendedLifetime(held) {} }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, Error>?
        init(_ c: CheckedContinuation<Void, Error>) { waiting = c }
        @discardableResult func give(_ result: Result<Void, Error>) -> Bool {
            guard let c = lock.withLock({ defer { waiting = nil }; return waiting }) else { return false }
            c.resume(with: result)
            return true
        }
    }

    var isUsable: Bool { engine.reason == nil }
    var isStuck: Bool { engine.isStuck }

    private func start(_ script: String) throws {
        quiet = Date().addingTimeInterval(rules.stretch)
        try engine.run(limit: rules.stretch) { context in
            let http: @convention(block) (Int, String, String) -> Void = { [weak self] in self?.request($0, $1, $2) }
            let say: @convention(block) (String) -> Void = { [log] in log($0) }
            let sleep: @convention(block) (Int, Double) -> Void = { [weak self] id, ms in
                self?.engine.queue.asyncAfter(deadline: .now() + min(max(ms.isFinite ? ms : 0, 0), 60_000) / 1000) { [weak self] in self?.settle([id]) }
            }
            let done: @convention(block) (Int, JSValue, JSValue) -> Void = { [weak self] id, error, json in
                self?.finish(id, error.isString ? .failure(self?.failure(error.toString()) ?? ForeignError(message: "failed")) : .success(Data((json.toString() ?? "null").utf8)))
            }
            let page: @convention(block) (String) -> JSValue? = { [weak self] in self?.page($0) }
            let now: @convention(block) (String, String) -> [Any] = { [weak self] in self?.requestNow($0, $1) ?? ["it is closed"] }
            guard let made = context.evaluateScript(Self.bootstrap), !made.isUndefined,
                  let bridge = made.call(withArguments: [http, say, sleep, done, page, rules.allows == nil ? NSNull() : now, rules.answer] as [Any]) else { return }
            guard let harbor = bridge.forProperty("harbor"), let plugin = context.evaluateScript("(function (harbor) {\n" + script + "\n})"), context.exception == nil else { return }
            plugin.call(withArguments: [harbor])
            guard context.exception == nil else { return }
            guard bridge.invokeMethod("registered", withArguments: [])?.toBool() == true else { throw ForeignError(message: "it doesn't offer anything Harbor can use") }
            self.bridge = bridge
        }
    }

    /// Whether the add-on has a method of this name.
    func has(_ method: String) async -> Bool {
        await withCheckedContinuation { c in
            engine.queue.async { c.resume(returning: (try? self.engine.run(limit: 5) { _ in self.bridge?.invokeMethod("has", withArguments: [method])?.toBool() ?? false }) ?? false) }
        }
    }

    /// Calls one of the add-on's methods and waits for what it answers, as JSON. After a time-out the add-on is closed:
    /// start another one for the next call.
    func call(_ method: String, _ arguments: [ForeignJSON], timeout: TimeInterval) async throws -> Data {
        let json = String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self)
        let id = lock.withLock { next += 1; answers = 0; offline = 0; return next }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.withLock { waiting[id] = c }
                if Task.isCancelled { finish(id, .failure(CancellationError())); return }
                engine.queue.async { self.ask(id, method, json) }
                // Not on the add-on's own queue, which an endless loop never gives back.
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self, finish(id, .failure(ForeignError(message: "took too long to answer", timedOut: true))) else { return }
                    close("it took too long")
                }
            }
        } onCancel: {
            finish(id, .failure(CancellationError()))
            // Nobody is waiting for its pages any more.
            if lock.withLock({ waiting.isEmpty }) { stopRequests() }
        }
    }

    func close(_ reason: String = "it was closed") {
        engine.kill(reason)
        stopRequests()
        for c in lock.withLock({ defer { waiting = [:] }; return Array(waiting.values) }) { c.resume(throwing: engine.stopped) }
    }

    private func stopRequests() {
        for r in lock.withLock({ defer { requests = [:] }; return Array(requests.values) }) { r.cancel() }
    }

    /// On `engine.queue`.
    private func ask(_ id: Int, _ method: String, _ json: String) {
        quiet = Date().addingTimeInterval(Self.patience)
        do { _ = try engine.run(limit: rules.stretch) { _ in self.bridge?.invokeMethod("call", withArguments: [id, method, json]) } } catch { broke(error, id) }
    }
    private func settle(_ arguments: [Any]) {
        guard engine.reason == nil else { return }
        do { _ = try engine.run(limit: rules.stretch) { _ in self.bridge?.invokeMethod("settle", withArguments: arguments) } } catch { broke(error, nil) }
    }
    private func broke(_ error: Error, _ id: Int?) {
        if engine.reason != nil { close() } else if let id { finish(id, .failure(error)) }
    }

    @discardableResult
    private func finish(_ id: Int, _ result: Result<Data, Error>) -> Bool {
        guard let c = lock.withLock({ waiting.removeValue(forKey: id) }) else { return false }
        c.resume(with: result)
        return true
    }

    /// The add-on's own words. When no page could be had because this device is offline, it isn't to blame.
    private func failure(_ text: String) -> ForeignError {
        let (answers, offline) = lock.withLock { (self.answers, self.offline) }
        return ForeignError(message: String(text.prefix(300)), timedOut: text == "timed out", isOffline: offline > 0 && answers == 0)
    }

    // MARK: What `harbor` does

    private struct Options: Decodable {
        var method: String?, headers: [String: ForeignJSON]?, body: ForeignJSON?, responseType: String?, redirect: String?, timeoutMs: Double?
    }

    private func read(_ url: String, _ json: String) -> (ForeignWeb.Request, kind: String) {
        let o = (try? JSONDecoder().decode(Options.self, from: Data(json.utf8))) ?? Options()
        var headers = (o.headers ?? [:]).compactMapValues(\.text), body = o.body?.text.map { Data($0.utf8) }
        if rules.allows != nil {
            if headers.first(where: { $0.key.lowercased() == "x-harbor-body-encoding" })?.value == "base64" { body = o.body?.text.flatMap { Data(base64Encoded: $0) } }
            headers = headers.filter { !["x-harbor-body-encoding", "accept-encoding"].contains($0.key.lowercased()) }
        }
        return (ForeignWeb.Request(url: url, method: o.method ?? "GET", headers: headers, body: body,
                                   redirect: o.redirect.flatMap(ForeignWeb.Redirect.init(rawValue:)) ?? .follow, timeout: (o.timeoutMs ?? 30_000) / 1000, allows: rules.allows), o.responseType ?? "text")
    }
    /// What became of a request: the error, or the answer without its body and the body.
    private func told(_ outcome: Result<ForeignWeb.Answer, Error>, _ kind: String) -> [Any] {
        lock.withLock {
            if case .failure(let e) = outcome, (e as? ForeignError)?.isOffline == true { offline += 1 } else { answers += 1 }
        }
        switch outcome {
        case .failure(let error): return [error is CancellationError ? "cancelled" : error.localizedDescription]
        case .success(let a):
            let meta: [String: Any] = ["status": a.status, "ok": a.isOK, "headers": a.headers, "url": a.url.absoluteString]
            guard let text = (try? JSONSerialization.data(withJSONObject: meta)).map({ String(decoding: $0, as: UTF8.self) }) else { return ["the answer can't be read"] }
            return [NSNull(), text, kind == "base64" ? a.body.base64EncodedString() : a.text]
        }
    }

    /// On `engine.queue`, which waits for the site.
    private func requestNow(_ url: String, _ json: String) -> [Any] {
        guard Date() < quiet else { return ["it took too long"] }
        let (r, kind) = read(url, json), done = DispatchSemaphore(value: 0), box = Box()
        held -= 1
        let id = held
        engine.waiting {
            lock.withLock {
                requests[id] = Task.detached(priority: .userInitiated) { [web] in
                    do { box.value = .success(try await web.send(r)) } catch { box.value = .failure(error) }
                    done.signal()
                }
            }
            // Closed just now, when there was nothing to cancel yet.
            if engine.reason != nil { stopRequests() }
            done.wait()
            lock.withLock { requests[id] = nil }
        }
        return told(box.value, kind)
    }
    private final class Box: @unchecked Sendable { var value: Result<ForeignWeb.Answer, Error> = .failure(CancellationError()) }

    private func request(_ id: Int, _ url: String, _ json: String) {
        let (r, kind) = read(url, json)
        guard lock.withLock({ requests.count < 200 }) else {
            engine.queue.async { self.settle([id, "too many requests at once"]) }
            return
        }
        // Holds the lock so the task can't end before it is noted.
        lock.withLock {
            requests[id] = Task { [weak self, web] in
                let outcome: Result<ForeignWeb.Answer, Error>
                do { outcome = .success(try await web.send(r)) } catch { outcome = .failure(error) }
                guard let self else { return }
                lock.withLock { self.requests[id] = nil }
                let told = told(outcome, kind), arguments: [Any] = [id] + (told.count > 1 ? told + [kind] : told)
                engine.queue.async { [weak self] in self?.settle(arguments) }
            }
        }
    }

    /// A page as something to search in. The reader lives in globals of its own, where the add-on's code never runs.
    private func page(_ html: String) -> JSValue? {
        if parse == nil, let source = reader(), let context = engine.sibling() {
            context.evaluateScript(source)
            context.exception = nil
            parse = context.evaluateScript(Self.pageReader)
            if context.exception != nil { parse = nil }
        }
        return parse?.call(withArguments: [html])
    }

    /// Everything the add-on could replace is taken hold of before its code runs.
    private static let bootstrap = """
    (function (http, say, pause, done, page, now, most) {
      "use strict";
      var P = Promise, write = JSON.stringify, read = JSON.parse, waiting = Object.create(null), next = 1, plugin = null;
      function words(v) {
        try {
          if (v instanceof Error) return String(v.message || v);
          if (typeof v === "string") return v;
          return (v && typeof v === "object" && typeof v.message === "string" ? v.message : write(v)) || String(v);
        } catch (e) { return "failed"; }
      }
      function wait(begin) {
        return new P(function (yes, no) { var id = next++; waiting[id] = [yes, no]; begin(id); });
      }
      var harbor = {
        http: function (url, options) { url = String(url); options = write(options || {}); return wait(function (id) { http(id, url, options); }); },
        parseHtml: function (html) {
          return new P(function (yes) {
            html = String(html);
            if (html.length > 6291456) throw new Error("the page is too large");
            var found = page(html);
            if (!found) throw new Error("this page can't be read");
            yes(found);
          });
        },
        register: function (p) { if (!plugin && p && typeof p === "object") plugin = p; },
        log: function () { say(Array.prototype.map.call(arguments, words).join(" ").slice(0, 600)); },
        sleep: function (ms) { ms = Number(ms) || 0; return wait(function (id) { pause(id, ms); }); }
      };
      if (now) harbor.httpSync = function (url, options) {
        var told = now(String(url), write(options || {}));
        if (told[0] != null) throw new Error(told[0]);
        var answer = read(told[1]);
        answer.body = told[2];
        return answer;
      };
      Object.freeze(harbor);
      return {
        harbor: harbor,
        registered: function () { return !!plugin; },
        has: function (name) { return !!plugin && typeof plugin[name] === "function"; },
        settle: function (id, error, meta, body, kind) {
          var held = waiting[id];
          if (!held) return;
          delete waiting[id];
          if (error != null) return held[1](new Error(error));
          if (meta == null) return held[0]();
          var answer = read(meta);
          if (kind === "json") { try { answer.body = read(body); } catch (e) { return held[1](new Error("the answer isn't JSON")); } }
          else answer.body = body;
          held[0](answer);
        },
        call: function (id, method, args) {
          new P(function (yes) {
            if (!plugin || typeof plugin[method] !== "function") throw new Error("it has no " + method);
            yes(plugin[method].apply(plugin, read(args)));
          }).then(function (v) {
            var text = write(v === undefined ? null : v);
            if (text && text.length > most) throw new Error("the answer is too large");
            done(id, null, text || "null");
          }).catch(function (e) { done(id, words(e) || "failed", null); });
        }
      };
    })
    """

    private static let pageReader = """
    (function () {
      function list(found) {
        var out = [];
        found.each(function (i, n) { if (!n.closest("[hidden]").length()) out.push(element(n)); });
        return out;
      }
      function element(x) {
        return {
          text: function () { return String(x.text()).replace(/\\s+/g, " ").trim(); },
          attr: function (n) { var v = x.attr(n); return v === undefined || v === null ? null : String(v); },
          getAttribute: function (n) { return this.attr(n); },
          querySelector: function (s) { return list(x.find(s))[0] || null; },
          querySelectorAll: function (s) { return list(x.find(s)); }
        };
      }
      return function (html) {
        var $ = LoadDoc(html.replace(/<(script|style|noscript|template|iframe|object)\\b[\\s\\S]*?<\\/\\1\\s*>/gi, "").replace(/<\\/?(?:script|style|embed|link|meta)\\b[^>]*>/gi, ""));
        return { querySelector: function (s) { return list($(s))[0] || null; }, querySelectorAll: function (s) { return list($(s)); } };
      };
    })()
    """
}
