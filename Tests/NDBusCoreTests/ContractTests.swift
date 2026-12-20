import XCTest
@testable import NDBusCore

final class ContractTests: XCTestCase {
    func testControlMessageRoundTrip() throws {
        let envelope = ControlEnvelope(id: 7, replyTo: 3, message: .setRoute(route: .remoteOutputToLocal, enabled: true))
        var codec = ControlLineCodec()
        let result = codec.feed(try ControlLineCodec.encode(envelope))
        XCTAssertEqual(result.envelopes, [envelope])
    }
}
