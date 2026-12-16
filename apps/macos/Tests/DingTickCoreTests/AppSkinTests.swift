import Foundation
import Testing
@testable import DingTickCore

@Test func appSkinCasesAndMetadataMatchSpecification() {
    #expect(AppSkin.allCases == [.standard, .christmas, .springFestival])

    #expect(AppSkin.standard.displayName == "默认")
    #expect(AppSkin.christmas.displayName == "圣诞限定")
    #expect(AppSkin.springFestival.displayName == "春节限定")

    #expect(AppSkin.standard.subtitle == "原生静谧玻璃")
    #expect(AppSkin.christmas.subtitle == "飘雪圣诞树 · 礼物铃铛")
    #expect(AppSkin.springFestival.subtitle == "大红喜庆 · 烟花鞭炮")

    #expect(AppSkin.standard.badgeText == nil)
    #expect(AppSkin.christmas.badgeText == "限定")
    #expect(AppSkin.springFestival.badgeText == "限定")

    #expect(AppSkin.standard.symbolName == "paintpalette")
    #expect(AppSkin.christmas.symbolName == "snowflake")
    #expect(AppSkin.springFestival.symbolName == "sparkles")
}

@Test func appSkinResolveFallsBackToStandard() {
    #expect(AppSkin.resolve("default") == .standard)
    #expect(AppSkin.resolve("christmas") == .christmas)
    #expect(AppSkin.resolve("springFestival") == .springFestival)

    #expect(AppSkin.resolve(nil) == .standard)
    #expect(AppSkin.resolve("") == .standard)
    #expect(AppSkin.resolve("unknown") == .standard)
}

@Test(arguments: AppSkin.allCases)
func appSkinRoundTripsThroughJSON(skin: AppSkin) throws {
    let encoded = try JSONEncoder().encode(skin)
    let decoded = try JSONDecoder().decode(AppSkin.self, from: encoded)
    #expect(decoded == skin)
}
