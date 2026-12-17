import SwiftUI

struct MatchReportView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let matchId: String
    let me: String?
    var fromRecord = false
    @State private var state: Loadable<MatchDetailResponse> = .idle
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            switch state {
            case .idle, .loading: VStack(spacing: 10) { Skeleton(height: 140); Skeleton(height: 260) }.padding(16)
            case .failed(let e): ErrorState(title: (e as? APIError)?.code == "not_found" ? "매치를 찾을 수 없어요" : "매치 정보를 불러올 수 없어요", message: e.localizedDescription, error: e, retry: { Task { await load() } })
            case .loaded(let m): content(m)
            }
        }
        .fcScreen().navigationTitle("매치 리포트").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    /// 끝난 경기는 불변 데이터 → 캐시가 있으면 네트워크를 아예 치지 않는다.
    private func load() async {
        let p = "/api/v1/match/\(matchId)"
        let q = me.map { ["me": $0] } ?? [:]
        if let hit: (value: MatchDetailResponse, isFresh: Bool) = await APIClient.shared.cachedValue(p, query: q) {
            state = .loaded(hit.value.maskedForCapture())
            Analytics.shared.track(.matchView, ["cached": true])
            // 로드 완료 햅틱은 제거 — 사용자 행동이 아닌 네트워크 타이밍에 울리는 진동은 의미가 없다(HIG).
            return
        }
        state = .loading
        do {
            let m: MatchDetailResponse = try await APIClient.shared.getAndCache(p, query: q, auth: false)
            state = .loaded(m.maskedForCapture())
            Analytics.shared.track(.matchView, ["cached": false])
        }
        catch { state = .failed(error) }
    }

    private func content(_ m: MatchDetailResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionLabel("\(m.matchTypeName.uppercased()) · \(m.matchDateLabel)")
            // 결과 히어로 + 바로 아래 공유 CTA(UX-AUDIT-GENZ #5). 매치 카드(1080×1920)는 원래 있었는데 진입점이 맨 아래라 안 보였다.
            MatchResultHero(m: m, onTapUser: { router.push(.user($0)) })
            let reasons = m.lossReasons
            if !reasons.isEmpty { lossPanel(reasons, advice: m.lossAdvice) }
            else if !m.winReasons.isEmpty { winPanel(m.winReasons, risk: m.winRisk) }  // 이긴 경기에도 원인(UX 패널 R4)
            ShareCardButton(match: m, label: m.me.result == "승" ? "이 경기 스토리로 자랑" : "이 경기 스토리로 공유", style: .hero)
            if let p = m.potm {
                Panel(padding: 12) {
                    HStack(spacing: 12) {
                        PlayerImage(spid: p.spId, size: 56, radius: 12)
                        VStack(alignment: .leading, spacing: 3) {
                            // "POTM"만으론 뜻을 몰랐고, 상대 선수인데 내 선수처럼 보였다(UX 패널 2026-11 R1) — 풀어 쓰고 편을 밝힌다
                            Text(p.side == m.me.nickname ? "경기 최우수 선수 · 우리 팀" : "경기 최우수 선수 · 상대 팀").fcFont(12, weight: .semibold).foregroundStyle(p.side == m.me.nickname ? FC.gold : FC.muted).lineLimit(1)
                            // 한 줄: 포지션 · 선수 — 구단주명 접두는 위 히어로에 이미 있어 뺐다(디자인 N7). 상대 선수면 그때만 밝힌다.
                            (Text("\(p.positionLabel) · ").foregroundStyle(FC.muted) + Text(p.name).foregroundStyle(FC.ink).bold())
                                .font(.fcFont(15, typeSize)).lineLimit(1).minimumScaleFactor(0.75)
                        }
                        Spacer()
                        Text(String(format: "%.1f", p.rating)).fcScoreboard(28).foregroundStyle(FC.gold)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("슛맵")
                // 범례: 왼쪽 = 나, 오른쪽 = 상대 — 위 히어로(나 왼쪽)와 같은 방향(유저 패널 C). 상대는 패배 빨강이 아니라 중립 muted(디자인 M9).
                HStack(spacing: 6) {
                    shotLegend(m.me, tone: FC.tint)
                    Spacer(minLength: 8)
                    if let o = m.opponent { shotLegend(o, tone: FC.muted) }
                }
                ShotMapView(mine: m.me.shots, theirs: m.opponent?.shots ?? [], myTone: FC.tint, theirTone: FC.muted)
                Text("왼쪽 골대 = 내가 공격 · 채운 점 골 · 빈 점 노골 · 금색 테두리 골대 맞힘 · 유효슛 = 골문 안으로 간 슛 · 점을 누르면 시간·선수").fcFont(11).foregroundStyle(FC.muted)
            }
            if let o = m.opponent {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("팀 스탯")
                    Panel(padding: 12) {
                        VStack(spacing: 8) {
                            // 숫자는 중립(ink) — 내 값을 강조색, 상대 값을 패배색으로 칠하면 "상대 = 나쁨"으로 읽혔다.
                            // 어느 쪽이 누구인지는 머리 줄로 밝힌다.
                            HStack {
                                Text(m.me.nickname).foregroundStyle(FC.tint).frame(width: 110, alignment: .leading)
                                Spacer()
                                Text(o.nickname).foregroundStyle(FC.muted).frame(width: 110, alignment: .trailing)
                            }
                            .fcFont(11, weight: .semibold).lineLimit(1)
                            stat("넥슨 평점 (선수 평균)", m.me.rating > 0 ? String(format: "%.1f", m.me.rating) : "-", o.rating > 0 ? String(format: "%.1f", o.rating) : "-")
                            stat("슛 (유효)", "\(m.me.stats.shots) (\(m.me.stats.effectiveShots))", "\(o.stats.shots) (\(o.stats.effectiveShots))")
                            stat("패스 성공률", m.me.stats.passRate.map { "\($0)%" } ?? "-", o.stats.passRate.map { "\($0)%" } ?? "-")
                            stat("드리블", "\(m.me.stats.dribble)", "\(o.stats.dribble)")
                            stat("태클 성공", "\(m.me.stats.tackleSuccess)/\(m.me.stats.tackleTry)", "\(o.stats.tackleSuccess)/\(o.stats.tackleTry)")
                            stat("코너킥", "\(m.me.stats.cornerKick)", "\(o.stats.cornerKick)")
                            stat("파울 (경고)", "\(m.me.stats.foul) (\(m.me.stats.yellowCards))", "\(o.stats.foul) (\(o.stats.yellowCards))")
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("선수별 넥슨 평점")
                // 선수마다 붙은 시즌 배지가 뭔지 몰랐다(UX 패널 R4~R6 P2)
                Text("이름 앞 배지는 선수 카드의 시즌이에요. 같은 선수도 시즌마다 능력치가 달라요.").fcFont(12).foregroundStyle(FC.muted)
                ratings(m.me)
                if let o = m.opponent { ratings(o) }
            }
            // 광고 — 리포트를 다 읽은 뒤 맨 끝, 작은 배너. 슛맵과 팀 스탯 사이 300×250 이 흐름을 끊었다(UX 패널 2026-11 R2 P1).
            AdSlot(placement: "match", format: .banner320x50).padding(.top, 8)
            HStack {
                // 전적 → 경기 → "전적으로"가 같은 전적을 또 쌓아 뒤로가기를 두 번 눌러야 했다.
                // 바로 앞 화면이 그 전적이면 뒤로 가고, 딥링크 등으로 들어왔을 때만 새로 연다.
                Button { if fromRecord { dismiss() } else { router.push(.user(m.me.nickname)) } } label: { Text("← \(m.me.nickname) 전적으로").fcFont(13).foregroundStyle(FC.muted).frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(.plain)
                Spacer()
                // 다시 만날 상대를 바로 읽어 두게(STRATEGY Phase 1 #4)
                if let o = m.opponent {
                    Button { router.push(.scout(o.nickname)) } label: { Text("\(o.nickname) 분석 →").fcFont(13, weight: .semibold).foregroundStyle(FC.tint).lineLimit(1).frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(.plain)
                }
            }
        }.padding(16)
    }

    /// 진 경기 "왜 졌을까" — 이 경기 기록에서 뽑은 1~2줄(`MatchDetailResponse.lossReasons`).
    private func winPanel(_ reasons: [String], risk: String?) -> some View {
        Panel(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel("이렇게 이겼어요", color: FC.win)
                ForEach(reasons, id: \.self) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("▸").fcScoreboard(12).foregroundStyle(FC.win)
                        Text(r).fcFont(14, weight: .semibold).foregroundStyle(FC.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let risk {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("▸").fcScoreboard(12).foregroundStyle(FC.lose)
                        Text(risk).fcFont(14).foregroundStyle(FC.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("이 경기 슛·유효슛·점유·최우수 선수로 본 진단이에요").fcText(.caption).foregroundStyle(FC.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func lossPanel(_ reasons: [String], advice: String?) -> some View {
        Panel(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel("왜 졌을까")
                ForEach(reasons, id: \.self) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("▸").fcScoreboard(12).foregroundStyle(FC.tint)
                        Text(r).fcFont(14, weight: .semibold).foregroundStyle(FC.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
                // 처방 한 줄 — 위 첫 근거에 맞춘 조언(유저 패널 3~5R A "원인 다음엔 뭘 하라는 건데")
                if let advice {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "lightbulb.fill").font(.system(size: 11)).foregroundStyle(FC.gold)
                        Text(advice).fcFont(13).foregroundStyle(FC.ink.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }
                Text("이 경기 슛·유효슛·슛 위치·점유·골 시간으로 본 진단이에요").fcText(.caption).foregroundStyle(FC.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func shotLegend(_ s: MatchSide, tone: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(tone).frame(width: 8, height: 8)
            Text("\(s.nickname) 슛 \(s.stats.shots)(유효 \(s.stats.effectiveShots))")
                .fcFont(12, weight: .medium).foregroundStyle(FC.ink).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
    private func stat(_ label: String, _ a: String, _ b: String) -> some View {
        HStack { Text(a).fcScoreboard(13, weight: .semibold).foregroundStyle(FC.ink).frame(width: 80, alignment: .leading); Spacer(); Text(label).fcFont(12).foregroundStyle(FC.muted); Spacer(); Text(b).fcScoreboard(13, weight: .semibold).foregroundStyle(FC.ink).frame(width: 80, alignment: .trailing) }
    }
    private func ratings(_ s: MatchSide) -> some View {
        Panel(padding: 10) {
            VStack(spacing: 6) {
                Text(s.nickname).fcFont(12, weight: .semibold).foregroundStyle(FC.muted).frame(maxWidth: .infinity, alignment: .leading)
                if s.players.isEmpty { Text("선수 기록 없음").fcFont(12).foregroundStyle(FC.muted) }
                ForEach(s.players) { p in
                    Button { router.push(.player(p.spId)) } label: {
                        HStack(spacing: 8) {
                            PlayerImage(spid: p.spId, size: 30, radius: 8)
                            Text(p.positionLabel).fcScoreboard(12, weight: .semibold).foregroundStyle(FC.muted).frame(width: 36, alignment: .leading)
                            SeasonBadge(spid: p.spId, season: "", height: 13)
                            (Text(p.name) + Text(p.goals > 0 ? " \(p.goals)골" : "").foregroundStyle(FC.ink) + Text(p.assists > 0 ? " \(p.assists)도움" : "").foregroundStyle(FC.muted)).font(.fcFont(13, typeSize)).foregroundStyle(FC.ink).lineLimit(1)
                            Spacer()
                            Text(String(format: "%.1f", p.rating)).fcScoreboard(13).foregroundStyle(p.rating >= 7.5 ? FC.win : p.rating < 6 ? FC.lose : FC.ink)  // 좋음 = 초록 하나(금색은 최우수 선수 전용, R3)
                        }
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

/// 슛맵 — 하프 피치(공격 방향 위), 좌표 0~1 정규화(범위 이탈 시 최대값 스케일). 점 탭 → 라벨.
/// 슛맵 — **양 팀을 하나의 전체 운동장**에 그린다.
///
/// 이전에는 팀마다 공격 진영(하프 코트)을 따로 그려 두 장이 나왔다. 실제 경기는 한 경기이고
/// 서로 반대 방향으로 공격하므로, 한 장에 합쳐야 "누가 어디서 쐈는지"가 한눈에 들어온다.
///
/// 넥슨 좌표계: `x` = **전체 운동장 길이 방향**(0 = 내 골라인, 1 = 상대 골라인), `y` = 좌우 폭(0~1).
/// 실측으로 확인했다 — 8:2 경기 슛 9개가 전부 `inPenalty=true` 인데 x 가 0.87~0.97 이었고,
/// `inPenalty=false` 인 슛은 x=0.824 로 페널티 박스 경계(1 − 16.5/105 = 0.843) 바로 밖이었다.
/// 예전 코드는 x·y 를 반대로 읽어 슛이 터치라인에 붙고 운동장이 90° 돌아간 것처럼 보였다.
///
/// 팀마다 **자기 공격 방향 기준**이므로, 한 화면에 놓으려면 한 팀을 180° 돌린다
/// (가로 반전 + 세로 반전). 가로만 뒤집으면 좌우가 거울처럼 어긋난다.
/// 내 슛은 **화면 왼쪽 골대 쪽**에 모인다(`meOnLeft`) — 히어로·범례·공유 카드의 "나 왼쪽"과 같은 방향.
struct ShotMapView: View {
    let mine: [Shot]
    let theirs: [Shot]
    let myTone: Color
    let theirTone: Color
    @State private var selected: Shot?
    @State private var selectedIsMine = true

    /// 실제 축구장 비율(105 × 68). 하프 코트를 세로로 그리던 때의 1.35 와 달리 가로로 길다.
    static let pitchRatio: CGFloat = 105.0 / 68.0

    var body: some View {
        let sx = Self.scale(mine + theirs, \.x), sy = Self.scale(mine + theirs, \.y)
        VStack(spacing: 6) {
            GeometryReader { g in
                ZStack {
                    Canvas { ctx, size in Self.drawPitch(ctx, size, ground: FC.turf, line: .white, lineWidth: 1.5, stripe: FC.turfStripe) }
                        .accessibilityHidden(true)
                    // 내 슛 — 왼쪽 골대를 공격(히어로의 "나 왼쪽"과 같은 쪽)
                    ForEach(mine) { s in
                        dot(s, tone: myTone, isMine: true)
                            .position(Self.point(s, sx: sx, sy: sy, mine: true, in: g.size))
                    }
                    // 상대 슛 — 오른쪽 골대를 공격
                    ForEach(theirs) { s in
                        dot(s, tone: theirTone, isMine: false)
                            .position(Self.point(s, sx: sx, sy: sy, mine: false, in: g.size))
                    }
                }
            }
            .aspectRatio(Self.pitchRatio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Radius.control))
            if let s = selected {
                Text("\(s.minute.map { "\($0)\' " } ?? "")\(s.player ?? "") — \(s.isGoal ? "골" : s.hitPost ? "골대" : "노골")\(s.inPenalty == true ? " · 박스 안" : "")")
                    .fcFont(12, weight: .semibold)
                    .foregroundStyle(selectedIsMine ? myTone : theirTone)
            }
        }
    }

    /// 넥슨이 0~1 로 줄 때도, 픽셀 좌표로 줄 때도 있어 최대값으로 정규화한다.
    static func scale(_ shots: [Shot], _ key: KeyPath<Shot, Double>) -> Double {
        let m = max(1, shots.map { abs($0[keyPath: key]) }.max() ?? 1)
        return m > 1.5 ? m : 1
    }

    /// 내 슛을 화면 왼쪽 골대 쪽에 모은다 — 헤더·범례·공유 카드가 모두 "나 왼쪽"이라 슛맵만 반대이던 것을 맞췄다.
    static let meOnLeft = true

    static func point(_ s: Shot, sx: Double, sy: Double, mine isMine: Bool, in size: CGSize) -> CGPoint {
        let length = CGFloat(min(1, max(0, s.x / sx)))     // 1 = 상대 골라인
        let width = CGFloat(min(1, max(0, s.y / sy)))      // 좌우
        // 왼쪽에 놓을 팀은 180° 회전(가로·세로 모두 반전) — 왼쪽 골대를 공격하게
        if isMine == meOnLeft {
            return CGPoint(x: (1 - length) * size.width, y: (1 - width) * size.height)
        }
        return CGPoint(x: length * size.width, y: width * size.height)
    }

    private func dot(_ s: Shot, tone: Color, isMine: Bool) -> some View {
        Circle()
            .strokeBorder(s.hitPost ? FC.gold : tone, lineWidth: 2)
            .background(Circle().fill(s.isGoal ? (s.hitPost ? FC.gold : tone) : Color.clear))
            .frame(width: s.isGoal ? 14 : 11, height: s.isGoal ? 14 : 11)
            // 11~14pt 점만 탭 영역이면 거의 안 눌린다 — 보이는 점은 그대로, 히트 영역만 28pt 원으로(.position 은 중심 기준).
            .frame(width: 28, height: 28)
            .contentShape(Circle())
            .onTapGesture {
                Haptic.light()
                if selected?.id == s.id && selectedIsMine == isMine { selected = nil }
                else { selected = s; selectedIsMine = isMine }
            }
            // 점은 탭 전용이라 VoiceOver 로는 슛 정보를 전혀 알 수 없었다 — 슛마다 낭독 요소를 준다.
            .accessibilityElement()
            .accessibilityLabel("\(isMine ? "내" : "상대") \(Self.describe(s))")
            .accessibilityAddTraits(.isButton)
    }

    /// 낭독용 슛 설명 — 예: "72분 손흥민 슛, 골, 박스 안"
    static func describe(_ s: Shot) -> String {
        "\(s.minute.map { "\($0)분 " } ?? "")\(s.player ?? "선수") 슛, \(s.isGoal ? "골" : s.hitPost ? "골대" : "노골")\(s.inPenalty == true ? ", 박스 안" : "")"
    }

    /// 가로로 긴 전체 운동장 — 양쪽 골대·페널티 박스, 가운데 하프라인과 센터서클.
    static func drawPitch(_ ctx: GraphicsContext, _ size: CGSize, ground: Color, line: Color, lineWidth: CGFloat = 1, stripe: Color? = nil) {
        var field = Path(); field.addRect(CGRect(origin: .zero, size: size))
        ctx.fill(field, with: .color(ground))
        if let stripe {
            // 잔디 깎은 줄무늬 — 세로 띠 10개 중 홀수 번째
            var bands = Path()
            let bw = size.width / 10
            for i in stride(from: 1, to: 10, by: 2) { bands.addRect(CGRect(x: CGFloat(i) * bw, y: 0, width: bw, height: size.height)) }
            ctx.fill(bands, with: .color(stripe))
        }

        let w = size.width, h = size.height
        var lines = Path()
        lines.addRect(CGRect(x: 1, y: 1, width: w - 2, height: h - 2))            // 터치라인
        lines.move(to: CGPoint(x: w / 2, y: 0))                                    // 하프라인
        lines.addLine(to: CGPoint(x: w / 2, y: h))
        let r = min(w, h) * 0.13
        lines.addEllipse(in: CGRect(x: w / 2 - r, y: h / 2 - r, width: r * 2, height: r * 2))  // 센터서클

        // 페널티 박스·골 에어리어 (실제 비율: 박스 16.5m 깊이 × 40.3m 폭)
        let boxDepth = w * 0.157, boxHeight = h * 0.593
        let areaDepth = w * 0.052, areaHeight = h * 0.269
        let goalDepth = w * 0.017, goalHeight = h * 0.108
        for left in [true, false] {
            let bx = left ? 0 : w - boxDepth
            lines.addRect(CGRect(x: bx, y: (h - boxHeight) / 2, width: boxDepth, height: boxHeight))
            let ax = left ? 0 : w - areaDepth
            lines.addRect(CGRect(x: ax, y: (h - areaHeight) / 2, width: areaDepth, height: areaHeight))
            let gx = left ? -goalDepth : w
            lines.addRect(CGRect(x: gx, y: (h - goalHeight) / 2, width: goalDepth, height: goalHeight))
        }
        ctx.stroke(lines, with: .color(line), lineWidth: lineWidth)
    }
}

/// 탭 없는 작은 전체 운동장 슛맵 — 버튼 안(마지막 경기 카드)에 넣는다.
/// ShotMapView 는 점마다 탭 제스처가 있어 카드 탭과 겹친다. 같은 좌표 규칙(point·scale)을 Canvas 한 장으로 그린다.
struct MiniShotMap: View {
    let mine: [Shot]
    let theirs: [Shot]
    var body: some View {
        let sx = ShotMapView.scale(mine + theirs, \.x), sy = ShotMapView.scale(mine + theirs, \.y)
        Canvas { ctx, size in
            ShotMapView.drawPitch(ctx, size, ground: FC.turf, line: .white, lineWidth: 1.5, stripe: FC.turfStripe)
            for (shots, isMine, tone) in [(theirs, false, FC.muted), (mine, true, FC.tint)] {
                for s in shots {
                    let pt = ShotMapView.point(s, sx: sx, sy: sy, mine: isMine, in: size)
                    let r: CGFloat = s.isGoal ? 5 : 3.5
                    let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                    let c = s.hitPost ? FC.gold : tone
                    if s.isGoal { ctx.fill(Path(ellipseIn: rect), with: .color(c)) }
                    ctx.stroke(Path(ellipseIn: rect), with: .color(c), lineWidth: 1.5)
                }
            }
        }
        .aspectRatio(ShotMapView.pitchRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Radius.chip))
        .accessibilityLabel("슛맵 · 내 슛 \(mine.count)개, 상대 슛 \(theirs.count)개")
    }
}

private extension MatchDetailResponse {
    /// 홍보 영상·스토어 캡처용(DEBUG 전용) — `-maskOpponent YES` 로 실행하면 상대 구단주명을 "상대"로 그린다.
    /// 화면 녹화는 프레임마다 가릴 수 없어서 그리기 전에 바꾼다. 릴리스 빌드에서는 아무것도 하지 않는다.
    func maskedForCapture() -> MatchDetailResponse {
        #if DEBUG
        guard UserDefaults.standard.bool(forKey: "maskOpponent"), let o = opponent else { return self }
        var m = self
        m.opponent?.nickname = "상대"
        if m.potm?.side == o.nickname { m.potm?.side = "상대" }
        return m
        #else
        return self
        #endif
    }
}
