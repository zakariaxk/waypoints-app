import Core
import DesignSystem
import SwiftUI

/// KNW-2: guides for the viewer's cars first, then a search over every task.
struct GuidesScreen: View {
    let ctx: GuidesContext
    @State private var forYours: [Guide] = []
    @State private var query = ""
    @State private var results: [Guide] = []
    @State private var loaded = false

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Field("Search every task", text: $query,
                      prompt: "brake pads, downpipe, alignment", bundle: .module)
                    .padding(.horizontal, Space.margin)
                    .padding(.top, Space.s16)
                if searching {
                    if results.isEmpty {
                        Text("No guides match.", bundle: .module)
                            .typeStyle(.body).foregroundStyle(Color.dust).padding(Space.margin)
                    } else {
                        SectionLabel("RESULTS", bundle: .module)
                        guideRows(results)
                    }
                } else if !forYours.isEmpty {
                    SectionLabel("FOR YOUR CARS", bundle: .module)
                    guideRows(forYours)
                } else if loaded {
                    Text("Add a car to your garage and matching guides show up here, or search every task above.", bundle: .module)
                        .typeStyle(.body).foregroundStyle(Color.dust).padding(Space.margin)
                }
            }
            .padding(.bottom, Space.s48)
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle(Text("Guides", bundle: .module))
        .task { await loadForYours() }
        .task(id: query) { await search() }
    }

    private func guideRows(_ guides: [Guide]) -> some View {
        ForEach(guides) { guide in
            Button { ctx.env.router.open(.guide(guide.id)) } label: {
                Row(Text(verbatim: guide.task),
                    subtitle: Text(verbatim: "\(guide.vehicleLabel) · \(GuideLogic.timeLabel(guide))"),
                    trailing: { Disclosure() })
            }
            .buttonStyle(RowButtonStyle())
        }
    }

    private func loadForYours() async {
        defer { loaded = true }
        guard let me = await ctx.env.auth.currentSession()?.userID else { return }
        let cars = (try? await ctx.env.garage.cars(of: me)) ?? []
        var guides: [Guide] = []
        for make in Set(cars.map(\.make)) { guides += (try? await ctx.env.guides.guidesForMake(make)) ?? [] }
        forYours = GuideLogic.forCars(cars, guides: guides)
    }

    private func search() async {
        guard searching else { results = []; return }
        // Debounce: a backend ilike per keystroke hammers the API while typing.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        results = ((try? await ctx.env.guides.search(query)) ?? []).sorted(by: GuideLogic.byVotes)
    }
}
