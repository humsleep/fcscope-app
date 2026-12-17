import Foundation
import UIKit
import Supabase
import AuthenticationServices
import CryptoKit
import Observation

/// Supabase 인증 — Apple(네이티브 시트 → signInWithIdToken), Google(PKCE, ASWebAuthenticationSession).
/// 세션은 SDK 가 Keychain 에 보관·자동 갱신. API 호출은 accessToken() 을 Bearer 로 싣는다.
@Observable
@MainActor
final class AuthManager {
    static let shared = AuthManager()

    private(set) var user: User? {
        didSet { if let user, user.id != oldValue?.id { Task { await syncVerifiedClub() } } }
    }
    private(set) var loading = true
    let client: SupabaseClient?
    private var currentNonce: String?

    private init() {
        // 값이 하나라도 비면 로그인 없이 동작(전적·스쿼드·픽 랭킹은 비로그인 기능).
        if let url = AppConfig.supabaseURL, let key = AppConfig.supabaseAnonKey {
            // emitLocalSessionAsInitialSession: 다음 메이저의 기본 동작을 미리 켠다 — 미설정 경고가 실행마다 18번 찍혔다(QA P2-12).
            // 켜면 initialSession 이 만료된 로컬 세션도 그대로 내보낸다 → handle() 에서 만료 세션은 로그인으로 치지 않는다.
            #if DEBUG
            client = SupabaseClient(supabaseURL: url, supabaseKey: key, options: .init(auth: .init(emitLocalSessionAsInitialSession: true), global: .init(logger: SupabaseDebugLogger())))
            #else
            client = SupabaseClient(supabaseURL: url, supabaseKey: key, options: .init(auth: .init(emitLocalSessionAsInitialSession: true)))
            #endif
        } else {
            client = nil
        }
        Task { await bootstrap() }
    }

    /// 계정에 인증한 구단주명이 있는데 기기의 내 구단이 비어 있으면(재설치·새 기기·웹에서 인증) 그 이름으로 채운다.
    /// 로그인해 있어도 홈이 "구단주명을 등록해 보세요"를 띄우던 버그 — 내 구단은 기기 값(LocalPrefs)만 보고 있었다.
    /// 기기에서 직접 고른 내 구단은 덮어쓰지 않는다.
    private func syncVerifiedClub() async {
        let id = user?.id
        guard id != nil, LocalPrefs.shared.myNickname == nil,
              let p: ProfileResponse = try? await APIClient.shared.get("/api/profile"),
              let v = p.profile?.verifiedNickname?.trimmingCharacters(in: .whitespaces), !v.isEmpty,
              LocalPrefs.shared.myNickname == nil, user?.id == id else { return }  // 그새 계정이 바뀌었으면 버린다
        LocalPrefs.shared.myNickname = v
    }

    var isConfigured: Bool { client != nil }
    var isLoggedIn: Bool { user != nil }

    private func bootstrap() async {
        defer { loading = false }
        guard let client else { return }
        if let session = try? await client.auth.session { user = session.user }
        // 메인 액터를 물려받는 Task 로 구독한다 — detached + MainActor.run 은 캡처한 self 를
        // 동시 실행 코드에서 참조해 Swift 6 에서 에러가 된다. 싱글턴이라 강한 참조여도 누수 없음.
        Task {
            for await (event, session) in client.auth.authStateChanges {
                handle(event: event, session: session)
            }
        }
    }

    private func handle(event: AuthChangeEvent, session: Session?) {
        switch event {
        case .initialSession:
            // 만료된 로컬 세션은 SDK 가 곧 갱신(tokenRefreshed)하거나 로그아웃시킨다 — 그 전엔 기존 상태를 유지한다.
            if let session, !session.isExpired { user = session.user } else if session == nil { user = nil }
        case .signedIn, .tokenRefreshed, .userUpdated: user = session?.user
        case .signedOut, .userDeleted: user = nil
        default: break
        }
    }

    nonisolated func accessToken() async -> String? {
        guard let client else { return nil }   // let 프로퍼티라 액터 홉 없이 읽힌다
        return try? await client.auth.session.accessToken
    }

    // MARK: Apple
    /// ASAuthorizationAppleIDRequest 에 넣을 해시 nonce. 원본은 Supabase 검증용으로 보관.
    func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        let nonce = Self.randomNonce()
        currentNonce = nonce
        request.requestedScopes = [.email, .fullName]
        request.nonce = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func completeApple(_ result: Result<ASAuthorization, Error>) async throws {
        guard let client else { throw AuthError.notConfigured }
        let auth = try result.get()
        guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = cred.identityToken, let token = String(data: tokenData, encoding: .utf8),
              let nonce = currentNonce else { throw AuthError.appleFailed }
        try await client.auth.signInWithIdToken(credentials: .init(provider: .apple, idToken: token, nonce: nonce))
        Haptic.success()
    }

    // MARK: Google (시스템 인증 세션 → fcscope://auth/callback)
    func signInWithGoogle() async throws {
        guard let client else { throw AuthError.notConfigured }
        try await client.auth.signInWithOAuth(provider: .google, redirectTo: AppConfig.oauthCallback)
        Haptic.success()
    }

    /// 로그인 실패를 화면 문구로 바꾼다. nil = 보여 줄 것 없음(사용자가 직접 닫음).
    ///
    /// Supabase 가 프로젝트를 제한하면(2026-12 DB 용량 초과 장애) Google 창 안에 JSON 오류 페이지만 뜨고,
    /// 사용자가 창을 닫으면 앱엔 "취소(WebAuthenticationSession 오류 1)"만 돌아왔다.
    /// 그래서 실패·취소 때마다 인증 서버 상태를 한 번 확인해, 서버 탓이면 점검 안내를 띄운다.
    func loginFailureMessage(for error: Error) async -> String? {
        let cancelled = Self.isCancel(error)
        switch await authServerHealth() {
        case .down: return AuthError.serverDown.errorDescription
        case .unreachable: return cancelled ? nil : APIError.network(error).errorDescription
        case .ok: return cancelled ? nil : error.localizedDescription
        }
    }

    private static func isCancel(_ error: Error) -> Bool {
        if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin { return true }
        if let e = error as? ASAuthorizationError, e.code == .canceled { return true }
        return false
    }

    private enum AuthHealth { case ok, down, unreachable }

    /// GoTrue 상태 확인 — 제한된 프로젝트는 402, 장애는 5xx 를 준다.
    private func authServerHealth() async -> AuthHealth {
        guard let base = AppConfig.supabaseURL, let key = AppConfig.supabaseAnonKey else { return .ok }
        var req = URLRequest(url: base.appendingPathComponent("auth/v1/health"), timeoutInterval: 5)
        req.setValue(key, forHTTPHeaderField: "apikey")
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let status = (resp as? HTTPURLResponse)?.statusCode else { return .unreachable }
        return status == 402 || status >= 500 ? .down : .ok
    }

    func signOut() async {
        try? await client?.auth.signOut()
        user = nil
    }

    /// App Store 5.1.1(v) — 서버에서 auth.users 삭제(cascade) 후 로컬 세션 정리.
    ///
    /// Apple 로그인 계정은 Apple 토큰도 폐기해야 한다. 앱은 refresh token 을 갖고 있지 않으므로
    /// 삭제 직전 Apple 재인증으로 authorizationCode(5분·1회용)를 받아 서버에 넘기고, 서버가 교환·폐기한다.
    /// 재인증 시트를 사용자가 취소하면 삭제도 멈춘다(취소 = 삭제 의사 철회). 그 밖의 실패는 코드 없이 삭제를 진행한다 —
    /// 삭제권이 토큰 폐기보다 우선이다.
    func deleteAccount() async throws {
        var body: [String: Any]?
        if isAppleUser {
            do {
                if let code = try await AppleReauth.authorizationCode() { body = ["appleAuthorizationCode": code] }
            } catch let e as ASAuthorizationError where e.code == .canceled {
                throw AuthError.deleteCancelled
            } catch {
                // 재인증 실패 — 폐기 없이 삭제
            }
        }
        let _: OkBody = try await APIClient.shared.send("/api/me/delete", method: "DELETE", json: body)
        Analytics.shared.track(.accountDelete)
        await Analytics.shared.flush()
        try? await client?.auth.signOut()
        user = nil
    }

    private var isAppleUser: Bool {
        guard let user else { return false }
        if case .string("apple") = user.appMetadata["provider"] { return true }
        return user.identities?.contains { $0.provider == "apple" } ?? false
    }

    private static func randomNonce(length: Int = 32) -> String {
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    enum AuthError: LocalizedError {
        case notConfigured, appleFailed, deleteCancelled, serverDown
        var errorDescription: String? {
            switch self {
            case .notConfigured: return "로그인 준비 중이에요. 전적 검색·스쿼드·픽 랭킹은 로그인 없이 쓸 수 있어요."
            case .serverDown: return "지금 로그인 서버를 점검하고 있어요. 잠시 후 다시 시도해 주세요. 전적 검색·스쿼드·픽 랭킹은 로그인 없이 쓸 수 있어요."
            case .appleFailed: return "Apple 로그인에 실패했어요."
            case .deleteCancelled: return "Apple 확인을 취소해 계정 삭제를 멈췄어요."
            }
        }
    }
}

/// 계정 삭제 직전 Apple 재인증 — authorizationCode 만 필요하므로 scope 없이 요청한다.
@MainActor
final class AppleReauth: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<String?, Error>?
    /// 컨트롤러는 delegate 를 약하게 잡는다 — 요청이 끝날 때까지 여기서 붙잡아 둔다.
    private static var inFlight: AppleReauth?

    static func authorizationCode() async throws -> String? {
        let reauth = AppleReauth()
        inFlight = reauth
        defer { inFlight = nil }
        return try await withCheckedThrowingContinuation { cont in
            reauth.continuation = cont
            let controller = ASAuthorizationController(authorizationRequests: [ASAuthorizationAppleIDProvider().createRequest()])
            controller.delegate = reauth
            controller.presentationContextProvider = reauth
            controller.performRequests()
        }
    }

    // ASAuthorizationController 는 delegate 를 메인 스레드에서 부른다.
    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        let code = (authorization.credential as? ASAuthorizationAppleIDCredential)?.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        MainActor.assumeIsolated { continuation?.resume(returning: code); continuation = nil }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        MainActor.assumeIsolated { continuation?.resume(throwing: error); continuation = nil }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}

#if DEBUG
/// 개발 빌드 전용 — supabase-swift 내부 동작(PKCE 코드 교환 등)을 콘솔로 본다.
struct SupabaseDebugLogger: SupabaseLogger {
    func log(message: SupabaseLogMessage) {
        print("[supabase] \(message)")
    }
}
#endif
