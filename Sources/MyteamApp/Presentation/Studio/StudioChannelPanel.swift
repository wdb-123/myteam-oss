import SwiftUI
import MyteamCore

struct StudioChannelPanel: View {
    let studio: StudioSession
    @Binding var pane: ChannelDesk.Pane
    @Binding var edit: ChannelPlan?
    @Binding var confirm: ChannelPlan?

    var body: some View {
        ChannelDesk(visible: studio.store.activePage == .studio, campaign: studio.draft,
                    replies: studio.replies, campaigns: studio.store.business.campaigns ?? [],
                    review: studio.channelReview, save: studio.save,
                    activate: { item in studio.switchTo(item); studio.tab = .channels },
                    handoff: handoff, verify: { studio.editing = $0 }, ask: studio.askForChannels,
                    choose: { studio.tab = .send }, pane: $pane, edit: $edit, confirm: $confirm)
            .id(studio.draft.id)
    }

    private func handoff(_ plan: ChannelPlan, _ confirmed: UUID?) {
        studio.handoff(plan, confirmed, copyText: { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }, open: { url, movie in
            guard NSWorkspace.shared.open(url) else { throw ClientError("未能打开站点，请在记录中核实。") }
            if let movie { NSWorkspace.shared.activateFileViewerSelecting([movie]) }
        })
    }
}
