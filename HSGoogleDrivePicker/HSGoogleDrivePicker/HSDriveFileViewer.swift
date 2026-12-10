//  Converted to Swift 5 by Swiftify v5.0.30657 - https://objectivec2swift.com/
//
//  ViewController.m
//  gdrive
//
//  Created by Rob Jonson on 13/10/2015.
//  Copyright © 2015 HobbyistSoftware. All rights reserved.
//


import UIKit
import GoogleSignIn
import GoogleAPIClientForREST
import AsyncImageView

public typealias GDriveFileViewerCompletionBlock = (HSDriveManager?, GTLRDrive_File?) -> Void
public typealias GDriveFileViewerMultiCompletionBlock = (HSDriveManager?, [GTLRDrive_File]) -> Void

/// Table View and controls to view files
open class HSDriveFileViewer: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    //* completion called when file viewer is closed *
    open var completion: GDriveFileViewerCompletionBlock?

    //* when set, a Select button lets the user check multiple files; called with all checked files *
    open var multiCompletion: GDriveFileViewerMultiCompletionBlock?
    @objc open var allowsMultipleSelection = false
    /// When true, the viewer enters selection mode as soon as it appears (used for gated batch entry).
    @objc open var shouldBeginSelectionOnAppear = false
    /// When set and allowsMultipleSelection is false, shows a "Multiselect" nav button that calls
    /// this block instead of entering selection directly (use for paywall gating).
    @objc open var multiselectGateBlock: (() -> Void)?
    private var selectionMode = false
    /// Video files are pickable too (see HSDrivePicker.allowsVideo).
    var allowsVideo = false

    private func isPickableFile(_ file: GTLRDrive_File?) -> Bool {
        guard let file else { return false }
        return file.isAudioFile() || (allowsVideo && file.isVideoFile())
    }
    private var selectedFiles: [String: GTLRDrive_File] = [:]
    
    //* Initialise the viewer with your id & API secret *
    
    
    //* tells view controller to pop up signin sheet if appropriate once it is visible *
    @objc open var shouldSignInOnAppear = false
    private var output: UILabel?
    private var manager: HSDriveManager = HSDriveManager()
    private var table: UITableView!
    private var toolbar: UIToolbar?
    private var searchBar: UISearchBar!
    private var fileList: GTLRDrive_FileList?
    
    private var segmentedControlButtonItem: UIBarButtonItem!
    private var folderTrail: [String] = []
    private var showShared = false
    private var visibleFiles: [GTLRDrive_File] {
        guard let files = fileList?.files else {
            return []
        }

        let term = searchBar?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !term.isEmpty else {
            return files
        }

        return files.filter { file in
            file.name?.localizedCaseInsensitiveContains(term) == true
        }
    }
    
    private lazy var blankImage: UIImage? = {
        UIGraphicsBeginImageContext(CGSize(width: 40, height: 40))
        UIGraphicsGetCurrentContext()?.addRect(CGRect(x: 0, y: 0, width: 40, height: 40)) // this may not be necessary
        let image = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        
        return image
    }()
    
    init() {

        super.init(nibName: nil, bundle: nil)
        self.title = "Google Drive"
  
        modalPresentationStyle = UIModalPresentationStyle.pageSheet

        folderTrail = ["root"]
    }
    
    
    required public init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override open func viewDidLoad() {
        super.viewDidLoad()
        
        navigationController?.navigationBar.isTranslucent = false
        navigationController?.navigationBar.backgroundColor = UIColor.secondarySystemBackground
        

        view.backgroundColor = UIColor.systemBackground

        
        // Create a UITextView to display output.
        let output = UILabel(frame: CGRect(x: 40, y: 100, width: view.bounds.size.width - 80, height: 40))
        output.numberOfLines = 0
        output.textAlignment = .center
        output.autoresizingMask = [.flexibleBottomMargin, .flexibleWidth]
        view.addSubview(output)
        self.output = output
        
        let toolbar = UIToolbar()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        self.toolbar = toolbar
        view.addSubview(toolbar)

        let searchBar = UISearchBar()
        searchBar.translatesAutoresizingMaskIntoConstraints = false
        searchBar.delegate = self
        searchBar.placeholder = "Filter files"
        searchBar.searchBarStyle = .minimal
        searchBar.autocapitalizationType = .none
        searchBar.autocorrectionType = .no
        searchBar.returnKeyType = .done
        self.searchBar = searchBar
        view.addSubview(searchBar)
        
        let tableView = UITableView(frame: view.bounds, style: .plain)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.delegate = self
        tableView.dataSource = self
        
        tableView.refreshControl = UIRefreshControl()
        tableView.refreshControl?.addTarget(self, action: #selector(getFiles), for: .valueChanged)

        
        view.addSubview(tableView)
        table = tableView

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: guide.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 44.0),

            searchBar.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            searchBar.heightAnchor.constraint(equalToConstant: 48.0),

            tableView.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        
        NotificationCenter.default.addObserver(self, selector: #selector(authFailed), name:  HSGoogleSignInNotifications.signInFailed, object: nil)
        
        NotificationCenter.default.addObserver(self, selector: #selector(authUpdated), name: HSGoogleSignInNotifications.signInChanged, object: nil)
        
        setupButtons()
        updateButtons()
        
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    // When the view appears, ensure that the Drive API service is authorized, and perform API calls.
    override open func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)        // keep super

        let hasDriveAuthorizer = (HSGoogleSignInBridge.authorizer != nil) && HSGoogleSignInBridge.hasDriveAccess

        // ---- are we already authorised for Drive? ----
        if hasDriveAuthorizer {
            getFiles()
        } else if shouldSignInOnAppear {
            shouldSignInOnAppear = false
            let completeSignIn: (GIDGoogleUser?, Error?) -> Void = { [weak self] user, error in
                guard let self else { return }
                if user != nil && HSGoogleSignInBridge.hasDriveAccess {
                    self.getFiles()
                    // Post-signin, honor batch entry: caller opted into multiselect before present.
                    // Do NOT clear shouldBeginSelectionOnAppear here — let the invariant below
                    // catch it too, in case viewDidAppear fires again post-auth.
                    if self.allowsMultipleSelection && !self.selectionMode {
                        self.beginSelection()
                    }
                } else if error != nil {
                    self.output?.text = error?.localizedDescription
                }
                self.updateRightButton()
            }
            // Restore the existing Drive session after app launch before presenting OAuth.
            HSGoogleSignInBridge.shared.restoreIfPossible { [weak self] restoredUser in
                guard let self, self.viewIfLoaded?.window != nil else { return }
                if restoredUser != nil && HSGoogleSignInBridge.hasDriveAccess {
                    completeSignIn(restoredUser, nil)
                } else {
                    _ = HSGoogleSignInBridge.shared.signIn(from: self, completion: completeSignIn)
                }
            }
            return
        }

        // no sign-in needed; just refresh the bar button
        updateRightButton()

        // Invariant: if the caller opted into multiselect (allowsMultipleSelection=true)
        // and we're not already in selection mode, enter it. This survives OAuth round-trips
        // where viewDidAppear may fire multiple times and the flag can get out of sync.
        if allowsMultipleSelection && !selectionMode {
            shouldBeginSelectionOnAppear = false
            beginSelection()
        } else if shouldBeginSelectionOnAppear {
            shouldBeginSelectionOnAppear = false
            beginSelection()
        }
    }
    
    override open func viewWillDisappear(_ animated: Bool) {

        super.viewWillDisappear(animated)
    }
    
    @objc func authUpdated() {
        getFiles()
    }
    
    func updateRightButton() {
        let close = UIBarButtonItem(title: "Close", style: .plain, target: self, action: #selector(cancel(_:)))

        if selectionMode {
            let loadTitle = selectedFiles.isEmpty ? "Load" : "Load (\(selectedFiles.count))"
            let load = UIBarButtonItem(title: loadTitle, style: .done, target: self, action: #selector(finishSelection))
            load.tintColor = .systemBlue
            navigationItem.rightBarButtonItems = [close, load]
            navigationItem.leftBarButtonItem = folderTrail.count > 1
                ? UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain, target: self, action: #selector(up(_:)))
                : UIBarButtonItem(title: manager.signOutLabel, style: .plain, target: self, action: #selector(signOut))
            navigationItem.leftBarButtonItem?.accessibilityLabel = folderTrail.count > 1 ? "Back" : "Sign Out"
            return
        }

        navigationItem.rightBarButtonItems = [close]
        if folderTrail.count > 1 {
            let back = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain, target: self, action: #selector(up(_:)))
            back.accessibilityLabel = "Back"
            navigationItem.leftBarButtonItem = back
        } else {
            let signOutButton = UIBarButtonItem(title: manager.signOutLabel, style: .plain, target: self, action: #selector(signOut))
            signOutButton.accessibilityLabel = "Sign Out"
            navigationItem.leftBarButtonItem = signOutButton
        }
    }

    @objc public func beginSelection() {
        selectionMode = true
        selectedFiles = [:]
        table?.reloadData()
        updateRightButton()
        updateButtons()
    }

    @objc func triggerMultiselectGate() {
        multiselectGateBlock?()
    }

    @objc func exitSelection() {
        selectionMode = false
        selectedFiles = [:]
        table?.reloadData()
        updateRightButton()
    }

    @objc func finishSelection() {
        let files = selectedFiles.values.sorted { ($0.name ?? "") < ($1.name ?? "") }
        if files.isEmpty {
            exitSelection()
            return
        }
        if files.count > 20 {
            let ac = UIAlertController(
                title: "Load Many Files?",
                message: "You've selected \(files.count) files. They'll each land on the next empty pad.",
                preferredStyle: .alert)
            ac.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            ac.addAction(UIAlertAction(title: "Load", style: .default) { [weak self] _ in
                guard let self else { return }
                self.dismiss(animated: true) {
                    self.multiCompletion?(self.manager, files)
                }
            })
            present(ac, animated: true)
            return
        }
        dismiss(animated: true) {
            self.multiCompletion?(self.manager, files)
        }
    }
    
    @objc func signOut() {
        HSGoogleSignInBridge.shared.signOut()          // clears current user
        NotificationCenter.default.post(               // keep legacy “changed” signal
            name: HSGoogleSignInNotifications.signInChanged,
            object: nil)

        dismiss(animated: true)
    }
    
    @objc func authFailed() {
        dismiss(animated: true)
    }
    
    @objc func cancel(_ sender: Any?) {
        dismiss(animated: true)
    }
    
    @objc
    func getFiles() {
        
        if let refreshControl = table.refreshControl {
            if !refreshControl.isRefreshing {
                refreshControl.beginRefreshing()
            }
        }
        
        manager.updateAuthoriser()
        manager.sharedWithMe = showShared
        fileList = nil
        
        updateDisplay()
        updateButtons()
        
        manager.fetchFiles(withCompletionHandler: { ticket, fileList, error in
            self.table?.refreshControl?.endRefreshing()
            
            if error != nil {
                let message = "Error: \(error?.localizedDescription ?? "")"
                self.output?.text = message

                let lowercased = error?.localizedDescription.lowercased() ?? ""
                let needsAuthRefresh = lowercased.contains("authentication needs to be updated")
                    || lowercased.contains("unauthorized")
                    || lowercased.contains("invalid credentials")

                if needsAuthRefresh {
                    self.shouldSignInOnAppear = true
                }
            } else {
                if let list = fileList as? GTLRDrive_FileList {
                    self.fileList = list
                }
                else {
                    print("Error: response is not a file list")
                }
            }
            
            self.updateDisplay()
            
        })
    }
    
    func updateDisplay() {
        updateButtons()
        
        
        if let fileList = fileList, let files = fileList.files {
            let filteredFiles = visibleFiles
            if files.count == 0 {
                output?.text = searchBar.text?.isEmpty == false ? "No matching files" : "Folder is empty"
                table?.isHidden = true
            } else if filteredFiles.count == 0 {
                output?.text = "No matching files"
                table?.isHidden = true
            } else {
                table?.isHidden = false
                table?.reloadData()
            }
        }
        else {
            output?.text = ""
           table?.isHidden = true
        }
        
    }
    
    func setupButtons() {
        let segItemsArray = ["Mine", "Shared"]
        let segmentedControl = UISegmentedControl(items: segItemsArray)
        segmentedControl.addTarget(self, action: #selector(mineSharedChanged(_:)), for: .valueChanged)
        segmentedControl.frame = CGRect(x: 0, y: 0, width: 100, height: 30)
        segmentedControl.selectedSegmentIndex = 0
        var segmentedControlButtonItem: UIBarButtonItem? = nil

        segmentedControlButtonItem = UIBarButtonItem(customView: segmentedControl)
   
        self.segmentedControlButtonItem = segmentedControlButtonItem
        
        updateRightButton()
    }
    
    func updateButtons() {
        let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        
        if selectionMode {
            let selectAll = makeBluePill(title: "Select All", action: #selector(selectAllBatch))
            let deselectAll = makeBluePill(title: "Deselect All", action: #selector(deselectAllBatch))
            let flexL = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
            let flexM = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
            let flexR = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
            toolbar?.setItems([flexL, selectAll, flexM, deselectAll, flexR], animated: true)
            return
        }

        toolbar?.setItems([flex, segmentedControlButtonItem], animated: true)
    }

    private func makeBluePill(title: String, action: Selector) -> UIBarButtonItem {
        let btn = UIButton(type: .system)
        btn.backgroundColor = .systemBlue
        btn.setTitleColor(.white, for: .normal)
        btn.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        btn.setTitle(title, for: .normal)
        btn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        btn.sizeToFit()
        btn.layer.cornerRadius = btn.bounds.height * 0.5
        btn.clipsToBounds = true
        btn.addTarget(self, action: action, for: .touchUpInside)
        return UIBarButtonItem(customView: btn)
    }

    @objc func selectAllBatch() {
        guard let files = fileList?.files else { return }
        for f in files where isPickableFile(f) {
            if let id = f.identifier { selectedFiles[id] = f }
        }
        table?.reloadData()
        updateRightButton()
    }

    @objc func deselectAllBatch() {
        selectedFiles = [:]
        table?.reloadData()
        updateRightButton()
    }
    
    // MARK: searching
    @objc func mineSharedChanged(_ sender: UISegmentedControl?) {
        showShared = sender?.selectedSegmentIndex == 1
        
        getFiles()
    }

    public func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        updateDisplay()
    }

    public func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    public func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchBar.text = ""
        searchBar.setShowsCancelButton(false, animated: true)
        searchBar.resignFirstResponder()
        updateDisplay()
    }

    public func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
        searchBar.setShowsCancelButton(true, animated: true)
    }

    public func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
        searchBar.setShowsCancelButton(false, animated: true)
    }
    
    @objc func up(_ sender: Any?) {
        if folderTrail.count > 1 {
            folderTrail.removeLast()
            manager.folderId = folderTrail.last ?? "root"
            updateRightButton()
            getFiles()
        }
    }
    
    func openFolder(_ file: GTLRDrive_File?) {
        guard let folderId = file?.identifier else {
            print("Can't open folder with no identifier")
            return
        }
        let currentFolder = folderTrail.last
        
        if (folderId == currentFolder) {
            return
        } else {
            folderTrail.append(folderId)
            manager.folderId = folderId
            updateRightButton()
            getFiles()
        }
    }
    
    // MARK: table
    func file(for indexPath: IndexPath) -> GTLRDrive_File? {
        let files = visibleFiles
        
        if indexPath.row >= files.count {
            return nil
        }
        
        return files[indexPath.row]
    }
    
    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return visibleFiles.count
    }
    
    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let identifier = "HSDriveFileViewer"
        var cell = tableView.dequeueReusableCell(withIdentifier: identifier)
        if cell == nil {
            cell = UITableViewCell(style: .default, reuseIdentifier: identifier)
            
            let iv = cell?.imageView
            iv?.image = blankImage
            
            let async = AsyncImageView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
            async.contentMode = UIView.ContentMode.center
            
            iv?.addSubview(async)
        }
        
        let async = cell?.imageView?.subviews.first as? AsyncImageView
        let file = self.file(for: indexPath)
        
        if file != nil {
            cell?.textLabel?.text = file?.name
            async?.imageURL = URL(string: file?.iconLink ?? "")
        } else {
            cell?.textLabel?.text = nil
            async?.image = nil
        }

        cell?.tintColor = UIColor(red: 0, green: 0.66, blue: 0.1, alpha: 1)

        // Only audio files (and folders) are pickable — grey out everything else.
        let isPickable = (file?.isFolder() == true) || isPickableFile(file)
        cell?.textLabel?.textColor = isPickable ? UIColor.label : UIColor.tertiaryLabel
        cell?.selectionStyle = isPickable ? .default : .none
        cell?.isUserInteractionEnabled = isPickable

        if selectionMode, let id = file?.identifier, file?.isFolder() != true, isPickableFile(file) {
            cell?.accessoryType = selectedFiles[id] != nil ? .checkmark : .none
        } else {
            cell?.accessoryType = .none
        }

        return cell!
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let file = self.file(for: indexPath)
        if selectionMode {
            tableView.deselectRow(at: indexPath, animated: false)
            if file?.isFolder() == true {
                // selection is keyed by file id, so it survives navigating between folders
                openFolder(file)
                return
            }
            guard let file, let id = file.identifier, isPickableFile(file) else { return }
            if selectedFiles[id] != nil {
                selectedFiles[id] = nil
            } else {
                selectedFiles[id] = file
            }
            updateRightButton()
            tableView.reloadRows(at: [indexPath], with: .none)
            return
        }
        if file?.isFolder() == true {
            openFolder(file)
        } else if isPickableFile(file) {
            dismiss(animated: true) {
                self.completion?(self.manager, file)
            }
        }
    }
}
