@MainActor
final class PairedApprovalEligibilityLatch {
    private(set) var entered = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?
    func pause() async {
        entered = true
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        released = true
        let waiting = continuation; continuation = nil
        waiting?.resume()
    }
}
