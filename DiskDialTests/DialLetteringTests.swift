import CoreGraphics
import Testing
@testable import DiskDial

@Suite("Dial lettering") @MainActor
struct DialLetteringTests {
    @Test("letters, accents and other scripts are outlines centred on their place")
    func outlines() throws {
        for character: Character in ["a", "W", "7", ".", "é", "文", "ж"] {
            let letter = DialLettering.letter(character)
            let box = try #require(letter.outline).boundingBoxOfPath
            #expect(!box.isEmpty, "\(character)")
            #expect(letter.width > 0 && letter.height > 8)
            #expect(abs(box.midX) < letter.width / 2, "\(character)")
            #expect(abs(box.midY) < letter.height / 2, "\(character)")
        }
        // y runs down the screen, so a full stop sits below the middle.
        #expect(try #require(DialLettering.letter(".").outline).boundingBoxOfPath.midY > 0)
    }

    @Test("a space takes room and draws nothing")
    func space() throws {
        let letter = DialLettering.letter(" ")
        #expect(letter.width > 0)
        #expect(try #require(letter.outline).isEmpty)
    }

    @Test("an emoji has no outline and is drawn as text")
    func emoji() {
        let letter = DialLettering.letter("📁")
        #expect(letter.outline == nil)
        #expect(letter.width > 0)
    }
}
