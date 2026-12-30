import Foundation

/// Remembers what was read from compressed sessions, so that a refresh doesn't
/// decompress them again. Codex writes an archive once and whole, so unlike
/// `IncrementalFileCache` there is nothing to resume.
///
/// Decompressing happens on this actor, never on the main actor.
actor CodexArchiveCache {
    /// `nil` for a damaged archive, which stays damaged until it is replaced.
    private var entries: [SessionFile: CodexSessionFileState?] = [:]

    /// `nil` when the archive can't be read.
    func state(for file: SessionFile, index: SessionIndex<CodexSessionFileState>?) throws -> CodexSessionFileState? {
        if let known = entries[file] { return known }
        do {
            let state = try CodexArchive.readCompressed(file, index: index)
            entries[file] = .some(state)
            return state
        } catch {
            // A refresh that was cancelled says nothing about the archive.
            try Task.checkCancellation()
            Log.provider.debug("Skipped an unreadable Codex archive")
            entries[file] = .some(nil)
            return nil
        }
    }

    /// Forgets archives that are gone, changed or too old.
    func retain(only files: Set<SessionFile>) {
        entries = entries.filter { files.contains($0.key) }
    }
}
