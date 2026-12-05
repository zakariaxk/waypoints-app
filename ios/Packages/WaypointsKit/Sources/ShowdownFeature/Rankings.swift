import Core
import DesignSystem
import SwiftUI

// MARK: F5

struct RankingsView: View {
    let env: AppEnvironment
    @State var cls: ShowdownClass
    @State private var period: RankingPeriod = .week
    @State private var list: [(rank: Int, contender: ShowdownContender)] = []
    @State private var me: UserID?
    @State private var loading = true
    @State private var failed = false
    @State private var reload = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SegmentedSwitch(selection: $period, options: [(.week, "This week"), (.allTime, "All time")], bundle: .module).padding(.horizontal, Space.margin)
                HStack(spacing: Space.s8) {
                    ForEach(ShowdownClass.allCases, id: \.self) { c in Chip(c.title, bundle: .module, isSelected: cls == c) { cls = c } }
                }
                .padding(Space.margin)
                let mine = list.filter { $0.contender.owner.userID == me }
                if !mine.isEmpty {
                    SectionLabel("Yours", bundle: .module)
                    ForEach(mine, id: \.contender.car.id) { row($0.rank, $0.contender) }
                    SectionLabel("All", bundle: .module)
                }
                ForEach(list, id: \.contender.car.id) { row($0.rank, $0.contender) }
                if list.isEmpty {
                    if loading {
                        SkeletonRow()
                    } else if failed {
                        ErrorState(Text("Couldn't load the rankings. Check your connection and try again.", bundle: .module)) { reload += 1 }
                            .padding(.horizontal, Space.margin)
                    } else {
                        Text("No cars are ranked here yet.", bundle: .module)
                            .typeStyle(.body).foregroundStyle(Color.dust).padding(.horizontal, Space.margin)
                    }
                }
            }
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle(Text("Rankings", bundle: .module))
        .task(id: "\(cls)\(period)\(reload)") {
            loading = true
            me = await env.auth.currentSession()?.userID
            let found = try? await env.showdown.rankings(in: cls, period: period, limit: 50)
            guard !Task.isCancelled else { return }
            // SAFE-3: cars and owners the user reported stay hidden for them.
            let hidden = (try? await env.safety.reportedTargets()) ?? []
            list = Showdown.ranked(found ?? [], hiding: hidden)
            failed = found == nil
            loading = false
        }
    }

    private func row(_ rank: Int, _ c: ShowdownContender) -> some View {
        Button { env.router.open(.car(c.car.id)) } label: {
            Row(Text(verbatim: c.car.shortLabel), subtitle: Text(verbatim: "@\(c.owner.handle)"), leading: {
                HStack(spacing: Space.s8) {
                    Text(verbatim: "\(rank)").typeStyle(.readoutM).foregroundStyle(Color.chalk).frame(minWidth: Space.s24)
                    MediaView(url: c.photos.first.map { env.media.publicURL(bucket: .cars, path: $0.path) }, aspectRatio: 1,
                              cornerRadius: Radius.r6, label: Text(verbatim: c.car.shortLabel))
                        .frame(width: Size.hitTarget, height: Size.hitTarget)
                        .allowsHitTesting(false)
                }
            }, trailing: { Text(readout: c.entry.rating.formatted(.number), token: .readoutS)
                .accessibilityLabel(Text("\(c.entry.rating.formatted(.number)) rating", bundle: .module)) })
        }
        .buttonStyle(RowButtonStyle())
    }
}
