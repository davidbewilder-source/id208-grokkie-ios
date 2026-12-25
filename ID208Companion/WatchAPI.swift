import Foundation

struct VoiceResponse: Decodable {
    var ok: Bool?
    var transcript: String?
    var action: String?
    var reply: String?
    var error: String?
    /// True when the server gave up waiting for Grokkie and returned the "Asking Grokkie..." placeholder.
    var pending: Bool?
    var request_id: String?
}

struct ReplyPollResponse: Decodable {
    var ok: Bool?
    var ready: Bool?
    var reply: String?
    var known: Bool?
}

struct WorkNote: Identifiable, Codable, Equatable {
    var id: String
    var t: String
    var text: String
    var tags: [String]
    var source: String
    var updated: String?

    init(id: String, t: String, text: String, tags: [String], source: String, updated: String?) {
        self.id = id; self.t = t; self.text = text; self.tags = tags; self.source = source; self.updated = updated
    }

    enum CodingKeys: String, CodingKey { case id, t, text, tags, source, updated }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString.lowercased()
        t = (try? c.decode(String.self, forKey: .t)) ?? ISO8601.local(Date())
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        source = (try? c.decode(String.self, forKey: .source)) ?? "pc"
        updated = try? c.decode(String.self, forKey: .updated)
    }

    static func new(_ text: String, tags: [String] = [], source: String = "iphone") -> WorkNote {
        let now = ISO8601.local(Date())
        return WorkNote(id: UUID().uuidString.lowercased(), t: now, text: text, tags: tags, source: source, updated: now)
    }
}

enum ISO8601 {
    static func local(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: d)
    }
}

struct NotesSyncResponse: Decodable {
    var added: Int?
    var updated: Int?
    var count: Int?
    var notes: [WorkNote]?
}

struct BotStatus: Decodable {
    var t: String?
    var short: String?
    var apex: Apex?
    var sniper: Sniper?
    var twox: Twox?

    struct Apex: Decodable {
        var state: String?
        var mode: String?
        var trades: Int?
        var net_pnl: Double?
        var active_bots: Int?
    }
    struct Sniper: Decodable {
        var state: String?
        var mode: String?
        var open_positions: Int?
        var enabled_books: [String]?
    }
    struct Twox: Decodable {
        var state: String?
        var record: Record?
        struct Record: Decodable {
            var W: Int?
            var L: Int?
            var units: Double?
            var roi_pct: Double?
        }
    }
}

struct MediaResponse: Decodable {
    var ok: Bool?
    var action: String?
    var error: String?
    var url: String?
    var now_playing: NowPlaying?
    struct NowPlaying: Decodable {
        var ok: Bool?
        var title: String?
        var artist: String?
        var detail: String?
    }
}

enum APIError: LocalizedError {
    case http(Int, String)
    case badURL
    var errorDescription: String? {
        switch self {
        case .http(let c, let m): return "HTTP \(c)\(m.isEmpty ? "" : ": " + m)"
        case .badURL: return "Bad server URL"
        }
    }
}

/// Talks to the KOHLSPC watch server through Tailscale: https://kohlspc.tailda96e7.ts.net/watch-api
/// The task contract names /voice, /notes, /status, /media; the server that is live today exposes
/// /api/notes, /api/notes/sync, /api/bots/status and /api/media/*. Each call tries the contract path
/// first and falls back to the live path on 404/405, so the app works with either.
final class WatchAPI {
    static let shared = WatchAPI()
    static let defaultBase = "https://kohlspc.tailda96e7.ts.net/watch-api"
    static let baseKey = "id208.serverBase"

    var base: String {
        get {
            let s = UserDefaults.standard.string(forKey: Self.baseKey)?.trimmingCharacters(in: .whitespaces) ?? ""
            return s.isEmpty ? Self.defaultBase : s.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.baseKey) }
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 90
        c.timeoutIntervalForResource = 120
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    private func url(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var comps = URLComponents(string: base + path) else { throw APIError.badURL }
        if !query.isEmpty { comps.queryItems = query }
        guard let u = comps.url else { throw APIError.badURL }
        return u
    }

    private func send(_ req: URLRequest) async throws -> Data {
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw APIError.http(code, String(data: data.prefix(200), encoding: .utf8) ?? "")
        }
        return data
    }

    private func isMissing(_ e: Error) -> Bool {
        if case APIError.http(let c, _) = e { return c == 404 || c == 405 }
        return false
    }

    /// Try paths in order; fall through only when the path doesn't exist.
    private func withFallback(_ paths: [String], _ make: (String) throws -> URLRequest) async throws -> Data {
        var last: Error = APIError.badURL
        for p in paths {
            do { return try await send(try make(p)) }
            catch {
                last = error
                if !isMissing(error) { throw error }
            }
        }
        throw last
    }

    // MARK: voice

    func uploadVoice(_ audio: Data, mode: String) async throws -> VoiceResponse {
        let data = try await withFallback(["/voice", "/api/voice"]) { p in
            var r = URLRequest(url: try self.url(p, query: [URLQueryItem(name: "mode", value: mode)]))
            r.httpMethod = "POST"
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            r.httpBody = audio
            return r
        }
        return try JSONDecoder().decode(VoiceResponse.self, from: data)
    }

    /// GET /voice/reply/<request_id>: {"ok":true,"ready":bool,"reply":string|null,"known":bool}
    func pollReply(_ requestId: String) async throws -> ReplyPollResponse {
        let enc = requestId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? requestId
        let data = try await withFallback(["/voice/reply/" + enc, "/api/voice/reply/" + enc]) { p in
            var r = URLRequest(url: try self.url(p))
            r.httpMethod = "GET"
            r.timeoutInterval = 15
            return r
        }
        return try JSONDecoder().decode(ReplyPollResponse.self, from: data)
    }

    /// Poll every interval seconds until Grokkie's reply is ready or maxSeconds elapsed.
    func waitForReply(_ requestId: String, maxSeconds: Double = 120, interval: Double = 2.5) async -> String? {
        let deadline = Date().addingTimeInterval(maxSeconds)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            if let r = try? await pollReply(requestId), r.ready == true,
               let reply = r.reply, !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return reply
            }
        }
        return nil
    }

    // MARK: notes

    func syncNotes(_ notes: [WorkNote]) async throws -> NotesSyncResponse {
        let body = try JSONEncoder().encode(["notes": notes])
        let data = try await withFallback(["/api/notes/sync", "/notes/sync", "/notes"]) { p in
            var r = URLRequest(url: try self.url(p))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
            return r
        }
        return try JSONDecoder().decode(NotesSyncResponse.self, from: data)
    }

    // MARK: bots

    func botStatus() async throws -> BotStatus {
        let data = try await withFallback(["/status", "/api/bots/status"]) { p in
            URLRequest(url: try self.url(p))
        }
        return try JSONDecoder().decode(BotStatus.self, from: data)
    }

    /// Bot P&L mapped to the watch Weather screen.
    func fetchPnLWeather(refresh: Bool = false) async throws -> PnLWeather {
        let q = refresh ? [URLQueryItem(name: "refresh", value: "1")] : []
        let data = try await withFallback(["/watch/pnl-weather", "/api/watch/pnl-weather"]) { p in
            var r = URLRequest(url: try self.url(p, query: q))
            r.httpMethod = "GET"
            r.timeoutInterval = 30
            return r
        }
        return try JSONDecoder().decode(PnLWeather.self, from: data)
    }

    /// Fetch live FastLZ-compressed custom1.iwf.lz for ID208 Plus (320x385).
    func fetchWatchFaceLZ(refresh: Bool = true) async throws -> (data: Data, originalSize: UInt32) {
        let q = refresh ? [URLQueryItem(name: "refresh", value: "1")] : []
        var lastError: Error = APIError.badURL
        for path in ["/watch/face/custom1.iwf.lz", "/api/watch/face/custom1.iwf.lz"] {
            do {
                var req = URLRequest(url: try self.url(path, query: q))
                req.httpMethod = "GET"
                req.timeoutInterval = 30
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { throw APIError.http(0, "no response") }
                if (200..<300).contains(http.statusCode), !data.isEmpty {
                    let origStr = http.value(forHTTPHeaderField: "X-Original-Size") ?? "497278"
                    let origSize = UInt32(origStr) ?? 497278
                    return (data, origSize)
                }
                lastError = APIError.http(http.statusCode, String(data: data.prefix(200), encoding: .utf8) ?? "")
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

        /// Upload a read-only dial-probe capture to KOHLSPC.
    func postDialProbe(_ payload: [String: Any]) async throws {
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await withFallback(["/watch/dial-probe", "/api/watch/dial-probe"]) { p in
            var r = URLRequest(url: try self.url(p))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
            r.timeoutInterval = 30
            return r
        }
    }

    // MARK: media

    func mediaControl(_ action: String) async throws -> MediaResponse {
        let body = try JSONSerialization.data(withJSONObject: ["action": action])
        let data = try await withFallback(["/media", "/api/media/control"]) { p in
            var r = URLRequest(url: try self.url(p))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
            return r
        }
        return try JSONDecoder().decode(MediaResponse.self, from: data)
    }

    func youtubeMusic(_ query: String) async throws -> MediaResponse {
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "action": "youtube_music"])
        let data = try await withFallback(["/api/media/youtube-music", "/media"]) { p in
            var r = URLRequest(url: try self.url(p))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
            return r
        }
        return try JSONDecoder().decode(MediaResponse.self, from: data)
    }

    func nowPlaying() async throws -> MediaResponse.NowPlaying {
        let data = try await withFallback(["/api/media/now-playing", "/media/now-playing"]) { p in
            URLRequest(url: try self.url(p))
        }
        return try JSONDecoder().decode(MediaResponse.NowPlaying.self, from: data)
    }
}

// MARK: bot P&L for the watch Weather screen

struct PnLWeatherDay: Decodable {
    let weather_code: Int?
    let max_temp: Int?
    let min_temp: Int?
    let date: String?
    let pnl: Double?
    let equity: Double?
}

/// GET /watch/pnl-weather on the KOHLSPC notes server (port 8796 via /watch-api).
struct PnLWeather: Decodable {
    let ok: Bool?
    let generated: String?
    let city: String
    let current_temp: Int
    let max_temp: Int
    let min_temp: Int
    let weather_code: Int
    let icon: String?
    let humidity: Int?
    let uv: Int?
    let aqi: Int?
    let future: [PnLWeatherDay]?

    /// One-line description for the iPhone UI.
    var summary: String {
        let days = (future ?? []).map { d -> String in
            let c = d.min_temp ?? 0
            return (d.date?.suffix(5) ?? "?") + " " + (c > 0 ? "+" : "") + "\(c)c"
        }.joined(separator: ", ")
        return "\"\(city)\"  big \(current_temp)  H \(max_temp) / L \(min_temp)  \(icon ?? "")" +
            (days.isEmpty ? "" : "  | prev days: " + days)
    }
}

/// Offline-first Work Notes stored as JSON in the app's Documents folder.
final class NotesStore: ObservableObject {
    static let shared = NotesStore()
    @Published private(set) var notes: [WorkNote] = []
    @Published var status = ""

    private var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("work-notes.json")
    }

    private init() { load() }

    func load() {
        guard let d = try? Data(contentsOf: fileURL) else { return }
        if let n = try? JSONDecoder().decode([WorkNote].self, from: d) { notes = n }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(notes) { try? d.write(to: fileURL, options: .atomic) }
    }

    func add(_ text: String, tags: [String] = []) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        notes.append(WorkNote.new(t, tags: tags))
        save()
    }

    func delete(_ ids: Set<String>) {
        notes.removeAll { ids.contains($0.id) }
        save()
    }

    var sorted: [WorkNote] { notes.sorted { $0.t > $1.t } }

    @MainActor
    func sync() async {
        status = "Syncing..."
        do {
            let res = try await WatchAPI.shared.syncNotes(notes)
            var have = Set(notes.map { $0.id })
            var pulled = 0
            for n in res.notes ?? [] where !have.contains(n.id) {
                notes.append(n)
                have.insert(n.id)
                pulled += 1
            }
            // Server wins for same id when its text differs (last writer on PC).
            if let server = res.notes {
                let byId = Dictionary(server.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for i in notes.indices {
                    if let s = byId[notes[i].id], s.text != notes[i].text, (s.updated ?? "") > (notes[i].updated ?? "") {
                        notes[i] = s
                    }
                }
            }
            save()
            status = "Synced: \(res.added ?? 0) new on PC, \(res.updated ?? 0) updated, \(pulled) pulled, \(res.count ?? 0) total on PC"
        } catch {
            status = "Sync failed (\(error.localizedDescription)). Notes stay saved on this iPhone."
        }
    }
}

/// Background URLSession uploader: iOS keeps the transfer alive while the app is suspended / the phone locked.
final class BackgroundVoiceUploader: NSObject, URLSessionDataDelegate {
    static let shared = BackgroundVoiceUploader()
    static let identifier = "com.kohl.id208companion.voiceupload"

    private var session: URLSession!
    private var buffers: [Int: Data] = [:]
    private var continuations: [Int: CheckedContinuation<(Data, Int), Error>] = [:]
    private let lock = NSLock()
    var backgroundCompletionHandler: (() -> Void)?

    private override init() {
        super.init()
        let c = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        c.timeoutIntervalForRequest = 90
        c.timeoutIntervalForResource = 180
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    func upload(file: URL, request: URLRequest) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { cont in
            let task = session.uploadTask(with: request, fromFile: file)
            lock.lock()
            continuations[task.taskIdentifier] = cont
            buffers[task.taskIdentifier] = Data()
            lock.unlock()
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); buffers[dataTask.taskIdentifier, default: Data()].append(data); lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let cont = continuations.removeValue(forKey: task.taskIdentifier)
        let data = buffers.removeValue(forKey: task.taskIdentifier) ?? Data()
        lock.unlock()
        guard let cont = cont else { return }
        if let e = error { cont.resume(throwing: e); return }
        cont.resume(returning: (data, (task.response as? HTTPURLResponse)?.statusCode ?? 0))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletionHandler?()
            self.backgroundCompletionHandler = nil
        }
    }
}

extension WatchAPI {
    /// POST raw mSBC through the background session; falls back to the foreground session if the
    /// background transfer itself fails (e.g. file errors).
    func uploadVoiceBackground(_ audio: Data, mode: String) async throws -> VoiceResponse {
        let dir = FileManager.default.temporaryDirectory
        let file = dir.appendingPathComponent("voice_\(UUID().uuidString).msbc")
        try audio.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var lastError: Error = APIError.badURL
        for p in ["/voice", "/api/voice"] {
            var r = URLRequest(url: try url(p, query: [URLQueryItem(name: "mode", value: mode)]))
            r.httpMethod = "POST"
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            do {
                let (data, code) = try await BackgroundVoiceUploader.shared.upload(file: file, request: r)
                if code == 404 || code == 405 { lastError = APIError.http(code, ""); continue }
                guard (200..<300).contains(code) else { throw APIError.http(code, String(data: data.prefix(200), encoding: .utf8) ?? "") }
                return try JSONDecoder().decode(VoiceResponse.self, from: data)
            } catch let e as APIError {
                throw e
            } catch let e as DecodingError {
                throw e
            } catch {
                // Transport failure on the background session: try the normal session once.
                return try await uploadVoice(audio, mode: mode)
            }
        }
        throw lastError
    }
}
