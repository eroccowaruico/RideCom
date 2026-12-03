import SwiftUI
import RTC

/// One card per route with label and value rows, then one row per observed path.
struct DiagnosticsNetworkView: View {
    @Bindable var viewModel: IntercomViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var report: RTCNetworkDiagnostics? {
        viewModel.isCurrentCallSelected ? viewModel.networkDiagnostics : nil
    }

    var routeMetrics: RouteMetrics? {
        viewModel.isCurrentCallSelected ? viewModel.lastRouteMetrics : nil
    }

    var connectionFailure: InternetTransportFailure? {
        viewModel.isCurrentCallSelected ? viewModel.internetTransportFailure : nil
    }

    var audioRouteChanges: [String: AudioRouteChange] {
        guard viewModel.isCurrentCallSelected else { return [:] }
        return viewModel.peerAudioReceipts.compactMapValues(\.routeChange)
    }

    var peerAuthenticationChanges: [String: PeerAuthenticationObservation] {
        viewModel.isCurrentCallSelected ? viewModel.callNetworkObservations.peerAuthentication : [:]
    }

    var body: some View {
        let report = self.report
        let changes = audioRouteChanges
        let peerChanges = peerAuthenticationChanges
        VStack(alignment: .leading, spacing: AppSpacing.large) {
            Text(verbatim: summaryText)
                .accessibilityIdentifier("networkDiagnosticsSummary")
            if let report {
                DiagnosticsValueRow(
                    "Session event drops", value: drops(report.eventDrops.overflow, report.eventDrops.expired),
                                    warns: report.eventDrops.expired > 0 || report.eventDrops.overflow > 0)
            }
            ForEach(RouteKind.allCases, id: \.rawValue) { kind in
                routeCard(kind, report: report)
            }
            if !peerChanges.isEmpty { peerAuthenticationCard(peerChanges) }
            pathsCard(report)
            if !changes.isEmpty { audioRouteChangesCard(changes) }
            Text(
                """
                RTT measures this device's ICE connection, not audio delay. Event drops occur inside this \
                device. Paths show the last authenticated reception, not guaranteed reachability.
                """
            )
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    var summaryText: String {
        let showingCurrentCall = viewModel.isCurrentCallSelected && viewModel.hasAnyActiveGroupConnection
        if showingCurrentCall || report != nil || connectionFailure != nil {
            return "Network diagnostics"
        }
        return "Not measured. Connect to a group to collect network diagnostics."
    }

    private func updated(_ report: RTCNetworkDiagnostics?) -> String? {
        guard let report else { return nil }
        let age = max(0, Date().timeIntervalSince1970 - report.generatedAt)
        return "Updated \(Int(age)) s ago\(age > 15 ? " · Stale" : "")"
    }

    private func drops(_ overflow: Int, _ expired: Int) -> String { "Overflow \(overflow) · Expired \(expired)" }

    private func routeCard(_ kind: RouteKind, report: RTCNetworkDiagnostics?) -> some View {
        let route = report?.routes.first { $0.route == kind }
        let cardID = kind == .webRTC ? "diagnosticsNetworkInternet" : "diagnosticsNetworkLocal"
        let observedPeers = report?.observedPeerCount(on: kind).map(String.init) ?? "Not measured"
        let metrics = routeMetrics.flatMap { $0.route == kind ? $0 : nil }
        let loss =
            (metrics?.packetLoss ?? route?.statistics.packetLoss).map { String(format: "%.1f%%", $0 * 100) }
            ?? "Not measured"
        let jitter = metrics?.jitter.map { String(format: "%.0f ms", $0 * 1000) } ?? "Not measured"
        return GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.small) {
                if kind == .webRTC, let failure = connectionFailure { connectionFailureRow(failure) }
                DiagnosticsValueRow("Availability", value: availability(for: kind),
                    detail: availabilityChangeTime(for: kind).map {
                        "Change observed \($0.formatted(date: .omitted, time: .standard))"
                    })
                    .accessibilityIdentifier("\(cardID)Availability")
                DiagnosticsValueRow("Observed peers", value: observedPeers)
                    .accessibilityIdentifier("\(cardID)ObservedPeers")
                DiagnosticsValueRow(
                    "RTT",
                    value: route?.statistics.roundTripTime.map { String(format: "%.0f ms", $0 * 1000) }
                        ?? "Not measured")
                DiagnosticsValueRow("Loss", value: loss)
                DiagnosticsValueRow("Jitter", value: jitter)
                DiagnosticsValueRow(
                    "Send queue", value: route?.statistics.bufferedBytes.map { "\($0) B" } ?? "Not measured")
                if let route {
                    let names = route.eventDrops.keys.sorted()
                    if names.isEmpty { DiagnosticsValueRow("Event drops", value: "Not measured") }
                    ForEach(names, id: \.self) { name in
                        if let value = route.eventDrops[name] {
                            DiagnosticsValueRow(names.count == 1 ? "Event drops" : "Event drops (\(name))",
                                value: drops(value.overflow, value.expired),
                                warns: value.expired > 0 || value.overflow > 0)
                        }
                    }
                    if route.statistics.roundTripTime == nil && route.statistics.bufferedBytes == nil {
                        Text(route.statistics.unavailableReason).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    DiagnosticsValueRow("Event drops", value: "Not measured")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            DiagnosticsCardHeader(kind == .webRTC ? "Internet" : "Local", trailing: updated(report))
        }
        .accessibilityIdentifier(cardID)
    }

    private func connectionFailureRow(_ failure: InternetTransportFailure) -> some View {
        let time = failure.observedAt.formatted(date: .omitted, time: .standard)
        return DiagnosticsValueRow("Connection failure", value: failure.diagnosticDetail,
            detail: "Observed \(time)", warns: true)
            .accessibilityIdentifier("diagnosticsNetworkInternetFailure")
    }

    func availability(for kind: RouteKind) -> String {
        guard viewModel.isCurrentCallSelected,
              let available = viewModel.callNetworkObservations.routeAvailability?.routes
        else { return "Not measured" }
        return available.contains(kind) ? "Available" : "Unavailable"
    }

    func availabilityChangeTime(for kind: RouteKind) -> Date? {
        viewModel.isCurrentCallSelected ? viewModel.callNetworkObservations.routeAvailability?.changedAt[kind] : nil
    }

    private func peerAuthenticationCard(_ changes: [String: PeerAuthenticationObservation]) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.small) {
                ForEach(changes.sorted { $0.key < $1.key }, id: \.key) { peerID, change in
                    let time = change.observedAt.formatted(date: .omitted, time: .standard)
                    DiagnosticsValueRow(peerName(peerID), value: authenticationLabel(change.state),
                        detail: "Observed \(time)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            DiagnosticsCardHeader("Peer authentication changes", trailing: nil)
        }
        .accessibilityIdentifier("diagnosticsPeerAuthenticationChanges")
    }

    private func authenticationLabel(_ state: PeerAuthenticationObservation.State) -> String {
        switch state {
        case .authenticated: "Authenticated"
        case .noLongerAuthenticated: "No longer authenticated"
        case .authenticatedAgain: "Authenticated again"
        }
    }

    /// The last authenticated reception per peer: who, how, and the hops as short ids.
    private func pathsCard(_ report: RTCNetworkDiagnostics?) -> some View {
        let peers = report?.peers ?? []
        return GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.small) {
                if peers.isEmpty { Text("Not measured").foregroundStyle(.secondary) }
                ForEach(peers, id: \.peerID) { peer in
                    let age = max(0, Date().timeIntervalSince1970 - peer.observedAt)
                    let name = peerName(peer.peerID.rawValue)
                    let route = routeName(peer.route)
                    let topology = peer.path.count > 2 ? "Relayed" : "Direct group path"
                    let arrow = dynamicTypeSize.isAccessibilitySize ? "\n↓\n" : " → "
                    let hops = peer.path.map { String($0.rawValue.prefix(8)) }.joined(separator: arrow)
                    VStack(alignment: .leading, spacing: AppSpacing.extraSmall) {
                        Text(verbatim: name).font(.subheadline.bold())
                        Text(verbatim: "\(route) · \(topology)").font(.subheadline)
                        Text(verbatim: hops).font(.caption.monospaced())
                        Text(verbatim: "Last received \(Int(age)) s ago\(age > 15 ? " · Stale" : "")")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    if peer.peerID != peers.last?.peerID { Divider() }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            DiagnosticsCardHeader("Paths", trailing: nil)
        }
        .accessibilityIdentifier("diagnosticsNetworkPaths")
    }

    private func audioRouteChangesCard(_ changes: [String: AudioRouteChange]) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.small) {
                ForEach(changes.sorted { $0.key < $1.key }, id: \.key) { peerID, change in
                    let routes = "\(routeName(change.previousRoute)) → \(routeName(change.currentRoute))"
                    let time = Date(timeIntervalSince1970: change.observedAt).formatted(date: .omitted, time: .standard)
                    DiagnosticsValueRow(peerName(peerID), value: routes, detail: "Observed \(time)")
                }
                Text(verbatim: "Audio can arrive over both routes. Times are recorded on receipt.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            DiagnosticsCardHeader("Audio route changes", trailing: nil)
        }
        .accessibilityIdentifier("diagnosticsAudioRouteChanges")
    }

    private func peerName(_ peerID: String) -> String {
        viewModel.selectedGroup?.members.first { $0.id == peerID }?.resolvedDisplayName
            ?? String(peerID.prefix(8))
    }

    private func routeName(_ kind: RouteKind) -> String { kind == .webRTC ? "Internet" : "Local" }
}

extension RTCNetworkDiagnostics {
    /// Count the last observed path of each peer on this route in the same report as Paths.
    func observedPeerCount(on kind: RouteKind) -> Int? {
        let count = peers.lazy.filter { $0.route == kind }.count
        return count > 0 || routes.contains { $0.route == kind } ? count : nil
    }
}

/// A card heading with an optional trailing note, such as when the values were updated.
struct DiagnosticsCardHeader: View {
    let title: String
    let trailing: String?

    init(_ title: String, trailing: String?) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        if let trailing {
            let note = Text(verbatim: trailing).font(.subheadline).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.small) {
                    Text(verbatim: title).fixedSize()
                    Spacer(minLength: 0)
                    note.fixedSize()
                }
                VStack(alignment: .leading, spacing: AppSpacing.extraSmall) {
                    Text(verbatim: title)
                    note
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text(verbatim: title)
        }
    }
}

/// One label and its value, as the implementation reports it. A warning adds a symbol, not only a color.
struct DiagnosticsValueRow: View {
    let title: String
    let value: String
    var detail: String?
    var warns = false

    init(_ title: String, value: String, detail: String? = nil, warns: Bool = false) {
        self.title = title
        self.value = value
        self.detail = detail
        self.warns = warns
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.small) {
                Text(verbatim: title).fixedSize()
                Spacer(minLength: 0)
                valueLabel(alignment: .trailing)
                    .multilineTextAlignment(.trailing)
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: AppSpacing.extraSmall) {
                Text(verbatim: title)
                valueLabel(alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private func valueLabel(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: AppSpacing.extraExtraSmall) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.extraSmall) {
                if warns { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppColorPalette.warning) }
                Text(verbatim: value).monospacedDigit()
            }
            if let detail {
                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
