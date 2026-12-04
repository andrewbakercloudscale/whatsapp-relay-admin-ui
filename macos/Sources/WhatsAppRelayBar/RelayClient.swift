import Foundation

/// Settings baked into Info.plist by install-macos.sh, overridable with `defaults write`.
enum RelayConfig {
    static func string(_ key: String, fallback: String) -> String {
        if let value = UserDefaults.standard.string(forKey: key), !value.isEmpty { return value }
        if let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty { return value }
        return fallback
    }

    static var dataDir: URL {
        URL(fileURLWithPath: string("WARelayDataDir", fallback: NSHomeDirectory() + "/Desktop/github/whatsapp-proxy/plugins/whatsapp-relay/data"))
    }

    static var launchdLabel: String { string("WARelayLaunchdLabel", fallback: "com.andrewbaker.whatsapp-relay.host") }
    static var port: Int { Int(string("WARelayPort", fallback: "47321")) ?? 47321 }
    static var tokenFile: URL { dataDir.appendingPathComponent("relay-host.token") }
    static var logFile: URL { dataDir.appendingPathComponent("relay-host.log") }
}

struct HostEvent: Decodable, Hashable {
    let at: String
    let kind: String
    let detail: String?
}

struct DisconnectInfo: Decodable, Hashable {
    let code: Int?
    let label: String?
    let at: String?
}

struct LastMessage: Decodable, Hashable {
    let at: String
    let chatName: String
    let isGroup: Bool
    let from: String
    let preview: String
    let live: Bool
}

struct HostStatus: Decodable {
    let pid: Int
    let status: String
    let health: String
    let user: String?
    let userName: String?
    let hasCreds: Bool
    let connectedAt: String?
    let lastDisconnect: DisconnectInfo?
    let qr: String?
    let qrExpiresAt: String?
    let blockedBy: String?
    let recentChatCount: Int?
    let lastMessage: LastMessage?
    let lastActivityAt: String?
    let hostStartedAt: String?
    let events: [HostEvent]
}

enum RelayError: LocalizedError {
    case serviceDown(String)
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .serviceDown(let why): return "Relay service is not running (\(why))."
        case .http(let code, let message): return "Relay host error \(code): \(message)"
        }
    }
}

/// Talks to relay-host.mjs on 127.0.0.1 with the bearer token from its data dir.
struct RelayClient {
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    func status() async throws -> HostStatus { try await call("GET", "/v1/status") }
    func connect() async throws -> HostStatus { try await call("POST", "/v1/connect") }
    func reconnect() async throws -> HostStatus { try await call("POST", "/v1/reconnect") }
    func disconnect() async throws -> HostStatus { try await call("POST", "/v1/disconnect") }

    private func call(_ method: String, _ path: String) async throws -> HostStatus {
        guard let token = try? String(contentsOf: RelayConfig.tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty
        else { throw RelayError.serviceDown("no token file yet") }

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(RelayConfig.port)\(path)")!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw RelayError.serviceDown(error.localizedDescription)
        }

        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw RelayError.http(code, message ?? "unexpected response")
        }
        return try JSONDecoder().decode(HostStatus.self, from: data)
    }
}

/// launchd control for the host process.
enum ServiceControl {
    @discardableResult
    static func run(_ args: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, output)
    }

    static var target: String { "gui/\(getuid())/\(RelayConfig.launchdLabel)" }
    static var plist: String { NSHomeDirectory() + "/Library/LaunchAgents/\(RelayConfig.launchdLabel).plist" }

    /// Restart the host, loading the agent first if it was booted out.
    static func restart() -> String? {
        let (code, output) = run(["kickstart", "-k", target])
        if code == 0 { return nil }
        let (bootCode, bootOutput) = run(["bootstrap", "gui/\(getuid())", plist])
        if bootCode == 0 { return nil }
        return "launchctl failed: \(output.isEmpty ? bootOutput : output)"
    }
}
