import AppKit
import SwiftUI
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
    private var autoLinkDone = false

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

    var shortStatus: String {
        if serviceError != nil { return "Service down" }
        switch status?.status {
        case "connected": return "Connected"
        case "connecting": return "Connecting"
        case "awaiting_qr_scan": return "Scan QR"
        case "not_linked": return "Not linked"
        case "blocked": return "Blocked"
        case nil: return "Checking"
        default: return "Disconnected"
        }
    }

    var needsLink: Bool {
        guard let status else { return false }
        return !status.hasCreds || status.status == "not_linked" || status.status == "awaiting_qr_scan"
    }

    /// Disconnects in the events the host still remembers.
    var dropsToday: Int? {
        status?.events.filter { $0.kind == "status:disconnected" }.count
    }

    static func describeDisconnect(_ label: String) -> String {
        switch label {
        case "code_500": return "bad session (500)"
        case "connection_closed": return "connection closed"
        case "connection_lost": return "connection lost"
        case "connection_replaced": return "replaced by another client"
        case "restart_required": return "restart required"
        case "timed_out": return "timed out"
        case "logged_out": return "logged out from the phone"
        default: return label.replacingOccurrences(of: "_", with: " ")
        }
    }

    static func describeEvent(_ event: HostEvent) -> (text: String, symbol: String, color: Color) {
        let detail = event.detail ?? ""
        let drop = detail.hasPrefix("last_disconnect=")
            ? describeDisconnect(String(detail.dropFirst("last_disconnect=".count))) : detail
        switch event.kind {
        case "status:connected": return ("Connected", "checkmark.circle.fill", Theme.green)
        case "status:connecting": return ("Reconnecting" + (drop.isEmpty ? "" : " after \(drop)"), "arrow.triangle.2.circlepath", Theme.amber)
        case "status:disconnected": return ("Dropped" + (drop.isEmpty ? "" : ": \(drop)"), "bolt.slash.fill", Theme.red)
        case "status:awaiting_qr_scan": return ("Waiting for QR scan", "qrcode", Theme.blue)
        case "status:not_linked": return ("Not linked", "link", Theme.red)
        case "status:stopped": return ("Stopped", "stop.circle.fill", Theme.slate)
        case "host_started": return ("Service started", "play.circle.fill", Theme.blue)
        case "host_stopping": return ("Service stopping", "stop.circle.fill", Theme.slate)
        case "reconnect_requested": return ("Reconnect requested", "hand.tap.fill", Theme.blue)
        case "disconnect_requested", "unlinked": return ("Unlinked", "link", Theme.red)
        case "linked": return ("Linked", "link.circle.fill", Theme.green)
        case "link_started": return ("Linking started", "qrcode", Theme.blue)
        case "link_expired": return ("QR expired", "clock.badge.xmark", Theme.amber)
        case "logged_out_by_phone": return ("Removed from the phone", "iphone.slash", Theme.red)
        case "reclaiming": return ("Taking the session back", "arrow.uturn.backward.circle.fill", Theme.amber)
        case "blocked": return ("Blocked: \(detail)", "lock.fill", Theme.red)
        case "sent": return ("Sent a message for Codex", "paperplane.fill", Theme.teal)
        default: return (event.kind.replacingOccurrences(of: "_", with: " ") + (detail.isEmpty ? "" : " — \(detail)"), "circle.fill", Theme.slate)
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

        // Never linked (a new install, or after Disconnect): open the window and ask for a
        // QR code straight away, rather than waiting for the login check.
        if !autoLinkDone, serviceError == nil, let status, !status.hasCreds, status.status == "not_linked" {
            autoLinkDone = true
            loginCheckDone = true
            onNeedsAttention?()
            Task { await connect() }
            return
        }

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
