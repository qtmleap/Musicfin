import SwiftUI

/// プレイリストを作るシート。曲を指定すれば、その曲を入れた状態で作る。
struct CreatePlaylistSheet: View {
    var itemIDs: [String] = []
    var onCreated: (String) -> Void = { _ in }

    @Environment(LibraryStore.self) private var library
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var isNameFocused: Bool

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("プレイリスト名", text: $name)
                    .focused($isNameFocused)
                    .submitLabel(.done)
                    .onSubmit { create() }
                    .accessibilityIdentifier("playlist.create.name")
            }
            .navigationTitle("新規プレイリスト")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isSaving)
                        .accessibilityIdentifier("playlist.create.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("作成") { create() }
                            .disabled(trimmedName.isEmpty)
                            .accessibilityIdentifier("playlist.create.confirm")
                    }
                }
            }
            .alert("プレイリストを作成できませんでした", isPresented: showsError) {
                Button("閉じる", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents([.medium])
        // 送信中に引き下げて閉じると、作られたのかどうかが分からなくなる。
        .interactiveDismissDisabled(isSaving)
        .onAppear { isNameFocused = true }
    }

    private var showsError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func create() {
        let name = trimmedName
        guard !name.isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let id = try await library.createPlaylist(name: name, itemIDs: itemIDs)
                toastCenter?.showSuccess(String(localized: "プレイリストを作成しました"), systemImage: "music.note.list")
                onCreated(id)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = library.playlistErrorMessage ?? error.localizedDescription
                library.playlistErrorMessage = nil
            }
        }
    }
}
