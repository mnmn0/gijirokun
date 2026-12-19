import Foundation
import Translation

enum TranslationReadiness {
    /// モデルが入っていて、すぐ翻訳できる。
    case ready
    /// 対応しているがモデルのダウンロードが必要。
    case needsDownload
    case unsupported
}

enum TranslatorError: LocalizedError {
    case unsupported(SpokenLanguage)
    case modelNotInstalled(SpokenLanguage)

    var errorDescription: String? {
        switch self {
        case .unsupported(let language):
            "この Mac では\(language.displayName)から日本語への翻訳に対応していません。"
        case .modelNotInstalled(let language):
            "\(language.displayName)→日本語の翻訳モデルがまだ入っていません。"
        }
    }
}

/// macOS 標準のオンデバイス翻訳(Translation フレームワーク)で日本語へ訳す。
@MainActor
final class Translator {
    static let target = Locale.Language(identifier: "ja")

    static func source(for language: SpokenLanguage) -> Locale.Language {
        Locale.Language(identifier: language.rawValue)
    }

    static func readiness(for language: SpokenLanguage) async -> TranslationReadiness {
        switch await LanguageAvailability().status(from: source(for: language), to: target) {
        case .installed: .ready
        case .supported: .needsDownload
        case .unsupported: .unsupported
        @unknown default: .unsupported
        }
    }

    private var sessions: [SpokenLanguage: TranslationSession] = [:]

    /// 原文と同じ順番で日本語訳を返す。
    func translate(_ texts: [String], from language: SpokenLanguage) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        let session = try await session(for: language)
        let requests = texts.enumerated().map { index, text in
            TranslationSession.Request(sourceText: text, clientIdentifier: String(index))
        }
        var translated = texts.map { _ in "" }
        for response in try await session.translations(from: requests) {
            if let id = response.clientIdentifier, let index = Int(id), translated.indices.contains(index) {
                translated[index] = response.targetText
            }
        }
        return translated
    }

    private func session(for language: SpokenLanguage) async throws -> TranslationSession {
        if let existing = sessions[language] { return existing }
        switch await Self.readiness(for: language) {
        case .ready: break
        case .needsDownload: throw TranslatorError.modelNotInstalled(language)
        case .unsupported: throw TranslatorError.unsupported(language)
        }
        let session = TranslationSession(installedSource: Self.source(for: language), target: Self.target)
        sessions[language] = session
        return session
    }
}
