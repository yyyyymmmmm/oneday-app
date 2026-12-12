import OneDayDesign
import SwiftUI

struct MemoryEntriesPage: View {
    @Environment(AppState.self) private var appState
    let store: MemoriesStore
    @State private var search = ""
    @State private var creating = false

    var body: some View {
        List { MemoryEntriesSection(store: store, searchText: $search) }
            .settingsListLayout()
            .navigationTitle("长期记忆")
            .searchable(text: $search, prompt: Text("搜索记忆"))
            .refreshable { await store.load(appState: appState) }
            .toolbar {
                if store.loadState == .ready && store.pluginAvailable && store.profileName != nil {
                    Button {
                        store.clearProposeError()
                        creating = true
                    } label: {
                        Label("新建插件记忆", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $creating) {
                MemoryEntryEditorView(store: store, mode: .create)
            }
    }
}
