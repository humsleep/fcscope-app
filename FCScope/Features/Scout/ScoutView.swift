import SwiftUI

/**
 경기 전 상대 분석("상대 저격") — 상대 구단주명 하나로 언제 넣고 언제 먹히는지, 어디서 슛을 때리는지,
 누가 골을 넣는지를 한 화면에(docs/STRATEGY-2026-11.md Phase 1 #4).

 새 백엔드는 없다. 전적 화면이 쓰는 `/api/v1/user/:nick` 과 report·playstyle·players 를 그대로 쓴다.
 상대 조회는 넥슨 호출이 들므로 "분석" 버튼을 누를 때만 부르고, 캐시가 신선하면 네트워크 없이 그린다.
 */
@Observable
@MainActor
final class ScoutViewModel {
    let matchType: Int
    var overview: Loadable<UserOverview> = .idle
    var report: ReportResponse?
    var style: PlaystyleResponse?
    var players: PlayersResponse?
    /// 상세(리포트·성향·선수)를 받는 중 — 개요가 먼저 그려지고 나머지는 뒤따른다
    var detailsLoading = false
    /// 내 최근 상대(표기 그대로, 최신순) — 추천 칩. 내 전적 캐시에서만 읽는다(추가 호출 없음).
    var recentOpponents: [String] = []
    private var mine: UserOverview?
    /// 앞 조회가 늦게 끝나 다른 상대 화면을 덮어쓰지 않게
    private var current = UUID()

    init(matchType: Int = 50) { self.matchType = matchType }

    private var query: [String: String] { ["type": String(matchType)] }
    private func path(_ nick: String, _ suffix: String = "") -> String {
        "/api/v1/user/\(nick.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? nick)\(suffix)"
    }

    func loadMine(_ me: String?) async {
        guard let me, let hit: (value: UserOverview, isFresh: Bool) = await APIClient.shared.cachedValue(path(me), query: query) else { return }
        mine = hit.value
        var seen = Set<String>()
        recentOpponents = Array(hit.value.matches.compactMap { $0.forfeit ? nil : $0.opponent?.nickname }
            .filter { seen.insert($0.lowercased()).inserted }.prefix(8))
    }

    /// 내 최근 30경기 중 이 상대와의 맞대결(승·무·패). 없으면 nil.
    func headToHead(_ opp: String) -> (win: Int, draw: Int, lose: Int)? {
        let games = mine?.matches.filter { !$0.forfeit && $0.opponent?.nickname.caseInsensitiveCompare(opp) == .orderedSame } ?? []
        guard !games.isEmpty else { return nil }
        return (games.filter { $0.result == "승" }.count, games.filter { $0.result == "무" }.count, games.filter { $0.result == "패" }.count)
    }

    func scout(_ raw: String) async {
        guard let n = VersusViewModel.validate(raw) else { overview = .failed(ScoutError.invalid); return }
        if case .loading = overview { return }
        let token = UUID()
        current = token
        report = nil; style = nil; players = nil
        overview = .loading
        do {
            let o: UserOverview = try await fetch(path(n))
            guard current == token else { return }
            overview = .loaded(o)
        } catch {
            if current == token { overview = .failed(error) }
            return
        }
        detailsLoading = true
        async let r: ReportResponse? = try? await self.fetch(self.path(n, "/report"))
        async let s: PlaystyleResponse? = try? await self.fetch(self.path(n, "/playstyle"))
        async let p: PlayersResponse? = try? await self.fetch(self.path(n, "/players"))
        let (rr, ss, pp) = await (r, s, p)
        guard current == token else { return }
        report = rr; style = ss; players = pp
        detailsLoading = false
        Analytics.shared.track(.sectionView, ["section": "scout"])
    }

    private func fetch<T: Decodable>(_ p: String) async throws -> T {
        if let hit: (value: T, isFresh: Bool) = await APIClient.shared.cachedValue(p, query: query), hit.isFresh { return hit.value }
        return try await APIClient.shared.getAndCache(p, query: query, auth: false)
    }

    enum ScoutError: LocalizedError {
        case invalid
        var errorDescription: String? { "구단주명을 다시 확인해 주세요." }
    }

    // MARK: 분석 — 화면 문구의 재료(순수 함수)

    /// 가장 많이 넣는 시간대 / 가장 많이 먹히는 시간대. 골이 2개 미만이면 의미가 없어 nil.
    static func peakBands(_ bands: [TimeBand]) -> (attack: TimeBand?, leak: TimeBand?) {
        let attack = bands.max { $0.forGoals < $1.forGoals }.flatMap { $0.forGoals >= 2 ? $0 : nil }
        let leak = bands.max { $0.againstGoals < $1.againstGoals }.flatMap { $0.againstGoals >= 2 ? $0 : nil }
        return (attack, leak)
    }

    /// 경계할 선수 — 골 많은 순, 동률이면 경기당 골. 골 없는 선수는 뺀다.
    static func dangerPlayers(_ ps: [PlayerCard], limit: Int = 3) -> [PlayerCard] {
        Array(ps.filter { $0.goals > 0 }.sorted { ($0.goals, $0.goalsPerGame) > ($1.goals, $1.goalsPerGame) }.prefix(limit))
    }
}

struct ScoutView: View {
    @State private var vm = ScoutViewModel()
    @State private var input: String
    @State private var prefs = LocalPrefs.shared
    @FocusState private var focused: Bool
    @Environment(AppRouter.self) private var router
    private let initial: String?

    init(opponent: String? = nil) {
        _input = State(initialValue: opponent ?? "")
        initial = opponent
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                intro
                inputPanel
                result
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaPadding(.bottom, 24)
        .fcScreen()
        .navigationTitle("상대 분석")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await vm.loadMine(prefs.myNickname)
            if let o = initial, vm.overview.value == nil { await vm.scout(o) }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("다음 상대, 미리 읽고 들어가기").fcFont(22, weight: .bold).foregroundStyle(FC.ink)
            Text("상대 구단주명을 넣으면 공식경기 최근 30경기로 득점 시간대·약한 시간대·슛 위치·주 득점원을 보여 줘요.")
                .fcFont(13).foregroundStyle(FC.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var busy: Bool { vm.overview.isLoading }

    private var inputPanel: some View {
        Panel(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "scope").font(.system(size: 17, weight: .medium)).foregroundStyle(FC.muted)
                        TextField("상대 구단주명", text: $input)
                            .fcFont(16).foregroundStyle(FC.ink)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.go).focused($focused)
                            .onSubmit(go)
                    }
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .background(FC.surface2, in: RoundedRectangle(cornerRadius: Radius.control))
                    Button(action: go) {
                        if busy { ProgressView().controlSize(.small).tint(FC.brandInk) } else { Text("분석") }
                    }
                    .buttonStyle(BrandButtonStyle(compact: true))
                    .frame(minHeight: 44)
                    .disabled(busy || VersusViewModel.validate(input) == nil)
                }
                if !vm.recentOpponents.isEmpty, vm.overview.value == nil {
                    Text("최근 만난 상대").fcText(.caption).foregroundStyle(FC.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(vm.recentOpponents, id: \.self) { n in
                                Button { input = n; go() } label: {
                                    Text(n).fcFont(13, weight: .semibold).foregroundStyle(FC.ink)
                                        .padding(.horizontal, 12).frame(height: 32)
                                        .background(FC.surface2, in: Capsule())
                                        .tapTarget()
                                }
                                .buttonStyle(.plain)
                                .disabled(busy)
                            }
                        }
                    }
                }
            }
        }
    }

    private func go() {
        focused = false
        Haptic.light()
        Task { await vm.scout(input) }
    }

    @ViewBuilder private var result: some View {
        switch vm.overview {
        case .idle: EmptyView()
        case .loading: Skeleton(height: 220)
        case .failed(let e):
            let notFound = (e as? APIError)?.isUserNotFound == true
            let retry: (() -> Void)? = notFound ? nil : { go() }
            ErrorState(title: notFound ? "그런 구단주를 찾을 수 없어요" : "상대를 분석하지 못했어요",
                       message: e.localizedDescription, error: e, retry: retry)
        case .loaded(let o):
            if o.summary.played == 0 {
                Panel { Text("최근 공식경기 기록이 없어 분석할 수 없어요.").fcFont(14).foregroundStyle(FC.muted) }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    summaryPanel(o)
                    if let r = vm.report?.report { timingPanel(r) }
                    if let s = vm.style { stylePanel(s) }
                    if let p = vm.players { dangerPanel(p) }
                    if vm.detailsLoading { Skeleton(height: 160) }
                    Button { router.push(.user(o.profile.nickname)) } label: {
                        HStack { Text("\(o.profile.nickname) 전적 전체 보기"); Spacer(); Image(systemName: "chevron.right") }
                            .fcFont(14, weight: .semibold).foregroundStyle(FC.tint)
                    }
                    .buttonStyle(.plain).padding(.horizontal, 4)
                }
            }
        }
    }

    // MARK: 요약 — 폼·승률·맞대결

    private func summaryPanel(_ o: UserOverview) -> some View {
        Panel(highlight: FC.lose.opacity(0.35)) {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("상대 · \(o.profile.nickname)", color: FC.lose)
                HStack(alignment: .lastTextBaseline, spacing: 20) {
                    stat("최근 \(o.summary.played)경기 승률", "\(o.summary.winRate)%")
                    stat("경기당 득점", String(format: "%.1f", Double(o.perf.goalsFor ?? o.summary.goalsFor) / Double(max(1, o.perf.normalPlayed ?? o.summary.played))))
                    stat("경기당 실점", String(format: "%.1f", Double(o.perf.goalsAgainst ?? o.summary.goalsAgainst) / Double(max(1, o.perf.normalPlayed ?? o.summary.played))))
                }
                // 최근 10경기(왼쪽 최신)
                HStack(spacing: 4) {
                    ForEach(o.matches.prefix(10)) { m in ResultBadge(result: m.result, size: 24) }
                }
                Text(o.streak.text).fcFont(13).foregroundStyle(FC.ink)
                if let h = vm.headToHead(o.profile.nickname) {
                    Text("나와의 최근 맞대결 \(h.win)승 \(h.draw)무 \(h.lose)패").fcFont(13, weight: .semibold).foregroundStyle(FC.tint)
                }
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).fcText(.meta).foregroundStyle(FC.muted)
            Text(value).fcScoreboard(22).foregroundStyle(FC.ink)
        }
    }

    // MARK: 시간대·득점 루트

    private func timingPanel(_ r: MatchReport) -> some View {
        let peak = ScoutViewModel.peakBands(r.timeBands)
        let routes = r.shotTypes.filter { $0.tries > 0 }.sorted { $0.goals > $1.goals }
        return Panel {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("언제 · 어떻게 넣나")
                if let a = peak.attack {
                    tip("exclamationmark.triangle.fill", FC.lose, "\(a.label)분에 가장 많이 넣어요 (\(a.forGoals)골). 이 시간엔 수비를 단단히.")
                }
                if let l = peak.leak {
                    tip("scope", FC.win, "\(l.label)분에 가장 많이 먹혀요 (\(l.againstGoals)실점). 이때 몰아치세요.")
                }
                if peak.attack == nil, peak.leak == nil {
                    Text("시간대별 골이 적어 뚜렷한 패턴이 없어요.").fcFont(13).foregroundStyle(FC.muted)
                }
                if !routes.isEmpty {
                    Text("슛 종류별 결정력").fcText(.caption).foregroundStyle(FC.muted).padding(.top, 4)
                    ForEach(routes.prefix(4)) { s in
                        HStack {
                            Text(s.label).fcFont(13).foregroundStyle(FC.ink).frame(width: 90, alignment: .leading)
                            RatioBar(ratio: CGFloat(s.goals) / CGFloat(max(1, s.tries)), color: FC.lose, height: 8)
                            Text("\(s.goals)/\(s.tries)").fcScoreboard(12).foregroundStyle(FC.muted).frame(width: 50, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private func tip(_ icon: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).frame(width: 18)
            Text(text).fcFont(14).foregroundStyle(FC.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 성향·슛맵

    private func stylePanel(_ p: PlaystyleResponse) -> some View {
        let r = p.result
        return Panel {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("플레이 유형 · 공략 포인트")
                Text(r.archetype.name).fcFont(20, weight: .bold).foregroundStyle(FC.ink)
                Text(r.archetype.tagline).fcFont(13).foregroundStyle(FC.muted)
                HStack(alignment: .top, spacing: 6) { Text("조심").fcFont(12, weight: .bold).foregroundStyle(FC.lose); Text(r.archetype.baseStrength).fcFont(13).foregroundStyle(FC.ink) }
                HStack(alignment: .top, spacing: 6) { Text("노려").fcFont(12, weight: .bold).foregroundStyle(FC.win); Text(r.archetype.baseWeakness).fcFont(13).foregroundStyle(FC.ink) }
                if !p.shots.isEmpty {
                    Text("상대 슛 위치 · 최근 \(p.shots.count)개").fcText(.caption).foregroundStyle(FC.muted).padding(.top, 4)
                    ShotMapView(mine: p.shots, theirs: [], myTone: FC.lose, theirTone: FC.muted)
                }
                Text("\(r.games)경기 기준 · 성향이지 실력 점수는 아니에요").fcFont(11).foregroundStyle(FC.muted)
            }
        }
    }

    // MARK: 경계할 선수

    @ViewBuilder private func dangerPanel(_ p: PlayersResponse) -> some View {
        let top = ScoutViewModel.dangerPlayers(p.players)
        if !top.isEmpty {
            Panel {
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("경계할 선수")
                    ForEach(top) { c in
                        Button { router.push(.player(c.spId)) } label: {
                            HStack(spacing: 10) {
                                PlayerImage(spid: c.spId, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.name).fcFont(15, weight: .semibold).foregroundStyle(FC.ink).lineLimit(1)
                                    Text("\(c.positionLabel) · \(c.season) · \(c.games)경기").fcText(.meta).foregroundStyle(FC.muted).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("\(c.goals)골").fcScoreboard(16).foregroundStyle(FC.lose)
                                    Text(String(format: "경기당 %.2f", c.goalsPerGame)).fcText(.meta).foregroundStyle(FC.muted)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
