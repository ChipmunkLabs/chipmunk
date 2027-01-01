import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectFileIdentityTests {
    @Test func sameInodeAndNormalizedEquivalentPathOrContentsAreNotExactVersions() {
        let original = ProjectFile(id: "caf\u{00E9}.swift", text: "let value = \"caf\u{00E9}\"\n", device: 1, inode: 2, mode: 0o100600, modifiedSeconds: 123, modifiedNanos: 456)
        let pathAlias = ProjectFile(id: "cafe\u{0301}.swift", text: original.text, device: original.device, inode: original.inode, mode: original.mode, modifiedSeconds: original.modifiedSeconds, modifiedNanos: original.modifiedNanos)
        let textAlias = ProjectFile(id: original.id, text: "let value = \"cafe\u{0301}\"\n", device: original.device, inode: original.inode, mode: original.mode, modifiedSeconds: original.modifiedSeconds, modifiedNanos: original.modifiedNanos)
        // Swift canonical-equivalent Strings compare equal, but a reviewed
        // path/version must bind its actual raw filesystem/source bytes.
        #expect(original.id == pathAlias.id && original.text == textAlias.text)
        #expect(original != pathAlias && !original.sameVersion(as: pathAlias))
        #expect(original != textAlias && !original.sameVersion(as: textAlias))
        #expect([original] != [pathAlias] && [original] != [textAlias])
        #expect(original.sameVersion(as: original))
    }
}
