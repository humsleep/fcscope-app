import SwiftUI

/// 홈 "오늘의 피온" — 매일 열 이유를 한 화면에(docs/STRATEGY-2026-11.md Phase 1).
/// 내 폼·지난 방문 이후 새 경기·이번 주 성적·즐겨찾기 폼은 디스크 캐시로만 그린다(네트워크 0).
/// 네트워크는 /api/v1/home(급상승·데모)과 커뮤니티 목록 1장(인기 글)뿐이다.
struct TodayView: View {
    @Environment(AppRouter.self) private var router
    @State private var vm = HomeViewModel()
    @State private var prefs = LocalPrefs.shared
    /// 내 구단 공식경기 캐시 — 지난 방문 이후 새 경기·이번 주 성적의 재료
    @State private var mine: UserOverview?
    @State private var hot: [Post] = []
    @State private var league: [LeagueEntry] = []
    @State private var schedule: [ScheduleItem] = []
    @State private var nickInput = ""
    @State private var registering = false
    @State private var registerError: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if let nick = prefs.myNickname { myFormCard(nick) } else { registerCard }
                // 피온 일정(이벤트·쿠폰·갱신·점검) — 웹 어드민에서 등록. 없으면 카드 자체를 숨긴다
                if !schedule.isEmpty { ScheduleCard(items: schedule) }
                // 마지막 경기(슛맵·POTM·결과) — 홈을 매일 열 이유. 전적 화면과 같은 카드(UX 패널 2026-11 R1 P1)
                if prefs.myNickname != nil, let o = mine, let last = o.matches.first { LastMatchCard(m: last, me: o.profile.ouid) }
                if let w = mine?.week, w.games > 0, let nick = prefs.myNickname { weekCard(w, nick: nick) }
                if league.count >= 2 { leagueCard }
                if !prefs.favorites.isEmpty { favoritesSection }
                if let home = vm.state.value {
                    if let mover = home.mover { MoverCard(m: mover) }
                    AdSlot(placement: "home", format: .banner320x50).padding(.top, 8)  // 접기 슬롯 — 못 받으면 빈 회색 상자가 남던 것(R1)
                } else if vm.state.isLoading { Skeleton(height: 60) }
                let visibleHot = hot.filter { !prefs.isBlocked($0.authorId) }
                if !visibleHot.isEmpty {
                    HotBox(posts: Array(visibleHot.prefix(3)), open: { p in
                        CommunityPrefs.shared.markRead(p.id)
                        router.push(.post(p.id))
                    }, more: { router.tab = .community })
                }
            }
            .padding(16)
            // 스냅샷·캐시는 다른 화면(전적)에서 바뀐다 — 화면 밖에서 시작한 전환 애니메이션이 멈춘 채 남지 않게(QA 2R P2-3)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
        }
        .fcScreen()
        .fcTabHeader("오늘의 피온")
        .task { await vm.load() }
        .task { await loadHot() }
        .task { schedule = await ScheduleAPI.load() }
        .refreshable { await vm.refresh(); await loadHot(); await loadMine(); schedule = await ScheduleAPI.load() }
        // 전적을 보고 돌아오면 본 경기 표시가 바뀌므로 나타날 때마다 다시 읽는다(디스크 읽기 1회).
        .onAppear { Task { await loadMine() } }
        // 로그인 직후 계정의 구단주명이 늦게 채워지면(AuthManager.syncVerifiedClub) 그때 다시 읽는다
        .onChange(of: prefs.myNickname) { _, _ in Task { await loadMine() } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            // 제목 "오늘의 피온"은 탭 헤더에 있다 — 여기선 날짜만
            Text(Date.now.formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "ko_KR"))))
                .fcText(.caption, weight: .semibold).foregroundStyle(FC.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private func loadMine() async {
        league = await FriendLeague.cachedRows()
        guard let nick = prefs.myNickname else { mine = nil; return }
        let path = "/api/v1/user/\(nick.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? nick)"
        let hit: (value: UserOverview, isFresh: Bool)? = await APIClient.shared.cachedValue(path, query: ["type": "50"])
        mine = hit?.value
    }

    /// 인기 글은 전체 탭 1쪽 응답의 hot 에 실려 온다(구 서버는 nil → 섹션을 숨긴다). 실패해도 홈은 그대로.
    private func loadHot() async {
        hot = (try? await CommunityAPI.list(["page": "1"]))?.hot ?? []
    }

    /// 구단주명이 없으면 홈의 절반이 비어 보인다 — 다른 탭으로 보내지 않고 여기서 바로 입력받는다.
    /// 넥슨에서 확인된 이름(표기 그대로)만 저장하고 그 전적으로 보낸다. 없는 이름은 저장하지 않는다(온보딩과 같은 규칙).
    private var registerCard: some View {
        Panel(highlight: FC.brandSolid.opacity(0.35)) {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("내 구단 고정", color: FC.brandSolid)
                Text("구단주명만 넣으면 끝").fcFont(17, weight: .bold).foregroundStyle(FC.ink)
                Text("매일 여기서 내 폼·새 경기·이번 주 성적을 보여 드려요.").fcFont(13).foregroundStyle(FC.muted)
                HStack(spacing: 8) {
                    TextField("구단주명", text: $nickInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.go).onSubmit { Task { await registerMine() } }
                        .fcFont(16)
                        .padding(.horizontal, 14).frame(height: 46)
                        .background(FC.surface2, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    Button { Task { await registerMine() } } label: {
                        Group { if registering { ProgressView().tint(FC.brandInk) } else { Text("등록") } }
                            .fcFont(15, weight: .bold).foregroundStyle(FC.brandInk)
                            .frame(width: 72, height: 46)
                            .background(FC.brandSolid, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(registering || nickInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let registerError { Text(registerError).fcFont(13, weight: .semibold).foregroundStyle(FC.lose) }
            }
        }
    }

    private func registerMine() async {
        let n = nickInput.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !registering else { return }
        registering = true; registerError = nil
        defer { registering = false }
        struct ProfileOnly: Decodable { let profile: UserProfile }
        let enc = n.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? n
        let saved: String
        do {
            let r: ProfileOnly = try await APIClient.shared.get("/api/v1/user/\(enc)", query: ["stage": "profile"], auth: false)
            saved = r.profile.nickname.caseInsensitiveCompare(n) == .orderedSame ? r.profile.nickname : n
        } catch {
            if (error as? APIError)?.isUserNotFound == true { registerError = "그런 구단주명을 찾지 못했어요"; Haptic.light(); return }
            saved = n  // 넥슨 확인 불가(점검 등) — 입력 그대로 저장
        }
        prefs.myNickname = saved
        Haptic.success()
        router.openUser(saved)
    }

    private func myFormCard(_ nick: String) -> some View {
        Button { router.openUser(nick) } label: {
            Panel {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel("내 구단")
                        Text(nick).fcFont(18, weight: .bold).foregroundStyle(FC.ink)
                        if let s = prefs.snapshot(for: nick) {
                            HStack(spacing: 8) {
                                Text("승률 \(s.winRate)%").fcScoreboard(14).foregroundStyle(FC.ink)
                                if let p = s.prevWinRate, p != s.winRate {
                                    Text(s.winRate > p ? "▲\(s.winRate - p)%p" : "▼\(p - s.winRate)%p").fcScoreboard(12).foregroundStyle(s.winRate > p ? FC.win : FC.lose)
                                }
                                if s.streak >= 2 { Text("\(s.streak)연승").fcFont(12, weight: .bold).foregroundStyle(FC.gold) }
                                if s.streak <= -2 { Text("\(-s.streak)연패").fcFont(12, weight: .bold).foregroundStyle(FC.lose) }
                            }
                        } else {
                            Text("탭해서 최근 폼 확인").fcFont(13).foregroundStyle(FC.muted)
                        }
                        if let o = mine, let new = prefs.matchesSinceLastSeen(nick: nick, in: o.matches), !new.isEmpty {
                            // 30경기 창 안에서만 셀 수 있다 — 창을 넘으면 "30+"로 정직하게.
                            let count = new.count >= 30 ? "30+" : "\(new.count)"
                            let w = new.filter { $0.result == "승" }.count, d = new.filter { $0.result == "무" }.count, l = new.filter { $0.result == "패" }.count
                            // 무승부가 빠지면 "6개 · 3승 1패"처럼 합이 안 맞아 보인다 — 있을 때만 끼운다.
                            Text("지난 방문 이후 새 경기 \(count)개 · \(w)승\(d > 0 ? " \(d)무" : "") \(l)패").fcFont(12, weight: .semibold).foregroundStyle(FC.ink)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").fcFont(12).foregroundStyle(FC.muted)
                }
            }
        }
        .buttonStyle(.plain)
    }

    /// 이번 주 성적 — 주간 카드는 전적 화면에서 만든다(여기선 바로가기만).
    private func weekCard(_ w: WeeklyRecap, nick: String) -> some View {
        Button { router.openUser(nick) } label: {
            Panel(padding: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "calendar").fcFont(20).foregroundStyle(FC.brandSolid)
                    VStack(alignment: .leading, spacing: 3) {
                        SectionLabel("이번 주 · \(w.label)")
                        // 한 줄에 몰면 큰 글씨에서 "승률 4…"로 잘렸다 — 기록과 승률을 각자 한 줄로(RecordView 주간 카드와 같은 처리)
                        Text("\(w.win)승 \(w.draw)무 \(w.lose)패")
                            .fcFont(15, weight: .bold).foregroundStyle(w.winRate >= 50 ? FC.win : FC.lose)
                            .lineLimit(1).minimumScaleFactor(0.8)
                        Text("승률 \(w.winRate)%").fcFont(12).foregroundStyle(FC.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize { Text("주간 카드").fcFont(12, weight: .semibold).foregroundStyle(FC.tint) }
                    Image(systemName: "chevron.right").fcFont(12).foregroundStyle(FC.muted)
                }
            }
        }
        .buttonStyle(.plain)
    }

    /// 친구 리그 요약 — 내 순위 + 상위 3명. 캐시만으로 그린다.
    private var leagueCard: some View {
        Button { router.push(.league) } label: {
            Panel(padding: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        SectionLabel("친구 리그 · 최근 7일")
                        Spacer()
                        let ranked = league.filter(\.qualified)
                        if let i = ranked.firstIndex(where: \.isMe) {
                            Text("내 순위 \(i + 1)위 / \(ranked.count)명").fcFont(12, weight: .bold).foregroundStyle(FC.tint)
                        }
                        Image(systemName: "chevron.right").fcFont(12).foregroundStyle(FC.muted)
                    }
                    let top = league.filter(\.qualified).prefix(3)
                    if top.isEmpty {
                        Text("아직 3경기 이상 뛴 친구가 없어요. 눌러서 최신 기록을 받아 보세요.").fcFont(12).foregroundStyle(FC.muted)
                    } else {
                        HStack(spacing: 8) {
                            ForEach(Array(top.enumerated()), id: \.element.id) { i, r in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(i + 1)위  \(r.nick)").fcFont(13, weight: .semibold).foregroundStyle(r.isMe ? FC.tint : FC.ink).lineLimit(1)
                                    Text("\(r.winRate)%").fcScoreboard(13).foregroundStyle(FC.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("⭐ 즐겨찾기 구단주")
            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(prefs.favorites, id: \.self) { n in
                    Button { router.openUser(n) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(n).fcFont(14, weight: .semibold).foregroundStyle(FC.ink).lineLimit(1)
                            if let s = prefs.snapshot(for: n) {
                                HStack(spacing: 4) {
                                    Text("\(s.winRate)%").fcScoreboard(13).foregroundStyle(FC.ink)
                                    if let p = s.prevWinRate, p != s.winRate {
                                        Text(s.winRate > p ? "▲" : "▼").fcScoreboard(11).foregroundStyle(s.winRate > p ? FC.win : FC.lose)
                                    }
                                    if s.streak >= 2 { Text("\(s.streak)연승").fcFont(11, weight: .bold).foregroundStyle(FC.win) }
                                }
                            } else { Text("폼 미확인").fcFont(11).foregroundStyle(FC.muted) }
                        }
                        .padding(10).background(FC.surface2, in: RoundedRectangle(cornerRadius: Radius.control))
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}
