import CryptoKit
import XCTest
@testable import Jotfinch

final class AccountTests: XCTestCase {
    private let server = URL(string:"https://notes.example")!
    private let a = Account(id:"one",email:"same@example.invalid",name:"相同显示名")
    private let b = Account(id:"two",email:"same@example.invalid",name:"相同显示名")

    func testProfileIsolationAcrossUsersAndServices() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(newID())
        defer { try? FileManager.default.removeItem(at:root) }
        let local = try Store(at:root)
        let first = try Profile(service:server,user:a)
        let second = try Profile(service:server,user:b)
        let elsewhere = try Profile(service:URL(string:"https://elsewhere.example")!,user:a)
        XCTAssertNotEqual(first.space,second.space)
        XCTAssertNotEqual(first.credential,elsewhere.credential)
        XCTAssertThrowsError(try first.validate(b))
        let n = Note(blocks:[Block(runs:[Run(text:"仅存本机")])])
        try local.save(n)
        try Profile.select(first,in:root)
        let left = try Store(at:first.directory(inside:root))
        XCTAssertNil(try left.record(n.id))
        let privateNote = Note(blocks:[Block(type:.check,runs:[Run(text:"账号一的清单")])])
        try left.save(privateNote)
        let op = try XCTUnwrap(left.next())
        let image = newID()
        try left.putImage(Data([0,1,2]),id:image,mime:"image/png",local:true)
        try left.setMetadata("5",for:"cursor")
        try left.setMetadata(privateNote.id,for:"desktop")
        for user in [second,elsewhere] {
            try Profile.select(user,in:root)
            let right = try Store(at:user.directory(inside:root))
            XCTAssertNil(try right.next())
            XCTAssertEqual(try right.cursor(),0)
            XCTAssertNil(try right.metadata("desktop"))
            XCTAssertTrue(try right.pendingImages().isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath:try right.imageURL(image).path))
            XCTAssertEqual(try Profile.selected(in:root),user)
        }
        try Profile.select(nil,in:root)
        XCTAssertNil(try Profile.selected(in:root))
        XCTAssertEqual(try local.record(n.id)?.note,n)
        XCTAssertNil(try local.record(privateNote.id))
        let reopened = try Store(at:first.directory(inside:root))
        XCTAssertEqual(try reopened.next(),op)
        XCTAssertEqual(try reopened.cursor(),5)
        XCTAssertEqual(try reopened.metadata("desktop"),privateNote.id)
        XCTAssertEqual(try reopened.pendingImages().first?.0,image)
    }

    func testLoginUsesPKCEAndUniqueState() throws {
        let attempt = try LoginAttempt("https://notes.example/")
        let other = try LoginAttempt("https://notes.example")
        XCTAssertEqual(attempt.verifier.count,43)
        XCTAssertNotEqual(attempt.verifier,other.verifier)
        XCTAssertNotEqual(attempt.state,other.state)
        let start = attempt.startURL(switching:true)
        let parts = try XCTUnwrap(URLComponents(url:start,resolvingAgainstBaseURL:false))
        let items = try XCTUnwrap(parts.queryItems)
        let query = Dictionary(uniqueKeysWithValues:items.map { ($0.name,$0.value ?? "") })
        XCTAssertEqual(start.path,"/api/auth/oidc/start")
        XCTAssertEqual(query["state"],attempt.state)
        XCTAssertEqual(query["client"],"mac")
        XCTAssertEqual(query["switch"],"1")
        XCTAssertFalse(start.absoluteString.contains(attempt.verifier))
        let challenge = Data(SHA256.hash(data:Data(attempt.verifier.utf8)))
            .base64EncodedString().replacingOccurrences(of:"/",with:"_")
            .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"=",with:"")
        XCTAssertEqual(query["challenge"],challenge)
        XCTAssertThrowsError(try LoginAttempt("http://notes.example"))
    }

    func testOnlyExpectedCallbackIsAccepted() throws {
        let request = try LoginAttempt("http://localhost:3031")
        let route = "jotfinch://auth/callback"
        let valid = "?state="+request.state+"&code=sample"
        XCTAssertEqual(try request.ticket(URL(string:route+valid)!),"sample")
        for invalid in ["other://auth/callback"+valid,
                        "jotfinch://auth@foreign/callback"+valid,
                        "jotfinch://auth:123/callback"+valid,
                        "jotfinch://auth/other"+valid,
                        route+"?code=sample",route+"?state=wrong&code=sample",
                        route+valid+"&state=bad",route+valid+"&code=bad",
                        route+valid+"&error=blocked",route+valid+"#other"] {
            XCTAssertThrowsError(try request.ticket(URL(string:invalid)!))
        }
    }
}
