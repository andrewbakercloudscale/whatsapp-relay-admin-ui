import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    static var commit: String { Bundle.main.object(forInfoDictionaryKey: "WARelayCommit") as? String ?? "local" }
}

/// The QR WhatsApp hands out, rendered natively so it scans cleanly.
struct QRCodeView: View {
    let payload: String

    var body: some View {
        if let image = Self.render(payload) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(12)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            Text("Could not render QR code").foregroundStyle(Theme.red)
        }
    }

    static func render(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: Header

struct HeaderView: View {
    @ObservedObject var model: RelayModel

    var body: some View {
        HStack(spacing: 12) {
            SymbolTile(symbol: "message.fill", color: Theme.brand, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("WhatsApp Relay UI").font(.title3.weight(.bold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Pill(text: model.shortStatus, color: model.health.color, large: true)
        }
    }

    private var subtitle: String {
        var parts = ["v\(AppInfo.version)"]
        if let user = model.status?.user {
            parts.append(model.status?.userName.map { "\($0) · \(RelayModel.prettyUser(user))" } ?? RelayModel.prettyUser(user))
        }
        return parts.joined(separator: "  ·  ")
    }
}

// MARK: Cards

struct ConnectionCard: View {
    @ObservedObject var model: RelayModel
    var showQR: () -> Void
    @State private var confirmDisconnect = false

    var body: some View {
        Card(title: "Connection", symbol: "antenna.radiowaves.left.and.right", tint: model.health.color,
             trailing: model.busy ? AnyView(ProgressView().controlSize(.small)) : nil) {
            Text(model.headline).font(.body.weight(.semibold)).foregroundStyle(model.health.color)

            HStack(spacing: 6) {
                if let since = RelayModel.relativeTime(model.status?.connectedAt), model.status?.status == "connected" {
                    Pill(text: "Up \(since.replacingOccurrences(of: " ago", with: ""))", symbol: "clock", color: Theme.green)
                }
                if let chats = model.status?.recentChatCount {
                    Pill(text: "\(chats) chats", symbol: "bubble.left.and.bubble.right", color: Theme.blue)
                }
                if let drops = model.dropsToday, drops > 0 {
                    Pill(text: "\(drops) drop\(drops == 1 ? "" : "s") recently", symbol: "arrow.triangle.2.circlepath", color: Theme.amber)
                }
            }

            if let drop = model.status?.lastDisconnect, let label = drop.label, model.status?.status != "connected" {
                Text("Last drop: \(RelayModel.describeDisconnect(label)) \(RelayModel.relativeTime(drop.at) ?? "")")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let blocked = model.status?.blockedBy {
                Text("The session is held by \(blocked).").font(.callout).foregroundStyle(Theme.red)
            }
            if let error = model.serviceError {
                Text(error).font(.callout).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.actionMessage {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                primaryButton
                if model.status?.hasCreds == true {
                    Button { confirmDisconnect = true } label: { Label("Disconnect", systemImage: "xmark.circle") }
                        .buttonStyle(PillButton(color: Theme.red))
                        .help("Unlink this Mac from your WhatsApp account")
                }
                Spacer()
                Button { Task { await model.restartService() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(PillButton(color: Theme.slate))
                    .help("Restart the background service")
                Button { model.openLog() } label: { Image(systemName: "doc.text.magnifyingglass") }
                    .buttonStyle(PillButton(color: Theme.slate))
                    .help("Open the service log")
            }
            .disabled(model.busy)
        }
        .confirmationDialog("Unlink this Mac from WhatsApp?", isPresented: $confirmDisconnect) {
            Button("Unlink", role: .destructive) { Task { await model.disconnect() } }
        } message: {
            Text("Codex loses WhatsApp access until you scan a new QR code. The old session files are kept aside, not deleted.")
        }
    }

    @ViewBuilder private var primaryButton: some View {
        if model.serviceError != nil {
            Button { Task { await model.restartService() } } label: { Label("Start service", systemImage: "play.fill") }
                .buttonStyle(FilledButton(color: Theme.brand))
        } else if model.needsLink {
            Button {
                showQR()
                Task { await model.connect() }
            } label: { Label("Connect with QR", systemImage: "qrcode") }
                .buttonStyle(FilledButton(color: Theme.brand))
        } else {
            Button { Task { await model.reconnect() } } label: { Label("Reconnect", systemImage: "bolt.horizontal.fill") }
                .buttonStyle(FilledButton(color: Theme.blue))
                .help("Drop the WhatsApp connection and open a fresh one")
        }
    }
}

/// Last incoming message: proof that traffic is actually flowing.
struct LastMessageCard: View {
    let message: LastMessage?

    var body: some View {
        Card(title: "Last message in", symbol: "bubble.left.fill", tint: Theme.teal,
             trailing: message.flatMap { m in RelayModel.clockTime(m.at).map { AnyView(Pill(text: $0, symbol: "clock", color: Theme.teal)) } }) {
            if let message {
                HStack(alignment: .firstTextBaseline) {
                    Text(message.from).font(.body.weight(.semibold)).lineLimit(1)
                    if message.isGroup {
                        Text("in \(message.chatName)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let ago = RelayModel.relativeTime(message.at) {
                        Text(ago).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(message.preview)
                    .font(.callout)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !message.live {
                    Label("From the cache: nothing new since the service started.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("No incoming messages yet").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct LinkCard: View {
    @ObservedObject var model: RelayModel

    var body: some View {
        Card(title: "Link this Mac", symbol: "qrcode.viewfinder", tint: Theme.brand) {
            if let qr = model.status?.qr {
                VStack(spacing: 8) {
                    QRCodeView(payload: qr).frame(width: 260, height: 260)
                    Text("WhatsApp → Settings → Linked Devices → Link a Device").font(.callout.weight(.semibold))
                    if let expires = RelayModel.relativeTime(model.status?.qrExpiresAt) {
                        Text("The linking window closes \(expires).").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for WhatsApp to issue a QR code…").font(.callout)
                }
            }
        }
    }
}

struct EventsCard: View {
    let events: [HostEvent]
    var limit = 6

    var body: some View {
        Card(title: "Recent events", symbol: "list.bullet.rectangle.fill", tint: Theme.orange) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(events.suffix(limit).reversed(), id: \.self) { event in
                    let info = RelayModel.describeEvent(event)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: info.symbol).font(.caption.weight(.bold)).foregroundStyle(info.color).frame(width: 14)
                        Text(info.text).font(.callout).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(RelayModel.relativeTime(event.at) ?? "").font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }
            }
        }
    }
}

// MARK: Footer

struct FooterView: View {
    @ObservedObject var model: RelayModel
    var showWindow: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
                .toggleStyle(.checkbox).font(.callout)
            Spacer()
            Button { ShareApp.show() } label: { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(PillButton(color: Theme.blue)).help("Share with a friend")
            Button { AboutWindow.show() } label: { Image(systemName: "info.circle") }
                .buttonStyle(PillButton(color: Theme.purple)).help("About WhatsApp Relay UI")
            if let showWindow {
                Button { showWindow() } label: { Image(systemName: "macwindow") }
                    .buttonStyle(PillButton(color: Theme.slate)).help("Open in a window")
            }
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .buttonStyle(PillButton(color: Theme.slate)).help("Quit the menu bar app (the service keeps running)")
        }
    }
}

// MARK: Screens

/// Dropdown from the menu bar icon.
struct MenuContent: View {
    @ObservedObject var model: RelayModel
    var openWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HeaderView(model: model)
            ConnectionCard(model: model, showQR: openWindow)
            if model.serviceError == nil {
                LastMessageCard(message: model.status?.lastMessage)
            }
            if let events = model.status?.events, !events.isEmpty {
                EventsCard(events: events, limit: 4)
            }
            FooterView(model: model, showWindow: openWindow)
        }
        .padding(14)
        .frame(width: 400)
    }
}

/// Standalone window: shown on login when broken, and for QR linking.
struct MainWindowView: View {
    @ObservedObject var model: RelayModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HeaderView(model: model)
                if model.status?.qr != nil || (model.linking && model.status?.status != "connected") {
                    LinkCard(model: model)
                }
                ConnectionCard(model: model, showQR: {})
                if model.serviceError == nil && model.status?.qr == nil {
                    LastMessageCard(message: model.status?.lastMessage)
                }
                if let events = model.status?.events, !events.isEmpty {
                    EventsCard(events: events, limit: 10)
                }
                FooterView(model: model)
            }
            .padding(18)
        }
        .frame(width: 460)
        .frame(minHeight: 420, idealHeight: 640)
    }
}
