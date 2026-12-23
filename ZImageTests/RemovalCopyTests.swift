import XCTest
@testable import ZImager

final class RemovalCopyTests: XCTestCase {
    func testAFolderGridIdIsThePathAndACatalogIdIsNot() {
        XCTAssertEqual(
            FolderRemoval.relativePath(uid: "folder-still:Photos/1999-03-24/fireplace-448-2.png"),
            "Photos/1999-03-24/fireplace-448-2.png"
        )
        XCTAssertEqual(
            FolderRemoval.relativePath(uid: "folder-video:Photos/1999-03-24/clip.mov"),
            "Photos/1999-03-24/clip.mov"
        )
        XCTAssertNil(FolderRemoval.relativePath(uid: "abc123"))
        XCTAssertNil(FolderRemoval.relativePath(uid: "folder-still:Photos/../secret.png"))
        XCTAssertEqual(FolderRemoval.media(uid: "folder-still:Photos/1999-03-24/fireplace-448-2.png"), "photo")
        XCTAssertEqual(FolderRemoval.media(uid: "folder-video:Photos/1999-03-24/clip.mov"), "video")
    }

    func testRemovalSentencesNameTheFileAndTheReason() {
        XCTAssertEqual(
            RemovalCopy.progress(index: 3, total: 12, name: "name.lri"),
            "Moving 3 of 12: name.lri. Copying the whole file into Photos/_Removed."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 0, stayed: 1, mirrorParked: 0, name: "name.lri", reason: .copying, mirrorName: "", mirrorReason: nil),
            "name.lri stayed. It is still being copied."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 0, stayed: 4, mirrorParked: 0, name: "name.lri", reason: .copying, mirrorName: "", mirrorReason: nil),
            "The files stayed. name.lri is still being copied."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 2, stayed: 3, mirrorParked: 0, name: "name.lri", reason: .copying, mirrorName: "", mirrorReason: nil),
            "2 moved to Photos/_Removed. 3 stayed. name.lri is still being copied."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 0, stayed: 1, mirrorParked: 0, name: "name.lri", reason: .unreachable, mirrorName: "", mirrorReason: nil),
            "The helper could not be reached. name.lri stayed."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 0, stayed: 1, mirrorParked: 0, name: "name.lri", reason: .busy, mirrorName: "", mirrorReason: nil),
            "name.lri stayed. A move of that file is already running."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 0, stayed: 1, mirrorParked: 0, name: "name.lri", reason: .catalog, mirrorName: "", mirrorReason: nil),
            "name.lri stayed. The catalog could not record the move."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 0, stayed: 1, mirrorParked: 0, name: "name.lri", reason: .missing, mirrorName: "", mirrorReason: nil),
            "name.lri stayed. It is not in the catalog."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 0, stayed: 1, mirrorParked: 0, name: "name.lri", reason: .refused("token"), mirrorName: "", mirrorReason: nil),
            "name.lri stayed. The helper refused it (token)."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 1, stayed: 0, mirrorParked: 1, name: "name.lri", reason: nil, mirrorName: "name.lri", mirrorReason: nil),
            "Moved to Photos/_Removed on the main server and the mirror."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 2, stayed: 0, mirrorParked: 2, name: "", reason: nil, mirrorName: "", mirrorReason: nil),
            "Moved 2 files to Photos/_Removed on the main server and the mirror."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 1, stayed: 0, mirrorParked: 0, name: "name.lri", reason: nil, mirrorName: "", mirrorReason: nil),
            "Moved to Photos/_Removed."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 4, stayed: 0, mirrorParked: 0, name: "", reason: nil, mirrorName: "", mirrorReason: nil),
            "Moved 4 files to Photos/_Removed."
        )
        XCTAssertEqual(
            RemovalCopy.finished(moved: 1, stayed: 0, mirrorParked: 0, name: "name.lri", reason: nil, mirrorName: "name.lri", mirrorReason: .copying),
            "Moved to Photos/_Removed. The mirror copy of name.lri is still being copied."
        )
    }

    func testRemovalReasonsMapHelperTokensAndTimeouts() {
        XCTAssertEqual(RemovalCopy.reason(token: "busy"), .busy)
        XCTAssertEqual(RemovalCopy.reason(token: "catalog"), .catalog)
        XCTAssertEqual(RemovalCopy.reason(token: "not_found"), .missing)
        XCTAssertEqual(RemovalCopy.reason(token: "library_unavailable"), .unreachable)
        XCTAssertEqual(RemovalCopy.reason(token: "method"), .refused("method"))
        XCTAssertEqual(RemovalCopy.reason(from: URLError(.timedOut), copying: true), .copying)
        XCTAssertEqual(RemovalCopy.reason(from: URLError(.timedOut), copying: false), .unreachable)
        XCTAssertEqual(RemovalCopy.reason(from: HelperError.offline, copying: true), .unreachable)
        XCTAssertEqual(RemovalCopy.reason(from: HelperError.unauthorized, copying: true), .refused("token"))
    }
}
