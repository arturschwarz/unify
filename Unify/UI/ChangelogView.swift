import SwiftUI

/// Shown once after Unify updated itself (or was updated by hand): what is new in the version now
/// running, from its release notes, in a card in the middle of the window.
struct ChangelogView: View {
    let version: String
    /// The release notes' "What's new" section, in Markdown.
    let notes: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 40, height: 40)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unify Is Up to Date").font(.title3.bold())
                        Text("What’s new in \(version)").foregroundStyle(.secondary)
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(ChangelogText.blocks(notes).enumerated()), id: \.offset) { _, block in
                            if block.bullet {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Circle().fill(Theme.ink).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                                    Text(block.text).fixedSize(horizontal: false, vertical: true)
                                }
                            } else {
                                Text(block.text).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 320)
                HStack {
                    Spacer()
                    Button("Continue", action: close)
                        .keyboardShortcut(.defaultAction)
                    // Escape closes it too.
                    Button("", action: close).keyboardShortcut(.cancelAction).hidden().frame(width: 0)
                }
            }
            .padding(24)
            .frame(width: 440)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("What’s new in Unify \(version)")
        }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.2)) { Updater.shared.dismissChangelog() }
    }
}

/// The notes as paragraphs and bullets, with their bold and links as Markdown gives them.
enum ChangelogText {
    struct Block {
        let text: AttributedString
        let bullet: Bool
    }

    static func blocks(_ notes: String) -> [Block] {
        notes.components(separatedBy: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let bullet = trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ")
            let body = bullet ? String(trimmed.dropFirst(2)) : trimmed
            let text = (try? AttributedString(markdown: body, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(body)
            return Block(text: text, bullet: bullet)
        }
    }
}
