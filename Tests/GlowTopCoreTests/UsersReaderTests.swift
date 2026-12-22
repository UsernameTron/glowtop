import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// §11.1's UID filter, the `nobody` trap, `pw_gecos` first-field extraction, `ut_type`
    /// filtering -- all pure, run from fixture rows with no real `getpwent`/`getutxent` call.
    final class UsersReaderTests {
        // MARK: - Accounts

        @Test
        func testNobodyIsExcludedDespitePassingTheUidFloor() throws {
            // `nobody`'s `pw_uid` is -2, which read through the unsigned `uid_t` is 4294967294 --
            // passes a bare `>= 500` and must still be excluded.
            #expect(!(UsersReader.isRealAccount(uid: uid_t(bitPattern: -2))))
            #expect(UsersReader.isRealAccount(uid: 501))
            #expect(UsersReader.isRealAccount(uid: 0))
            #expect(!(UsersReader.isRealAccount(uid: 499)))
        }

        @Test
        func testDuplicatePasswdEntriesAreDeduped() throws {
            let raw = [
                UsersReader.RawAccount(name: "nobody", uid: uid_t(bitPattern: -2), gid: 0, gecos: "", homeDirectory: "/var/empty", shell: "/usr/bin/false"),
                UsersReader.RawAccount(name: "nobody", uid: uid_t(bitPattern: -2), gid: 0, gecos: "", homeDirectory: "/var/empty", shell: "/usr/bin/false"),
                UsersReader.RawAccount(name: "jappleseed", uid: 501, gid: 20, gecos: "J Appleseed,,,", homeDirectory: "/Users/jappleseed", shell: "/bin/zsh"),
            ]
            let accounts = UsersReader.project(raw, admins: ["jappleseed"], groupName: { _ in "staff" })
            #expect(accounts.count == 1)
            #expect(accounts[0].name == "jappleseed")
        }

        @Test
        func testGecosTakesOnlyTheFirstField() throws {
            #expect(UsersReader.firstGecosField("J Appleseed,,,") == "J Appleseed")
            #expect(UsersReader.firstGecosField("Solo Name") == "Solo Name")
            #expect(UsersReader.firstGecosField("") == "")
        }

        @Test
        func testAdminMembershipComesFromTheGroupList() throws {
            let raw = [
                UsersReader.RawAccount(name: "jappleseed", uid: 501, gid: 20, gecos: "J Appleseed", homeDirectory: "/Users/jappleseed", shell: "/bin/zsh"),
                UsersReader.RawAccount(name: "test", uid: 502, gid: 20, gecos: "Test User", homeDirectory: "/Users/test", shell: "/bin/zsh"),
            ]
            let accounts = UsersReader.project(raw, admins: ["root", "jappleseed"], groupName: { _ in "staff" })
            #expect(accounts.first(where: { $0.name == "jappleseed" })?.admin == true)
            #expect(accounts.first(where: { $0.name == "test" })?.admin == false)
        }

        // MARK: - Sessions

        @Test
        func testOnlyUserProcessRecordsAreSessions() throws {
            let now = Date(timeIntervalSince1970: 1_000_000)
            let raw = [
                UsersReader.RawSession(user: "", line: "", host: "", type: Int16(BOOT_TIME), epochSeconds: 900_000),
                UsersReader.RawSession(user: "", line: "", host: "", type: Int16(DEAD_PROCESS), epochSeconds: 900_000),
                UsersReader.RawSession(user: "jappleseed", line: "console", host: "", type: Int16(USER_PROCESS), epochSeconds: 999_000),
            ]
            let sessions = UsersReader.project(raw, now: now)
            #expect(sessions.count == 1)
            #expect(sessions[0].user == "jappleseed")
        }

        @Test
        func testRemoteSessionDetectedFromNonEmptyHost() throws {
            #expect(UsersReader.sessionKind(line: "console", host: "") == .console)
            #expect(UsersReader.sessionKind(line: "ttys000", host: "") == .terminal)
            #expect(UsersReader.sessionKind(line: "ttys001", host: "10.0.0.5") == .remote)
        }
    }
}
