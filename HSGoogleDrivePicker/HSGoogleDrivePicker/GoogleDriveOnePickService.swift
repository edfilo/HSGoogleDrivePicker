import AuthenticationServices
import Security
import UIKit

final class GoogleDriveOnePickService: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let driveFileScope = "https://www.googleapis.com/auth/drive.file"

    struct PickerResult {
        let pickedFileIDs: [String]
        let authorizationCode: String
    }

    struct TokenResult {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: TimeInterval?
        let expiresAt: Date?
        let scope: String?
        let tokenType: String?
    }

    enum PickerError: LocalizedError {
        case invalidAuthorizationURL
        case missingCallbackURL
        case oauthError(String)
        case missingAuthorizationCode
        case noFilesPicked
        case missingAccessToken
        case tokenExchangeFailed(String)
        case userCancelled

        var errorDescription: String? {
            switch self {
            case .invalidAuthorizationURL:
                return "Unable to build Google Drive authorization URL."
            case .missingCallbackURL:
                return "Google Drive did not return a callback URL."
            case .oauthError(let value):
                return "Google Drive authorization failed: \(value)"
            case .missingAuthorizationCode:
                return "Google Drive did not return an authorization code."
            case .noFilesPicked:
                return "No Google Drive file was selected."
            case .missingAccessToken:
                return "Google did not return a Drive access token."
            case .tokenExchangeFailed(let message):
                return message
            case .userCancelled:
                return "Google Drive import was cancelled."
            }
        }
    }

    private let clientID: String
    private let redirectURI: String
    private let callbackScheme: String
    private let loginHint: String?
    private let tokenEndpoint: URL
    private weak var presenter: UIViewController?
    private var session: ASWebAuthenticationSession?

    init(clientID: String,
         redirectURI: String,
         callbackScheme: String,
         loginHint: String? = nil,
         tokenEndpoint: URL = URL(string: "https://oauth2.googleapis.com/token")!,
         presenter: UIViewController?) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.callbackScheme = callbackScheme
        self.loginHint = loginHint ?? GoogleDriveOnePickTokenStore.loginHint(clientID: clientID)
        self.tokenEndpoint = tokenEndpoint
        self.presenter = presenter
    }

    func pickFiles(allowMultiple: Bool = false,
                   mimeTypes: [String] = [],
                   completion: @escaping (Result<PickerResult, Error>) -> Void) {
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "scope", value: Self.driveFileScope),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "trigger_onepick", value: "true")
        ]

        if let loginHint, !loginHint.isEmpty {
            queryItems.append(URLQueryItem(name: "login_hint", value: loginHint))
        }

        if allowMultiple {
            queryItems.append(URLQueryItem(name: "allow_multiple", value: "true"))
        }

        if !mimeTypes.isEmpty {
            queryItems.append(URLQueryItem(name: "mimetypes", value: mimeTypes.joined(separator: ",")))
        }

        components.queryItems = queryItems
        print("[GoogleDriveOnePick] Starting Picker auth prompt=consent trigger_onepick=true ephemeral=false loginHintPresent=\(!(loginHint ?? "").isEmpty)")

        guard let url = components.url else {
            completion(.failure(PickerError.invalidAuthorizationURL))
            return
        }

        session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
            if let error {
                let nsError = error as NSError
                if nsError.domain == ASWebAuthenticationSessionError.errorDomain &&
                    nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                    completion(.failure(PickerError.userCancelled))
                    return
                }
                completion(.failure(error))
                return
            }

            guard let callbackURL else {
                completion(.failure(PickerError.missingCallbackURL))
                return
            }

            let params = Self.queryItems(from: callbackURL)

            if let errorValue = params["error"], !errorValue.isEmpty {
                if errorValue == "access_denied" {
                    completion(.failure(PickerError.userCancelled))
                    return
                }
                completion(.failure(PickerError.oauthError(errorValue)))
                return
            }

            guard let code = params["code"], !code.isEmpty else {
                completion(.failure(PickerError.missingAuthorizationCode))
                return
            }

            let ids = params["picked_file_ids"]?
                .split(separator: ",")
                .map(String.init)
                .filter { !$0.isEmpty } ?? []

            guard !ids.isEmpty else {
                completion(.failure(PickerError.noFilesPicked))
                return
            }

            print("[GoogleDriveOnePick] Picker callback received pickedFileCount=\(ids.count)")
            completion(.success(PickerResult(pickedFileIDs: ids, authorizationCode: code)))
        }

        session?.presentationContextProvider = self
        session?.prefersEphemeralWebBrowserSession = false
        session?.start()
    }

    func exchangeAuthorizationCode(_ code: String,
                                   completion: @escaping (Result<TokenResult, Error>) -> Void) {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var bodyComponents = URLComponents()
        bodyComponents.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI)
        ]
        request.httpBody = bodyComponents.percentEncodedQuery?.data(using: .utf8)

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(error))
                return
            }

            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data else {
                completion(.failure(PickerError.tokenExchangeFailed("Google token exchange returned no data.")))
                return
            }

            if !(200...299).contains(statusCode) {
                let message = String(data: data, encoding: .utf8) ?? "Google token exchange failed."
                completion(.failure(PickerError.tokenExchangeFailed(message)))
                return
            }

            do {
                let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                guard let accessToken = json?["access_token"] as? String, !accessToken.isEmpty else {
                    completion(.failure(PickerError.missingAccessToken))
                    return
                }

                let expiresIn = (json?["expires_in"] as? NSNumber)?.doubleValue
                let expiresAt = expiresIn.map { Date().addingTimeInterval(max(0, $0 - 60)) }
                let result = TokenResult(accessToken: accessToken,
                                         refreshToken: json?["refresh_token"] as? String,
                                         expiresIn: expiresIn,
                                         expiresAt: expiresAt,
                                         scope: json?["scope"] as? String,
                                         tokenType: json?["token_type"] as? String)
                GoogleDriveOnePickTokenStore.save(result, clientID: self.clientID)
                let hasRefreshToken = !(result.refreshToken ?? "").isEmpty
                let expiresDescription = result.expiresIn != nil ? "\(result.expiresIn!)" : "nil"
                print("[GoogleDriveOnePick] Token exchange succeeded refreshTokenPresent=\(hasRefreshToken) expiresIn=\(expiresDescription)")
                self.fetchAndStoreLoginHint(accessToken: accessToken)
                completion(.success(result))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    private static func queryItems(from url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var result: [String: String] = [:]
        for item in items {
            result[item.name] = item.value
        }
        return result
    }

    private func fetchAndStoreLoginHint(accessToken: String) {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/about")!
        components.queryItems = [
            URLQueryItem(name: "fields", value: "user(emailAddress,displayName,permissionId)")
        ]
        guard let url = components.url else { return }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let user = json["user"] as? [String: Any],
                  let email = user["emailAddress"] as? String,
                  !email.isEmpty else {
                return
            }
            GoogleDriveOnePickTokenStore.saveLoginHint(email, clientID: self.clientID)
            print("[GoogleDriveOnePick] Saved Drive login hint from about endpoint")
        }.resume()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if let window = presenter?.view.window {
            return window
        }

        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}

private enum GoogleDriveOnePickTokenStore {
    private static let service = "com.filowatt.backpackstudio.google-drive-onepick"

    static func save(_ token: GoogleDriveOnePickService.TokenResult, clientID: String) {
        guard let refreshToken = token.refreshToken, !refreshToken.isEmpty else { return }

        var payload: [String: Any] = [
            "access_token": token.accessToken,
            "refresh_token": refreshToken
        ]
        payload["expires_at"] = token.expiresAt?.timeIntervalSince1970
        payload["scope"] = token.scope
        payload["token_type"] = token.tokenType

        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: clientID
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    static func saveLoginHint(_ loginHint: String, clientID: String) {
        UserDefaults.standard.set(loginHint, forKey: loginHintKey(clientID: clientID))
    }

    static func loginHint(clientID: String) -> String? {
        UserDefaults.standard.string(forKey: loginHintKey(clientID: clientID))
    }

    private static func loginHintKey(clientID: String) -> String {
        "GoogleDriveOnePickLoginHint.\(clientID)"
    }
}
