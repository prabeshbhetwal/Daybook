import Foundation

/// Bridges `AgentActivityModel` into `SessionStore` so Daybook's existing
/// status surfaces (Menu Bar, Popover, Window underline, Story rail) can render
/// waiting and working agents without polling timers or hard-coded providers.
extension SessionStore {
    /// Connects the live or test `AgentActivityModel` to this store.
    /// When never attached (or when every adapter is disabled), all published
    /// agent activity arrays stay empty and existing tracking is unchanged.
    func attach(agentActivity model: AgentActivityModel) {
        self.agentActivity = model
        model.onStateChanged = { [weak self, weak model] in
            guard let self, let model else { return }
            // A newly archived run can change a finished day's story without
            // changing today's figures or the list of live agents.
            if self.agentTimelineArchiveRevision != model.archive.revision {
                self.agentTimelineArchiveRevision = model.archive.revision
                self.objectWillChange.send()
            }
            self.syncAgentActivityReadModels()
        }
        model.onOutsideEvidenceChanged = { [weak self] in
            self?.objectWillChange.send()
            self?.updateTicker()
        }
        syncAgentActivityReadModels()
        updateTicker()
    }

    func syncAgentActivityReadModels() {
        let hadLiveAgents = hasAgentActivitySurfaceContent
        defer {
            let needsTickerNow = hasAgentActivitySurfaceContent || hasBackgroundAgentTickerNeed
            if hadLiveAgents != hasAgentActivitySurfaceContent
                || (schedulesTicker && needsTickerNow && !hasScheduledTicker)
                || (schedulesTicker && !needsTickerNow && hasScheduledTicker) {
                updateTicker()
            }
        }
        guard let model = agentActivity else {
            if !agentAttentionItems.isEmpty { agentAttentionItems = [] }
            if !staleWaitingAgentProcesses.isEmpty { staleWaitingAgentProcesses = [] }
            if !agentWorkingItems.isEmpty { agentWorkingItems = [] }
            if agentTodayAccounting != .empty { agentTodayAccounting = .empty }
            return
        }
        noteAgentHosts(model)
        if agentAttentionItems != model.attentionItems {
            agentAttentionItems = model.attentionItems
        }
        pruneStaleWaitingAgentProcesses()
        if agentWorkingItems != model.workingItems {
            agentWorkingItems = model.workingItems
        }
        if agentTodayAccounting != model.todayAccounting {
            agentTodayAccounting = model.todayAccounting
        }
    }

    var agentWaitingCount: Int { agentAttentionItems.count }
    var agentWorkingCount: Int { agentWorkingItems.count }
    var hasAgentActivitySurfaceContent: Bool {
        !agentAttentionItems.isEmpty || !agentWorkingItems.isEmpty
    }

    /// True while T3 Code is connected or an outside-session agent run is open
    /// on an awake Mac, keeping the 1 Hz ticker alive even behind a screen lock.
    var hasBackgroundAgentTickerNeed: Bool {
        guard !machineSleeping, let model = agentActivity else { return false }
        return model.hasOpenOutsideAgentWork
            || model.isAdapterEnabled(AgentAdapterRegistry.t3CodeID)
    }

    /// Driven by Daybook's single 1 Hz ticker; runs staleness checks and daily
    /// retention pruning without adding any extra timer.
    func tickAgentActivity() {
        agentActivity?.tick(step: tick)
    }

    func handleAgentActivitySleepWake() {
        agentActivity?.handleSleepWake()
    }
}
