import Foundation

/// Safety filters, expressive keep-lists, canonical mixed-case spellings, contextual bigrams,
/// and deterministic context-based disambiguation rules for prose autocorrection.
nonisolated enum AutocorrectContextRules {
    /// Words that autocorrect, spatial decoding, missed-space splitting, and retroactive
    /// repair must never auto-insert as a replacement.
    static let neverAutoSuggest: Set<String> = [
        "fuck", "fucking", "fucked", "fucker", "fucks",
        "shit", "shitty", "shitting",
        "bitch", "bitches", "bitching",
        "cunt", "cunts",
        "dick", "dicks",
        "cock", "cocks",
        "pussy",
        "asshole", "assholes",
        "bastard", "whore", "slut", "porn",
        "nigger", "nigga", "faggot", "fag",
        "retard", "retarded",
    ]

    /// Expressive, conversational, and slang tokens kept verbatim without letter collapsing.
    static let expressiveAllowlist: Set<String> = [
        "haha", "hahaha", "hahahaha", "hehe", "lol", "lmao", "lmfao", "rofl",
        "hmm", "hmmm", "umm", "uhh", "oof", "shhh", "brrr", "aww", "awww", "yay", "ugh",
        "nah", "yep", "yup", "nope", "tbh", "imo", "imho", "idk", "brb", "btw", "fyi",
        "afaik", "lgtm", "wip", "ok", "okay", "kk",
        "gonna", "wanna", "gotta", "kinda", "sorta", "imma", "dunno",
        "bro", "bruh", "ngl", "fr", "rn", "af", "pls", "plz", "thx", "ty", "np", "nvm",
        "omw", "smh", "irl", "dm", "dms", "pm", "pms",
    ]

    /// Unambiguous canonical capitalization / mixed-case spellings (excludes ambiguous nouns/months like may, march, august).
    static let canonicalSpellings: [String: String] = [
        "i'm": "I'm",
        "i've": "I've",
        "i'll": "I'll",
        "i'd": "I'd",
        "monday": "Monday",
        "tuesday": "Tuesday",
        "wednesday": "Wednesday",
        "thursday": "Thursday",
        "friday": "Friday",
        "saturday": "Saturday",
        "sunday": "Sunday",
        "january": "January",
        "february": "February",
        "april": "April",
        "june": "June",
        "july": "July",
        "september": "September",
        "october": "October",
        "november": "November",
        "december": "December",
        "iphone": "iPhone",
        "ipad": "iPad",
        "ios": "iOS",
        "macos": "macOS",
        "ipados": "iPadOS",
        "watchos": "watchOS",
        "visionos": "visionOS",
        "xcode": "Xcode",
        "swiftui": "SwiftUI",
        "uikit": "UIKit",
        "github": "GitHub",
        "gitlab": "GitLab",
        "chatgpt": "ChatGPT",
        "openai": "OpenAI",
        "youtube": "YouTube",
        "whatsapp": "WhatsApp",
        "imessage": "iMessage",
        "facetime": "FaceTime",
        "macbook": "MacBook",
        "airpods": "AirPods",
        "testflight": "TestFlight",
        "linkedin": "LinkedIn",
        "tiktok": "TikTok",
        "javascript": "JavaScript",
        "typescript": "TypeScript",
        "postgresql": "PostgreSQL",
        "graphql": "GraphQL",
        "codegraff": "CodeGraff",
    ]

    /// High-frequency English word-pair priors used both for next-word prediction and
    /// breaking ties across spatial / multi-edit autocorrect candidates.
    static let contextualBigrams: [String: [String]] = [
        "i": ["am", "think", "can", "will", "have", "just", "was", "need"],
        "i'm": ["not", "sure", "on", "going", "good", "here", "trying", "sorry"],
        "i'll": ["be", "let", "check", "send", "get", "see", "do", "make"],
        "i've": ["been", "got", "seen", "had", "done", "never", "already"],
        "i'd": ["love", "like", "rather", "be", "say", "prefer", "think"],
        "thank": ["you", "goodness", "heavens"],
        "thanks": ["for", "a", "so", "again", "man", "everyone"],
        "in": ["the", "a", "this", "my", "our", "front", "case", "time"],
        "on": ["the", "my", "it", "this", "top", "time", "your", "our"],
        "to": ["be", "the", "do", "get", "go", "make", "see", "have", "you", "me", "work"],
        "it": ["is", "was", "will", "would", "can", "looks", "sounds", "has"],
        "it's": ["not", "a", "been", "going", "so", "just", "too", "fine"],
        "we": ["are", "can", "will", "have", "need", "should", "just", "could"],
        "we're": ["on", "going", "ready", "not", "good", "all", "here", "working"],
        "we'll": ["see", "be", "get", "have", "do", "check", "send", "make"],
        "we've": ["been", "got", "had", "seen", "already", "done"],
        "we'd": ["like", "love", "rather", "be", "have", "prefer"],
        "you": ["can", "are", "know", "have", "want", "need", "think", "get"],
        "you're": ["welcome", "right", "good", "awesome", "going", "not", "the"],
        "you've": ["got", "been", "seen", "done", "made"],
        "you'll": ["be", "see", "get", "have", "need", "find"],
        "they": ["are", "were", "have", "can", "will", "don't", "just"],
        "they're": ["not", "going", "all", "on", "working", "here", "ready"],
        "he": ["is", "was", "has", "can", "will", "said", "just"],
        "he's": ["not", "going", "a", "been", "here", "right", "on"],
        "she": ["is", "was", "has", "can", "will", "said", "just"],
        "she's": ["not", "going", "a", "been", "here", "right", "on"],
        "see": ["you", "the", "what", "if", "how", "it"],
        "good": ["morning", "idea", "luck", "night", "news", "job", "point", "stuff", "to"],
        "for": ["the", "a", "you", "me", "us", "now", "sure", "this", "my"],
        "at": ["the", "least", "all", "this", "work", "home", "first", "once"],
        "by": ["the", "now", "far", "hand", "using", "myself"],
        "as": ["soon", "well", "the", "a", "far", "much", "long"],
        "how": ["are", "to", "much", "about", "many", "do", "did", "is", "was"],
        "can": ["you", "i", "we", "they", "help", "make", "get"],
        "could": ["you", "be", "not", "we", "have", "use"],
        "would": ["you", "be", "love", "like", "have", "not"],
        "should": ["be", "we", "i", "have", "work", "not"],
        "will": ["be", "do", "you", "have", "get", "make"],
        "do": ["you", "not", "it", "this", "that", "we"],
        "did": ["you", "not", "it", "this", "that", "they"],
        "don't": ["know", "think", "worry", "want", "have", "need", "like"],
        "can't": ["wait", "believe", "find", "get", "tell", "see"],
        "won't": ["be", "work", "take", "have", "let"],
        "didn't": ["know", "work", "see", "get", "think", "mean"],
        "haven't": ["seen", "had", "tried", "checked", "been"],
        "have": ["a", "to", "you", "been", "the", "some", "any"],
        "has": ["to", "been", "a", "the", "some", "more"],
        "had": ["to", "a", "been", "the", "some", "no"],
        "are": ["you", "we", "they", "there", "some", "not", "the"],
        "is": ["it", "the", "that", "this", "not", "a", "too", "ready"],
        "was": ["it", "just", "the", "a", "not", "going", "really", "so"],
        "were": ["you", "they", "there", "the", "not", "still"],
        "be": ["there", "able", "back", "a", "sure", "the", "good"],
        "been": ["a", "working", "thinking", "trying", "waiting", "there"],
        "get": ["the", "it", "back", "a", "to", "started", "this"],
        "got": ["it", "the", "a", "to", "some", "back"],
        "go": ["to", "ahead", "back", "home", "for", "with"],
        "come": ["back", "over", "here", "with", "on"],
        "take": ["a", "the", "care", "it", "time", "some"],
        "give": ["me", "you", "it", "a", "us", "the"],
        "tell": ["me", "you", "us", "them", "him", "her"],
        "ask": ["you", "me", "for", "about", "if", "the"],
        "find": ["out", "the", "it", "a", "some"],
        "check": ["the", "it", "out", "if", "this"],
        "send": ["it", "me", "you", "the", "a"],
        "try": ["to", "it", "again", "this", "the"],
        "use": ["the", "it", "a", "this", "to"],
        "work": ["on", "with", "for", "well", "together", "now"],
        "working": ["on", "now", "well", "great", "fine", "today"],
        "let": ["me", "us", "you", "him", "her", "them", "it"],
        "let's": ["go", "do", "see", "get", "make", "try"],
        "make": ["sure", "it", "sense", "a", "the", "this"],
        "need": ["to", "a", "anything", "help", "some", "the"],
        "want": ["to", "me", "some", "a", "the", "you"],
        "wanted": ["to", "you", "a", "the"],
        "going": ["to", "back", "now", "on", "well"],
        "just": ["wanted", "a", "checking", "trying", "got", "saw", "finished"],
        "please": ["let", "check", "send", "take", "make"],
        "sounds": ["good", "great", "like", "awesome", "fun"],
        "looks": ["good", "great", "like", "clean", "nice"],
        "not": ["sure", "yet", "really", "going", "working", "bad", "a", "the"],
        "of": ["the", "course", "us", "it", "this", "my", "all", "them"],
        "with": ["the", "you", "me", "this", "a", "my", "us", "that"],
        "from": ["the", "my", "here", "home", "now", "scratch", "this", "our"],
        "this": ["is", "week", "morning", "looks", "one", "should", "way"],
        "that": ["is", "sounds", "was", "looks", "would", "makes", "way"],
        "these": ["are", "look", "days", "things", "changes"],
        "those": ["are", "look", "days", "things"],
        "what": ["do", "time", "about", "is", "are", "you", "a"],
        "where": ["are", "did", "is", "you", "we", "the"],
        "when": ["you", "did", "we", "i", "it", "the"],
        "why": ["not", "did", "is", "are", "would", "don't"],
        "who": ["is", "are", "was", "did", "knows"],
        "if": ["you", "we", "it", "they", "there", "i", "that"],
        "because": ["of", "it", "i", "we", "you", "the"],
        "since": ["it", "the", "we", "i", "you", "last"],
        "while": ["we", "you", "i", "it", "the"],
        "though": ["it", "i", "we", "you", "the"],
        "so": ["much", "good", "we", "i", "far", "glad", "that"],
        "but": ["i", "it", "not", "we", "you", "the"],
        "and": ["the", "i", "then", "stuff", "more", "some", "also", "it"],
        "or": ["not", "something", "maybe", "stuff", "anything"],
        "about": ["the", "it", "this", "to", "a", "that"],
        "after": ["the", "a", "that", "this", "all", "work"],
        "before": ["the", "we", "i", "you", "it", "that"],
        "out": ["of", "the", "there", "here", "how", "what"],
        "up": ["with", "to", "for", "the", "in", "on"],
        "back": ["to", "on", "in", "home", "from", "with"],
        "over": ["the", "here", "there", "to", "it"],
        "all": ["the", "good", "right", "of", "day", "set"],
        "some": ["of", "more", "time", "stuff", "work", "good"],
        "any": ["other", "time", "idea", "way", "more", "luck"],
        "many": ["thanks", "people", "times", "more", "of"],
        "more": ["than", "time", "info", "details", "work", "often"],
        "less": ["than", "time", "work", "likely"],
        "better": ["than", "now", "yet", "way", "with"],
        "faster": ["than", "now", "and", "way"],
        "worse": ["than", "now", "and"],
        "other": ["than", "hand", "side", "way", "things"],
        "rather": ["than", "be", "have", "not"],
        "my": ["phone", "way", "bad", "code", "app", "fault", "end"],
        "your": ["time", "help", "code", "turn", "side", "work", "phone"],
        "our": ["team", "plan", "build", "app", "best", "code"],
        "their": ["own", "team", "work", "side", "best"],
        "there": ["is", "are", "was", "were", "yet", "now"],
        "here": ["is", "are", "now", "to", "we"],
        "very": ["good", "much", "nice", "fast", "clean", "cool", "helpful"],
        "pretty": ["good", "sure", "much", "cool", "fast", "clean"],
        "really": ["good", "nice", "appreciate", "like", "want", "need", "fast"],
        "too": ["much", "bad", "late", "many", "fast", "hard", "soon"],
        "way": ["better", "faster", "more", "too", "to", "back"],
        "much": ["better", "faster", "more", "easier", "appreciated"],
        "a": ["lot", "few", "little", "bit", "good", "great", "new"],
        "an": ["hour", "idea", "update", "issue", "example"],
        "the": ["same", "best", "first", "new", "other", "last", "next", "only"],
        "no": ["worries", "problem", "way", "doubt", "rush"],
        "yes": ["please", "sure", "definitely", "it", "totally"],
        "hey": ["there", "how", "quick", "thanks", "team"],
        "hi": ["there", "everyone", "how", "thanks"],
        "hello": ["there", "world", "everyone"],
        "sorry": ["for", "about", "i", "to", "i'm"],
        "sure": ["thing", "about", "if", "what", "i"],
        "feel": ["free", "better", "good", "like", "bad"],
        "keep": ["it", "going", "the", "up", "in"],
        "puts": ["the", "it", "everything"],
        "put": ["it", "the", "this", "that"],
        "open": ["the", "a", "it", "to", "source"],
        "close": ["to", "the", "enough", "it"],
        "run": ["the", "it", "tests", "into", "on"],
        "test": ["the", "it", "case", "suite", "this"],
        "build": ["the", "a", "and", "it", "from"],
        "fix": ["the", "it", "this", "for", "that"],
        "ship": ["it", "the", "this", "now"],
        "right": ["now", "away", "here", "there", "back"],
        "next": ["week", "time", "step", "release", "to"],
        "last": ["week", "night", "time", "one"],
        "new": ["release", "build", "feature", "version", "issue"],
        "wait": ["for", "a", "until", "till"],
        "talk": ["soon", "to", "about", "later"],
        "happy": ["to", "with", "birthday", "about"],
        "ready": ["to", "for", "now", "when"],
        "able": ["to", "be", "get"],
        "almost": ["done", "ready", "there", "always"],
        "already": ["have", "know", "did", "done", "got"],
        "still": ["working", "not", "have", "need", "good"],
        "never": ["mind", "had", "seen", "thought", "been"],
        "always": ["be", "good", "nice", "great", "have"],
        "probably": ["not", "the", "a", "be", "best"],
        "definitely": ["not", "the", "a", "worth", "better"],
    ]

    /// Contextual bigram preference bonus subtracted from candidate cost when `candidate`
    /// commonly follows `previous`.
    static func bigramBonus(after previous: String?, candidate: String) -> Double {
        guard let previous else { return 0 }
        let prevLower = previous.lowercased()
        let candLower = candidate.lowercased()
        guard let followers = contextualBigrams[prevLower],
              let idx = followers.firstIndex(of: candLower) else {
            return 0
        }
        switch idx {
        case 0: return 1.15
        case 1: return 0.90
        case 2: return 0.70
        default: return 0.55
        }
    }

    static func isStrongBigram(_ a: String, _ b: String) -> Bool {
        contextualBigrams[a.lowercased()]?.contains(b.lowercased()) == true
    }

    // MARK: - Retroactive Word t-1 Disambiguation

    private static let clauseStarters: Set<String> = [
        "if", "when", "while", "because", "since", "though", "although", "so", "but", "and", "or",
        "that", "think", "know", "hope", "glad", "sure", "guess", "means", "looks", "sounds",
        "like", "now", "yeah", "yes", "no", "okay", "ok", "hey", "hi", "well", "actually",
        "honestly", "basically", "told", "said", "heard", "assuming", "bet",
    ]

    private static let illLeftBlockers: Set<String> = [
        "feel", "felt", "very", "so", "too", "getting", "became", "seriously", "mentally",
        "terminally", "chronically", "look", "looks", "seem", "seems", "is", "was", "am",
        "are", "been", "be", "an", "the", "my", "his", "her", "their", "of", "for", "with",
        "from", "to", "in", "on", "at",
    ]

    private static let idLeftBlockers: Set<String> = [
        "a", "an", "the", "my", "your", "his", "her", "its", "our", "their",
        "in", "on", "at", "of", "for", "with", "from", "to", "by", "as",
        "user", "app", "apple", "face", "touch", "photo", "valid", "fake",
        "student", "driver", "tax", "order", "session", "request", "device", "bundle",
        "team", "account", "client", "group", "unique", "new", "old", "same",
        "wrong", "invalid", "missing", "no", "any", "each", "every", "this", "that",
    ]

    private static let contractionLeftBlockers: Set<String> = [
        "in", "on", "at", "of", "with", "by", "from", "into", "within", "without",
        "during", "despite", "the", "a", "an", "my", "your", "his", "her", "our",
        "their", "its", "these", "those",
        "can", "could", "will", "would", "shall", "should", "may", "might", "must", "to",
    ]

    private static let itsLeftBlockers: Set<String> = [
        "in", "on", "at", "of", "with", "by", "from", "to", "for", "into", "about",
        "over", "under", "through", "around", "between", "among", "within", "without",
        "despite", "during", "has", "had", "lost", "kept", "found", "changed", "updated",
        "reached", "hit", "passed", "missed", "show", "shows", "showed", "use", "uses",
        "used", "get", "gets", "got", "take", "takes", "took", "make", "makes", "made",
        "check", "checks", "see", "saw", "know", "knew", "love", "like", "hate", "want",
        "need", "hold", "holds", "held",
    ]

    private static let shellLeftBlockers: Set<String> = contractionLeftBlockers.union([
        "sea", "egg", "bash", "zsh", "fish", "unix", "linux", "command", "reverse",
    ])

    private static let wereQuestionFollowers: Set<String> = [
        "you", "they", "we", "there", "these", "those", "the", "your", "their",
        "his", "her", "my", "our", "any", "both", "some", "many", "two", "three",
    ]

    private static let modalVerbFollowers: Set<String> = [
        "be", "go", "get", "let", "see", "do", "make", "take", "check", "send", "try",
        "have", "give", "call", "come", "keep", "put", "run", "start", "stop", "use",
        "work", "wait", "look", "find", "tell", "ask", "bring", "fix", "push", "ship",
        "add", "update", "ping", "text", "email", "message", "grab", "head", "just",
        "probably", "definitely", "also", "never", "always", "still", "soon", "need",
        "want", "figure", "handle", "review", "test", "deploy", "merge", "build", "open",
        "close", "show", "share", "write", "read", "play", "watch", "buy", "order",
        "book", "pick", "drop", "meet", "join", "leave", "stay", "sleep", "eat",
        "drink", "drive", "fly", "walk", "talk", "help", "pay", "save", "clean",
        "move", "change", "switch", "turn", "set", "know", "remember", "forget", "think",
        "miss", "love", "hate",
    ]

    private static let wouldHadFollowers: Set<String> = [
        "love", "like", "rather", "prefer", "be", "have", "say", "think", "guess",
        "bet", "hope", "suggest", "recommend", "imagine", "expect", "assume", "argue",
        "agree", "hate", "gladly", "happily", "probably", "definitely", "just", "also",
        "still", "never", "always", "need", "want", "appreciate", "enjoy", "do", "go",
        "get", "take", "make", "give", "use", "try", "wait", "check", "ask", "tell",
        "pick", "choose", "keep", "leave", "start", "stop", "run", "pay", "buy",
        "been", "already", "forgotten", "seen", "heard", "done", "gone", "had",
        "made", "told", "asked", "thought", "known",
    ]

    private static let presentPredicateFollowers: Set<String> = [
        "going", "gonna", "getting", "trying", "working", "looking", "waiting", "heading",
        "leaving", "coming", "running", "building", "shipping", "testing", "fixing",
        "making", "doing", "having", "taking", "using", "seeing", "talking", "thinking",
        "planning", "hoping", "starting", "moving", "staying", "back", "here", "there",
        "ready", "good", "fine", "done", "close", "almost", "about", "not", "still",
        "already", "just", "currently", "now", "all", "both", "sure", "happy", "glad",
        "sorry", "excited", "lucky", "safe", "open", "live", "on", "in", "at", "out",
        "off", "up", "down",
    ]

    private static let wellDiscourseOrAdjFollowers: Set<String> = [
        "yes", "no", "yeah", "nope", "nah", "ok", "okay", "then", "now", "maybe",
        "anyway", "actually", "honestly", "obviously", "clearly", "basically", "done",
        "said", "known", "made", "worth", "paid", "written", "built", "over", "above",
        "below", "under", "into", "beyond", "before", "after", "enough", "off", "too",
        "as", "that", "this", "it", "i", "you", "he", "she", "they", "we", "what",
        "why", "how", "who", "where", "when", "if",
    ]

    private static let itsContractionFollowers: Set<String> = [
        "a", "an", "the", "not", "been", "going", "gonna", "getting", "working", "running",
        "loading", "building", "failing", "crashing", "happening", "coming", "looking",
        "feeling", "taking", "making", "so", "just", "too", "very", "really", "pretty",
        "quite", "super", "way", "much", "more", "less", "all", "still", "already",
        "almost", "about", "only", "even", "also", "never", "always", "usually",
        "probably", "definitely", "actually", "honestly", "basically", "literally",
        "finally", "now", "here", "there", "fine", "good", "great", "awesome", "nice",
        "cool", "bad", "hard", "easy", "fast", "slow", "weird", "crazy", "wild",
        "true", "false", "clear", "obvious", "possible", "impossible", "important",
        "worth", "ok", "okay", "ready", "done", "live", "up", "down", "out", "off",
        "back", "over", "time", "better", "worse", "best", "no", "like", "what", "how",
        "why", "when", "where", "who",
    ]

    private static let formLeftBlockers: Set<String> = [
        "the", "a", "an", "this", "that", "new", "old", "good", "bad", "best", "true",
        "pure", "final", "short", "long", "full", "blank", "empty", "simple", "basic",
        "other", "another", "same", "different", "some", "any", "each", "every", "one",
        "two", "in", "of", "to", "will", "would", "can", "could", "should", "must",
        "may", "might", "they", "we", "you", "i", "fill", "submit", "complete", "sign",
        "send", "print", "create", "build", "make", "takes", "take", "took", "taken",
    ]

    private static let fromRightFollowers: Set<String> = [
        "the", "my", "your", "our", "their", "his", "her", "this", "that", "these",
        "those", "here", "there", "home", "work", "now", "then", "scratch", "memory",
        "time", "start", "beginning", "top", "bottom", "left", "right", "inside",
        "outside", "above", "below", "within", "github", "xcode", "main", "origin",
        "device", "local", "remote", "yesterday", "today", "last", "next", "all",
        "both", "each", "every", "being", "getting", "having", "doing", "making",
        "going", "working", "using",
    ]

    private static let yourContractionFollowers: Set<String> = [
        "welcome", "going", "gonna", "getting", "doing", "trying", "working", "looking",
        "waiting", "coming", "leaving", "kidding", "joking", "not", "already", "still",
        "always", "never", "about", "almost", "here", "there", "done", "ready", "wrong",
    ]

    private static let comparativesForThan: Set<String> = [
        "more", "less", "better", "worse", "faster", "slower", "bigger", "smaller",
        "larger", "higher", "lower", "longer", "shorter", "older", "younger", "newer",
        "cheaper", "easier", "harder", "stronger", "weaker", "closer", "further",
        "farther", "earlier", "later", "sooner", "rather", "other", "different",
        "greater", "fewer",
    ]

    private static let tooIntensifiers: Set<String> = [
        "much", "many", "bad", "late", "early", "big", "small", "long", "short", "hard",
        "easy", "far", "high", "hot", "cold", "loud", "dark", "bright", "heavy", "busy",
        "tired", "expensive", "soon", "often", "weird", "crazy", "quick", "deep",
        "wide", "tight", "weak", "strong", "old", "young", "few", "little", "good",
        "nice", "sweet",
    ]

    private static let toInfinitiveTriggers: Set<String> = [
        "going", "want", "need", "have", "has", "had", "try", "trying", "tried", "used",
        "able", "ready", "back", "up", "down", "next", "how", "where", "supposed",
        "about", "wait", "waiting", "start", "started", "plan", "planning", "hope",
        "hoping", "like", "love", "prefer", "decide", "decided", "forget", "forgot",
        "remember", "learn", "learned",
    ]

    private static let thereIsFollowers: Set<String> = [
        "is", "are", "was", "were", "isn't", "aren't", "wasn't", "weren't", "seems", "appears",
    ]

    private static let theyreFollowers: Set<String> = [
        "going", "gonna", "getting", "trying", "working", "looking", "waiting", "coming",
        "leaving", "doing", "making", "having", "running", "building", "shipping",
        "not", "already", "still", "ready", "here", "back", "done", "all", "both",
        "so", "very", "really", "pretty", "good", "great", "fine",
    ]

    /// Evaluates whether word `t-1` (`word`) should be repaired once `next` (word `t`) is known,
    /// returning the properly cased replacement or `nil` when context is ambiguous.
    static func retroactiveContextFix(
        word: String,
        previous: String?,
        next: String,
        startsSentence: Bool,
        apostropheLean: Double = 0
    ) -> String? {
        guard apostropheLean > -1.0 else { return nil }
        let lower = word.lowercased()
        let prevLower = previous?.lowercased()
        let nextLower = next.lowercased()
        let atClauseBoundary = startsSentence || (prevLower.map { clauseStarters.contains($0) } ?? false)

        let rawFix: String?
        switch lower {
        case "ill":
            guard !(prevLower.map { illLeftBlockers.contains($0) } ?? false),
                  modalVerbFollowers.contains(nextLower) else { return nil }
            rawFix = "I'll"

        case "id":
            guard !(prevLower.map { idLeftBlockers.contains($0) } ?? false),
                  wouldHadFollowers.contains(nextLower) else { return nil }
            rawFix = "I'd"

        case "were":
            guard atClauseBoundary,
                  !(startsSentence && wereQuestionFollowers.contains(nextLower)),
                  presentPredicateFollowers.contains(nextLower) else { return nil }
            rawFix = "we're"

        case "well":
            guard atClauseBoundary,
                  !wellDiscourseOrAdjFollowers.contains(nextLower),
                  modalVerbFollowers.contains(nextLower) else { return nil }
            rawFix = "we'll"

        case "its":
            guard !(prevLower.map { itsLeftBlockers.contains($0) } ?? false),
                  itsContractionFollowers.contains(nextLower) else { return nil }
            rawFix = "it's"

        case "wed":
            guard atClauseBoundary,
                  !(prevLower.map { contractionLeftBlockers.contains($0) } ?? false),
                  nextLower != "to",
                  wouldHadFollowers.contains(nextLower) else { return nil }
            rawFix = "we'd"

        case "hell":
            guard atClauseBoundary,
                  !(prevLower.map { contractionLeftBlockers.contains($0) } ?? false),
                  nextLower != "no",
                  modalVerbFollowers.contains(nextLower) else { return nil }
            rawFix = "he'll"

        case "shell":
            guard atClauseBoundary,
                  !(prevLower.map { shellLeftBlockers.contains($0) } ?? false),
                  modalVerbFollowers.contains(nextLower) else { return nil }
            rawFix = "she'll"

        case "form":
            guard !(prevLower.map { formLeftBlockers.contains($0) } ?? false),
                  fromRightFollowers.contains(nextLower) else { return nil }
            rawFix = "from"

        case "your":
            guard atClauseBoundary,
                  yourContractionFollowers.contains(nextLower) else { return nil }
            rawFix = "you're"

        case "then":
            guard let prevLower, comparativesForThan.contains(prevLower) else { return nil }
            rawFix = "than"

        case "to":
            guard !(prevLower.map { toInfinitiveTriggers.contains($0) } ?? false),
                  tooIntensifiers.contains(nextLower) else { return nil }
            rawFix = "too"

        case "their":
            guard thereIsFollowers.contains(nextLower) else { return nil }
            rawFix = "there"

        case "there":
            guard atClauseBoundary,
                  theyreFollowers.contains(nextLower) else { return nil }
            rawFix = "they're"

        default:
            return nil
        }

        guard let rawFix else { return nil }
        return matchContextCase(of: word, onto: rawFix)
    }

    static func matchContextCase(of word: String, onto target: String) -> String {
        guard !target.isEmpty else { return target }
        if target.hasPrefix("I'") { return target }
        guard let first = word.first, first.isUppercase, let t = target.first else {
            return target
        }
        return t.uppercased() + target.dropFirst()
    }
}
