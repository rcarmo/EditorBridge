#if os(macOS)
import EditorBridgeKit
import SwiftUI

struct SnapshotsDetailView: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HeaderView(title: "Snapshots", subtitle: "\(model.snapshots.count) captured")

            if model.snapshots.isEmpty {
                ContentUnavailableView("No Snapshots", systemImage: "clock.arrow.circlepath", description: Text("Capture a snapshot before applying document-wide edits."))
            } else {
                List(model.snapshots, id: \.id) { snapshot in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(snapshot.document.name ?? snapshot.document.appName)
                                .font(.headline)
                            Text(snapshot.id)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(snapshot.document.text.count) characters")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            model.restoreSnapshot(snapshot)
                        } label: {
                            Label("Restore", systemImage: "arrow.counterclockwise")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(24)
        .onAppear {
            model.refreshSnapshots()
        }
    }
}
#endif
