import AppKit
import SwiftUI

/// Debounced `[[task:...]]` / `[[inbox:...]]` wiki-link chips bar below the task notes editor.
struct TaskLinkedEntitiesChipsView: View {
    let notes: String
    let store: VitalStore
    let onOpenEntity: (String, String) -> Void

    private struct HydrationKey: Equatable {
        let online: Bool
        let notes: String
    }

    @State private var linkedEntities: [VitalWikiLinkResolver.EntityReference] = []

    var body: some View {
        Group {
            if !linkedEntities.isEmpty {
                VitalFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(linkedEntities, id: \.key) { ref in
                        let chip = store.resolvedEntityChip(kind: ref.kind, id: ref.id)
                        let resolvedTitle: String = {
                            if let title = chip?.title, !title.isEmpty {
                                return title
                            }
                            return "\(ref.kind == "task" ? "任务" : "收集") #\(ref.id.prefix(8))"
                        }()
                        let icon: String = {
                            if ref.kind == "task" {
                                return chip?.isDone == true ? "checkmark.circle.fill" : "circle"
                            }
                            return "doc.text"
                        }()
                        Button {
                            DocumentSaveCoordinator.commitActiveIME(resignFirstResponder: true)
                            onOpenEntity(ref.kind, ref.id)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: icon)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                                Text(resolvedTitle)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Theme.tertiary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Theme.selected, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(ref.kind == "task" ? "打开关联任务" : "打开关联收集条目")
                    }
                }
                .padding(.top, 2)
            }
        }
        .task(id: HydrationKey(online: store.online, notes: notes)) {
            if !notes.contains("[[") {
                if !linkedEntities.isEmpty {
                    linkedEntities = []
                }
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            let extracted = VitalWikiLinkResolver.extractEntities(from: notes)
            if extracted != linkedEntities {
                linkedEntities = extracted
            }
            if store.online && !extracted.isEmpty {
                store.hydrateEntityTitles(for: extracted.map { (kind: $0.kind, id: $0.id) })
            }
        }
    }
}
