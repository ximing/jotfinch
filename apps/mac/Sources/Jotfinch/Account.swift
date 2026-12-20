import AppKit
import AuthenticationServices
import CryptoKit
import Security

enum LoginError: LocalizedError {
    case random, invalidCallback, unavailable, service, expired, wrongUser, cancelled, unsaved
    var errorDescription: String? {
        switch self {
        case .random: return "系统无法创建安全登录请求，请稍后重试"
        case .invalidCallback: return "登录返回信息无效或已过期，请重新登录"
        case .unavailable: return "该服务尚未启用统一登录"
        case .service: return "无法连接登录服务，请检查服务地址和网络"
        case .expired: return "登录已过期，请重新登录，离线内容仍保留在本机"
        case .wrongUser: return "登录账号与资料库不匹配，已暂停同步"
        case .cancelled: return "已取消登录"
        case .unsaved: return "尚有本机内容未写入，暂时不能切换账号。请确认磁盘空间后重试。"
        }
    }
}

struct Account: Codable, Equatable {
    let id: String
    let email: String
    let name: String
    var display: String { !name.isEmpty ? name : (email.isEmpty ? "个人账号" : email) }
}

struct LoginReply: Decodable {
    let token: String
    let user: Account
}

/// An installation's local-only database is kept at its original path. No
/// unclaimed drafts, revisions, images or outbox rows migrate on first login.
struct Profile: Codable, Equatable {
    let service: URL
    let user: Account

    init(service: URL, user: Account) throws {
        guard !user.id.isEmpty else { throw LoginError.wrongUser }
        self.service = try Service.validate(service.absoluteString)
        self.user = user
    }

    var space: String {
        SHA256.hash(data: Data((service.absoluteString + "\n" + user.id).utf8))
            .map { String(format:"%02x",$0) }.joined()
    }

    var credential: String { "session-v2:" + space }

    func directory(inside root: URL) -> URL {
        root.appendingPathComponent("Accounts",isDirectory:true).appendingPathComponent(space,isDirectory:true)
    }

    func validate(_ actual: Account) throws {
        guard actual.id == user.id else { throw LoginError.wrongUser }
    }

    static func selected(in root: URL) throws -> Profile? {
        let file = root.appendingPathComponent("active-account.json")
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        let decoder = JSONDecoder()
        let account = try decoder.decode(Profile?.self,from:Data(contentsOf:file))
        guard let account else { return nil }
        return try Profile(service:account.service,user:account.user)
    }

    static func select(_ profile: Profile?, in root: URL) throws {
        let url = root.appendingPathComponent("active-account.json")
        try JSONEncoder().encode(profile).write(to:url,options:.atomic)
    }
}

struct LoginAttempt {
    let id = UUID()
    let service: URL
    let verifier: String
    let state: String

    private static func urlSafe(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-")
            .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating:0,count:32)
        let result = bytes.withUnsafeMutableBytes { raw in
            SecRandomCopyBytes(kSecRandomDefault,raw.count,raw.baseAddress!)
        }
        guard result == errSecSuccess else { throw LoginError.random }
        return urlSafe(Data(bytes))
    }

    init(_ value: String) throws {
        let clean = value.trimmingCharacters(in:.whitespacesAndNewlines)
            .trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        service = try Service.validate(clean)
        verifier = try Self.random()
        state = try Self.random()
    }

    func startURL(switching: Bool) -> URL {
        let challenge = Self.urlSafe(Data(SHA256.hash(data:Data(verifier.utf8))))
        var query = [URLQueryItem(name:"client",value:"mac"),URLQueryItem(name:"challenge",value:challenge),
                     URLQueryItem(name:"state",value:state)]
        if switching { query.append(URLQueryItem(name:"switch",value:"1")) }
        return service.appendingPathComponent("api/auth/oidc/start").appending(queryItems:query)
    }

    func ticket(_ url: URL) throws -> String {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              parts.scheme == "jotfinch", parts.host == "auth", parts.percentEncodedPath == "/callback",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let query = parts.queryItems,
              query.filter({$0.name=="state"}).count == 1,
              query.first(where:{$0.name=="state"})?.value == state,
              !query.contains(where:{$0.name=="error"}),
              query.filter({$0.name=="code"}).count == 1,
              let code = query.first(where:{$0.name=="code"})?.value, !code.isEmpty
        else { throw LoginError.invalidCallback }
        return code
    }
}

@MainActor
final class LoginController: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var attempt: LoginAttempt?
    private var browser: ASWebAuthenticationSession?
    private var network: Task<Void,Never>?
    private let anchor: NSWindow
    private let completed: (Result<(Profile, String),LoginError>) -> Void

    init(window: NSWindow, completed: @escaping (Result<(Profile, String),LoginError>) -> Void) {
        anchor = window
        self.completed = completed
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }

    func start(address: String, switching: Bool) throws {
        stop()
        let pending = try LoginAttempt(address)
        attempt = pending
        network = Task {
            do {
                guard try await Service.available(pending.service) else { throw LoginError.unavailable }
                guard attempt?.id == pending.id, !Task.isCancelled else { return }
                let session = ASWebAuthenticationSession(url:pending.startURL(switching:switching),
                                                         callbackURLScheme:"jotfinch") { [weak self] url, _ in
                    Task { @MainActor in
                        guard let self, self.attempt?.id == pending.id, self.browser != nil else { return }
                        guard let url else { self.finish(.failure(.cancelled)); return }
                        self.accept(url)
                    }
                }
                browser = session
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = switching
                if !session.start() { finish(.failure(.service)) }
            } catch {
                if attempt?.id == pending.id { finish(.failure(error as? LoginError ?? .service)) }
            }
        }
    }

    func accept(_ url: URL) {
        guard let pending = attempt, browser != nil else { return }
        guard let code = try? pending.ticket(url) else { finish(.failure(.invalidCallback)); return }
        browser = nil
        network = Task {
            do {
                let reply = try await Service.exchange(pending,code:code)
                let profile = try Profile(service:pending.service,user:reply.user)
                let remote = Service(base:pending.service,key:reply.token)
                try await profile.validate(remote.me())
                guard attempt?.id == pending.id, !Task.isCancelled else { return }
                finish(.success((profile,reply.token)))
            } catch {
                if attempt?.id == pending.id { finish(.failure(error as? LoginError ?? .service)) }
            }
        }
    }

    private func finish(_ response: Result<(Profile,String), LoginError>) {
        attempt = nil
        browser = nil
        network = nil
        completed(response)
    }

    func stop() {
        attempt = nil
        browser?.cancel()
        browser = nil
        network?.cancel()
        network = nil
    }
}
