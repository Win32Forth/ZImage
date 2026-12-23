import Foundation

/// Why one Remove from Library file stayed in place.
enum RemovalStayReason: Equatable, Sendable {
    /// The Mac stopped waiting. The helper can still be hashing and copying that file.
    case copying
    case unreachable
    case busy
    case catalog
    case missing
    case refused(String)
}

/// A folder-grid id is `folder-still:` or `folder-video:` plus the path. It is not a catalog id.
enum FolderRemoval {
    static func relativePath(uid: String) -> String? {
        let prefix: String
        if uid.hasPrefix("folder-still:") {
            prefix = "folder-still:"
        } else if uid.hasPrefix("folder-video:") {
            prefix = "folder-video:"
        } else {
            return nil
        }
        let rest = String(uid.dropFirst(prefix.count))
        guard LibraryFlattenAdmit.target(relativePath: rest) != nil else { return nil }
        return rest
    }

    /// Stills are photos. A folder video is looked up as video so a still search does not miss it.
    static func media(uid: String) -> String {
        uid.hasPrefix("folder-video:") ? "video" : "photo"
    }
}

/// Sentences for Remove from Library. The helper copies the whole file before it answers.
enum RemovalCopy {
    static func progress(index: Int, total: Int, name: String) -> String {
        "Moving \(index) of \(total): \(name). Copying the whole file into Photos/_Removed."
    }

    static func mirrorProgress(name: String) -> String {
        "Moving the mirror copy of \(name). Copying the whole file into Photos/_Removed."
    }

    static func reason(token: String) -> RemovalStayReason {
        switch token {
        case "busy":
            return .busy
        case "catalog":
            return .catalog
        case "not_found":
            return .missing
        case "library_unavailable":
            return .unreachable
        default:
            return .refused(token.isEmpty ? "error" : token)
        }
    }

    /// `copying` is true only while waiting on the move itself. A lookup timeout is not a copy.
    static func reason(from error: Error, copying: Bool) -> RemovalStayReason {
        if isTimeout(error) {
            return copying ? .copying : .unreachable
        }
        if let helper = error as? HelperError, helper == .unauthorized {
            return .refused("token")
        }
        return .unreachable
    }

    static func finished(
        moved: Int,
        stayed: Int,
        mirrorParked: Int,
        name: String,
        reason: RemovalStayReason?,
        mirrorName: String,
        mirrorReason: RemovalStayReason?
    ) -> String {
        if stayed == 0 && mirrorReason == nil {
            if mirrorParked > 0 {
                return moved == 1
                    ? "Moved to Photos/_Removed on the main server and the mirror."
                    : "Moved \(moved) files to Photos/_Removed on the main server and the mirror."
            }
            return moved == 1 ? "Moved to Photos/_Removed." : "Moved \(moved) files to Photos/_Removed."
        }
        let file = name.isEmpty ? "The file" : name
        if stayed == 0, let mirrorReason {
            let head = moved == 1
                ? "Moved to Photos/_Removed."
                : "Moved \(moved) files to Photos/_Removed."
            return "\(head) \(mirrorClause(name: mirrorName.isEmpty ? file : mirrorName, reason: mirrorReason))"
        }
        let stayReason = reason ?? .unreachable
        if moved == 0 && stayed <= 1 {
            return alone(name: file, reason: stayReason)
        }
        let lead = moved == 0
            ? "The files stayed. \(groupDetail(name: file, reason: stayReason))"
            : "\(moved) moved to Photos/_Removed. \(stayed) stayed. \(groupDetail(name: file, reason: stayReason))"
        guard let mirrorReason else { return lead }
        let mirrorFile = mirrorName.isEmpty ? file : mirrorName
        return "\(lead) \(mirrorClause(name: mirrorFile, reason: mirrorReason))"
    }

    private static func isTimeout(_ error: Error) -> Bool {
        if let url = error as? URLError, url.code == .timedOut {
            return true
        }
        let bridged = error as NSError
        return bridged.domain == NSURLErrorDomain && bridged.code == NSURLErrorTimedOut
    }

    private static func alone(name: String, reason: RemovalStayReason) -> String {
        switch reason {
        case .copying:
            return "\(name) stayed. It is still being copied."
        case .unreachable:
            return "The helper could not be reached. \(name) stayed."
        case .busy:
            return "\(name) stayed. A move of that file is already running."
        case .catalog:
            return "\(name) stayed. The catalog could not record the move."
        case .missing:
            return "\(name) stayed. It is not in the catalog."
        case .refused(let token):
            return "\(name) stayed. The helper refused it (\(token))."
        }
    }

    private static func groupDetail(name: String, reason: RemovalStayReason) -> String {
        switch reason {
        case .copying:
            return "\(name) is still being copied."
        case .unreachable:
            return "The helper could not be reached. \(name) stayed."
        case .busy:
            return "A move of \(name) is already running."
        case .catalog:
            return "The catalog could not record the move of \(name)."
        case .missing:
            return "\(name) is not in the catalog."
        case .refused(let token):
            return "The helper refused \(name) (\(token))."
        }
    }

    private static func mirrorClause(name: String, reason: RemovalStayReason) -> String {
        switch reason {
        case .copying:
            return "The mirror copy of \(name) is still being copied."
        case .unreachable:
            return "The mirror helper could not be reached. \(name) stayed."
        case .busy:
            return "The mirror copy of \(name) stayed. A move of that file is already running."
        case .catalog:
            return "The mirror copy of \(name) stayed. The catalog could not record the move."
        case .missing:
            return "The mirror copy of \(name) stayed. It is not in the catalog."
        case .refused(let token):
            return "The mirror copy of \(name) stayed. The helper refused it (\(token))."
        }
    }
}
