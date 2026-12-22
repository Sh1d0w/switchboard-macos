import Testing
import AppKit
import Foundation
@testable import Switchboard

@Suite struct ModelsLogicTests {
    @Test func setupTokenForm() {
        // a wrapped paste loses its breaks; only a subscription's
        #expect(ModelsLogic.keyText("claude-subscription", " sk-ant-oat01-ab\n cd ") == "sk-ant-oat01-abcd")
        #expect(ModelsLogic.keyText("anthropic", " sk-ant-api03-x \n") == "sk-ant-api03-x")
        #expect(ModelsLogic.keyProblem("claude-subscription", "sk-ant-oat01-abc") == "")
        #expect(ModelsLogic.keyProblem("claude-subscription", "sk-ant-oat01-").hasPrefix("That isn't a setup-token"))
        #expect(ModelsLogic.keyProblem("claude-subscription", "sk-ant-api03-x").hasPrefix("That isn't a setup-token"))
        #expect(ModelsLogic.keyProblem("claude-subscription", "") == "")
        #expect(ModelsLogic.keyProblem("anthropic", "sk-ant-oat01-abc").hasPrefix("That's a Claude setup-token"))
        #expect(ModelsLogic.keyProblem("openai", "sk-proj-1") == "")
        #expect(ModelsLogic.addError("claude-subscription", "unknown provider kind `claude-subscription`") == "This server doesn't offer Claude subscriptions yet: update it, then add it again.")
        #expect(ModelsLogic.addError("anthropic", "bad `key`") == "bad key")
    }

    @Test func tokenEnd() {
        let day: Int64 = 86_400_000, now: Int64 = 1_800_000_000_000
        func sub(_ e: Int64) -> Provider { Provider(["kind": "claude-subscription", "has_key": true, "expires": .num(Int(e))]) }
        #expect(ModelsLogic.tokenState(sub(now + 200 * day), now: now) == .ok)
        #expect(ModelsLogic.tokenState(sub(now + 10 * day), now: now) == .soon)
        #expect(ModelsLogic.tokenState(sub(now - 1), now: now) == .expired)
        #expect(ModelsLogic.tokenState(Provider(["kind": "anthropic", "expires": .num(Int(now))]), now: now) == .none)
        #expect(ModelsLogic.keyTag(sub(now - 1), now: now).text == "token expired")
        #expect(ModelsLogic.keyTag(sub(now + 10 * day), now: now).text == "token ends soon")
        #expect(ModelsLogic.keyTag(Provider(["kind": "anthropic", "has_key": true]), now: now).text == "key set")
        #expect(ModelsLogic.providerLine(sub(now + 200 * day), kindName: "Claude subscription", now: now) == "Claude subscription")
        #expect(ModelsLogic.providerLine(sub(now - 1), kindName: "", now: now).hasPrefix("Claude subscription · token expired on "))
    }

    private func m(_ id: String, _ name: String, tools: Bool = true, vision: Bool = true, ctx: Int = 200_000, tested: Int64 = 5, note: String = "") -> LLMModel {
        LLMModel(["id": .string(id), "provider_id": "p", "name": .string(name), "tested": .num(Int(tested)),
                  "caps": ["tools": .bool(tools), "vision": .bool(vision), "context": .num(ctx), "note": .string(note)]])
    }

    @Test func sharedCaps() {
        let ms = [m("a", "a", ctx: 200_000), m("b", "b", vision: false, ctx: 1_000_000)]
        let s = ModelsLogic.shared(ms)
        #expect(s == ModelsLogic.Shared(tools: true, vision: false, reasoning: false, ctx: 200_000))
        #expect(ModelsLogic.sharedText(s) == "tools, 200k on all")
        #expect(ModelsLogic.sharedText(ModelsLogic.shared([m("a", "a", ctx: 0)])) == "tools, vision on all")
        #expect(ModelsLogic.ctxText(1_000_000) == "1M" && ModelsLogic.ctxText(1_500_000) == "1.5M" && ModelsLogic.ctxText(128_000) == "128k")
    }

    @Test func failureAndTested() {
        #expect(ModelsLogic.failure(m("a", "a", tested: 0, note: "not tested yet: model call failed: 401 bad key"), session: nil) == "401 bad key")
        #expect(ModelsLogic.failure(m("a", "a", tested: 5, note: "not tested yet: x"), session: nil) == "")
        #expect(ModelsLogic.failure(m("a", "a", tested: 5), session: ("timeout", 10)) == "timeout")
        #expect(ModelsLogic.failure(m("a", "a", tested: 20), session: ("timeout", 10)) == "")  // passed since
        let now: Int64 = 2_000_000_000_000
        #expect(ModelsLogic.testedText(now - 60_000, now: now) == "tested now")
        #expect(ModelsLogic.testedText(now - 3 * 3_600_000, now: now) == "tested 3 h")
        #expect(ModelsLogic.testedText(now - 2 * 86_400_000, now: now) == "tested 2 d")
    }

    @Test func olderFold() {
        let ms = [m("1", "claude-opus-4-6"), m("2", "claude-opus-5-5"), m("3", "claude-sonnet-4-5-20250929"),
                  m("4", "claude-sonnet-5-5"), m("5", "gpt-5"), m("6", "gpt-5-mini"), m("7", "llama"), m("8", "claude-haiku-4-5")]
        #expect(ModelsLogic.olderIDs(ms) { _ in false } == ["1", "3"])
        #expect(ModelsLogic.olderIDs(ms) { $0.id == "1" } == ["3"])  // the advisor stays in sight
        #expect(ModelsLogic.family("claude-sonnet-4-5-20250929").key == "claude-sonnet")
    }
}

/// Against a fresh (locked) 1.14+ server (SB_MODELS_TEST_ADDR, its secret in SB_MODELS_TEST_SECRET):
/// a Claude subscription added and its token replaced through the confirm dialog, as the pane does.
@MainActor @Suite(.serialized) struct ModelsLiveTests {
    nonisolated static let addr = ProcessInfo.processInfo.environment["SB_MODELS_TEST_ADDR"]

    @Test(.enabled(if: addr != nil)) func claudeSubscription() async throws {
        _ = NSApplication.shared
        let secret = ProcessInfo.processInfo.environment["SB_MODELS_TEST_SECRET"]!
        let h = BackupVaultLiveTests()
        let c = try await h.claimed(Self.addr!, secret)
        let r = try await h.confirmed(c, secret, "POST", "/providers",
                                      ["name": "Claude subscription", "kind": "claude-subscription", "base_url": "",
                                       "api_key": .string(ModelsLogic.keyText("claude-subscription", "sk-ant-oat01-test\n-token"))],
                                      "Add a model provider")
        let id = r["provider"]["id"].string
        #expect(!id.isEmpty)
        let ps = try await c.get("/providers").array.map(Provider.init)
        let p = try #require(ps.first { $0.id == id })
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        #expect(p.subscription && p.hasKey)
        #expect(ModelsLogic.tokenState(p, now: now) == .ok)                      // a year away
        #expect(abs(p.expires - now - 365 * 86_400_000) < 2 * 86_400_000)
        #expect(ModelsLogic.keyTag(p, now: now).text == "token set")
        let ms = try await c.get("/models").array.map(LLMModel.init).filter { $0.providerID == id }
        #expect(!ms.isEmpty)
        print("subscription models:", ms.map(\.name), "shared:", ModelsLogic.sharedText(ModelsLogic.shared(ms)),
              "older:", ModelsLogic.olderIDs(ms) { _ in false }.sorted())
        // an API key isn't a token: the server refuses it as the form does
        await #expect(throws: (any Error).self) {
            _ = try await h.confirmed(c, secret, "PATCH", "/providers/\(id)", ["api_key": "sk-ant-api03-x"], "Replace this Claude subscription's token")
        }
        _ = try await h.confirmed(c, secret, "PATCH", "/providers/\(id)", ["api_key": "sk-ant-oat01-other"], "Replace this Claude subscription's token")
        // an older-than-kind error reads as "update it" (checked by its words; this server knows the kind)
        do {
            _ = try await h.confirmed(c, secret, "POST", "/providers", ["name": "X", "kind": "claude-subscription-nope", "api_key": "k"], "Add a model provider")
            Issue.record("an unknown kind was taken")
        } catch { print("unknown kind:", error.localizedDescription) }
    }
}
