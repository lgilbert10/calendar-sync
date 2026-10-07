import Foundation

/// Invitation metadata is displayed as reference text, never as new invitations.
struct SourceEventDetails: Hashable {
    var notes: String? = nil
    var url: URL? = nil
    var organizer: String? = nil
    var attendees: [String] = []

    var unifiedNotes: String? {
        var sections: [String] = []
        if let notes, !notes.isEmpty { sections.append(notes) }
        if let url { sections.append("Source event URL: \(url.absoluteString)") }
        if let organizer { sections.append("Organizer: \(organizer)") }
        if !attendees.isEmpty {
            sections.append("Invitees (from source event):\n" + attendees.sorted().joined(separator: "\n"))
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }
}
