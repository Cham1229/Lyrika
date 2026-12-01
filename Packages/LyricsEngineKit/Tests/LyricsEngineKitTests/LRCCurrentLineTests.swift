import XCTest
import LyricsEngineKit

final class LRCCurrentLineTests: XCTestCase {
    func testCurrentLineChangesAtTheNextTimestamp() {
        let lyrics = LRCParser.parse("""
            [00:01.00]First line
            [00:04.25]Second line
            """)

        XCTAssertNil(lyrics.currentLine(at: 0.999))
        XCTAssertEqual(lyrics.currentLine(at: 1.000)?.text, "First line")
        XCTAssertEqual(lyrics.currentLine(at: 4.249)?.text, "First line")
        XCTAssertEqual(lyrics.currentLine(at: 4.250)?.text, "Second line")
        XCTAssertEqual(lyrics.currentLine(at: 4.251)?.text, "Second line")
    }
}
