import SwiftUI

/// 피온 일정 — 이벤트·쿠폰·선수 갱신·점검. 웹 어드민(/admin "피온 일정")에서 등록하고 GET /api/v1/schedule 로 받는다.
/// 서버 필드가 늘어도 깨지지 않게 전부 옵셔널로 받고, 시각을 못 읽은 항목은 버린다.
struct ScheduleItem: Decodable, Identifiable, Hashable {
    let id: Int
    let kind: String?
    let title: String?
    let detail: String?
    let code: String?
    let link: String?
    let startsAt: String?
    let endsAt: String?

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso = ISO8601DateFormatter()
    private static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        return isoFrac.date(from: s) ?? iso.date(from: s)
    }

    var start: Date? { Self.date(startsAt) }
    var end: Date? { Self.date(endsAt) }
    func isLive(_ now: Date) -> Bool { (start ?? .distantFuture) <= now }

    var kindLabel: String {
        switch kind ?? "" {
        case "event": "이벤트"
        case "coupon": "쿠폰"
        case "update": "선수 갱신"
        case "maintenance": "점검"
        default: "소식"
        }
    }
    var icon: String {
        switch kind ?? "" {
        case "coupon": "ticket.fill"
        case "update": "arrow.triangle.2.circlepath"
        case "maintenance": "wrench.and.screwdriver.fill"
        default: "party.popper.fill"
        }
    }
    var tone: Color {
        switch kind ?? "" {
        case "coupon": FC.gold
        case "maintenance": FC.lose
        case "update": FC.tint
        default: FC.win
        }
    }
}

struct ScheduleResponse: Decodable { let items: [ScheduleItem]? }

enum ScheduleAPI {
    static let path = "/api/v1/schedule"

    /// 캐시가 신선하면 네트워크를 건너뛴다. 실패하면 마지막 캐시, 그것도 없으면 빈 목록(홈은 그대로).
    static func load() async -> [ScheduleItem] {
        let hit: (value: ScheduleResponse, isFresh: Bool)? = await APIClient.shared.cachedValue(path)
        if let hit, hit.isFresh { return clean(hit.value) }
        if let fresh: ScheduleResponse = try? await APIClient.shared.getAndCache(path, auth: false) { return clean(fresh) }
        return hit.map { clean($0.value) } ?? []
    }

    /// 캐시가 오래됐을 수 있으니 끝난 항목은 앱에서도 한 번 더 거른다.
    static func clean(_ r: ScheduleResponse, now: Date = .now) -> [ScheduleItem] {
        (r.items ?? []).filter { i in
            guard i.start != nil, let t = i.title, !t.isEmpty else { return false }
            return (i.end ?? .distantFuture) > now
        }
    }
}

/// 홈 카드 — 진행 중은 "N일 남음", 예정은 "N일 뒤 시작". 쿠폰은 코드 복사 버튼.
struct ScheduleCard: View {
    let items: [ScheduleItem]
    @State private var expanded = false
    @State private var copied: Int?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Panel(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionLabel("피온 일정")
                    Spacer()
                    if items.count > 3 {
                        Button(expanded ? "접기" : "전체 \(items.count)개") { withAnimation(.snappy) { expanded.toggle() } }
                            .fcFont(12, weight: .semibold).foregroundStyle(FC.tint).buttonStyle(.plain)
                    }
                }
                // 남은 시간 표시는 1분마다 갱신
                TimelineView(.periodic(from: .now, by: 60)) { ctx in
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(expanded ? items : Array(items.prefix(3))) { i in row(i, now: ctx.date) }
                    }
                }
            }
        }
    }

    private func row(_ i: ScheduleItem, now: Date) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: i.icon).fcFont(15).foregroundStyle(i.tone)
                .frame(width: 30, height: 30)
                .background(i.tone.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(i.kindLabel).fcFont(11, weight: .bold).foregroundStyle(i.tone)
                    Text(Self.when(i, now: now)).fcFont(11, weight: .semibold).foregroundStyle(i.isLive(now) ? FC.ink : FC.muted)
                }
                Text(i.title ?? "").fcFont(14, weight: .semibold).foregroundStyle(FC.ink).fixedSize(horizontal: false, vertical: true)
                if let d = i.detail, !d.isEmpty {
                    Text(d).fcFont(12).foregroundStyle(FC.muted).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if let c = i.code, !c.isEmpty {
                        Button {
                            UIPasteboard.general.string = c
                            Haptic.success()
                            copied = i.id
                            Analytics.shared.track(.featureOpen, ["feature": "schedule_coupon_copy"])
                        } label: {
                            Label(copied == i.id ? "복사됨" : c, systemImage: copied == i.id ? "checkmark" : "doc.on.doc")
                                .fcFont(12, weight: .bold).foregroundStyle(FC.ink)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(FC.surface2, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("쿠폰 코드 \(c) 복사")
                    }
                    if let l = i.link, let url = URL(string: l), url.scheme == "https" {
                        Button {
                            Analytics.shared.track(.featureOpen, ["feature": "schedule_link"])
                            openURL(url)
                        } label: {
                            Label("자세히", systemImage: "arrow.up.right").fcFont(12, weight: .semibold).foregroundStyle(FC.tint)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }

    /// "오늘 종료" / "3일 남음" / "내일 시작" / "12월 24일 시작"
    static func when(_ i: ScheduleItem, now: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        func days(_ d: Date) -> Int { cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0 }
        if i.isLive(now) {
            guard let e = i.end else { return "진행 중" }
            let left = e.timeIntervalSince(now)
            if left < 3600 { return "곧 종료" }
            if left < 86_400 { return "\(Int(left / 3600))시간 남음" }
            return "\(days(e))일 남음"
        }
        guard let s = i.start else { return "" }
        let ahead = s.timeIntervalSince(now)
        if ahead < 86_400, days(s) == 0 {
            return s.formatted(.dateTime.hour().minute().locale(Locale(identifier: "ko_KR"))) + " 시작"
        }
        switch days(s) {
        case 1: return "내일 시작"
        case 2...6: return "\(days(s))일 뒤 시작"
        default: return s.formatted(.dateTime.month().day().locale(Locale(identifier: "ko_KR"))) + " 시작"
        }
    }
}
