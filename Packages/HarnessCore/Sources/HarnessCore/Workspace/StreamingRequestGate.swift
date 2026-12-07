import Foundation

/// 流式请求的代次闸门：同一时刻只允许一个在途请求，停止或切换会话后旧请求的一切迟到回调都失效。
///
/// 用法：`begin()` 领取令牌（已有在途请求时返回 nil，防止双发重入）；
/// 每个流式 chunk / 工具回调 / 结束与错误处理前用 `isCurrent(_:)` 校验；
/// 停止或新建会话调用 `invalidate()`；请求自然结束调用 `finish(_:)`，仅当前代次能释放忙碌态。
public struct StreamingRequestGate: Sendable {
    public struct Token: Hashable, Sendable {
        public let generation: UInt64
    }

    public private(set) var activeToken: Token?
    private var generation: UInt64 = 0

    public init() {}

    public var isBusy: Bool { activeToken != nil }

    public mutating func begin() -> Token? {
        guard activeToken == nil else { return nil }
        generation &+= 1
        let token = Token(generation: generation)
        activeToken = token
        return token
    }

    public func isCurrent(_ token: Token) -> Bool {
        activeToken == token
    }

    public mutating func invalidate() {
        activeToken = nil
    }

    /// 返回 true 表示该令牌仍是当前请求，调用方可以释放忙碌态与任务句柄
    @discardableResult
    public mutating func finish(_ token: Token) -> Bool {
        guard activeToken == token else { return false }
        activeToken = nil
        return true
    }
}
