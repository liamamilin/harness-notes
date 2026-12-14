import AppKit
import Foundation
import HarnessCore
import Observation

extension AppState {
    // MARK: - 行内幽灵字补全风格管理与轻量快轨请求

    func updateCompletionSettings(_ mutate: (inout CompletionSettings) -> Void) {
        mutate(&completionSettings)
        completionSettings.debounceMilliseconds = min(1500, max(250, completionSettings.debounceMilliseconds))
        completionSettings.pauseMilliseconds = min(2500, max(500, completionSettings.pauseMilliseconds))
        completionSettings.maxPromptTokens = min(32768, max(256, completionSettings.maxPromptTokens))
        completionSettings.maxOutputTokens = completionSettings.maxOutputTokens <= 0 ? 0 : min(16384, max(16, completionSettings.maxOutputTokens))
        let latest = completionSettings
        UserDefaults.standard.set(latest.activeStyleID, forKey: "HarnessNotes.completionActiveStyleID")
        guard let policyStore else { return }
        Task {
            guard self.policyStore === policyStore else { return }
            do {
                try await policyStore.saveCompletionSettings(latest)
            } catch {
                guard self.policyStore === policyStore else { return }
                lastErrorMessage = "保存补全风格失败：\(error.localizedDescription)"
            }
        }
    }

    func selectCompletionTriggerMode(_ mode: CompletionTriggerMode) {
        updateCompletionSettings { $0.triggerMode = mode }
        showToast("行内补全已切至「\(mode.displayName)」")
    }

    func selectCompletionStyle(_ styleID: String) {
        updateCompletionSettings { $0.activeStyleID = styleID }
        showToast("行内补全风格已切至「\(completionSettings.activeStyle.name)」")
    }

    func upsertCompletionStyle(_ profile: CompletionStyleProfile) {
        updateCompletionSettings { settings in
            if let idx = settings.styles.firstIndex(where: { $0.id == profile.id }) {
                settings.styles[idx] = profile
            } else {
                settings.styles.append(profile)
            }
        }
    }

    func deleteCompletionStyle(_ styleID: String) {
        updateCompletionSettings { settings in
            guard settings.styles.count > 1 else { return }
            settings.styles.removeAll { $0.id == styleID }
            if settings.activeStyleID == styleID, let first = settings.styles.first {
                settings.activeStyleID = first.id
            }
        }
    }

    func resetCompletionStylesToDefaults() {
        updateCompletionSettings { settings in
            settings.styles = CompletionStyleProfile.builtInPresets
            settings.activeStyleID = CompletionStyleProfile.builtInPresets[0].id
            settings.triggerMode = .auto
            settings.enableVaultMemorySearch = false
            settings.debounceMilliseconds = 300
            settings.pauseMilliseconds = 900
            settings.maxPromptTokens = 2048
            settings.maxOutputTokens = 0
        }
        Task { await inlineCompletionCache.clear() }
        showToast("已恢复默认补全风格预设")
    }

    /// 写作时零 Token 后台召回相关历史随记与受保护笔记（本地 FTS5 + Accelerate SIMD，<2ms，不调用 LLM）
    func scheduleAmbientRelatedNotesRefresh(for text: String, excludingAnchorID: UUID? = nil) {
        ambientRecallTask?.cancel()
        ambientRecallClaimedCurrentPause = false
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 12 else {
            if !ambientRelatedNotes.isEmpty {
                ambientRelatedNotes = []
            }
            return
        }
        let querySeed = String(cleaned.suffix(180))
        ambientRecallTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            guard !self.isInlineGhostCompletionActive else { return }
            await self.refreshAmbientRelatedNotesNow(querySeed: querySeed, excludingAnchorID: excludingAnchorID)
        }
    }

    private func refreshAmbientRelatedNotesNow(querySeed: String, excludingAnchorID: UUID?) async {
        var results: [AmbientRelatedNote] = []

        // 1. 本地混合检索历史随记（零 Token、零网络）
        if let ingestion {
            let pair = await resolvedPreparedEmbedding(for: .queryEmbed, ingestion: ingestion)
            let hits = (try? await ingestion.hybridSearch(
                query: querySeed,
                embeddingProvider: pair?.provider,
                embeddingModelKey: pair?.modelKey,
                limit: 3
            )) ?? []
            for hit in hits {
                let compact = hit.entry.content
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !compact.isEmpty else { continue }
                // 避免把与当前正文完全相同的内容召回
                if querySeed.contains(compact.prefix(40)) { continue }
                let firstLine = hit.entry.content
                    .components(separatedBy: .newlines)
                    .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
                    .replacingOccurrences(of: "#", with: "")
                    .trimmingCharacters(in: .whitespaces) ?? "随记"
                results.append(
                    AmbientRelatedNote(
                        id: "raw:\(hit.entry.id.uuidString)",
                        kind: .rawEntry(hit.entry),
                        title: String(firstLine.prefix(28)),
                        snippet: String(compact.prefix(110)),
                        matchBadge: hit.matchKind.badgeLabel,
                        timestamp: hit.entry.createdAt
                    )
                )
            }
        }

        // 2. 轻量匹配已有受保护笔记（排除当前正在编辑的笔记）
        let lowerSeed = querySeed.lowercased()
        for doc in anchors where doc.id != excludingAnchorID {
            let lowerTitle = doc.title.lowercased()
            let titleTokens = lowerTitle.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).filter { $0.count >= 2 }
            let matched = (!lowerTitle.isEmpty && lowerSeed.contains(lowerTitle))
                || titleTokens.contains(where: { lowerSeed.contains($0) })
            if matched {
                let preview = (anchorContents[doc.id] ?? "")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                results.append(
                    AmbientRelatedNote(
                        id: "anchor:\(doc.id.uuidString)",
                        kind: .anchor(doc),
                        title: doc.title,
                        snippet: preview.isEmpty ? "受保护笔记" : String(preview.prefix(110)),
                        matchBadge: "笔记",
                        timestamp: doc.updatedAt
                    )
                )
            }
            if results.count >= 4 { break }
        }

        guard !isInlineGhostCompletionActive else { return }
        let finalResults = Array(results.prefix(4))
        ambientRelatedNotes = finalResults
        if !finalResults.isEmpty {
            ambientRecallClaimedCurrentPause = true
        }
    }

    /// 笔记底部「来路」数据：从哪条随记转来、谁用 [[ ]] 链过这篇、哪些随记提到它
    struct AnchorBacklinkItem: Identifiable, Hashable {
        let anchor: AnchorDocument
        let excerpt: String
        var id: UUID { anchor.id }
    }

    struct AnchorProvenance {
        let sourceEntry: RawEntry?
        let references: [AnchorReference]
        let backlinks: [AnchorBacklinkItem]
        let mentioningEntries: [RawEntry]

        var totalCount: Int {
            (sourceEntry == nil ? 0 : 1) + references.count + backlinks.count + mentioningEntries.count
        }
        var isEmpty: Bool { totalCount == 0 }
    }

    struct AnchorReference: Identifiable {
        let number: Int
        let entry: RawEntry
        var id: Int { number }
    }

    func anchorProvenance(for anchorID: UUID) -> AnchorProvenance {
        guard let target = anchors.first(where: { $0.id == anchorID }) else {
            return AnchorProvenance(sourceEntry: nil, references: [], backlinks: [], mentioningEntries: [])
        }

        let sourceEntry = target.sourceRawEntryID.flatMap { sourceID in
            entries.first(where: { $0.id == sourceID })
        }
        let references = (target.referenceRawEntryIDs ?? []).enumerated().compactMap { index, id in
            entries.first(where: { $0.id == id }).map { AnchorReference(number: index + 1, entry: $0) }
        }

        let rawTitle = target.title.trimmingCharacters(in: .whitespacesAndNewlines)

        var backlinks: [AnchorBacklinkItem] = []
        for doc in anchors where doc.id != anchorID {
            let body = anchorContents[doc.id] ?? ""
            guard let matchedLine = WikiLinkParser.firstMatchingLine(
                in: body,
                targetingAnchorID: anchorID,
                targetingTitle: rawTitle.isEmpty ? nil : rawTitle
            ) else { continue }
            backlinks.append(AnchorBacklinkItem(anchor: doc, excerpt: String(matchedLine.prefix(100))))
        }
        backlinks.sort { $0.anchor.updatedAt > $1.anchor.updatedAt }

        var mentioningEntries: [RawEntry] = []
        for entry in entries {
            if entry.id == target.sourceRawEntryID { continue }
            let explicitLink = WikiLinkParser.lineTargets(
                entry.content,
                anchorID: anchorID,
                title: rawTitle.isEmpty ? nil : rawTitle
            )
            if explicitLink {
                mentioningEntries.append(entry)
                if mentioningEntries.count >= 8 { break }
            }
        }

        return AnchorProvenance(
            sourceEntry: sourceEntry,
            references: references,
            backlinks: backlinks,
            mentioningEntries: mentioningEntries
        )
    }

    private func recordCompletionTelemetry(
        model: String,
        styleName: String,
        latencyMs: Int,
        cacheHit: Bool,
        estimatedPromptTokens: Int,
        estimatedOutputTokens: Int
    ) {
        completionTelemetry.append(
            CompletionTelemetrySample(
                timestamp: Date(),
                model: model,
                styleName: styleName,
                latencyMs: latencyMs,
                cacheHit: cacheHit,
                estimatedPromptTokens: estimatedPromptTokens,
                estimatedOutputTokens: estimatedOutputTokens
            )
        )
        if completionTelemetry.count > 30 {
            completionTelemetry.removeFirst(completionTelemetry.count - 30)
        }
    }

    func clearCompletionTelemetry() {
        completionTelemetry.removeAll()
    }

    /// 基于历史拒绝修改建议与视图调整记录，提炼可一键沉淀为长期偏好的隐式规则建议
    func refreshImplicitPreferenceSuggestions() {
        var candidates: [ImplicitPreferenceSuggestion] = []
        let existingRules = Set(policy.styleRules + policy.clusteringRules)

        // 1. 分析连续拒绝的修改建议模式
        let rejectedHunks = proposals.flatMap(\.hunks).filter { $0.status == .rejected }
        let rejectedLongRewrites = rejectedHunks.filter { $0.isReplacement && $0.proposedText.count > 80 }
        if rejectedLongRewrites.count >= 2 {
            let rule = "修改受保护笔记时优先做精准局部微调，避免大段重写原文"
            if !existingRules.contains(rule) && !dismissedImplicitRules.contains(rule) {
                candidates.append(
                    ImplicitPreferenceSuggestion(
                        proposedRule: rule,
                        evidence: "检测到你已拒绝 \(rejectedLongRewrites.count) 次较长段落改写建议"
                    )
                )
            }
        }
        let rejectedAppends = rejectedHunks.filter { !$0.isReplacement }
        if rejectedAppends.count >= 2 {
            let rule = "仅在补充实质性新观点或案例时才向受保护笔记追加段落，避免泛泛总结"
            if !existingRules.contains(rule) && !dismissedImplicitRules.contains(rule) {
                candidates.append(
                    ImplicitPreferenceSuggestion(
                        proposedRule: rule,
                        evidence: "检测到你已拒绝 \(rejectedAppends.count) 次文末追加建议"
                    )
                )
            }
        }

        // 2. 分析高频重复的视图调整意图
        let steeringTexts = steeringHistory.map(\.userFeedback)
        let conciseHits = steeringTexts.filter {
            $0.contains("简短") || $0.contains("精简") || $0.contains("太长") || $0.contains("简洁")
        }
        if conciseHits.count >= 2 {
            let rule = "输出保持高信息密度与简短句式，直接给结论，避免冗长铺垫"
            if !existingRules.contains(rule) && !dismissedImplicitRules.contains(rule) {
                candidates.append(
                    ImplicitPreferenceSuggestion(
                        proposedRule: rule,
                        evidence: "你在 \(conciseHits.count) 次视图调整中反复要求更精简"
                    )
                )
            }
        }

        let bilingualHits = steeringTexts.filter {
            $0.contains("英文") || $0.contains("双语") || $0.lowercased().contains("english")
        }
        if bilingualHits.count >= 2 {
            let rule = "涉及英文概念或学习笔记时保留原词与双语对照"
            if !existingRules.contains(rule) && !dismissedImplicitRules.contains(rule) {
                candidates.append(
                    ImplicitPreferenceSuggestion(
                        proposedRule: rule,
                        evidence: "你在 \(bilingualHits.count) 次视图调整中提及英文/双语要求"
                    )
                )
            }
        }

        implicitPreferenceSuggestions = candidates
    }

    func acceptImplicitPreferenceSuggestion(_ suggestion: ImplicitPreferenceSuggestion) async {
        if !policy.styleRules.contains(suggestion.proposedRule) {
            policy.styleRules.append(suggestion.proposedRule)
            await savePolicy()
        }
        dismissedImplicitRules.insert(suggestion.proposedRule)
        implicitPreferenceSuggestions.removeAll { $0.id == suggestion.id }
        showToast("已沉淀为长期 AI 偏好规则")
    }

    func dismissImplicitPreferenceSuggestion(_ suggestion: ImplicitPreferenceSuggestion) {
        dismissedImplicitRules.insert(suggestion.proposedRule)
        implicitPreferenceSuggestions.removeAll { $0.id == suggestion.id }
    }

    func requestInlineCompletion(
        prefix: String,
        suffix: String,
        documentTitle: String?,
        manualTrigger: Bool,
        onPartial: (@MainActor (String) -> Void)? = nil
    ) async -> String? {
        let style = completionSettings.activeStyle
        let route = routerConfig.fastRoute
        let useMemory = completionSettings.enableVaultMemorySearch && style.useVaultMemory

        // 自动触发优先命中前台 LRU / 前缀延展缓存（0ms、0 Token）；手动 ⌥Tab 允许跳过缓存重新生成
        if !manualTrigger,
           let cached = await inlineCompletionCache.lookup(
               prefix: prefix,
               suffix: suffix,
               styleID: style.id,
               model: route.model,
               memoryEnabled: useMemory
           ) {
            recordCompletionTelemetry(
                model: route.model,
                styleName: style.name,
                latencyMs: 0,
                cacheHit: true,
                estimatedPromptTokens: 0,
                estimatedOutputTokens: 0
            )
            return cached
        }

        let startDate = Date()
        let provider = routerConfig.makeLLMProvider(for: route)

        var recalled: [RawEntry] = []
        if useMemory, let ingestion {
            let querySeed = String(prefix.suffix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !querySeed.isEmpty {
                let pair = await resolvedPreparedEmbedding(for: .queryEmbed, ingestion: ingestion)
                let hits = (try? await ingestion.hybridSearch(
                    query: querySeed,
                    embeddingProvider: pair?.provider,
                    embeddingModelKey: pair?.modelKey,
                    limit: 2
                )) ?? []
                recalled = hits.map(\.entry)
            }
        }

        let engine = InlineCompletionEngine()
        var effectiveStyle = style
        effectiveStyle.useVaultMemory = useMemory
        let req = InlineCompletionRequest(
            prefixText: prefix,
            suffixText: suffix,
            documentTitle: documentTitle,
            style: effectiveStyle,
            policyStyleRules: policy.styleRules,
            recalledEntries: recalled,
            knownAnchorTitles: useMemory ? anchors.map(\.title) : [],
            maxPromptTokens: completionSettings.maxPromptTokens,
            maxOutputTokens: completionSettings.maxOutputTokens
        )
        do {
            let partialHandler: (@Sendable (String) async -> Void)? = onPartial.map { cb in
                { @Sendable partial in
                    await MainActor.run {
                        cb(partial)
                    }
                }
            }
            let suggestion = try await engine.complete(
                request: req,
                provider: provider,
                model: route.model,
                onPartial: partialHandler
            )
            guard !suggestion.isEmpty else {
                if manualTrigger {
                    showToast("当前模型未返回补全内容，可重试或切换模型")
                }
                return nil
            }
            await inlineCompletionCache.store(
                completion: suggestion,
                prefix: prefix,
                suffix: suffix,
                styleID: style.id,
                model: route.model,
                memoryEnabled: useMemory
            )
            let latencyMs = max(1, Int(Date().timeIntervalSince(startDate) * 1000))
            let estPrompt = min(completionSettings.maxPromptTokens, InlineCompletionEngine.estimateTokens(prefix) + InlineCompletionEngine.estimateTokens(suffix) + 180)
            let estOut = InlineCompletionEngine.estimateTokens(suggestion)
            recordCompletionTelemetry(
                model: route.model,
                styleName: style.name,
                latencyMs: latencyMs,
                cacheHit: false,
                estimatedPromptTokens: estPrompt,
                estimatedOutputTokens: estOut
            )
            return suggestion
        } catch {
            if manualTrigger {
                showToast("补全请求失败：\(error.localizedDescription)")
            }
            return nil
        }
    }

    /// Vault 中已使用过的全部标签（供 `#` 自动补全使用，按出现频次降序；带 O(1) 指纹缓存避免每次按键全库扫描）
    var knownVaultTags: [String] {
        let totalAnchorChars = anchorContents.values.reduce(0) { $0 + $1.utf16.count }
        let fp = (entries.count, entries.first?.id, anchors.count, totalAnchorChars)
        if fp == cachedTagsFingerprint {
            return cachedKnownVaultTags
        }
        var counts: [String: Int] = [:]
        let regex = Self.vaultTagRegex
        let texts: [String] = entries.map(\.content) + Array(anchorContents.values)
        for text in texts where text.contains("#") {
            let ns = text as NSString
            if let matches = regex?.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                for m in matches {
                    let tag = ns.substring(with: m.range(at: 1))
                    if !tag.isEmpty {
                        counts[tag, default: 0] += 1
                    }
                }
            }
        }
        let sorted = counts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .map(\.key)
        cachedTagsFingerprint = fp
        cachedKnownVaultTags = sorted
        return sorted
    }

    /// 供 `[[` 双向引用补全使用的候选目标（受保护笔记 + 自动主题）
    var wikiLinkSuggestions: [(title: String, subtitle: String, isAnchor: Bool)] {
        var result: [(String, String, Bool)] = anchors.map { doc in
            (doc.title, doc.isLocked ? "受保护笔记" : "笔记", true)
        }
        let anchorTitles = Set(anchors.map(\.title))
        for topic in topicClusters where !anchorTitles.contains(topic.title) {
            result.append((topic.title, "自动主题 · \(topic.entryIDs.count) 条随记", false))
        }
        return result
    }

    /// ⌘+点击 `[[笔记标题]]` / `[[id:UUID]]` / `[[标题|显示名]]` / `[[标题#小节]]`
    func openWikiLink(title: String) {
        if let id = WikiLinkParser.targetAnchorID(from: title),
           let byID = anchors.first(where: { $0.id == id }) {
            openAnchorTab(byID)
            return
        }
        let trimmed = WikiLinkParser.targetTitle(from: title)
        guard !trimmed.isEmpty else { return }
        let titleHits = anchors.filter { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }
        if titleHits.count == 1 {
            openAnchorTab(titleHits[0])
            return
        }
        if titleHits.count > 1 {
            showToast("标题「\(trimmed)」存在多篇同名笔记，请改用稳定链接")
            return
        }
        if let topic = topicClusters.first(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            openGardeningHubTab(focusingTopicID: topic.id)
            showToast("已定位至自动主题「\(topic.title)」")
            return
        }
        showToast("未找到笔记「\(trimmed)」，按 ⌘K 可全局检索")
    }

    func persistRouterConfig() {
        if let data = try? JSONEncoder().encode(routerConfig) {
            UserDefaults.standard.set(data, forKey: "HarnessNotes.routerConfig")
        }
        // 服务地址 / 模型变化会使指纹失效；热同步权威，令在途补建在下一条停止。
        syncEmbeddingSendAuthority()
    }

    // MARK: - 云端 / 远程向量发送边界

    var cloudEmbeddingDestination: CloudEmbeddingDestination {
        CloudEmbeddingSendGate.destination(for: routerConfig)
    }

    var needsCloudEmbeddingConsent: Bool {
        CloudEmbeddingSendGate.requiresExplicitConsent(config: routerConfig)
            && !CloudEmbeddingSendGate.isConsentValid(
                cloudEmbeddingConsent,
                config: routerConfig,
                vaultPath: vaultPath
            )
    }

    var hasValidCloudEmbeddingConsent: Bool {
        CloudEmbeddingSendGate.isConsentValid(
            cloudEmbeddingConsent,
            config: routerConfig,
            vaultPath: vaultPath
        )
    }

    @discardableResult
    func nextEmbeddingAuthorityPublishSeq() -> UInt64 {
        embeddingAuthorityPublishSeq &+= 1
        return embeddingAuthorityPublishSeq
    }

    /// 同步发布当前同意 / 配置；后端、地址、模型、Vault 变更的统一失效入口（generation 随变更抬升）。
    @discardableResult
    func publishEmbeddingSendAuthorityNow() -> Bool {
        let seq = nextEmbeddingAuthorityPublishSeq()
        return embeddingSendAuthority.publish(
            seq: seq,
            consent: cloudEmbeddingConsent,
            vaultPath: vaultPath,
            config: routerConfig
        )
    }

    func syncEmbeddingSendAuthority() {
        let seq = nextEmbeddingAuthorityPublishSeq()
        let consent = cloudEmbeddingConsent
        let path = vaultPath
        let config = routerConfig
        if embeddingAuthorityPublishSuspended {
            embeddingAuthorityPendingPublishes.append(
                (seq: seq, consent: consent, vaultPath: path, config: config)
            )
            return
        }
        // 后台/设置变更走同一发布入口；序号保证旧更新无法覆盖较新状态
        _ = embeddingSendAuthority.publish(
            seq: seq,
            consent: consent,
            vaultPath: path,
            config: config
        )
    }

    func flushPendingEmbeddingAuthorityPublishes() {
        let pending = embeddingAuthorityPendingPublishes
        embeddingAuthorityPendingPublishes = []
        for item in pending {
            _ = embeddingSendAuthority.publish(
                seq: item.seq,
                consent: item.consent,
                vaultPath: item.vaultPath,
                config: item.config
            )
        }
    }

    func publishEmbeddingSendAuthority() async {
        _ = publishEmbeddingSendAuthorityNow()
    }

    func persistCloudEmbeddingConsentToDisk() {
        if let consent = cloudEmbeddingConsent,
           let data = try? JSONEncoder().encode(consent) {
            UserDefaults.standard.set(data, forKey: "HarnessNotes.cloudEmbeddingConsent")
        } else {
            UserDefaults.standard.removeObject(forKey: "HarnessNotes.cloudEmbeddingConsent")
        }
    }

    func persistCloudEmbeddingConsent() {
        persistCloudEmbeddingConsentToDisk()
        syncEmbeddingSendAuthority()
    }

    /// 撤销按钮入口：同步使旧授权代次失效；不依赖后台异步发布。
    func revokeCloudEmbeddingConsent() {
        cloudEmbeddingConsent = nil
        persistCloudEmbeddingConsentToDisk()
        // 与 CloudEmbeddingConsentControl.revoke 相同：处理函数返回前代次已失效
        let seq = nextEmbeddingAuthorityPublishSeq()
        _ = CloudEmbeddingConsentControl.revoke(authority: embeddingSendAuthority, seq: seq)
        // 可选的后台同步入队不得恢复已撤销状态（序号更旧会被拒绝）
        syncEmbeddingSendAuthority()
        showToast("已取消远程向量授权；本机关键词查找与记录不受影响")
    }

    /// 明确授权当前目的地 + 当前 Vault，并按勾选分轨生效。
    func authorizeCloudEmbedding(
        allowQueryEmbed: Bool,
        allowNewEntryIndexing: Bool,
        allowHistoryBackfill: Bool
    ) {
        let dest = cloudEmbeddingDestination
        let consent = CloudEmbeddingConsent(
            destinationFingerprint: dest.fingerprint,
            vaultPath: vaultPath,
            allowQueryEmbed: allowQueryEmbed,
            allowNewEntryIndexing: allowNewEntryIndexing,
            allowHistoryBackfill: allowHistoryBackfill
        )
        cloudEmbeddingConsent = consent
        persistCloudEmbeddingConsentToDisk()
        // 同步授予：迟到的旧撤销序号无法覆盖本次授权
        let seq = nextEmbeddingAuthorityPublishSeq()
        _ = CloudEmbeddingConsentControl.authorize(
            authority: embeddingSendAuthority,
            seq: seq,
            consent: consent,
            vaultPath: vaultPath,
            config: routerConfig
        )
        let prompt = CloudEmbeddingSendGate.authorizationPrompt(config: routerConfig, scopes: consent)
        showToast("已授权 \(prompt.service)")
        if allowHistoryBackfill {
            Task { await backfillEmbeddingsSilently(showCompletionToast: true) }
        } else {
            Task { await refreshEmbeddingStats() }
        }
    }

    /// 第一次挂起前捕获配置快照；Provider、授权绑定与模型键成对返回。
    /// 跨 await 后快照失效则停止准备。新授权 / 本机免授权不会放行旧远程 Provider。
    func prepareEmbeddingSend(
        for kind: CloudEmbeddingSendKind,
        inner: (any EmbeddingProvider)? = nil,
        afterPublish: (@Sendable () async -> Void)? = nil
    ) async -> EmbeddingSendPreparation.Result? {
        let snapshot = EmbeddingPrepareSnapshot(
            vaultPath: vaultPath,
            config: routerConfig,
            consent: cloudEmbeddingConsent,
            kind: kind
        )
        let seq = nextEmbeddingAuthorityPublishSeq()
        return await EmbeddingSendPreparation.prepare(
            snapshot: snapshot,
            authority: embeddingSendAuthority,
            publishSeq: seq,
            inner: inner,
            afterPublish: afterPublish
        )
    }

    /// 准备结果仍匹配当前 Vault 实例时可用。
    func preparedEmbeddingStillMatchesVault(
        _ prepared: EmbeddingSendPreparation.Result,
        ingestion: IngestionActor?
    ) -> Bool {
        vaultPath == prepared.vaultPath
            && self.ingestion === ingestion
            && embeddingSendAuthority.allows(prepared.binding)
    }

    /// Provider / modelKey / 绑定成对解析；跨 await 后 Vault / 绑定失效则返回 nil。
    func resolvedPreparedEmbedding(
        for kind: CloudEmbeddingSendKind,
        ingestion: IngestionActor?,
        inner: (any EmbeddingProvider)? = nil
    ) async -> EmbeddingSendPreparation.Result? {
        guard let prepared = await prepareEmbeddingSend(for: kind, inner: inner) else { return nil }
        guard preparedEmbeddingStillMatchesVault(prepared, ingestion: ingestion) else { return nil }
        return prepared
    }

    /// 写入本地向量的同步提交许可（随记 / 导入 / 补建共用最终校验）。
    func embeddingCommitPermit(for prepared: EmbeddingSendPreparation.Result) -> EmbeddingCommitPermit {
        EmbeddingCommitPermit(authority: embeddingSendAuthority, binding: prepared.binding)
    }
}
