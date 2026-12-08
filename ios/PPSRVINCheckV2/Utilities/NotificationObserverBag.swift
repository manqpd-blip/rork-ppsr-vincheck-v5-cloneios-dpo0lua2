import Foundation

/// Holds block-based notification observers and unregisters them on release.
///
/// `NotificationCenter.addObserver(forName:object:queue:using:)` returns a token
/// that the caller must hand back, and the owner is usually the natural place to
/// do it — except that a main-actor owner cannot touch its own isolated stored
/// properties from `deinit`. Owning the tokens here sidesteps that: this type is
/// `nonisolated`, so its `deinit` can read its own storage, and removal happens
/// exactly when the owner is released without the owner writing any teardown.
///
/// The alternative — leaving observers registered — is not harmless. A closure
/// registered with the default centre is retained by it forever, and anything
/// the closure captures is retained with it, so an owner that is rebuilt during
/// normal use leaks a full copy of itself every time.
nonisolated final class NotificationObserverBag {
    private let lock = NSLock()
    private var tokens: [any NSObjectProtocol] = []

    func keep(_ token: any NSObjectProtocol) {
        lock.lock()
        defer { lock.unlock() }
        tokens.append(token)
    }

    /// Unregisters everything early. Safe to call more than once.
    func removeAll() {
        let snapshot: [any NSObjectProtocol]
        lock.lock()
        snapshot = tokens
        tokens.removeAll()
        lock.unlock()
        for token in snapshot {
            NotificationCenter.default.removeObserver(token)
        }
    }

    deinit {
        // deinit is exclusive; no concurrent keep/removeAll can race here.
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}
