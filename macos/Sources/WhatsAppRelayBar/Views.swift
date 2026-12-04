import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

extension Health {
    var color: Color {
        switch self {
        case .healthy: return .green
        case .working: return .orange
        case .broken: return .red
        case .unknown: return .secondary
        }
    }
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
            Text("Could not render QR code").foregroundStyle(.red)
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

struct StatusHeader: View {
    @ObservedObject var model: RelayModel

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(model.health.color).frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.headline).font(.headline)
                if let user = model.status?.user, model.status?.status == "connected" {
                    Text("\(model.status?.userName ?? "Linked") · \(RelayModel.prettyUser(user))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }
}

struct DetailRows: View {
    @ObservedObject var model: RelayModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let since = RelayModel.relativeTime(model.status?.connectedAt) {
                row("Connected", since)
            }
            if let drop = model.status?.lastDisconnect, let label = drop.label, model.status?.status != "connected" {
                row("Last drop", "\(label) \(RelayModel.relativeTime(drop.at) ?? "")")
            }
            if let blocked = model.status?.blockedBy {
                row("Held by", blocked)
            }
            if let chats = model.status?.recentChatCount {
                row("Cached chats", "\(chats)")
            }
            if let error = model.serviceError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.actionMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            Text(value).textSelection(.enabled)
        }
    }
}

struct ActionButtons: View {
    @ObservedObject var model: RelayModel
    @State private var confirmDisconnect = false
    var showQR: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if model.serviceError != nil {
                    Button("Start service") { Task { await model.restartService() } }
                        .buttonStyle(.borderedProminent)
                } else if model.status?.hasCreds == false || model.status?.status == "not_linked" || model.status?.status == "awaiting_qr_scan" {
                    Button("Connect (QR)…") {
                        showQR()
                        Task { await model.connect() }
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Reconnect") { Task { await model.reconnect() } }
                }

                if model.status?.hasCreds == true {
                    Button("Disconnect…", role: .destructive) { confirmDisconnect = true }
                }
            }
            .disabled(model.busy)

            HStack {
                Button("Restart service") { Task { await model.restartService() } }
                Button("Open log") { model.openLog() }
            }
            .controlSize(.small)
            .disabled(model.busy)
        }
        .confirmationDialog(
            "Unlink this Mac from WhatsApp?",
            isPresented: $confirmDisconnect
        ) {
            Button("Unlink", role: .destructive) { Task { await model.disconnect() } }
        } message: {
            Text("Codex loses WhatsApp access until you scan a new QR code. The old session files are kept aside, not deleted.")
        }
    }
}

/// Last incoming message: proof that traffic is actually flowing.
struct LastMessageView: View {
    let message: LastMessage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Last message in").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let message {
                    Text([RelayModel.clockTime(message.at), RelayModel.relativeTime(message.at)].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let message {
                Text(message.isGroup ? "\(message.from) in \(message.chatName)" : message.from)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(message.preview)
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !message.live {
                    Text("From the cache. Nothing new has arrived since the service started.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("No incoming messages yet").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct EventList: View {
    let events: [HostEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(events.suffix(8).reversed(), id: \.self) { event in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(RelayModel.relativeTime(event.at) ?? event.at)
                        .foregroundStyle(.secondary)
                        .frame(width: 95, alignment: .leading)
                    Text(event.kind + (event.detail.map { " — \($0)" } ?? ""))
                        .lineLimit(2)
                }
                .font(.system(size: 10, design: .monospaced))
            }
        }
    }
}

/// Dropdown from the menu bar icon.
struct MenuContent: View {
    @ObservedObject var model: RelayModel
    var openWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatusHeader(model: model)
            DetailRows(model: model)
            if model.serviceError == nil {
                LastMessageView(message: model.status?.lastMessage)
            }
            Divider()
            ActionButtons(model: model, showQR: openWindow)
            Divider()
            if let events = model.status?.events, !events.isEmpty {
                Text("Recent events").font(.caption).foregroundStyle(.secondary)
                EventList(events: events)
                Divider()
            }
            HStack {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer()
                Button("Window") { openWindow() }.controlSize(.small)
                Button("Quit") { NSApp.terminate(nil) }.controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

/// Standalone window: shown on login when broken, and for QR linking.
struct MainWindowView: View {
    @ObservedObject var model: RelayModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StatusHeader(model: model)

            if let qr = model.status?.qr {
                VStack(spacing: 8) {
                    QRCodeView(payload: qr).frame(width: 280, height: 280)
                    Text("WhatsApp → Settings → Linked Devices → Link a Device")
                        .font(.callout)
                    if let expires = RelayModel.relativeTime(model.status?.qrExpiresAt) {
                        Text("Linking window closes \(expires)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
            } else if model.linking && model.status?.status != "connected" {
                ProgressView("Waiting for WhatsApp to issue a QR code…")
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if model.status?.status == "connected" {
                Label("WhatsApp is linked and Codex can use it.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }

            if model.serviceError == nil && model.status?.qr == nil {
                LastMessageView(message: model.status?.lastMessage)
            }
            DetailRows(model: model)
            ActionButtons(model: model, showQR: {})

            if let events = model.status?.events, !events.isEmpty {
                Divider()
                EventList(events: events)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
