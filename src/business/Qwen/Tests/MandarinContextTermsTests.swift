import Testing
@testable import SpeechInput

struct MandarinContextTermsTests {
    @Test func findsAContextTermWhenTheDraftSeparatesItsCharactersAndMishearsAnInitial() {
        let result = MandarinContextTerms.annotate("选选制都正确。", context: "录音 选字 正确")
        #expect(result.matches == ["选制": ["选字"]])
        #expect(result.transcript == "选〔选字／选制〕都正确。")
    }

    @Test func rejoinsAdjacentChineseCharactersFromTheWindowContext() {
        let result = MandarinContextTerms.annotate("选选制都正确。", context: "录音 选 字 都 正确")
        #expect(result.matches == ["选制": ["选字"]])
        #expect(result.transcript == "选〔选字／选制〕都正确。")
    }

    @Test func keepsNumbersOutOfTheNearSoundCandidates() {
        let result = MandarinContextTerms.annotate("还有四十条。", context: "事实 说明")
        #expect(result.matches.isEmpty)
        #expect(result.transcript == "还有四十条。")
    }

    @Test func leavesDifferentSequencesUnmarkedWhenTwoInitialsDiffer() {
        let result = MandarinContextTerms.annotate("我正在思索。", context: "诗说 说明")
        #expect(result.matches.isEmpty)
        #expect(result.transcript == "我正在思索。")
    }

    @Test(arguments: [
        ("那什么时机做地府呢？", "前后文本 diff 回归评测", "地府", "diff"),
        ("先用吉特看提交记录。", "版本管理 Git 分支", "吉特", "Git"),
        ("先清一下开吃，然后再跑测试。", "性能 cache 命中率", "开吃", "cache"),
        ("把斯威夫特版本更新一下。", "工具链 Swift 发布", "斯威夫特", "Swift"),
        ("这个诶皮艾可以复用。", "接口 API 文档", "诶皮艾", "API"),
    ])
    func proposesEnglishTermsForMandarinNearSounds(draft: String, context: String, heard: String, term: String) {
        let result = MandarinContextTerms.annotate(draft, context: context)
        #expect(result.matches == [heard: [term]])
        #expect(result.transcript == draft.replacingOccurrences(of: heard, with: "〔\(term)／\(heard)〕"))
    }

    @Test func ignoresUnrelatedEnglishTermsAndKeepsExistingEnglishSpelling() {
        let draft = "游戏里有地府入口。还有四十条，Git 已经提交。"
        let result = MandarinContextTerms.annotate(draft, context: "Linux React Kafka Git 是 说明")
        #expect(result.matches.isEmpty)
        #expect(result.transcript == draft)
    }

    @Test func aCrossLanguageCandidateKeepsTheOriginalAvailableForReview() {
        let draft = "这款游戏里有地府入口。"
        let result = MandarinContextTerms.annotate(draft, context: "游戏 关卡 diff")
        #expect(result.transcript == "这款游戏里有〔diff／地府〕入口。")
        #expect(result.matches == ["地府": ["diff"]])
    }

    @Test func sharedConsonantsAloneDoNotMakeAnEnglishCandidate() {
        let draft = "杜甫是唐代诗人。"
        let result = MandarinContextTerms.annotate(draft, context: "前后文本 diff 唐代 诗人")
        #expect(result.matches.isEmpty)
        #expect(result.transcript == draft)
    }
}
