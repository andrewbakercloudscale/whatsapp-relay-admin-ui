import AppKit
import Foundation
import ServiceManagement
import UserNotifications

enum Health {
    case healthy, working, broken, unknown
}

@MainActor
final class RelayModel: ObservableObject {
    @Published private(set) var status: HostStatus?
    @Published private(set) var serviceError: String?
    @Published private(set) var lastChecked: Date?
    @Published var actionMessage: String?
    @Published var busy = false

    /// Set when someone asked for a QR; the window then stays on the QR until linked.
    @Published var linking = false

    private let client = RelayClient()
    private var timer: Timer?
    private var brokenSince: Date?
    private var notifiedForThisOutage = false
    private let launchedAt = Date()
    private var loginCheckDone = false

    /// Broken this long before we notify, so a routine reconnect stays quiet.
    private let outageGrace: TimeInterval = 90
    /// Give the host time to connect after login before judging it.
    private let loginGrace: TimeInterval = 25

    var onNeedsAttention: (() -> Void)?

    var health: Health {
        if serviceError != nil { return .broken }
        switch status?.health {
        case "healthy": return .healthy
        case "working": return .working
        case "broken": return .broken
        default: return .unknown
        }
    }

    var headline: String {
        if serviceError != nil { return "Relay service not running" }
        guard let status else { return "Checking…" }
        switch status.status {
        case "connected": return "Connected"
        case "connecting": return "Connecting…"
        case "awaiting_qr_scan": return "Waiting for QR scan"
        case "not_linked": return "Not linked — scan a QR code"
        case "stopped": return "Stopped"
        case "blocked": return "Blocked by another relay process"
        case "disconnected": return "Disconnected (\(status.lastDisconnect?.label ?? "unknown"))"
        default: return status.status
        }
    }

    var menuBarSymbol: String {
        switch health {
        case .healthy: return "checkmark.message.fill"
        case .working: return "ellipsis.message.fill"
        case .broken: return "exclamationmark.bubble.fill"
        case .unknown: return "message"
        }
    }

    func start() {
        requestNotificationPermission()
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func refresh() async {
        do {
            let latest = try await client.status()
            status = latest
            serviceError = nil
            if latest.status == "connected" && linking { linking = false }
        } catch {
            serviceError = error.localizedDescription
        }
        lastChecked = Date()
        evaluateAlerts()
    }

    private func evaluateAlerts() {
        let now = Date()

        // "Popup when I log in": one check, once the host has had time to connect.
        if !loginCheckDone && now.timeIntervalSince(launchedAt) > loginGrace {
            loginCheckDone = true
            if health == .broken || health == .unknown {
                notify(title: "WhatsApp Relay needs attention", body: headline)
                notifiedForThisOutage = true
                onNeedsAttention?()
            }
        }

        if health == .broken {
            if brokenSince == nil { brokenSince = now }
            if !notifiedForThisOutage, let since = brokenSince, now.timeIntervalSince(since) > outageGrace {
                notifiedForThisOutage = true
                notify(title: "WhatsApp Relay is down", body: headline)
                onNeedsAttention?()
            }
        } else if health == .healthy {
            if notifiedForThisOutage {
                notify(title: "WhatsApp Relay is back", body: status?.user.map { "Connected as \(Self.prettyUser($0))" } ?? "Connected")
            }
            brokenSince = nil
            notifiedForThisOutage = false
        }
    }

    // MARK: Actions

    func connect() async {
        linking = true
        await perform("Requesting QR code…") { try await self.client.connect() }
    }

    func reconnect() async {
        await perform("Reconnecting…") { try await self.client.reconnect() }
    }

    func disconnect() async {
        linking = false
        await perform("Unlinking…") { try await self.client.disconnect() }
    }

    func restartService() async {
        busy = true
        actionMessage = "Restarting service…"
        let error = await Task.detached { ServiceControl.restart() }.value
        actionMessage = error ?? "Service restarted"
        try? await Task.sleep(for: .seconds(2))
        await refresh()
        busy = false
    }

    private func perform(_ message: String, _ action: @escaping () async throws -> HostStatus) async {
        busy = true
        actionMessage = message
        do {
            status = try await action()
            serviceError = nil
            actionMessage = nil
        } catch {
            actionMessage = error.localizedDescription
        }
        busy = false
    }

    func openLog() {
        NSWorkspace.shared.open(RelayConfig.logFile)
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                actionMessage = "Launch at login: \(error.localizedDescription)"
            }
            objectWillChange.send()
        }
    }

    // MARK: Notifications

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func prettyUser(_ jid: String) -> String {
        // "27821234567:12@s.whatsapp.net" -> "+27821234567"
        let number = jid.split(separator: "@").first.map(String.init) ?? jid
        return "+" + (number.split(separator: ":").first.map(String.init) ?? number)
    }

    static func date(_ iso: String?) -> Date? {
        guard let iso else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: iso) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: iso)
    }

    /// "Today 19:42", "Yesterday 08:15", "27 Nov 20:01".
    static func clockTime(_ iso: String?) -> String? {
        guard let date = date(iso) else { return nil }
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return "Today \(time)" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday \(time)" }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    static func relativeTime(_ iso: String?) -> String? {
        guard let date = date(iso) else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
