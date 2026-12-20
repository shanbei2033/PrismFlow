import Foundation

/// Privacy-safe diagnostics ring buffer (max 500 entries) with plain-text & shareable file export.
/// Never logs raw playback URIs, cookies, tokens, or file system paths.
public final class DiagnosticsStore: DiagnosticsStoreProtocol, @unchecked Sendable {
    public static let maxEntries: Int = 500

    private let lock = NSLock()
    private var entries: [DiagnosticEntry] = []

    public init() {}

    public func record(_ event: DiagnosticEvent) {
        append(DiagnosticEntry(category: "Event", message: event.rawValue))
    }

    public func recordCatalogMetadata(_ stats: CatalogMetadataStats) {
        let msg = "CatalogMetadata recovered=\(stats.fallbackRecovered) " +
            "noTagsDetected=\(stats.noTagsDetected) partial=\(stats.partialTags) " +
            "cursorOrLookup=\(stats.lookupIssues) reader=\(stats.readerIssues) " +
            "permission=\(stats.permissionFailures) unreadable=\(stats.readFailures)"
        append(DiagnosticEntry(category: "Catalog", message: msg))
    }

    public func recordOnlineLookup(_ diagnostic: OnlineLookupDiagnostic) {
        append(DiagnosticEntry(category: "OnlineLookup", message: diagnostic.toSanitizedLine()))
    }

    public func recordMessage(category: String, message: String) {
        let cleanCategory = String(category.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        let cleanMessage = String(
            message
                .replacingOccurrences(of: #"(?i)\b(?:https?|file|content)://\S+"#, with: "[redacted-url]", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(400)
        )
        guard !cleanMessage.isEmpty else { return }
        append(DiagnosticEntry(category: cleanCategory.isEmpty ? "App" : cleanCategory, message: cleanMessage))
    }

    public func recentEntries(limit: Int = 200) -> [DiagnosticEntry] {
        lock.lock()
        defer { lock.unlock() }
        let clamped = max(0, limit)
        if entries.count <= clamped { return entries }
        return Array(entries.suffix(clamped))
    }

    public func exportLogText() -> String {
        lock.lock()
        let snapshot = entries
        lock.unlock()

        let header = "# PrismFlow iOS Diagnostics Export\n# Entries: \(snapshot.count)\n"
        let lines = snapshot.map { entry in
            "\(entry.timestampMs) [\(entry.category)] \(entry.message)"
        }
        return header + lines.joined(separator: "\n") + "\n"
    }

    public func exportLogToTempFile() throws -> URL {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let suffix = UUID().uuidString.prefix(6)
        let filename = "PrismFlow-iOS-\(stamp)-\(suffix).txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        let text = exportLogText()
        try text.write(to: url, atomically: true, encoding: .utf8)
        record(.logExported)
        return url
    }

    private func append(_ entry: DiagnosticEntry) {
        lock.lock()
        if entries.count >= Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries + 1)
        }
        entries.append(entry)
        lock.unlock()
    }
}
