import Foundation
import Security
import Network

enum Credentials {
    static func query(_ address: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "plus.aimo.jotfinch.sync",
         kSecAttrAccount as String: address]
    }

    static func load(_ address: String) throws -> String? {
        var q = query(address)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure.hiddenAccount }
        return String(data: data, encoding: .utf8)
    }

    static func update(_ address: String, key: String?) throws {
        let q = query(address) as CFDictionary
        guard let key, !key.isEmpty else {
            let status = SecItemDelete(q)
            if status != errSecSuccess && status != errSecItemNotFound { throw Failure.hiddenAccount }
            return
        }
        let attrs = [kSecValueData as String: Data(key.utf8)] as CFDictionary
        var status = SecItemUpdate(q, attrs)
        if status == errSecItemNotFound {
            var values = query(address)
            values[kSecValueData as String] = Data(key.utf8)
            values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(values as CFDictionary, nil)
        }
        if status != errSecSuccess { throw Failure.hiddenAccount }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct Service {
    static let defaultAddress = "https://jotfinch.aimo.plus"
    static func validate(_ value: String) throws -> URL {
        guard let url = URL(string: value), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1","localhost","[::1]"].contains(host))
        else { throw Failure.invalidServer }
        return url
    }
    let base: URL
    let key: String
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private func request(_ path: String, body: Data? = nil) -> URLRequest {
        var req = URLRequest(url: base.appendingPathComponent("api/" + path))
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    private func checked(_ response: URLResponse, allowConflict: Bool = false) throws -> Int {
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        if http.statusCode == 401 { throw Failure.badKey }
        guard (200..<300).contains(http.statusCode) || (allowConflict && http.statusCode == 409)
        else { throw Failure.http(http.statusCode) }
        return http.statusCode
    }

    func changes(since: Int64) async throws -> Page {
        var req = request("changes")
        req.url = req.url?.appending(queryItems: [URLQueryItem(name: "since", value: String(since))])
        let (bytes, response) = try await Self.session.data(for: req)
        _ = try checked(response)
        return try JSONDecoder().decode(Page.self, from: bytes)
    }

    func send(_ op: PushOperation) async throws -> (Note, Bool) {
        struct Reply: Decodable { var note: Note }
        let req = try request("notes", body: JSONEncoder().encode(op))
        let (bytes, response) = try await Self.session.data(for: req)
        let status = try checked(response, allowConflict: true)
        return (try JSONDecoder().decode(Reply.self, from: bytes).note, status == 409)
    }

    func events(_ callback: @escaping @MainActor (Int64) -> Void) async throws {
        var req = request("events")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 90
        let (bytes, response) = try await Self.session.bytes(for: req)
        _ = try checked(response)
        struct Event: Decodable { let cursor: Int64 }
        for try await line in bytes.lines where line.hasPrefix("data:") {
            try Task.checkCancellation()
            if let event = try? JSONDecoder().decode(Event.self, from: Data(line.dropFirst(5).utf8)) {
                await callback(event.cursor)
            }
        }
    }

    private func signedURL(_ path: String, body: Data? = nil) async throws -> URL {
        struct Grant: Decodable { let url: URL }
        let (bytes, response) = try await Self.session.data(for: request(path, body: body))
        _ = try checked(response)
        let link = try JSONDecoder().decode(Grant.self, from: bytes).url
        guard link.scheme == "https" || (link.scheme == "http" && link.host == base.host && base.scheme == "http")
        else { throw Failure.invalidResponse }
        return link
    }

    func upload(id: String, type: String, data: Data) async throws {
        struct Meta: Encodable { var id: String; var contentType: String; var size: Int }
        let json = try JSONEncoder().encode(Meta(id: id, contentType: type, size: data.count))
        var req = try await URLRequest(url: signedURL("attachments", body: json))
        req.httpMethod = "PUT"
        req.setValue(type, forHTTPHeaderField: "Content-Type")
        let (_, response) = try await Self.session.upload(for: req, from: data)
        _ = try checked(response)
    }

    func download(_ id: String) async throws -> (Data, String) {
        let url = try await signedURL("attachments/" + id)
        let (file, response) = try await Self.session.download(from: url)
        _ = try checked(response)
        let type = response.mimeType ?? ""
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard ["image/png","image/jpeg","image/webp"].contains(type), size <= 10 * 1024 * 1024 else {
            throw Failure.tooLarge
        }
        return (try Data(contentsOf: file), type)
    }
}

@MainActor
final class Sync {
    let store: Store
    var statusChanged: ((String) -> Void)?
    var changed: ((Set<String>) -> Void)?
    var photoChanged: ((String) -> Void)?
    private var account: Profile?
    private var verified = false
    private var blocked: String?
    private(set) var online = false
    private var service: Service?
    private let monitor = NWPathMonitor()
    private var delayed, stream, worker, photoWorker, retry: Task<Void, Never>?
    private var needsPass = false
    private var attempts = 0
    private var pendingSince: Date?
    private var requested = Set<String>()
    private var epoch = 0

    init(store: Store) { self.store = store }

    func start(profile: Profile?, loginToken: String? = nil) {
        // A legacy local profile must never silently upload into the first account.
        guard let profile else { statusChanged?("仅存本机"); return }
        account = profile
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.wake() }
        }
        monitor.start(queue: .global(qos: .utility))
        do {
            guard let token = try loginToken ?? Credentials.load(profile.credential) else {
                throw LoginError.expired
            }
            service = Service(base:profile.service,key:token)
            wake()
        } catch {
            blocked = error.localizedDescription
            statusChanged?(error.localizedDescription)
        }
    }

    func retire() -> Service? {
        let previous = service
        stop()
        monitor.cancel()
        requested.removeAll()
        statusChanged = nil
        changed = nil
        photoChanged = nil
        return previous
    }

    private func suspend(_ message: String) {
        blocked = message
        stop()
        statusChanged?(message)
    }

    private func stop() {
        epoch += 1
        delayed?.cancel(); stream?.cancel(); worker?.cancel(); photoWorker?.cancel(); retry?.cancel()
        delayed = nil; stream = nil; worker = nil; photoWorker = nil; retry = nil
        service = nil; online = false; needsPass = false; attempts = 0
    }

    func saved(immediate: Bool = false) {
        guard service != nil else { statusChanged?(blocked ?? "已存本机"); return }
        statusChanged?("已存本机 · 待同步")
        delayed?.cancel()
        if pendingSince == nil { pendingSince = Date() }
        if immediate || -(pendingSince?.timeIntervalSinceNow ?? 0) >= 2 { wake(); return }
        delayed = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { wake() }
        }
    }

    func wake() {
        guard let service else { return }
        pendingSince = nil
        delayed?.cancel()
        retry?.cancel()
        retry = nil
        let generation = epoch
        if verified && stream == nil {
            stream = Task {
                var pause: UInt64 = 1
                while !Task.isCancelled {
                    let since = Date()
                    do {
                        try await service.events { [weak self] cursor in
                            guard let self, generation == epoch else { return }
                            if cursor > ((try? store.cursor()) ?? 0) { wake() }
                        }
                    } catch Failure.badKey {
                        if generation == epoch { suspend(LoginError.expired.localizedDescription) }
                        return
                    }
                    catch { /* Reconnect without discarding the local outbox. */ }
                    if Task.isCancelled { return }
                    if -since.timeIntervalSinceNow > 15 { pause = 1 }
                    try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
                    pause = min(60, 2 * pause)
                    if !Task.isCancelled { wake() }
                }
            }
        }
        if worker != nil { needsPass = true; return }
        worker = Task {
            defer { if generation == epoch { worker = nil } }
            do {
                if !verified {
                    guard let account else { throw LoginError.expired }
                    let user = try await service.me()
                    try Task.checkCancellation()
                    try account.validate(user)
                    verified = true
                    wake()
                }
                repeat {
                    needsPass = false
                    while let op = try store.next() {
                        do {
                            let (saved, conflict) = try await service.send(op)
                            try Task.checkCancellation()
                            let ids = try store.acknowledge(op, server: saved, conflict: conflict)
                            changed?(ids)
                        } catch Failure.http(let code) where code == 400 || code == 413 {
                            try Task.checkCancellation()
                            try store.reject(op)
                        }
                    }
                    var more = true
                    while more {
                        let cursor = try store.cursor()
                        let page = try await service.changes(since: cursor)
                        try Task.checkCancellation()
                        guard !page.more || page.cursor > cursor else { throw Failure.invalidResponse }
                        let ids = try store.consume(page)
                        if !ids.isEmpty { changed?(ids) }
                        more = page.more
                    }
                } while needsPass
                attempts = 0
                online = true
                if try store.hasRejected() { statusChanged?("部分笔记过大或格式不兼容 · 修改后重试") }
                else if try !store.pendingImages().isEmpty { statusChanged?("正文已同步 · 图片待上传") }
                else { statusChanged?(try store.hasPending() ? "已存本机 · 待同步" : "已同步") }
                syncPhotos()
            } catch {
                if generation != epoch || Task.isCancelled { return }
                online = false
                if case Failure.badKey = error { suspend(LoginError.expired.localizedDescription); return }
                if error is LoginError { suspend(error.localizedDescription); return }
                if error is DecodingError { statusChanged?(Failure.invalidResponse.localizedDescription) }
                else if error is Failure { statusChanged?(error.localizedDescription) }
                else { statusChanged?("离线 · 已存本机") }
                attempts = min(attempts + 1, 6)
                let delay = Double(1 << attempts) + Double.random(in: 0...1)
                retry = Task {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    if !Task.isCancelled { wake() }
                }
            }
        }
    }

    func want(_ id: String) {
        if requested.insert(id).inserted { syncPhotos() }
    }

    private func syncPhotos() {
        guard let service, photoWorker == nil, online else { return }
        let generation = epoch
        photoWorker = Task {
            defer { if epoch == generation { photoWorker = nil } }
            repeat {
                var failures = false
                do {
                    for (id,mime) in try store.pendingImages() {
                        do {
                            let bytes = try Data(contentsOf: store.imageURL(id))
                            try await service.upload(id: id, type: mime, data: bytes)
                            try Task.checkCancellation()
                            try store.uploaded(id)
                            requested.remove(id)
                        } catch { failures = true }
                        if Task.isCancelled { return }
                    }
                    for id in requested {
                        do {
                            let (bytes,mime) = try await service.download(id)
                            try Task.checkCancellation()
                            try store.putImage(bytes, id: id, mime: mime, local: false)
                            requested.remove(id)
                            photoChanged?(id)
                        } catch { failures = true }
                        if Task.isCancelled { return }
                    }
                } catch { failures = true }
                if failures {
                    statusChanged?("图片待同步")
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                } else if requested.isEmpty && ((try? store.pendingImages().isEmpty) ?? true) {
                    if (try? store.hasRejected()) == false && (try? store.hasPending()) == false {
                        statusChanged?("已同步")
                    }
                    return
                }
            } while !Task.isCancelled
        }
    }
}

extension Service {
    static func available(_ base: URL) async throws -> Bool {
        struct State: Decodable { let enabled: Bool }
        let req = URLRequest(url:base.appendingPathComponent("api/auth/oidc/status"),timeoutInterval:12)
        let (data,response) = try await session.data(for:req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LoginError.service }
        return try JSONDecoder().decode(State.self,from:data).enabled
    }

    static func exchange(_ pending: LoginAttempt, code: String) async throws -> LoginReply {
        var req = URLRequest(url:pending.service.appendingPathComponent("api/auth/native-exchange"),timeoutInterval:20)
        req.httpMethod = "POST"
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody = try JSONEncoder().encode(["code":code,"verifier":pending.verifier,"client":"mac"])
        let (data,response) = try await session.data(for:req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LoginError.invalidCallback }
        let result = try JSONDecoder().decode(LoginReply.self,from:data)
        guard !result.token.isEmpty else { throw LoginError.invalidCallback }
        return result
    }

    func me() async throws -> Account {
        struct Current: Decodable { let user: Account }
        let (data,response) = try await Self.session.data(for:request("auth/me"))
        _ = try checked(response)
        return try JSONDecoder().decode(Current.self,from:data).user
    }

    func logout() async throws {
        var req = request("auth/logout",body:Data("{}".utf8))
        req.timeoutInterval = 8
        let (_,response) = try await Self.session.data(for:req)
        _ = try checked(response)
    }
}
