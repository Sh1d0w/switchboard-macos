import Testing
@testable import Switchboard

@Suite struct ModelMentionTests {
    @Test func theListOpensWhereTheComposersDoes() {
        #expect(ModelMention.trigger(in: "@")?.at == 0)
        #expect(ModelMention.trigger(in: "ask @opus per")?.query == "opus per")
        #expect(ModelMention.trigger(in: "(@son")?.query == "son")
        #expect(ModelMention.trigger(in: "me@example.com") == nil)          // in an address
        #expect(ModelMention.trigger(in: "run `x @y") == nil)               // in a code span
        #expect(ModelMention.trigger(in: "```\n@a") == nil)                 // in a fence
        #expect(ModelMention.trigger(in: "@ opus") == nil)                  // a space first
        #expect(ModelMention.trigger(in: "@a\nb") == nil)
    }

    @Test func aTokenGoesInWithASpace() {
        #expect(ModelMention.insert("@Claude Opus 5.5", at: 4, in: "ask @opus") == "ask @Claude Opus 5.5 ")
    }

    @Test func backspaceTakesATokenOutWhole() {
        let t = [ModelMention.Token(token: "@Claude Opus 5.5", model: "pv/opus")]
        #expect(ModelMention.wholeTokenRemoved(old: "ask @Claude Opus 5.5 now", new: "ask @Claude Opus 5. now", tokens: t) == "ask  now")
        #expect(ModelMention.wholeTokenRemoved(old: "ask @Claude Opus 5.5 now", new: "ask @Claude Opus 5.5 no", tokens: t) == nil)
        #expect(ModelMention.wholeTokenRemoved(old: "a @Claude Opus 5.5", new: "a @Claude Opus 5.5x", tokens: t) == nil)
    }

    @Test func mentionsAreTheWholeTokensEachOnce() {
        let t = [ModelMention.Token(token: "@Claude Opus 5.5 · Personal", model: "pv_p/claude-opus-5-5"),
                 ModelMention.Token(token: "@Claude Opus 5.5 · Personal", model: "pv_p/claude-opus-5-5"),
                 ModelMention.Token(token: "@Sonnet", model: "pv/sonnet")]
        let p = ModelMention.payload("Write the notes @Claude Opus 5.5 · Personal and @Sonn", t)
        #expect(p == [["model_id": "pv_p/claude-opus-5-5", "text": "@Claude Opus 5.5 · Personal"]])
        #expect(ModelMention.payload("no token", t).isEmpty)
    }

    @Test @MainActor func aReviewSendsItsNotesMentionsOnceAtMostTen() {
        func m(_ t: String, _ id: String) -> String { JSON.object(["model_id": .string(id), "text": .string(t)]).text() }
        var a = VideoNote(at: 1, text: "faster @Opus please"); a.mentions = [m("@Opus", "pv/opus")]
        var b = VideoNote(at: 2, text: "again @Opus and @Sonnet"); b.mentions = [m("@Opus", "pv/opus"), m("@Sonnet", "pv/sonnet")]
        var c = VideoNote(at: 3, text: "the token was edited away"); c.mentions = [m("@Haiku", "pv/haiku")]
        #expect(VideoViewerModel.mentions(of: [a, b, c]) == [["model_id": "pv/opus", "text": "@Opus"], ["model_id": "pv/sonnet", "text": "@Sonnet"]])
        var many = VideoNote(at: 4, text: (0..<12).map { "@M\($0)x" }.joined(separator: " "))
        many.mentions = (0..<12).map { m("@M\($0)x", "pv/m\($0)") }
        #expect(VideoViewerModel.mentions(of: [many]).count == 10)
        #expect(VideoViewerModel.tokens(b.mentions) == [.init(token: "@Opus", model: "pv/opus"), .init(token: "@Sonnet", model: "pv/sonnet")])
    }
}
