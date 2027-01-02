import SwiftUI

struct ToastBanner: Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
    let actionLabel: String?
    let onAction: (() -> Void)?

    static func == (lhs: ToastBanner, rhs: ToastBanner) -> Bool {
        lhs.id == rhs.id
    }
}

struct ToastBannerView: View {
    let toast: ToastBanner
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? Theme.danger : Theme.accent)
            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            if let label = toast.actionLabel, let action = toast.onAction {
                Button(label) {
                    action()
                    onDismiss()
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: .black.opacity(0.12), radius: 14, x: 0, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(toast.isError ? Theme.danger.opacity(0.35) : Theme.cardEdge, lineWidth: toast.isError ? 1 : 0.5)
        )
    }
}
