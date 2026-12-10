//  Created by Rob Jonson on 13/10/2015.
//  Copyright © 2015 HobbyistSoftware. All rights reserved.
//

import GoogleAPIClientForREST

extension GTLRDrive_File {
    func isFolder() -> Bool {
        return mimeType == "application/vnd.google-apps.folder"
    }

    /// True for anything the host app will actually be able to import as audio.
    /// Checks mimeType (audio/*, ogg, flac) then falls back to filename extension for
    /// files Drive uploaded with generic application/octet-stream. MIDI is excluded —
    /// Drive tags it as audio/midi, but the importer can't decode it.
    func isAudioFile() -> Bool {
        let disallowedExts: Set<String> = ["mid","midi","kar","xmf","rmi"]
        let ext: String = (name.flatMap { ($0 as NSString).pathExtension.lowercased() }) ?? ""
        if !ext.isEmpty && disallowedExts.contains(ext) { return false }

        if let mime = mimeType?.lowercased() {
            if mime.contains("midi") { return false }
            if mime.hasPrefix("audio/") { return true }
            if mime == "application/ogg" || mime == "application/x-flac" { return true }
        }
        let audioExts: Set<String> = ["mp3","m4a","aac","wav","aif","aiff","aifc","caf","flac","ogg","oga","opus","wma","m4b","m4r"]
        if !ext.isEmpty && audioExts.contains(ext) { return true }
        return false
    }
    
    /// A video the host app can take the sound from (mp4, mov, m4v).
    func isVideoFile() -> Bool {
        let ext: String = (name.flatMap { ($0 as NSString).pathExtension.lowercased() }) ?? ""
        if ["mp4","mov","m4v"].contains(ext) { return true }
        let mime = mimeType?.lowercased() ?? ""
        return mime == "video/mp4" || mime == "video/quicktime" || mime == "video/x-m4v"
    }

    var downloadUrlString:String? {
        
        guard let identifier = identifier, identifier.count != 0  else {
            return nil
        }

        let urlString = "https://www.googleapis.com/drive/v3/files/\(identifier)?alt=media"
        return urlString
    }
    
    var downloadURL:URL? {
        guard let downloadUrlString = downloadUrlString else {
            return nil
        }
        return URL.init(string: downloadUrlString)
    }
}
