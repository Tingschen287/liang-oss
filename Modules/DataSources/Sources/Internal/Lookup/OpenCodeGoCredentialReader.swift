import Foundation
import Quotas

/// OpenCode v2 migrated auth.json into its own database. Once the credential
/// table exists it is authoritative: logout must never resurrect a legacy key.
/// The key is read in-process and is never saved, logged or passed to a command.
struct OpenCodeGoCredentialReader: CredentialFinding {
    let homeDirectory: URL
    let environment: @Sendable (String) -> String?

    func find() throws -> FoundCredential? {
        do { return try read() }
        catch { throw UsageError.executionFailed("Credential read failed") }
    }

    private func read() throws -> FoundCredential? {
        let data = Paths.resolve("${XDG_DATA_HOME:-~/.local/share}", homeDirectory: homeDirectory, environment: environment)
        let override = environment("OPENCODE_DB").flatMap { $0.isEmpty ? nil : $0 }
        let path: String
        if let override {
            // OpenCode resolves relative OPENCODE_DB values under its data directory.
            path = override.hasPrefix("/") ? override : data + "/opencode/" + override
        } else {
            path = data + "/opencode/opencode.db"
        }
        if FileManager.default.fileExists(atPath: path),
           try ReadOnlyQuery.tables(at: path, name: "OpenCode credentials").contains("credential") {
            let rows = try ReadOnlyQuery.rows(at: path, query: """
                SELECT value, active FROM credential WHERE integration_id = 'opencode-go'
                """, name: "OpenCode credentials")
            let active = rows.filter { $0["active"] == "1" }
            // Do not guess between accounts. A sole unflagged record is legacy v2.
            let candidates = active.isEmpty && rows.count == 1 && rows[0]["active"] == nil ? rows : active
            guard !candidates.isEmpty else { return nil }
            guard candidates.count == 1,
                  let text = candidates[0]["value"],
                  let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  value["type"] as? String == "key",
                  let key = value["key"] as? String else {
                throw UsageError.executionFailed("Credential read failed")
            }
            let token = Credential.trimmed(key)
            guard !token.isEmpty else { return nil }
            return FoundCredential(credential: Credential(["token": token]), save: nil)
        }
        // An explicitly selected database must never borrow a different install's key.
        guard override == nil else { return nil }
        let legacy = URL(fileURLWithPath: data + "/opencode/auth.json")
        guard FileManager.default.fileExists(atPath: legacy.path) else { return nil }
        guard let document = try JSONSerialization.jsonObject(with: Data(contentsOf: legacy)) as? [String: Any] else {
            throw UsageError.executionFailed("Credential read failed")
        }
        guard let go = document["opencode-go"] else { return nil }
        guard let record = go as? [String: Any], let key = record["key"] as? String else {
            throw UsageError.executionFailed("Credential read failed")
        }
        let token = Credential.trimmed(key)
        guard !token.isEmpty else { return nil }
        return FoundCredential(credential: Credential(["token": token]), save: nil)
    }
}
