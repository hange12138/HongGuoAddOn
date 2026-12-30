import Foundation

/// 插件版不带绿果 Rust 静态库 liblvguo_core.a：LVCore 改为桩实现，
/// 所有调用直接失败，调用方按果多原设计退回 JS 核心链
/// （detail/seasons/source 都有 JS 兜底，见 HGModels.swift）。
/// 代价：加密片源走 JS 链 + HGStream 边下边解，不走本地媒体服务。
final class LVCore: @unchecked Sendable {
    static let shared = LVCore()
    private(set) var version = ""
    private(set) var mediaBase = ""
    private init() {}

    func ensureMediaAlive() {}

    func call(_ action: String, _ params: [String: Any] = [:]) async throws -> Any {
        throw HGError.message("插件版不带 Rust 核心，走 JS 核心")
    }

    func detail(_ sid: String) async throws -> HGDetail {
        throw HGError.message("插件版不带 Rust 核心，走 JS 核心")
    }

    func seasons(_ sid: String) async throws -> [HGSeason] {
        throw HGError.message("插件版不带 Rust 核心，走 JS 核心")
    }

    func source(_ vid: String) async throws -> HGSource {
        throw HGError.message("插件版不带 Rust 核心，走 JS 核心")
    }
}
