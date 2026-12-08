import Foundation
import Testing
@testable import TetherCore

@Suite struct FolderMessagesTests {
    private func listing(_ path: String) -> FolderListing {
        FolderListing(requestID: MessageSamples.rid, path: path, folders: [])
    }

    @Test func theParentOfAPathIsTheFolderAbove() {
        #expect(listing("/Users/ada/src").parent == "/Users/ada")
        #expect(listing("/Users/ada/src/").parent == "/Users/ada")
        #expect(listing("/Users").parent == "/")
        #expect(listing("/").parent == nil)
    }

    @Test func anAbsentTruncatedFlagMeansNotTruncated() throws {
        let json = #"{"request_id":"\#(MessageSamples.rid.string)","path":"/","folders":["a"]}"#
        let decoded: FolderListing = try JSONCoding.decode(Data(json.utf8))
        #expect(decoded.truncated == false)
        #expect(!String(decoding: try JSONCoding.encode(decoded), as: UTF8.self).contains("truncated"))
    }
}
