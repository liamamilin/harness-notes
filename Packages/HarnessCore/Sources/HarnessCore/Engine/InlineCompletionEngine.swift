import Foundation

/// 行内幽灵字补全请求上下文
public struct InlineCompletionRequest: Sendable {
    public let prefixText: String
    public let suffixText: String
    public let documentTitle: String?
    public let style: CompletionStyleProfile
    public let policyStyleRules: [String]
    public let recalledEntries: [RawEntry]
    public let knownAnchorTitles: [String]
    /// 最大输入 Token 预算（用户自定义，范围 256...32768）
    public let maxPromptTokens: Int
    /// 最大输出 Token 上限（用户自定义；0 表示不限制，交由客户端按单次最大补全字数流式截断）
    public let maxOutputTokens: Int

    public init(
        prefixText: String,
        suffixText: String = "",
        documentTitle: String? = nil,
        style: CompletionStyleProfile,
        policyStyleRules: [String] = [],
        recalledEntries: [RawEntry] = [],
        knownAnchorTitles: [String] = [],
        maxPromptTokens: Int = 2048,
        maxOutputTokens: Int = 0
    ) {
        self.prefixText = prefixText
        self.suffixText = suffixText
        self.documentTitle = documentTitle
        self.style = style
        self.policyStyleRules = policyStyleRules
        self.recalledEntries = recalledEntries
        self.knownAnchorTitles = knownAnchorTitles
        self.maxPromptTokens = min(32768, max(256, maxPromptTokens))
        self.maxOutputTokens = maxOutputTokens <= 0 ? 0 : min(16384, max(16, maxOutputTokens))
    }
}

/// 原生行内幽灵字补全引擎（Cursor Tab 风格 + 个人知识库记忆增强）
/// - 严格只产出「紧接光标之后」的续写文本，自动剥离重复前文与多余引号/说明
/// - 严格控制 Max Prompt Tokens（1024/2048）与 Max Output Tokens（64/128），最大化首字与端到端速度
public enum CompletionLanguage: String, Sendable {
    case chinese
    case english
}

public struct InlineCompletionEngine: Sendable {
    public init() {}

    /// 轻量 Token 估算（CJK 约 0.85 token/字，拉丁/ASCII 约 0.28 token/字符，保守上取整）
    public static func estimateTokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var total = 0.0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF, 0x3000...0x303F, 0xFF00...0xFFEF:
                total += 0.85
            default:
                total += 0.28
            }
        }
        return max(1, Int(ceil(total)))
    }

    /// 从末尾保留光标前文，确保估算 Token 数不超过 `maxTokens`
    public static func trimPrefixToTokenBudget(_ text: String, maxTokens: Int) -> String {
        guard maxTokens > 0, !text.isEmpty else { return "" }
        if estimateTokens(text) <= maxTokens { return text }
        var acc = 0.0
        var startIdx = text.endIndex
        while startIdx > text.startIndex {
            let prev = text.index(before: startIdx)
            let ch = text[prev]
            var weight = 0.0
            for scalar in ch.unicodeScalars {
                switch scalar.value {
                case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF, 0x3000...0x303F, 0xFF00...0xFFEF:
                    weight += 0.85
                default:
                    weight += 0.28
                }
            }
            if acc + weight > Double(maxTokens) {
                break
            }
            acc += weight
            startIdx = prev
        }
        return String(text[startIdx...])
    }

    /// 从开头保留光标后文，确保估算 Token 数不超过 `maxTokens`
    public static func trimSuffixToTokenBudget(_ text: String, maxTokens: Int) -> String {
        guard maxTokens > 0, !text.isEmpty else { return "" }
        if estimateTokens(text) <= maxTokens { return text }
        var acc = 0.0
        var endIdx = text.startIndex
        while endIdx < text.endIndex {
            let ch = text[endIdx]
            var weight = 0.0
            for scalar in ch.unicodeScalars {
                switch scalar.value {
                case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF, 0x3000...0x303F, 0xFF00...0xFFEF:
                    weight += 0.85
                default:
                    weight += 0.28
                }
            }
            if acc + weight > Double(maxTokens) {
                break
            }
            acc += weight
            endIdx = text.index(after: endIdx)
        }
        return String(text[..<endIdx])
    }

    /// 依据光标前最近一小段文本判断当前书写语言（中文 / 英文），用于选择提示词语言与长度预算
    public static func detectLanguage(of text: String) -> CompletionLanguage {
        let tail = text.suffix(120)
        var cjk = 0
        var latin = 0
        for scalar in tail.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF:
                cjk += 1
            case 0x41...0x5A, 0x61...0x7A:
                latin += 1
            default:
                break
            }
        }
        if cjk == 0 { return .english }
        return cjk * 3 >= latin ? .chinese : .english
    }

    /// 内置风格的英文指令（自定义风格沿用用户自己写的指令）
    static func englishInstruction(for style: CompletionStyleProfile) -> String {
        switch style.id {
        case "cognitive_expand":
            return "Push the user's idea one level deeper: name the underlying mechanism, mental model, or crisp conceptual distinction that elevates what they just wrote (1-2 punchy sentences). Add genuine cognitive value—NEVER pad with trivial endings like 'etc.', 'and so on', or generic filler."
        case "concise_continue":
            return "Complete the user's thought with high information density (1 sharp sentence): crystallize the mechanism, contrast, or takeaway behind their raw intuition. NEVER end with lazy filler like 'etc.', 'and so on', 'and more', or clichés."
        case "structured_expand":
            return "Extend the user's thought with 1-2 high-signal dimensions, criteria, or concrete examples that sharpen the idea. Keep Markdown tidy. No generic padding or 'etc.' tails."
        case "memory_weave":
            return "Prefer the recalled notes below. If they spark a non-obvious connection or contrast, weave that insight or [[Note Title]] link naturally; otherwise push the current idea one level deeper."
        case "socratic_challenge":
            return "Follow the claim with one sharp counterexample, hidden assumption, or boundary condition where it breaks down (e.g., '— yet this breaks down once...'). Concise and thought-provoking."
        default:
            return style.systemInstruction
        }
    }

    public func complete(
        request: InlineCompletionRequest,
        provider: any LLMProvider,
        model: String
    ) async throws -> String {
        // 按用户配置的 Max Prompt Tokens 预算裁剪前后文，避免上传整篇超大文档
        let promptBudget = min(32768, max(256, request.maxPromptTokens))
        let reservedOverhead = 220
        let contentBudget = max(128, promptBudget - reservedOverhead)
        let suffixBudget = min(512, contentBudget / 5)
        let suffixHead = Self.trimSuffixToTokenBudget(request.suffixText, maxTokens: suffixBudget)
        let suffixUsed = Self.estimateTokens(suffixHead)
        let prefixBudget = max(96, contentBudget - suffixUsed)
        let prefixTail = Self.trimPrefixToTokenBudget(request.prefixText, maxTokens: prefixBudget)

        guard !prefixTail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }

        let language = Self.detectLanguage(of: prefixTail)
        // 英文约 4 字符 ≈ 1 token、中文约 1.5 字 ≈ 1 token：字符预算按语言折算，保证两种语言输出体量一致
        let baseChars = min(400, max(16, request.style.maxCharacters))
        let maxChars = language == .english ? min(600, Int(Double(baseChars) * 2.4)) : baseChars

        var contextSections: [String] = []
        let isEN = language == .english
        if let title = request.documentTitle, !title.isEmpty {
            contextSections.append(isEN ? "Document title: \(title)" : "当前文档标题：\(title)")
        }
        if !request.policyStyleRules.isEmpty {
            let rules = request.policyStyleRules.prefix(4).joined(separator: isEN ? "; " : "；")
            contextSections.append(isEN ? "User writing preferences: \(rules)" : "用户写作风格偏好：\(rules)")
        }
        if request.style.useVaultMemory {
            if !request.knownAnchorTitles.isEmpty {
                let titles = request.knownAnchorTitles.prefix(8).map { "[[\($0)]]" }.joined(separator: isEN ? ", " : "、")
                contextSections.append(isEN ? "Existing notes (cite only if naturally relevant): \(titles)" : "已有笔记（仅在自然相关时可引用）：\(titles)")
            }
            if !request.recalledEntries.isEmpty {
                let memoryLines = request.recalledEntries.prefix(2).enumerated().map { idx, e in
                    "(\(idx + 1)) \(String(e.content.replacingOccurrences(of: "\n", with: " ").prefix(140)))"
                }.joined(separator: "\n")
                contextSections.append(isEN ? "Related past notes:\n\(memoryLines)" : "相关历史随记：\n\(memoryLines)")
            }
        }

        let contextBlock: String
        if contextSections.isEmpty {
            contextBlock = ""
        } else {
            contextBlock = (isEN ? "\n\n[Context]\n" : "\n\n【背景参考】\n") + contextSections.joined(separator: "\n")
        }

        let systemPrompt: String
        let userPrompt: String
        let hasSuffix = !suffixHead.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if isEN {
            systemPrompt = """
            You are a high-signal cognitive co-thinking ghost-text engine inside a personal note editor. Style: "\(request.style.name)".
            \(Self.englishInstruction(for: request.style))

            Rules:
            1. Output ONLY the exact text to insert right at <CURSOR> — no quotes, labels, or meta commentary.
            2. NEVER output lazy, obvious, or low-value tails like "etc.", "and so on", "and more", "for example...", or empty clichés. If the user is listing items, either name the single most illuminating missing element or synthesize the unifying concept/mechanism behind the list.
            3. Every completion must add real cognitive delta: a sharper abstraction, underlying mechanism, crisp contrast, or non-obvious implication.
            4. Never repeat text before <CURSOR>; stay within ~\(maxChars) characters and match the language before <CURSOR>.
            5. Connect seamlessly at <CURSOR> (start with a leading space only when grammar requires one).\(contextBlock)
            """
            userPrompt = hasSuffix
                ? "Fill in at <CURSOR> with a sharp, high-insight continuation that connects to the text after it:\n\n\(prefixTail)<CURSOR>\(suffixHead)"
                : "Continue right at <CURSOR> with a crisp, cognition-expanding continuation:\n\n\(prefixTail)<CURSOR>"
        } else {
            systemPrompt = """
            你是个人认知笔记系统里的「高密度思考共创」行内幽灵字引擎。当前风格：「\(request.style.name)」
            风格指令：\(request.style.systemInstruction)

            规则：
            1. 只输出紧接 <CURSOR> 之后应直接插入的续写文本；严禁引号、前缀标签、解释或客套话。
            2. 严禁输出毫无信息量的敷衍收尾（如「等等」「之类的」「etc.」「综上所述」「换句话说」）。如果用户在列举要素，要么补出最关键却容易漏掉的那个维度，要么直接点破这些要素共同指向的底层机制或核心抽象。
            3. 每次续写都必须提供真实的认知增量：更锋利的本质提炼、底层因果、关键对比或反直觉推论，让用户有「眼前一亮」的启发感。
            4. 严禁重复 <CURSOR> 之前的内容；控制在约 \(maxChars) 字以内，与前文保持同语种。
            5. 与光标处自然衔接，不无故加前导空格。\(contextBlock)
            """
            userPrompt = hasSuffix
                ? "请在 <CURSOR> 处补全高密度、能拓宽认知的续写（需自然衔接后文）：\n\n\(prefixTail)<CURSOR>\(suffixHead)"
                : "请紧接 <CURSOR> 处续写一句有启发感、能把思路往深推一层的内容：\n\n\(prefixTail)<CURSOR>"
        }

        // 尊重用户配置的 maxOutputTokens（0 = 不限制，交由客户端按可见字符上限实时断流，避免思考型对话模型被截断为空）
        let apiMaxTokens: Int? = request.maxOutputTokens > 0 ? request.maxOutputTokens : nil
        let reqOptions = LLMRequestOptions(
            model: model,
            temperature: request.style.temperature,
            maxTokens: apiMaxTokens,
            disableThinking: true
        )

        let stream = provider.streamChat(
            messages: [
                LLMMessage(role: .system, content: systemPrompt),
                LLMMessage(role: .user, content: userPrompt)
            ],
            options: reqOptions
        )

        var buffer = ""
        let hardCap = maxChars + 28
        for try await chunk in stream {
            if Task.isCancelled { return "" }
            buffer.append(chunk)
            if buffer.count >= hardCap {
                break
            }
        }

        return Self.sanitizeCompletion(buffer, prefix: prefixTail, maxChars: maxChars)
    }

    /// 判断光标紧后方的字符是否处于单词/汉字内部（用于自动补全防打扰，避免在单词中间弹出幽灵字）
    public static func isWordContinuationScalar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value == 0x5F { return true } // '_'
        if CharacterSet.alphanumerics.contains(scalar) { return true }
        return false
    }

    // MARK: - 清洗与边界工具（纯函数，单测全覆盖）

    public static func sanitizeCompletion(_ raw: String, prefix: String, maxChars: Int) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")

        // 剥离模型偶发的代码围栏或 <CURSOR> 残留
        if text.hasPrefix("```") {
            if let nl = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: nl)...])
            }
            if text.hasSuffix("```") {
                text = String(text.dropLast(3))
            }
        }
        text = text.replacingOccurrences(of: "<CURSOR>", with: "")

        // 剥离常见的意外引导前缀
        let unwantedPrefixes = ["续写：", "续写:", "补全：", "补全:", "Continuation:", "Output:"]
        for bad in unwantedPrefixes {
            let trimmedLead = text.trimmingCharacters(in: .whitespaces)
            if trimmedLead.hasPrefix(bad) {
                text = String(trimmedLead.dropFirst(bad.count))
                break
            }
        }

        // 去掉外层成对引号
        let trimmed = text.trimmingCharacters(in: .newlines)
        if trimmed.count >= 2,
           ((trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("「") && trimmed.hasSuffix("」"))) {
            text = String(trimmed.dropFirst().dropLast())
        }

        // 去重：如果模型不小心重复了 prefix 末尾的若干字符，精准剥除重叠部分
        let overlapTrimmed = stripPrefixOverlap(completion: text, prefix: prefix)
        text = overlapTrimmed

        // 去掉开头多余换行（除非是列表展开风格）
        while text.hasPrefix("\n\n") {
            text.removeFirst()
        }

        // 如果超出 maxChars，尽量在最近的中英文句末/逗号处优雅截断
        if text.count > maxChars {
            let cutIdx = text.index(text.startIndex, offsetBy: maxChars)
            let head = String(text[..<cutIdx])
            let sentenceStops: Set<Character> = ["。", "！", "？", ".", "!", "?", "\n", "；", ";", "，", ","]
            if let lastStop = head.lastIndex(where: { sentenceStops.contains($0) }),
               head.distance(from: head.startIndex, to: lastStop) >= max(8, maxChars / 2) {
                text = String(head[...lastStop])
            } else {
                text = head
            }
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
    }

    /// 检测 completion 开头是否重复了 prefix 末尾的片段（最长匹配 40 字符）
    private static func stripPrefixOverlap(completion: String, prefix: String) -> String {
        guard !completion.isEmpty, !prefix.isEmpty else { return completion }
        let maxCheck = min(40, min(completion.count, prefix.count))
        for len in stride(from: maxCheck, through: 2, by: -1) {
            let suffixOfPrefix = prefix.suffix(len)
            if completion.hasPrefix(suffixOfPrefix) {
                return String(completion.dropFirst(len))
            }
        }
        return completion
    }

    /// `⌘→` 逐句/逐意群接受：返回下一个自然语义边界（含标点或空格）
    public static func nextClauseChunk(in ghostText: String) -> (accepted: String, remaining: String) {
        guard !ghostText.isEmpty else { return ("", "") }
        let delimiters: Set<Character> = ["，", "。", "；", "！", "？", "、", ",", ".", ";", "!", "?", "\n"]
        var idx = ghostText.startIndex
        var seenContent = false

        while idx < ghostText.endIndex {
            let ch = ghostText[idx]
            let nextIdx = ghostText.index(after: idx)
            if !ch.isWhitespace { seenContent = true }
            if seenContent && delimiters.contains(ch) {
                return (String(ghostText[..<nextIdx]), String(ghostText[nextIdx...]))
            }
            // 若是英文词组，遇到空格且已超过 8 个字符也可自然切分
            if seenContent && ch == " " && ghostText.distance(from: ghostText.startIndex, to: idx) >= 8 {
                return (String(ghostText[..<nextIdx]), String(ghostText[nextIdx...]))
            }
            idx = nextIdx
        }
        return (ghostText, "")
    }
}

/// 前台行内补全轻量缓存（LRU + 前缀延展命中 + TTL），避免同一前文或顺着幽灵字继续打字时重复消耗 Token
public actor InlineCompletionCache {
    private struct Entry: Sendable {
        let styleID: String
        let model: String
        let memoryEnabled: Bool
        let prefixTail: String
        let suffixHead: String
        let completion: String
        var lastUsedAt: Date
    }

    private var entries: [Entry] = []
    private let maxEntries: Int
    private let ttlSeconds: TimeInterval

    public init(maxEntries: Int = 32, ttlSeconds: TimeInterval = 300) {
        self.maxEntries = max(4, maxEntries)
        self.ttlSeconds = max(15, ttlSeconds)
    }

    public func lookup(
        prefix: String,
        suffix: String,
        styleID: String,
        model: String,
        memoryEnabled: Bool
    ) -> String? {
        let now = Date()
        entries.removeAll { now.timeIntervalSince($0.lastUsedAt) > ttlSeconds }

        let pTail = String(prefix.suffix(300))
        let sHead = String(suffix.prefix(80))

        // 1. 精确命中（删改后回到同一前文、或切换标签再回来）
        if let idx = entries.firstIndex(where: {
            $0.styleID == styleID
                && $0.model == model
                && $0.memoryEnabled == memoryEnabled
                && $0.suffixHead == sHead
                && $0.prefixTail == pTail
        }) {
            entries[idx].lastUsedAt = now
            return entries[idx].completion
        }

        // 2. 前缀延展命中：用户顺着上次补全继续敲了几个字，直接返回剩余部分（0 Token、0ms）
        for idx in entries.indices.reversed() {
            let item = entries[idx]
            guard item.styleID == styleID,
                  item.model == model,
                  item.memoryEnabled == memoryEnabled,
                  item.suffixHead == sHead,
                  pTail.count > item.prefixTail.count,
                  pTail.hasPrefix(item.prefixTail) else { continue }

            let typedDelta = String(pTail.dropFirst(item.prefixTail.count))
            if !typedDelta.isEmpty && item.completion.hasPrefix(typedDelta) {
                let remaining = String(item.completion.dropFirst(typedDelta.count))
                if !remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    entries[idx].lastUsedAt = now
                    return remaining
                }
            }
        }

        return nil
    }

    public func store(
        completion: String,
        prefix: String,
        suffix: String,
        styleID: String,
        model: String,
        memoryEnabled: Bool
    ) {
        let cleaned = completion
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let pTail = String(prefix.suffix(300))
        let sHead = String(suffix.prefix(80))
        let now = Date()

        entries.removeAll {
            $0.styleID == styleID
                && $0.model == model
                && $0.memoryEnabled == memoryEnabled
                && $0.suffixHead == sHead
                && $0.prefixTail == pTail
        }
        entries.append(Entry(
            styleID: styleID,
            model: model,
            memoryEnabled: memoryEnabled,
            prefixTail: pTail,
            suffixHead: sHead,
            completion: cleaned,
            lastUsedAt: now
        ))
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    public func clear() {
        entries.removeAll()
    }
}
