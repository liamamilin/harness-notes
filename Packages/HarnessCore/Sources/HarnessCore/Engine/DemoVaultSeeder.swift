import Foundation

/// 演示认知库填充器：帮助在原型评审阶段一键体验完整闭环（Stream -> Intent -> Steering -> Anchor PR -> Policy）
public enum DemoVaultSeeder {
    public static func seedDemoContent(
        ingestion: IngestionActor,
        anchorStore: AnchorStore,
        policyStore: PolicyStore
    ) async throws {
        let existing = try await ingestion.recentEntries(limit: 1)
        if existing.isEmpty {
            let samples: [(String, EntrySource)] = [
                (
                    "传统笔记软件最大的心智税在于“安放信息”：刚冒出一个灵感，就要纠结放哪个文件夹、起什么标题、打什么标签。写着写着精力全花在当图书管理员上了。 #产品哲学 #认知卸载",
                    .quickCapture
                ),
                (
                    "Event Sourcing 非常适合个人知识库：raw/ 目录只增不改，AI 生成的摘要和聚类全都放在 compiled/ 里。只要换了更强的模型或者改了偏好，一键重编就行，彻底消除黑盒焦虑。 #架构 #EventSourcing",
                    .quickCapture
                ),
                (
                    "本地模型策略：日常碎片清洗、标签提取用本地 Ollama 小模型跑在后台，完全免费且隐私留在本地；深度视图编译和观点冲突探测先拿本地大模型试效果，不够再切云端 API。 #Ollama #成本控制",
                    .quickCapture
                ),
                (
                    "锚点区（Anchor Zone）的权限边界必须死守：一旦我把某篇架构文档 Pin 锁定了，任何后台 Agent 都不能直接覆写它，只能发类似 GitHub PR 的行内 Diff 建议卡片让我一键 Accept 或 Reject。 #人机协作 #锚点区",
                    .quickCapture
                ),
                (
                    "摘录：Kubernetes 的核心不是命令式脚本，而是声明式调谐循环（Reconciliation Loop）——你只需声明期望状态，控制循环在后台持续把现状拉向目标状态。HarnessNotes 本质上就是认知层的控制循环。 #Harness #声明式",
                    .clipper
                ),
                (
                    "今天试想了一下交互：主界面不要做三栏文件夹树！默认就是一条极简输入流，底部一个统一命令栏——随手敲回车是记录，切换成「我想要什么」就能直接让系统按需编译出大纲、时间线或对比表。 #交互原型 #无目录树",
                    .quickCapture
                )
            ]

            for (text, source) in samples {
                _ = try await ingestion.ingest(content: text, source: source)
            }
        }

        let anchors = try await anchorStore.listAnchors()
        if anchors.isEmpty {
            let anchorMarkdown = """
            # HarnessNotes 核心架构宪法

            ## 1. 存储铁律
            - `raw/YYYY-MM.jsonl` 采用严格的 Append-Only 追加写入，AI 无权修改或删除。
            - `compiled/` 为衍生视图缓存，随时可基于原始流和个人认知宪法全量重编。

            ## 2. 权限隔离
            - **流沙区（Sand Zone）**：碎片默认由后台 GardeningActor 自由聚类、提炼。
            - **锚点区（Anchor Zone）**：锁定文档由人类接管，AI 仅能提交变更建议（ChangeProposal）。
            """

            let doc = try await anchorStore.createAnchor(
                title: "HarnessNotes 核心架构宪法",
                markdown: anchorMarkdown,
                isLocked: true
            )

            let entries = try await ingestion.recentEntries(limit: 6)
            let relatedIDs = entries.prefix(3).map(\.id)

            let hunk1 = DiffHunk(
                anchorParagraphIndex: 3,
                originalText: "- **锚点区（Anchor Zone）**：锁定文档由人类接管，AI 仅能提交变更建议（ChangeProposal）。",
                proposedText: "- **锚点区（Anchor Zone）**：锁定文档由人类接管，引入 Nimbalyst 风格的行内 Diff 安全阀——AI 只能就地标红/标绿提出逐块建议，经人类一键 Accept / Reject 后才落盘。",
                rationale: "吸纳你刚提出的新原则：将 Nimbalyst 行内 Diff 审查作为锚点区的核心安全阀。",
                sourceRawEntryIDs: Array(relatedIDs.prefix(1)),
                status: .pending
            )

            let hunk2 = DiffHunk(
                anchorParagraphIndex: nil,
                originalText: "",
                proposedText: """
                ## 3. 浏览器隐喻工作台与本地模型策略
                - **交互隐喻**：顶部多标签页 + 统一 Omnibox 地址/意图栏 + 横向书签栏收藏核心笔记（彻底无目录树）+ 右侧可折叠 AI 交互侧边栏。
                - **模型分层**：优先跑本地 Ollama 保障零摩擦与隐私，需要深度推理时再按需接入云端 API。
                """,
                rationale: "综合你最近关于「浏览器式产品形态」与「本地 Ollama 优先」的原始流碎片，建议新增第 3 节。",
                sourceRawEntryIDs: Array(relatedIDs.dropFirst()),
                status: .pending
            )

            let proposal = ChangeProposal(
                targetAnchorID: doc.id,
                sourceRawEntryIDs: relatedIDs,
                rationale: "后台 Gardening 发现了 2 处与本锚点文档高度相关的新演进，已以行内 Diff 安全阀形态呈现。",
                diffPatch: """
                @@ 锚点区安全阀与浏览器形态更新 @@
                -- **锚点区（Anchor Zone）**：锁定文档由人类接管，AI 仅能提交变更建议（ChangeProposal）。
                +- **锚点区（Anchor Zone）**：锁定文档由人类接管，引入 Nimbalyst 风格的行内 Diff 安全阀。
                +## 3. 浏览器隐喻工作台与本地模型策略
                """,
                proposedAddition: hunk2.proposedText,
                hunks: [hunk1, hunk2]
            )
            _ = try await anchorStore.submitProposal(proposal)
        }

        _ = try await policyStore.loadPolicy()
    }
}
