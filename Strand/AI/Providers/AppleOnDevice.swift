import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Availability of Apple's on-device Foundation Model (Apple Intelligence).
/// Ungated so callers on iOS 17–25 / macOS 13–25 compile without `#if` boilerplate.
enum AppleOnDeviceStatus: Equatable {
    case available
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case unsupportedOS
    case unavailable

    static var current: AppleOnDeviceStatus {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return .deviceNotEligible
                case .appleIntelligenceNotEnabled:
                    return .appleIntelligenceNotEnabled
                case .modelNotReady:
                    return .modelNotReady
                @unknown default:
                    return .unavailable
                }
            }
        }
        #endif
        return .unsupportedOS
    }

    var isAvailable: Bool { self == .available }

    var userMessage: String {
        switch self {
        case .available:
            return String(localized: "Available on this iPhone — runs fully offline with no API key.")
        case .deviceNotEligible:
            return String(localized: "This device does not support Apple Intelligence.")
        case .appleIntelligenceNotEnabled:
            return String(localized: "Turn on Apple Intelligence in Settings › Apple Intelligence & Siri to use this coach.")
        case .modelNotReady:
            return String(localized: "The Apple Intelligence model is still downloading or getting ready. Please try again in a few minutes.")
        case .unsupportedOS:
            return String(localized: "Requires iOS 26 or later with Apple Intelligence.")
        case .unavailable:
            return String(localized: "Apple Intelligence is temporarily unavailable. Please try again later.")
        }
    }
}

/// Compact context fitter for the ~4k-token on-device window (instructions + prompt + reply).
/// Pure so it can be unit-tested and reused for a tighter retry if the model reports context overflow.
enum AppleOnDeviceBudget {
    struct Fit {
        let instructions: String
        let prompt: String
    }

    static func fit(
        systemPrompt: String,
        messages: [(role: ChatMessage.Role, content: String)],
        scale: Double = 1.0
    ) -> Fit {
        let maxInstructions = max(400, Int(1_600 * scale))
        let maxContext = max(800, Int(3_800 * scale))
        let maxHistory = max(400, Int(2_400 * scale))
        let maxQuestion = max(300, Int(900 * scale))

        let instructions = clip(systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines), limit: maxInstructions)

        guard !messages.isEmpty else { return Fit(instructions: instructions, prompt: "") }

        let marker = "\n\n---\n\nQuestion: "
        var contextBlock = ""
        var turns: [(role: ChatMessage.Role, content: String)] = []

        for (index, msg) in messages.enumerated() {
            if index == 0, msg.role == .user, let range = msg.content.range(of: marker) {
                let rawContext = String(msg.content[..<range.lowerBound])
                let rawQuestion = String(msg.content[range.upperBound...])
                contextBlock = trimContext(rawContext, limit: maxContext)
                turns.append((.user, rawQuestion))
            } else {
                turns.append(msg)
            }
        }

        let currentTurn = turns.removeLast()
        let currentQuestion = clip(currentTurn.content.trimmingCharacters(in: .whitespacesAndNewlines), limit: maxQuestion)

        // Keep the most recent turns that fit within the history budget, dropping older middle turns first.
        var keptHistory: [String] = []
        var usedHistory = 0
        for turn in turns.reversed() {
            let prefix = turn.role == .user ? "User: " : "Coach: "
            let line = prefix + clip(turn.content.trimmingCharacters(in: .whitespacesAndNewlines), limit: 500)
            let cost = line.count + 2
            if usedHistory + cost > maxHistory { break }
            keptHistory.append(line)
            usedHistory += cost
        }
        keptHistory.reverse()

        var parts: [String] = []
        if !contextBlock.isEmpty { parts.append(contextBlock) }
        if !keptHistory.isEmpty { parts.append("Recent conversation:\n" + keptHistory.joined(separator: "\n")) }
        parts.append("Question: " + currentQuestion)

        return Fit(instructions: instructions, prompt: parts.joined(separator: "\n\n"))
    }

    /// Drops trailing detail lines first so the top summary and most recent days survive within the budget.
    private static func trimContext(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        var kept: [String] = []
        var used = 0
        for line in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(line)
            let cost = s.count + 1
            if used + cost > limit { break }
            kept.append(s)
            used += cost
        }
        if kept.isEmpty { return clip(trimmed, limit: limit) }
        return kept.joined(separator: "\n")
    }

    private static func clip(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let idx = text.index(text.startIndex, offsetBy: max(0, limit - 1))
        return String(text[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

/// On-device AI coach client backed by Apple's FoundationModels framework (iOS 26+).
/// Never makes network requests and never requires an API key.
struct AppleOnDeviceClient: AIProviderClient {
    func fetchModels(key: String, session: URLSession) async throws -> [String] {
        []
    }

    func send(
        key: String,
        model: String,
        systemPrompt: String,
        messages: [(role: ChatMessage.Role, content: String)],
        session: URLSession
    ) async throws -> String {
        let status = AppleOnDeviceStatus.current
        guard status.isAvailable else { throw AICoachError.onDevice(status.userMessage) }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            return try await respond(systemPrompt: systemPrompt, messages: messages, scale: 1.0, canRetry: true)
        }
        #endif
        throw AICoachError.onDevice(AppleOnDeviceStatus.unsupportedOS.userMessage)
    }

    func stream(
        key: String,
        model: String,
        systemPrompt: String,
        messages: [(role: ChatMessage.Role, content: String)],
        session: URLSession,
        onDelta: (String) -> Void
    ) async throws {
        let status = AppleOnDeviceStatus.current
        guard status.isAvailable else { throw AICoachError.onDevice(status.userMessage) }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            try await streamRespond(systemPrompt: systemPrompt, messages: messages, scale: 1.0, canRetry: true, onDelta: onDelta)
            return
        }
        #endif
        throw AICoachError.onDevice(AppleOnDeviceStatus.unsupportedOS.userMessage)
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private func respond(
        systemPrompt: String,
        messages: [(role: ChatMessage.Role, content: String)],
        scale: Double,
        canRetry: Bool
    ) async throws -> String {
        let fit = AppleOnDeviceBudget.fit(systemPrompt: systemPrompt, messages: messages, scale: scale)
        // Fresh session per turn: AICoach already manages the sliding history, so reusing a session
        // would double-count prior turns inside the ~4k-token window.
        let lmSession = LanguageModelSession(instructions: fit.instructions)
        do {
            let response = try await lmSession.respond(to: fit.prompt)
            return response.content
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = error, canRetry {
                return try await respond(systemPrompt: systemPrompt, messages: messages, scale: scale * 0.5, canRetry: false)
            }
            throw mapGenerationError(error)
        } catch {
            throw AICoachError.onDevice(error.localizedDescription)
        }
    }

    @available(iOS 26.0, macOS 26.0, *)
    private func streamRespond(
        systemPrompt: String,
        messages: [(role: ChatMessage.Role, content: String)],
        scale: Double,
        canRetry: Bool,
        onDelta: (String) -> Void
    ) async throws {
        let fit = AppleOnDeviceBudget.fit(systemPrompt: systemPrompt, messages: messages, scale: scale)
        let lmSession = LanguageModelSession(instructions: fit.instructions)
        var previous = ""
        do {
            let stream = lmSession.streamResponse(to: fit.prompt)
            for try await snapshot in stream {
                let current = snapshot.content
                if current.hasPrefix(previous) {
                    let delta = String(current.dropFirst(previous.count))
                    if !delta.isEmpty { onDelta(delta) }
                    previous = current
                } else if current.count > previous.count {
                    // Rare rewrite: keep emitting only the newly added tail so the transcript stays monotonic.
                    let delta = String(current.dropFirst(previous.count))
                    if !delta.isEmpty { onDelta(delta) }
                    previous = current
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = error, canRetry, previous.isEmpty {
                try await streamRespond(systemPrompt: systemPrompt, messages: messages, scale: scale * 0.5, canRetry: false, onDelta: onDelta)
                return
            }
            throw mapGenerationError(error)
        } catch {
            throw AICoachError.onDevice(error.localizedDescription)
        }
    }

    @available(iOS 26.0, macOS 26.0, *)
    private func mapGenerationError(_ error: LanguageModelSession.GenerationError) -> AICoachError {
        switch error {
        case .exceededContextWindowSize:
            return .onDevice(String(localized: "This conversation is too long for the on-device model. Start a new conversation to continue."))
        case .assetsUnavailable:
            return .onDevice(AppleOnDeviceStatus.modelNotReady.userMessage)
        case .guardrailViolation:
            return .onDevice(String(localized: "Apple Intelligence cannot answer this request."))
        case .unsupportedLanguageOrLocale:
            return .onDevice(String(localized: "This language is not supported by Apple Intelligence on this device."))
        case .concurrentRequests:
            return .onDevice(String(localized: "Apple Intelligence is busy with another request. Please try again in a moment."))
        @unknown default:
            return .onDevice(error.localizedDescription)
        }
    }
    #endif
}
