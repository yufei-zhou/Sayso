import Foundation

/// The language being learned. Each has its own prompt files; the modes work the same in both.
enum Language: String, CaseIterable, Codable {
    case en, fr

    var label: String { rawValue.uppercased() }
    var name: String { self == .en ? "English" : "French" }
}

enum Mode: String, CaseIterable, Codable {
    case polish, reply, zh

    /// What goes in the empty input box.
    func placeholder(_ language: Language) -> String {
        switch self {
        case .polish: "Write or paste your \(language.name)"
        case .reply: "Paste the message you're replying to"
        case .zh: language == .en ? "Write in Chinese" : "Write in Chinese or English"
        }
    }

    func title(_ language: Language) -> String {
        switch self {
        case .polish: "Polish"
        case .reply: "Reply"
        case .zh: language == .en ? "中 → En" : "中 → Fr"
        }
    }
}

enum Voice: String, CaseIterable, Codable {
    case sharp, chill

    var title: String { rawValue.uppercased() }
}

/// The prompt files ship in the app bundle (Resources/prompts for English, Resources/prompts/fr for French; the same
/// files the eval scripts use). `SAYSO_PROMPTS` points at another folder (eval and tests only).
enum PromptFiles {
    static let directory: URL = {
        if let override = ProcessInfo.processInfo.environment["SAYSO_PROMPTS"] {
            return URL(fileURLWithPath: override)
        }
        return Bundle.main.resourceURL!.appendingPathComponent("prompts")
    }()

    static func directory(_ language: Language) -> URL {
        language == .en ? directory : directory.appendingPathComponent(language.rawValue)
    }
}

/// Builds requests from the prompt files: task file (lines tagged [sharp]/[chill] kept only for that voice) +
/// voice file + output format. (Few-shot examples were
/// dropped on 2026-11-11: a blind comparison showed they no longer improved the answers; see eval/README.md, round 6.)
enum Prompts {
    private static func read(_ name: String, _ language: Language) -> String {
        ((try? String(contentsOf: PromptFiles.directory(language).appendingPathComponent(name), encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func instructions(mode: Mode, voice: Voice, language: Language) -> String {
        let tag = #/\[(sharp|chill)\] ?(.*)/#
        let task = read("\(mode.rawValue).md", language).components(separatedBy: "\n").compactMap { line -> String? in
            guard let match = line.wholeMatch(of: tag) else { return line }
            return match.output.1 == voice.rawValue ? String(match.output.2) : nil
        }.joined(separator: "\n")
        let prompt = task + "\n\n" + read("_\(voice.rawValue).md", language) + "\n\n" + read("_format.md", language)
        // Claude always thinks, and now and then drafts out loud in the answer unless told not to (eval/README.md, round 9).
        return Provider.current == .anthropic ? prompt + "\n\n" + read("_claude.md", .en) : prompt
    }

    /// Reply mode sends the received message and the user's optional note in a labelled form the prompt describes.
    static func userTurn(mode: Mode, text: String, note: String) -> String {
        guard mode == .reply else { return text }
        return "Message:\n\(text)" + (note.isEmpty ? "" : "\n\nMy note: \(note)")
    }

    static func input(mode: Mode, voice: Voice, text: String, note: String = "") -> [[String: String]] {
        [["role": "user", "content": userTurn(mode: mode, text: text, note: note)]]
    }

    static func grammar(_ language: Language) -> String { read("grammar.md", language) }
}
