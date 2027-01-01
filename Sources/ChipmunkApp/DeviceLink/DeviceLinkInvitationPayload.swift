import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Network

/// Out-of-band enrollment text for a short-lived *existing* invitation.
/// This is not a URL, route discovery, authentication, or a connection request.
/// Do not persist it, log it, put it on the clipboard automatically or open it
/// through a system URL handler. The encrypted pairing still verifies both
/// screens and needs a separate approval on the host.
struct DeviceLinkInvitationPayload: Equatable, Sendable {
    enum Problem: LocalizedError, Equatable {
        case invalid, expired, clock
        var errorDescription: String? {
            switch self {
            case .invalid: return "This is not a valid Chipmunk invitation. Use a current QR or enter the details manually."
            case .expired: return "This invitation has expired. Create a new invitation on your Mac."
            case .clock: return "The invitation time is inconsistent. Check both devices’ clocks or enter the details manually."
            }
        }
    }

    static let prefix = "CHIPMUNK-INVITE/1/"
    static let maximumBytes = 160
    /// The host enforces five minutes and a monotonic deadline. A small local
    /// clock tolerance permits display/import but never extends host authority.
    static let maximumFuture: TimeInterval = 360
    let address: String
    let port: UInt16
    let expires: Date
    private let key: Data
    var code: String { DeviceLinkWire.format(key) }
    private var hex: String { key.map { String(format: "%02X", $0) }.joined() }
    var encoded: String {
        Self.prefix + address + "/" + String(port) + "/" +
        String(Int64(expires.timeIntervalSince1970)) + "/" + hex
    }

    init(address: String, port: UInt16, code: String, expires: Date, now: Date = Date()) throws {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.utf8.count <= 15, let ip = try? DeviceLinkWire.address(input),
              ip.rawValue.map({ String($0) }).joined(separator: ".") == input, port != 0,
              code.utf8.count <= 80, let key = try? DeviceLinkWire.invitationKey(code), key.count == 16 else {
            throw Problem.invalid
        }
        let rawSeconds = expires.timeIntervalSince1970
        guard rawSeconds.isFinite, (1...253_402_300_799).contains(rawSeconds),
              now.timeIntervalSince1970.isFinite else { throw Problem.clock }
        let rounded = Date(timeIntervalSince1970: floor(rawSeconds))
        guard rounded > now else { throw Problem.expired }
        guard rounded.timeIntervalSince(now) <= Self.maximumFuture else { throw Problem.clock }
        self.address = input; self.port = port; self.key = key; self.expires = rounded
    }

    static func decode(_ text: String, now: Date = Date()) throws -> Self {
        guard text.utf8.count <= maximumBytes else { throw Problem.invalid }
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = input.split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 6, fields[0] == "CHIPMUNK-INVITE", fields[1] == "1",
              let port = UInt16(fields[3]), port > 0, String(port) == fields[3],
              let seconds = Int64(fields[4]), seconds > 0, String(seconds) == fields[4],
              fields[5].utf8.count == 32,
              fields[5].utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else {
            throw Problem.invalid
        }
        let payload = try Self(address: String(fields[2]), port: port, code: String(fields[5]),
            expires: Date(timeIntervalSince1970: Double(seconds)), now: now)
        // Reject mixed-case, noncanonical routes, extra fields, encodings,
        // embedded delimiters, queries, path rewriting or alternate versions.
        guard payload.encoded.utf8.elementsEqual(input.utf8) else { throw Problem.invalid }
        return payload
    }

    func current(at now: Date) -> Bool {
        now.timeIntervalSince1970.isFinite && now < expires && expires.timeIntervalSince(now) <= Self.maximumFuture
    }

    /// A rendered QR or imported form cannot become a different invitation
    /// merely because the host issued a new code or the user edited fields.
    func matches(code: String, expiry: Date) -> Bool {
        let seconds = expiry.timeIntervalSince1970
        guard seconds.isFinite, (1...253_402_300_799).contains(seconds), code.utf8.count <= 80,
              let current = try? DeviceLinkWire.invitationKey(code) else { return false }
        return key == current && Date(timeIntervalSince1970: floor(seconds)) == expires
    }

    func matchesForm(address: String, port: String, code: String) -> Bool {
        self.address == address && String(self.port) == port &&
        code.utf8.count <= 80 && (try? DeviceLinkWire.invitationKey(code)) == key
    }
}

/// Pure local QR generation, no network, file, camera or clipboard access.
/// The opaque one-time code is present only in this in-memory image.
enum DeviceLinkInvitationQR {
    static func image(_ payload: DeviceLinkInvitationPayload, now: Date = Date()) -> CGImage? {
        guard payload.current(at: now) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.encoded.utf8)
        filter.correctionLevel = "M"
        guard let raw = filter.outputImage else { return nil }
        let modules = raw.extent.width
        guard modules >= 21, modules <= 177, raw.extent.height == modules else { return nil }
        let scaled = raw.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let extent = scaled.extent.insetBy(dx: -32, dy: -32)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
        let quiet = scaled.composited(over: white).cropped(to: extent)
        return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(quiet, from: extent)
    }
}
