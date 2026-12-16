public enum AppSkin: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case standard = "default"
    case christmas = "christmas"
    case springFestival = "springFestival"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: "默认"
        case .christmas: "圣诞限定"
        case .springFestival: "春节限定"
        }
    }

    public var subtitle: String {
        switch self {
        case .standard: "原生静谧玻璃"
        case .christmas: "飘雪圣诞树 · 礼物铃铛"
        case .springFestival: "大红喜庆 · 烟花鞭炮"
        }
    }

    public var badgeText: String? {
        switch self {
        case .standard: nil
        case .christmas, .springFestival: "限定"
        }
    }

    public var symbolName: String {
        switch self {
        case .standard: "paintpalette"
        case .christmas: "snowflake"
        case .springFestival: "sparkles"
        }
    }

    public static func resolve(_ rawValue: String?) -> AppSkin {
        rawValue.flatMap(AppSkin.init(rawValue:)) ?? .standard
    }
}
