import Testing
@testable import TetherUI

@Suite @MainActor struct SwiftTermSurfaceTests {
    @Test func reportsTheRequestedSize() {
        let surface: any TerminalSurface = SwiftTermSurface(columns: 100, rows: 30)
        #expect(surface.size.columns == 100)
        #expect(surface.size.rows == 30)
    }

    @Test func acceptsBytesAndResets() {
        let surface = SwiftTermSurface()
        surface.feed(Array("hello".utf8))
        surface.reset()
        #expect(surface.size.columns == 80)
    }
}
