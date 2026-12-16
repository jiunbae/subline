import Foundation

/// Preferences kept in memory only. A `UserDefaults(suiteName:)` suite leaves a plist in
/// ~/Library/Preferences even after `removePersistentDomain`, one per test, so the harness uses this.
/// Every getter PlayerModel uses (string, stringArray, dictionary, bool, object) reads through
/// `object(forKey:)`, and every typed setter is routed to the dictionary here.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    private let lock = NSLock()

    init() { super.init(suiteName: nil)! }

    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { set(nil, forKey: key) }
    override func set(_ value: Bool, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Int, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Float, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Double, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ url: URL?, forKey key: String) { set(url as Any?, forKey: key) }
    override func removePersistentDomain(forName domainName: String) {}
    override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {}
}
