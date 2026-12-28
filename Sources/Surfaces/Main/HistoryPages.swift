import SwiftUI

/// The History switch sits above each reader, independent of the Timeline tree.
struct HistoryPages: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var navigation: MainWindowModel
    let settings: SettingsModel
    var timelineScrolls = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Tokens.Space.l) {
                Text("History")
                    .font(Tokens.Typography.title)
                    .accessibilityAddTraits(.isHeader)
                HistorySegmentedPicker(label: "History view", options: HistoryPage.allCases,
                                       selection: Binding(get: { navigation.historyPage },
                                                          set: { navigation.showHistory($0) }),
                                       title: { $0.rawValue })
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.m)
            Divider()
            switch navigation.historyPage {
            case .timeline:
                HistoryWorkspace(store: store, navigation: navigation, settings: settings,
                                 scrolls: timelineScrolls)
                    .onAppear {
                        store.setReviewVisible(true)
                        revealPickedSessionAfterMount()
                    }
                    .onDisappear { store.setReviewVisible(false) }
            case .projects:
                ProjectHistoryView(store: store, openSession: navigation.showProjectSession)
            case .agents:
                AgentHistoryView(store: store, scope: Binding(
                    get: { navigation.agentHistoryScope },
                    set: { navigation.showAgentHistory(scope: $0) }),
                    openSettings: { navigation.openSettings(section: .aiAgents) })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StoryStyle.canvas)
    }

    private func revealPickedSessionAfterMount() {
        guard let pick = navigation.historySession, !navigation.hasPendingHistorySearchFocus else { return }
        let request = navigation.historyScrollRequest
        DispatchQueue.main.async {
            guard navigation.workspace == .history, navigation.historyPage == .timeline,
                  navigation.historySession == pick, navigation.historyScrollRequest == request,
                  !navigation.hasPendingHistorySearchFocus else { return }
            navigation.revealHistory(target: pick.scrollID, focus: nil)
        }
    }
}
