import Foundation
import Testing
@testable import Switchboard

/// The names the pickers show and the rows they list: the desktop's cases (models_tests.cpp).
@Suite struct ModelNamesTests {
    @Test(arguments: [
        ("claude-opus-5-6", "", "", "Opus 5.6"),
        ("claude-haiku-5-5-20260901", "Claude Haiku 5.5", "", "Haiku 5.5"),
        ("claude-3-5-sonnet-20241022", "Claude Sonnet 3.5 (Old)", "", "Sonnet 3.5"),
        ("claude-opus-4-20250514", "", "", "Opus 4"),
        ("anthropic/claude-opus-5.6", "Anthropic: Claude Opus 5.6", "", "Opus 5.6"),
        ("anthropic/claude-opus-5.6:batch", "Anthropic: Claude Opus 5.6 (batch)", "", "Opus 5.6 (batch)"),
        ("openai/gpt-5.5-codex", "OpenAI: GPT-5.5 Codex", "", "GPT-5.5 Codex"),
        ("Qwen/Qwen4-35B-A3B", "", "", "Qwen4-35B-A3B"),
        ("claude-opus-5-6", "Claude Opus 5.6", "Claude big: mine", "Claude big: mine"),
    ])
    func shortName(id: String, label: String, own: String, name: String) {
        #expect(ModelNames.shortName(id: id, label: label, own: own) == name)
    }

    static func model(_ provider: String, _ name: String, own: String = "", context: Int = 0) -> LLMModel {
        LLMModel(["id": .string(provider + "/" + name), "name": .string(name), "provider_id": .string(provider),
                  "caps": ["label_user": .string(own), "context": .num(context)]])
    }
    static let providers = [Provider(["id": "max", "name": "Personal", "kind": "claude-subscription"]),
                            Provider(["id": "api", "name": "Work", "kind": "anthropic"]),
                            Provider(["id": "own", "name": "Self Hosted", "kind": "openai-compatible"])]
    static let models = [model("max", "claude-fable-5-2"), model("max", "claude-opus-5-6", context: 1_000_000), model("max", "claude-opus-5-5"),
                         model("max", "claude-opus-4-8"), model("api", "claude-opus-5-6"), model("api", "claude-haiku-5-5-20260901"),
                         model("api", "claude-haiku-5-5-20260801"), model("own", "Qwen4-35B-A3B", context: 262_144), model("own", "Other", own: "Fast one")]

    @Test func accountsShowWhereNeeded() {
        let n = ModelNames.names(Self.models, Self.providers)
        #expect(n["max/claude-opus-5-6"]?.text == "Opus 5.6 · Personal")  // both accounts have it
        #expect(n["api/claude-opus-5-6"]?.account == "Work")
        #expect(n["max/claude-opus-5-5"]?.text == "Opus 5.5")
        #expect(n["api/claude-haiku-5-5-20260901"]?.name == "claude-haiku-5-5-20260901")  // two of one account read the same
        #expect(n["own/Other"]?.name == "Fast one")
    }

    @Test func rows() {
        let names = ModelNames.names(Self.models, Self.providers)
        func ids(_ query: String, keep: Set<String> = [], unfolded: Set<String> = []) -> [String] {
            ModelNames.rows(Self.models, Self.providers, names: names, query: query, keep: keep, unfolded: unfolded).flatMap(\.rows).map {
                if case .older(_, let n, _) = $0 { return "+\(n)" }
                return $0.modelID ?? ""
            }
        }
        let rest = ["api/claude-opus-5-6", "api/claude-haiku-5-5-20260901", "api/claude-haiku-5-5-20260801", "own/Qwen4-35B-A3B", "own/Other"]
        #expect(ids("") == ["max/claude-opus-5-6", "max/claude-fable-5-2", "+2"] + rest)
        #expect(ids("", keep: ["max/claude-opus-4-8"]) == ["max/claude-opus-5-6", "max/claude-fable-5-2", "max/claude-opus-4-8", "+1"] + rest)
        #expect(ids("", unfolded: ["max"]) == ["max/claude-opus-5-6", "max/claude-fable-5-2", "+2", "max/claude-opus-5-5", "max/claude-opus-4-8"] + rest)
        #expect(ids("opus") == ["max/claude-opus-5-6", "api/claude-opus-5-6", "max/claude-opus-5-5", "max/claude-opus-4-8"])
        #expect(ids("work OPUS") == ["api/claude-opus-5-6"])
        #expect(ids("opus-5-5") == ["max/claude-opus-5-5"])
        #expect(ids("fast") == ["own/Other"])
        #expect(ids("nothing").isEmpty)
    }

    @Test func contextSizes() {
        #expect([400_000, 262_144, 1_000_000, 1_048_576, 1_500_000, 0].map(ModelNames.contextText) == ["400k", "262k", "1M", "1M", "1.5M", ""])
    }

    @Test func olderVersionsFold() {
        func older(_ names: [String], _ keep: Set<String> = []) -> [String] { ModelNames.olderIDs(names.map { ($0, $0) }, keep: keep).sorted() }
        let mixed = ["claude-opus-4-5", "claude-opus-4-1", "claude-sonnet-4-20250514", "claude-sonnet-4-5", "gpt-5", "gpt-5-mini", "gpt-4.1", "qwen"]
        #expect(older(mixed) == ["claude-opus-4-1", "claude-sonnet-4-20250514", "gpt-4.1"])
        #expect(older(mixed, ["claude-opus-4-1", "gpt-4.1"]) == ["claude-sonnet-4-20250514"])
        #expect(older(["gpt-5-2025-08-07", "gpt-5", "gpt-5.1", "gpt-5.2", "gpt-5.2-2025-12-11"]) == ["gpt-5", "gpt-5-2025-08-07", "gpt-5.1"])
        #expect(older(["kimi-k2-0905", "kimi-k2.5"]) == ["kimi-k2-0905"])
        #expect(older(["mistral-large-2411", "mistral-large-2512"]) == ["mistral-large-2411"])
        #expect(older(["gpt-4", "gpt-4-0613", "gpt-4-0314"]) == ["gpt-4-0314"])
    }

    /// A model that's gone reads so in its setting, and the setting's own choices read as they are.
    @MainActor @Test func fieldText() {
        let s = AppStore()
        s.models = Self.models; s.providers = Self.providers
        let none = [ModelList.Choice(id: "", name: "Server default", note: "none set")]
        #expect(ModelField.text(s, "", choices: none) == "Server default (none set)")
        #expect(ModelField.text(s, "own/Other", choices: none, phrase: "Switch to %@") == "Switch to Fast one")
        #expect(ModelField.text(s, "gone/x", choices: none) == "gone/x (not available)")
    }
}

@Suite struct StageAgentTests {
    static func project(_ extra: JSON = [:]) -> Project {
        Project(.object(["id": "p", "name": "Harbor", "default_model": "m/a", "advisor": "m/adv", "default_agent_model": "m/b",
                         "stages": ["advisor": ["model": "m/adv", "effort": ""], "tester": ["model": "m/t", "effort": "high"]]] as [String: JSON]))
    }
    static func draft(staged: Bool = true, efforts: Bool = true) -> ProjectDraft {
        var d = ProjectDraft(project()); d.staged = staged; d.agentEfforts = efforts; return d
    }

    @Test func onlyChangedStagesAreSent() throws {
        let base = Self.draft()
        #expect(try base.patch(from: base).object.isEmpty)
        var d = base
        d.stages["tester"] = .init(model: "m/t", effort: "low")
        d.stages["advisor"] = .init()
        #expect(try d.patch(from: base) == ["stages": ["tester": ["model": "m/t", "effort": "low"], "advisor": ["model": "", "effort": ""]]])
        #expect(d.changedSections(from: base) == [.models])
        d = base
        d.agentEffort = "high"
        #expect(try d.patch(from: base) == ["default_agent_effort": "high"])
    }

    /// Before API level 3 the advisor alone; before 4 no agent effort.
    @Test func olderServers() throws {
        let base = Self.draft(staged: false, efforts: false)
        var d = base
        d.advisor = "off"; d.agentEffort = "high"; d.stages["planner"] = .init(model: "m/a")
        #expect(try d.patch(from: base) == ["advisor": "off"])
        #expect(try d.body()["stages"].exists == false)
    }

    @Test func newProjectNamesOnlySetStages() throws {
        var d = ProjectDraft()
        d.name = "New"; d.staged = true
        #expect(try d.body()["stages"].exists == false && d.body()["advisor"].exists == false)
        d.stages["reviewer"] = .init(model: "m/r")
        #expect(try d.body()["stages"] == ["reviewer": ["model": "m/r", "effort": ""]])
    }

    @Test func consultCardWords() {
        #expect(["planner", "tester", "reviewer", "", "advisor"].map(ConsultCard.name) == ["Planner", "Tester", "Reviewer", "Consult agent", "Consult agent"])
        #expect(ConsultCard.stateWords("reported", ["verdict": "pass"]) == "Passed")
        #expect(ConsultCard.stateWords("ended", ["verdict": "fail", "outcome": "finished"]) == "Failed · ended, everything of it freed")
        #expect(ConsultCard.stateWords("reported", [:]) == "Reported back")
    }
}

@Suite struct ChatGPTPlanTests {
    @Test func signInPagesAreOpenAIsOwn() {
        #expect(ChatGPTPlan.signInPage("https://auth.openai.com/authorize?x=1") != nil)
        #expect(ChatGPTPlan.signInPage("http://127.0.0.1:4555/authorize") != nil)
        for bad in ["https://auth.openai.com.evil.io/a", "http://auth.openai.com/a", "https://me@auth.openai.com/a", "https://127.0.0.1/a", "file:///etc", ""] {
            #expect(ChatGPTPlan.signInPage(bad) == nil, "\(bad)")
        }
    }

    @Test func pastedAddress() {
        let at = "http://127.0.0.1:5000/callback"
        #expect(ChatGPTPlan.pasted(" \(at)?code=c&state=s1 \n", state: "s1") == ("", ""))
        #expect(ChatGPTPlan.pasted("\(at)#?error=access_denied&state=s1", state: "s1") == ("access_denied", ""))
        #expect(ChatGPTPlan.pasted("\(at)?code=c", state: "s1").problem.contains("whole address"))
        #expect(ChatGPTPlan.pasted("\(at)?code=c&state=old", state: "s1").problem.contains("another sign-in"))
    }

    @Test func stateWords() {
        #expect(ChatGPTPlan.stateText(["state": "reconnect", "consent": true]).text == "sign in again")
        #expect(ChatGPTPlan.stateText(["state": "ok", "consent": false]).text == "not confirmed")
        #expect(ChatGPTPlan.stateText(["state": "limit", "consent": true]).text == "limit reached")
        #expect(ChatGPTPlan.stateText(["state": "ok", "consent": true]).text == "connected")
        let p = Provider(["id": "g", "name": "ChatGPT plan", "kind": "chatgpt-plan", "chatgpt_plan": ["account": "sam@example.com"]])
        #expect(p.agentsOnly && !p.subscription)
        #expect(ModelsLogic.providerLine(p, kindName: "ChatGPT plan", now: 0) == "ChatGPT plan · sam@example.com")
    }

    /// The listener stays for a second round, armed again with the new state.
    @MainActor @Test func listenerTakesASecondRound() async throws {
        let a = LoopbackAuth()
        a.stays = true
        var got: [String] = []
        #expect(await a.listen(timeoutSeconds: 20) { if case .query(let q, _) = $0 { got.append(q["code"] ?? "") } })
        a.expect(path: "/callback", state: "one")
        _ = try await SecurityLoopback.get("\(a.callbackURL)?state=one&code=1")
        let (_, again) = try await SecurityLoopback.get("\(a.callbackURL)?state=one&code=1")
        #expect((again as? HTTPURLResponse)?.statusCode == 404)  // (used up)
        a.expect(path: "/callback", state: "two")
        _ = try await SecurityLoopback.get("\(a.callbackURL)?state=two&code=2")
        #expect(got == ["1", "2"])
        a.cancel()
    }
    private enum SecurityLoopback {
        static func get(_ url: String) async throws -> (Data, URLResponse) {
            for _ in 0..<20 {
                do { return try await URLSession.shared.data(from: URL(string: url)!) } catch let e as URLError where e.code == .cannotConnectToHost {
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
            return try await URLSession.shared.data(from: URL(string: url)!)
        }
    }

    @Test func planStops() {
        var b = TranscriptBuilder(tidy: true, threadID: "t", mcpNames: [:], queued: [])
        let e = { (id: Int64, p: JSON) in StreamEvent(["id": .num64(id), "type": "error", "payload": p]) }
        let rows = b.build([e(1, ["message": "No room", "kind": "plan_limit", "usage_url": "https://chatgpt.com/settings/usage"]), e(2, ["message": "Boom"])],
                           overlay: LiveOverlay(), working: false)
        #expect(rows.map(\.status) == ["plan_limit", ""] && rows[0].payload["usage_url"].string.hasSuffix("/usage"))
        #expect(Notifier.planStop(["kind": "plan_limit", "message": "x"]) == "Your ChatGPT plan reached a usage limit")
        #expect(Notifier.planStop(["kind": "plan_consent", "message": "Confirm\nit"]) == "Confirm it")
        #expect(Notifier.planStop(["message": "x"]) == nil)
    }
}

@Suite struct PlanAnswerTests {
    @MainActor @Test func onlyWholeNumbersOfTheExactShape() {
        let p = ArtifactViewerModel.planAnswer
        #expect(p(#"sb-plan {"t":"answer","q":0,"a":1}"#).map { [$0.q, $0.a] } == [0, 1])
        for bad in [#"sb-plan {"t":"answer","q":10,"a":1}"#, #"sb-plan {"t":"answer","q":0,"a":1} "#, #"sb-plan {"t":"answer","a":1,"q":0}"#,
                    #"sb-plan {"t":"answer","q":"0","a":1}"#, #"sb-canvas {"t":"answer","q":0,"a":1}"#] { #expect(p(bad) == nil, "\(bad)") }
    }
}

@Suite struct ChatUseTests {
    @Test func ages() {
        #expect([42_000, 725_000, 12_240_000, 1_051_200_000].map { ChatUse.age(Int64($0)) } == ["42s", "12m 5s", "3h 24m", "12d 4h"])
    }
    @Test func sixRowsAtMost() {
        func s(_ n: Int) -> JSON { ["models": .array((1...n).map { ["model_id": .string("m\($0)"), "tokens": .num(1000 * $0), "agents_tokens": 0, "requests": 1, "cost": 0] })] }
        #expect(ChatUse.lines(s(6)) { $0 }.count == 6)
        let l = ChatUse.lines(s(8)) { $0 }
        #expect(l.count == 6 && l[5].name == "3 more models" && l[5].tokens == 21_000)
        #expect(l[0].tip.hasSuffix("1 request · no cost recorded"))
        #expect(ChatUse.lines(["models": [["model_id": ""]]]) { $0 }[0].name == "Unknown model")
        #expect(ChatUse.tokens(1_240_000_000) == "1.24B" && ChatUse.tokens(5_442_000) == "5.4M")
        #expect([0, 1, 3].map(ChatUse.title) == ["Tokens by model", "Tokens by model, with 1 agent", "Tokens by model, with 3 agents"])
    }
}

@Suite struct RepoResyncTests {
    @MainActor @Test func answers() async {
        let r = RepoResync()
        await r.run("p", "my repo") { path in
            #expect(path == "/projects/p/repos/my%20repo/resync")
            return ["state": "ok", "message": "fetched again", "problems": ["one branch is gone"]]
        }
        #expect(r.answers["p/my repo"]?.text == "Resynced: Fetched again\nOne branch is gone")
        await r.run("p", "x") { _ in throw AppError.message("no such repository") }
        #expect(r.answers["p/x"]?.text == "Resync failed: No such repository")
    }
}
