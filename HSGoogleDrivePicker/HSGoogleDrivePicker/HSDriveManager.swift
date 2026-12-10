import GoogleAPIClientForREST
import GTMSessionFetcher

private let kKeychainItemName = "Drive API"

private final class HSDriveBearerAuthorizer: NSObject, GTMFetcherAuthorizationProtocol {
    private var accessToken: String
    private let refreshToken: String?
    private let clientID: String?
    private let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    private var expiresAt: Date?
    let userEmail: String? = nil
    var canAuthorize: Bool { true }
    var shouldAuthorizeAllRequests: Bool = false
    weak var fetcherService: GTMSessionFetcherServiceProtocol?

    init(accessToken: String, refreshToken: String? = nil, clientID: String? = nil, expiresAt: Date? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.clientID = clientID
        self.expiresAt = expiresAt
    }

    func authorizeRequest(_ request: NSMutableURLRequest?, completionHandler handler: @escaping (Error?) -> Void) {
        refreshIfNeeded { [weak self] error in
            guard let self else {
                handler(error)
                return
            }
            request?.setValue("Bearer \(self.accessToken)", forHTTPHeaderField: "Authorization")
            handler(error)
        }
    }

    func authorizeRequest(_ request: NSMutableURLRequest?, delegate: Any, didFinish sel: Selector) {
        request?.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        _ = (delegate as AnyObject).perform(sel, with: self, with: nil)
    }

    func stopAuthorization() {}
    func stopAuthorization(for request: URLRequest) {}
    func isAuthorizingRequest(_ request: URLRequest) -> Bool { false }
    func isAuthorizedRequest(_ request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "Authorization") != nil
    }
    func primeForRefresh() -> Bool {
        guard refreshToken != nil, clientID != nil else { return false }
        expiresAt = .distantPast
        return true
    }

    private func refreshIfNeeded(completion: @escaping (Error?) -> Void) {
        if let expiresAt, expiresAt > Date() {
            completion(nil)
            return
        }
        guard let refreshToken, let clientID else {
            completion(nil)
            return
        }

        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        request.httpBody = body.percentEncodedQuery?.data(using: .utf8)

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            if let error {
                completion(error)
                return
            }

            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let accessToken = json["access_token"] as? String,
                  !accessToken.isEmpty else {
                completion(nil)
                return
            }

            self?.accessToken = accessToken
            if let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue {
                self?.expiresAt = Date().addingTimeInterval(max(0, expiresIn - 60))
            }
            print("[HSDriveManager] Refreshed cached Drive access token")
            completion(nil)
        }.resume()
    }
}


/// Manage interaction with Drive
/// Drive manager is declared as an NSObject so that the completion handler in DrivePicker.pick(...) can be represented in Obj-C
@objcMembers open class HSDriveManager:NSObject {
    //* called by view controller when auth changes after a sign in *
    
    
    //* runs a fetch with the current search settings. Cancels any outstanding fetch *
    
    
    /** If the download completes succesfully, then the completion handler will be called with NULL for the error
     returns GTMHTTPFetcher - this can be used to monitor download progress.
     **/
    
    
    //* if No, shows 'my files'. Default is NO *
    open var sharedWithMe = false
    //* initially 'root'. Ignored if sharedWithMe is selected *
    open var folderId:String = "root"
    //* Default is NO *
    open var showTrashed = false
    //* Default is 1000 *
    open var maxResults = 1000
    //* Default is YES. This is not recommended by Google, but I don't want to implement multi-page logic *
    open var autoFetchPages = false
    //* Default is 'Sign out'*
    open var signOutLabel:String = "Sign out"
    
    private var service: GTLRDriveService?
    
    override init() {

        // Initialize the Drive API service & load existing credentials from the keychain if available.
        service = GTLRDriveService()
        
        //service?.authorizer = HSGIDSignInHandler.authoriser
        service?.authorizer = HSGoogleSignInBridge.authorizer
    }

    init(accessToken: String, refreshToken: String? = nil, clientID: String? = nil, expiresAt: Date? = nil) {
        service = GTLRDriveService()
        service?.authorizer = HSDriveBearerAuthorizer(accessToken: accessToken,
                                                      refreshToken: refreshToken,
                                                      clientID: clientID,
                                                      expiresAt: expiresAt)
    }
    
    
    // MARK: download
    @discardableResult
    @objc public func downloadFile(_ file: GTLRDrive_File?, toPath path: String, withCompletionHandler handler: @escaping (_ error: Error?) -> Void) -> GTMSessionFetcher? {
        
        guard let downloadURL = file?.downloadURL else {
            return nil
        }
        
        let destinationUrl = URL(fileURLWithPath: path)
        
        let fetcher = service?.fetcherService.fetcher(with: downloadURL)
        fetcher?.destinationFileURL = destinationUrl
        
        fetcher?.beginFetch(completionHandler: { data, error in
            if error == nil {
                // Success.
                handler(nil)
            } else {

                if let error = error {
                    print("An error occurred: \(error)")
                }
                if let data = (error as NSError?)?.userInfo["data"] as? Data  {
                    let dError = String(data: data, encoding: .utf8)
                    print("Error data: \(String(describing: dError))")
                }
                handler(error)
            }
        })
        
        return fetcher
    }
    
    // MARK: file listing
    var filterQuery:String {
        var query = "'\(folderId)' in parents"
        if sharedWithMe {
            query = "sharedWithMe"
        }
        
        if !showTrashed {
            query = query + (" and trashed = false")
        }

        return query
    }
    
    // Construct a query to get names and IDs of files using the Google Drive API.
    func fetchFiles(withCompletionHandler handler: @escaping GTLRServiceCompletionHandler) {
        
        service?.shouldFetchNextPages = autoFetchPages
        
        let query = GTLRDriveQuery_FilesList.query()
        
        query.q = self.filterQuery
        query.fields = "files(id,kind,mimeType,name,size,iconLink)"
        
        
        query.pageSize = maxResults
        
        service?.executeQuery(query, completionHandler: handler)
        
    }

    @objc public func fetchFileMetadata(fileId: String,
                                        completion: @escaping (_ file: GTLRDrive_File?, _ error: Error?) -> Void) {
        let query = GTLRDriveQuery_FilesGet.query(withFileId: fileId)
        query.fields = "id,kind,mimeType,name,size,iconLink,webContentLink"
        query.supportsTeamDrives = true

        service?.executeQuery(query) { _, object, error in
            completion(object as? GTLRDrive_File, error)
        }
    }
    
    // MARK: auth controller
    func updateAuthoriser() {
        service?.authorizer = HSGoogleSignInBridge.authorizer
        //service?.authorizer = HSGIDSignInHandler.authoriser
    }
}
