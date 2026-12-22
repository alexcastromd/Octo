import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class GoogleAuthService {
    var isSignedIn: Bool = false
    var isAuthenticating: Bool = false
    var errorMessage: String?
    var clientId: String {
        didSet {
            let trimmed = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != clientId { clientId = trimmed }
            UserDefaults.standard.set(trimmed, forKey: Self.clientIdDefaultsKey)
        }
    }

    private static let clientIdDefaultsKey = "google_oauth_client_id"
    private static let accessTokenKey = "access_token"
    private static let refreshTokenKey = "refresh_token"
    private static let expiryDateKey = "token_expiry_ts"
    private static let scopesKey = "google_granted_scopes"
    private static let wantsUploadKey = "google_wants_upload"
    private static let loginIDKey = "google_login_id"
    private static let readScope = "https://www.googleapis.com/auth/drive.readonly"
    /// Só deixa mexer nos arquivos que o próprio Octo criar; os outros continuam só para leitura.
    private static let uploadScope = "https://www.googleapis.com/auth/drive.file"

    /// A pessoa aceitou a permissão extra para enviar músicas.
    private(set) var canUpload = false
    /// Muda a cada login: um envio aberto numa conta não continua em outra.
    var loginID: String { UserDefaults.standard.string(forKey: Self.loginIDKey) ?? "" }

    private let presentationContext = WebAuthPresentationContext()
    @ObservationIgnored private var authSession: ASWebAuthenticationSession?

    init() {
        self.clientId = UserDefaults.standard.string(forKey: Self.clientIdDefaultsKey) ?? ""
        self.isSignedIn = KeychainStore.load(forKey: Self.refreshTokenKey) != nil
            || KeychainStore.load(forKey: Self.accessTokenKey) != nil
        self.canUpload = isSignedIn
            && (UserDefaults.standard.stringArray(forKey: Self.scopesKey) ?? []).contains(Self.uploadScope)
    }

    var reversedClientIdScheme: String? {
        let id = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        if id.hasSuffix(".apps.googleusercontent.com") {
            let prefix = id.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
            return "com.googleusercontent.apps.\(prefix)"
        }
        return "com.googleusercontent.apps.\(id)"
    }

    /// - Parameter forUpload: pede também a permissão de envio. Fica fora do login comum para
    ///   quem só ouve e baixa não precisar aceitar mais nada.
    func signIn(forUpload: Bool = false) async {
        errorMessage = nil
        // Quem já aceitou não perde o envio ao entrar de novo.
        let wantsUpload = forUpload || UserDefaults.standard.bool(forKey: Self.wantsUploadKey)
        let scopes = wantsUpload ? [Self.readScope, Self.uploadScope] : [Self.readScope]
        guard let scheme = reversedClientIdScheme else {
            errorMessage = "Informe seu Google OAuth Client ID (tipo iOS) nos Ajustes antes de entrar."
            return
        }

        let verifier = Self.generateCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let redirectURI = "\(scheme):/oauth2redirect"

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "select_account consent")
        ]

        guard let authURL = components.url else {
            errorMessage = "URL de autenticação inválida."
            return
        }

        isAuthenticating = true
        defer { isAuthenticating = false }

        do {
            let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(
                    url: authURL,
                    callbackURLScheme: scheme
                ) { url, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let url {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: AuthError.cancelled)
                    }
                }
                session.presentationContextProvider = self.presentationContext
                session.prefersEphemeralWebBrowserSession = false
                self.authSession = session
                session.start()
            }

            guard let queryItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems,
                  let code = queryItems.first(where: { $0.name == "code" })?.value else {
                let err = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "error" })?.value
                throw AuthError.serverError(err ?? "Código de autorização não recebido.")
            }

            try await exchangeCodeForTokens(code: code, verifier: verifier, redirectURI: redirectURI)
            isSignedIn = true
            if forUpload, !canUpload {
                errorMessage = "A permissão de envio não foi marcada. Tente de novo e marque as duas opções do Google Drive."
            }
        } catch {
            if (error as NSError).code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    func signOut() {
        KeychainStore.delete(forKey: Self.accessTokenKey)
        KeychainStore.delete(forKey: Self.refreshTokenKey)
        UserDefaults.standard.removeObject(forKey: Self.expiryDateKey)
        UserDefaults.standard.removeObject(forKey: Self.scopesKey)
        UserDefaults.standard.removeObject(forKey: Self.wantsUploadKey)
        isSignedIn = false
        canUpload = false
    }

    /// - Parameter minValidity: segundos que o token ainda precisa valer. O streaming pede
    ///   uma folga maior: o token vai fixo no pedido do áudio e, se vencer no meio da faixa,
    ///   o Drive recusa o resto do arquivo.
    func validAccessToken(minValidity: TimeInterval = 60) async throws -> String {
        let expiry = UserDefaults.standard.double(forKey: Self.expiryDateKey)
        let now = Date().timeIntervalSince1970
        if let token = KeychainStore.load(forKey: Self.accessTokenKey), expiry > now + minValidity {
            return token
        }
        return try await refreshAccessToken()
    }

    /// Quando vence o token de acesso atual.
    var accessTokenExpiry: Date {
        Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Self.expiryDateKey))
    }

    private func exchangeCodeForTokens(code: String, verifier: String, redirectURI: String) async throws {
        let bodyParams = [
            "client_id": clientId,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]
        let response = try await postTokenRequest(params: bodyParams)
        // Com duas permissões, o Google mostra uma caixa para cada: sem a de leitura o Drive
        // inteiro deixaria de abrir. A sessão anterior continua valendo.
        let granted = (response.scope ?? Self.readScope).split(separator: " ").map(String.init)
        guard granted.contains(Self.readScope) else {
            throw AuthError.serverError("faltou marcar a permissão para ver os arquivos do Google Drive. Tente de novo e marque todas as opções.")
        }
        saveTokens(response)
        UserDefaults.standard.set(granted, forKey: Self.scopesKey)
        UserDefaults.standard.set(UUID().uuidString, forKey: Self.loginIDKey)
        canUpload = granted.contains(Self.uploadScope)
        UserDefaults.standard.set(canUpload, forKey: Self.wantsUploadKey)
    }

    private func refreshAccessToken() async throws -> String {
        guard let refreshToken = KeychainStore.load(forKey: Self.refreshTokenKey) else {
            isSignedIn = false
            throw AuthError.notSignedIn
        }
        let bodyParams = [
            "client_id": clientId,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ]
        do {
            let response = try await postTokenRequest(params: bodyParams)
            saveTokens(response)
            return response.accessToken
        } catch AuthError.google(let code) where code == "invalid_grant" {
            // Acesso revogado ou sessão vencida: antes os Ajustes seguiam mostrando
            // "Conectado" em verde sem nada do Drive funcionar.
            let wantsUpload = UserDefaults.standard.bool(forKey: Self.wantsUploadKey)
            signOut()
            // A sessão venceu, a pessoa não saiu: a próxima entrada já pede as duas permissões.
            UserDefaults.standard.set(wantsUpload, forKey: Self.wantsUploadKey)
            errorMessage = AuthError.google(code).errorDescription
            throw AuthError.google(code)
        }
    }

    private func postTokenRequest(params: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var form = URLComponents()
        form.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            // O Google responde {"error": "invalid_grant", ...}: guarda só o código, e a
            // mensagem ao usuário sai em português (antes aparecia o JSON cru, em inglês).
            struct GoogleError: Decodable { let error: String }
            let code = (try? JSONDecoder().decode(GoogleError.self, from: data))?.error
                ?? "http_\((response as? HTTPURLResponse)?.statusCode ?? 0)"
            throw AuthError.google(code)
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private func saveTokens(_ token: TokenResponse) {
        KeychainStore.save(token.accessToken, forKey: Self.accessTokenKey)
        if let refresh = token.refreshToken {
            KeychainStore.save(refresh, forKey: Self.refreshTokenKey)
        }
        let expiry = Date().timeIntervalSince1970 + TimeInterval(token.expiresIn)
        UserDefaults.standard.set(expiry, forKey: Self.expiryDateKey)
    }

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncodedString()
    }

    private static func codeChallenge(for verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64URLEncodedString()
    }
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let expiresIn: Int
    let refreshToken: String?
    /// Permissões aceitas, separadas por espaço.
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
    }
}

enum AuthError: LocalizedError {
    case notSignedIn
    case cancelled
    case serverError(String)
    /// Erro devolvido pelo Google (código como "invalid_grant").
    case google(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Sessão expirada. Faça login novamente no Google Drive."
        case .cancelled: return "Login cancelado."
        case .serverError(let msg): return "Erro no login do Google (OAuth): \(msg)"
        case .google(let code):
            switch code {
            case "invalid_grant":
                return "Sua sessão do Google expirou ou o acesso foi removido. Entre de novo para usar o Drive."
            case "invalid_client", "unauthorized_client":
                return "O Client ID do Google não foi aceito (invalid_client). Confira em Ajustes e entre de novo."
            default:
                return "O Google recusou o pedido (\(code)). Tente de novo em instantes."
            }
        }
    }
}

@MainActor
private final class WebAuthPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return keyWindow
        }
        return scenes.first?.windows.first ?? ASPresentationAnchor()
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
