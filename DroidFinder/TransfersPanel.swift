import AppKit
import SwiftUI

struct TransfersPanel: View {
    @EnvironmentObject var transfers: TransferManager

    var body: some View {
        let o = transfers.overall
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(transfers.hasActive ? "Copying \(transfers.active.count) item\(transfers.active.count == 1 ? "" : "s")" : "Transfers")
                    .font(.headline)
                Spacer()
                if transfers.hasActive {
                    Text("\(Fmt.size(o.done)) of \(Fmt.size(o.total))" +
                         (o.speed > 0 ? " — \(Fmt.size(Int64(o.speed)))/s, \(Fmt.eta(Double(max(0, o.total - o.done)) / o.speed)) left" : ""))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Button("Cancel All") { transfers.cancelAll() }.controlSize(.small)
                } else {
                    Button("Clear") { transfers.clearFinished() }.controlSize(.small)
                }
                Button { transfers.panelVisible = false } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).help("Hide")
            }
            ProgressView(value: o.total > 0 ? min(1, Double(o.done) / Double(o.total)) : (transfers.hasActive ? 0 : 1))
                .progressViewStyle(.linear)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(transfers.transfers.reversed()) { t in
                        TransferRow(transfer: t)
                    }
                }
            }
            .frame(maxHeight: 150)
        }
        .padding(10)
        .background(.bar)
    }
}

struct TransferRow: View {
    @ObservedObject var transfer: Transfer
    @EnvironmentObject var transfers: TransferManager

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: transfer.direction == .toMac ? "arrow.down.to.line"
                  : transfer.direction == .toPhone ? "arrow.up.to.line" : "arrow.left.arrow.right")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(transfer.name).lineLimit(1).truncationMode(.middle)
                    if !transfer.protocolName.isEmpty {
                        Text(transfer.protocolName).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 4).overlay(Capsule().stroke(.tertiary))
                    }
                    Spacer()
                    Text(detail).font(.caption).monospacedDigit().foregroundStyle(detailColor)
                        .lineLimit(1)
                }
                ProgressView(value: transfer.fraction).progressViewStyle(.linear).controlSize(.small)
            }
            if transfer.state.isFinished {
                if transfer.state == .done, transfer.direction == .toMac {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: transfer.finalPath)])
                    } label: { Image(systemName: "magnifyingglass.circle.fill") }
                        .buttonStyle(.borderless).help("Show in Finder")
                } else {
                    Image(systemName: icon).foregroundStyle(detailColor)
                }
            } else {
                Button { transfers.cancel(transfer) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Cancel")
            }
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        switch transfer.state {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "slash.circle"
        default: return "circle"
        }
    }

    private var detailColor: Color {
        if case .failed = transfer.state { return .red }
        return .secondary
    }

    private var detail: String {
        switch transfer.state {
        case .queued: return "Waiting…"
        case .running:
            var s = "\(Fmt.size(transfer.transferredBytes)) of \(Fmt.size(transfer.totalBytes))"
            if transfer.speed > 0 { s += " — \(Fmt.size(Int64(transfer.speed)))/s, \(Fmt.eta(transfer.eta)) left" }
            return s
        case .done: return "\(Fmt.size(transfer.totalBytes)) — done"
        case .failed(let m): return m
        case .cancelled: return "Cancelled"
        }
    }
}
