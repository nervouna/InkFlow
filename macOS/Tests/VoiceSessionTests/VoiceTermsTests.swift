import Foundation
@testable import InkFlowDomain
@testable import InkFlowCore

extension VoiceSessionTests {
    @MainActor static func voiceTerms() async throws {
        try protectedBoundaries()
        try mailboxBoundaries()
        try mailboxLiterals()
        let terms = try VoiceTerms([
            .init(trigger: "git", replacement: "Git"),
            .init(trigger: "git hub", replacement: "GitHub"),
            .init(trigger: "hub service", replacement: "HubService"),
            .init(trigger: "GitHub", replacement: "chained"),
            .init(trigger: "node js", replacement: "Node.js"),
            .init(trigger: "c++", replacement: "C++"),
            .init(trigger: "a.b", replacement: "A.B"),
            .init(trigger: "red blue", replacement: "first"),
            .init(trigger: "blue sky", replacement: "second"),
            .init(trigger: "blue ocean", replacement: "longer")
        ])
        var commits: [String] = []
        var previews: [String] = []
        let session = VoiceSession(terms: terms, onPreview: { previews.append($0) },
            onCommit: { commits.append($0.text) }, onRequestFinalize: { _ in }, onFinish: { _ in })
        let id = session.start()
        session.receiveVolatile("git hub", id: id)
        precondition(previews == ["git hub"] && commits.isEmpty)
        let protected = [
            "https://host/git?name=git#git", "www.git.example", "git@example.com", "git+tag@example.com",
            #""git hub"@example.com"#, #"/tmp/a\ git hub"#, #""/tmp/a \" git hub""#,
            #"5" "/tmp/a git hub""#, #"5" "git hub"@example.org"#,
            #"open"/tmp/a git hub""#, "目录「/tmp/a git hub\n",
            #"unmatched "note "/tmp/a git hub""#, #"标记「字，"git hub"@example.org"#,
            #"unmatched "note /tmp "/tmp/a git hub""#,
            "git`hub@example.org", "git!#$%&'*+-/=?^_`{|}~hub@example.org",
            "https://example.org/a：git/x", "/tmp/a：git/file", "git`tag`hub@example.org",
            "https://example.com/a'git", "git'o@example.com", "https://example.org/a,git",
            "https://host/first,git@example.org,git", #"/tmp/a\ git\ hub"#,
            "git://example.org/a;git:git(git)", "https://host/a(git)/git@example.org;git",
            "/tmp/a;git", "git:/tmp/git", "./a[git]/b:git", "git+tag@example.org",
            "git.example", "project.git", "sub.a.b", "node js.example", "git-hub.example",
            "./git", "~/git", "lib/git/src", "C:\\bin\\git", "\"/Users/A B/git hub and git\"",
            "'C:\\My git hub\\project'", "「~/some git hub notes」", "“/a/git hub and git”",
            "`run git hub and git`", "``git hub``", "``a `git hub` example``"
        ]
        let unchanged = [
            "agit git2 git_ gitHub2 2git _git égit gitü", "c++17 abc++ za.b a.bx axb",
            "node\njs node\r\njs node\u{2028}js", "red blue sky", "node ", "js"
        ]
        var expected: [String] = []
        for text in unchanged + protected {
            session.receiveFinal(text, id: id)
            expected.append(text)
        }
        for (input, output) in [
            ("用GiT\t  hub查git！", "用GitHub查Git！"),
            ("red blue ocean", "red longer"),
            ("git hub service", "Git HubService"),
            ("git hub,git@example.org", "GitHub,git@example.org"),
            ("git`hub@example.org，git hub！", "git`hub@example.org，GitHub！"),
            ("git<https://example.org/a;git:git(git)>git", "Git<https://example.org/a;git:git(git)>Git"),
            ("git`tag@example.org，git hub `git hub`", "git`tag@example.org，GitHub `git hub`"),
            ("git`a@example.org，git hub，git`b@example.org", "git`a@example.org，GitHub，git`b@example.org"),
            (#"`echo "/tmp/a` git hub"#, #"`echo "/tmp/a` GitHub"#),
            (#"5"，“/tmp/目录 git hub”，git hub"#, #"5"，“/tmp/目录 git hub”，GitHub"#),
            (#"5" "/tmp/a git hub" git hub"#, #"5" "/tmp/a git hub" GitHub"#),
            (#""/tmp/a" git hub "/tmp/b git hub""#, #""/tmp/a" GitHub "/tmp/b git hub""#),
            (#""git hub!"@example.org,git hub"#, #""git hub!"@example.org,GitHub"#),
            ("git@domain.org,git hub", "git@domain.org,GitHub"),
            ("git hub,https://example.com/a,git", "GitHub,https://example.com/a,git"),
            (#""git hub"@example.org,git hub"#, #""git hub"@example.org,GitHub"#),
            ("（node\u{3000}Js） c++、a.b", "（Node.js） C++、A.B"),
            ("git hub, git hub; git.", "GitHub, GitHub; Git."),
            ("git https://host/git，git。", "Git https://host/git，Git。"),
            ("「git hub」🙂 git\u{00a0}hub", "「GitHub」🙂 GitHub")
        ] {
            session.receiveFinal(input, id: id)
            expected.append(output)
        }
        session.stop(id: id)
        session.finalized(id: id)
        precondition(commits.count == expected.count)
        let failures = zip(commits, expected).filter { $0 != $1 }
        precondition(failures.isEmpty, "Unexpected voice term results \(failures)")
        try await polishedTerms()
        try await timedOutTerms()
        try await tailTerms()
        try boundedTerms()
    }

    @MainActor private static func protectedBoundaries() throws {
        let terms = try VoiceTerms([.init(trigger: "git hub", replacement: "GitHub")])
        var commits: [String] = []
        var expected: [String] = []
        let session = VoiceSession(terms: terms, onPreview: { _ in },
            onCommit: { commits.append($0.text) }, onRequestFinalize: { _ in }, onFinish: { _ in })
        let id = session.start()
        for code in ["`/bin/echo git hub`", "``https://example.org/ `git hub` git hub``", "`git@example.org git hub`"] {
            session.receiveFinal("请执行\(code)，再用 git hub", id: id)
            expected.append("请执行\(code)，再用 GitHub")
            session.receiveFinal("git hub\(code)git hub", id: id)
            expected.append("GitHub\(code)GitHub")
        }
        for literal in ["https://github.com", "/tmp/a", "www.example.org"] {
            session.receiveFinal("请看 git hub：\(literal)：git hub", id: id)
            expected.append("请看 GitHub：\(literal)：GitHub")
        }
        session.receiveFinal("git hub<https://example.org/>git hub", id: id)
        expected.append("GitHub<https://example.org/>GitHub")
        session.stop(id: id)
        session.finalized(id: id)
        precondition(commits.count == expected.count)
        let failures = zip(commits, expected).filter { $0 != $1 }
        precondition(failures.isEmpty, "Unexpected protected boundaries \(failures)")
    }

    @MainActor private static func mailboxBoundaries() throws {
        let terms = try VoiceTerms([.init(trigger: "git hub", replacement: "GitHub")])
        var commits: [String] = []
        var expected: [String] = []
        let session = VoiceSession(terms: terms, onPreview: { _ in },
            onCommit: { commits.append($0.text) }, onRequestFinalize: { _ in }, onFinish: { _ in })
        let id = session.start()
        for separator in ",;:()<>[]：；【】《》" {
            session.receiveFinal("git@example.org\(separator)git hub", id: id)
            session.receiveFinal("git hub\(separator)git@example.org", id: id)
            expected.append("git@example.org\(separator)GitHub")
            expected.append("GitHub\(separator)git@example.org")
        }
        session.stop(id: id)
        session.finalized(id: id)
        precondition(commits == expected, "Mailbox swallowed standalone terms: \(commits)")
    }

    @MainActor private static func mailboxLiterals() throws {
        let terms = try VoiceTerms([.init(trigger: "face", replacement: "FaceTime")])
        var commits: [String] = []
        let session = VoiceSession(terms: terms, onPreview: { _ in },
            onCommit: { commits.append($0.text) }, onRequestFinalize: { _ in }, onFinish: { _ in })
        let id = session.start()
        session.receiveFinal("user@[IPv6:face::1]", id: id)
        session.receiveFinal("face;face@[IPv6:face::1];face@example.org;face", id: id)
        session.receiveFinal("face<user@[IPv6:face:face::2]>face，face@[face]face", id: id)
        session.receiveFinal("face user@[IPv6:face::1 face", id: id)
        session.stop(id: id)
        session.finalized(id: id)
        precondition(commits == [
            "user@[IPv6:face::1]",
            "FaceTime;face@[IPv6:face::1];face@example.org;FaceTime",
            "FaceTime<user@[IPv6:face:face::2]>FaceTime，face@[face]FaceTime",
            "FaceTime user@[IPv6:face::1 FaceTime"
        ], "Unexpected domain literal results \(commits)")
    }

    @MainActor private static func polishedTerms() async throws {
        let terms = try VoiceTerms([
            .init(trigger: "Codex pro", replacement: "LocalOnly"),
            .init(trigger: "node js", replacement: "Node.js")
        ])
        var commits: [String] = []
        var requests: [String] = []
        var contexts: [String?] = []
        var outcomes: [VoiceSession.Outcome] = []
        let session = VoiceSession(aliases: .init(generation: 1, revision: 1, availability: .available,
            entries: [.init(code: "codux", text: "Codex", commits: 1)]), terms: terms,
            correct: { text, previous in
                requests.append(text)
                contexts.append(previous)
                if requests.count == 1 { return text + "。" }
                if requests.count == 2 { throw VoiceCorrectionClient.Failure.network }
                return "node js"
            }, onPreview: { _ in }, onCommit: { commits.append($0.text) },
            onRequestFinalize: { _ in }, onFinish: { outcomes.append($0) })
        let id = session.start()
        session.receiveFinal("codux pro", id: id)
        session.receiveFinal("用 codux pro", id: id)
        session.stop(id: id)
        session.receiveFinal("尾", id: id)
        session.finalized(id: id)
        try await waitUntil { session.id == nil }
        precondition(requests == ["Codex pro", "用 Codex pro", "尾"])
        precondition(contexts == [nil, "codux pro", "用 codux pro"])
        precondition(commits == ["LocalOnly。", "用 LocalOnly", "Node.js"])
        precondition(outcomes == [.completed(usedRawFallback: true)])
    }

    @MainActor private static func timedOutTerms() async throws {
        var limits = VoiceSession.Limits()
        limits.correctionWait = .milliseconds(30)
        let terms = try VoiceTerms([.init(trigger: "git hub", replacement: "GitHub")])
        var commits: [String] = []
        var resume: CheckedContinuation<Void, Never>?
        var returned = false
        let session = VoiceSession(limits: limits, terms: terms, correct: { _, _ in
            await withCheckedContinuation { resume = $0 }
            returned = true
            return "late git hub"
        }, onPreview: { _ in }, onCommit: { commits.append($0.text) },
        onRequestFinalize: { _ in }, onFinish: { _ in })
        let id = session.start()
        session.receiveFinal("git hub", id: id)
        try await waitUntil { resume != nil }
        session.stop(id: id)
        session.finalized(id: id)
        try await waitUntil { session.id == nil }
        resume?.resume()
        try await waitUntil { returned }
        precondition(commits == ["GitHub"])
    }

    @MainActor private static func boundedTerms() throws {
        var limits = VoiceSession.Limits()
        limits.textUTF16 = 4
        let terms = try VoiceTerms([.init(trigger: "a", replacement: "🙂🙂")])
        var commits: [String] = []
        let session = VoiceSession(limits: limits, terms: terms, onPreview: { _ in },
            onCommit: { commits.append($0.text) }, onRequestFinalize: { _ in }, onFinish: { _ in })
        let id = session.start()
        session.receiveFinal("a", id: id)
        session.receiveFinal("a a", id: id)
        session.stop(id: id)
        session.finalized(id: id)
        precondition(commits == ["🙂🙂", "a a"])
    }

    @MainActor private static func tailTerms() async throws {
        var limits = VoiceSession.Limits()
        limits.tail = .milliseconds(10)
        let active = try VoiceTerms([.init(trigger: "git hub", replacement: "GitHub")])
        for terms in [VoiceTerms(), active] {
            var commits: [String] = []
            let session = VoiceSession(limits: limits, terms: terms, onPreview: { _ in },
                onCommit: { commits.append($0.text) }, onRequestFinalize: { _ in }, onFinish: { _ in })
            let id = session.start()
            session.receiveVolatile("git hub", id: id)
            session.stop(id: id)
            try await waitUntil { session.id == nil }
            session.receiveFinal("late git hub", id: id)
            session.finalized(id: id)
            precondition(commits == [terms.rules.isEmpty ? "git hub" : "GitHub"])
        }
    }
}
