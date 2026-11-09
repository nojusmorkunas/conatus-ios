import GRDB
import Testing
@testable import ConatusKit

/// Checks the package and its database dependency are wired up. The real tests arrive with the
/// domain port (phase 1) and the data layer (phase 2).
@Suite struct SetupTests {
    @Test func grdbOpensAnInMemoryDatabase() throws {
        let queue = try DatabaseQueue()
        let answer = try queue.read { db in try Int.fetchOne(db, sql: "SELECT 41 + 1") }
        #expect(answer == 42)
    }

    @Test func schemeMatchesTheServer() {
        // The server's lib/native-app.ts redirects browser sign-in here.
        #expect(Conatus.urlScheme == "com.useconatus.app")
    }
}
