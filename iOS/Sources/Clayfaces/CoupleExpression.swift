import Foundation

public struct CoupleExpression: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    /// The wire IDs also identify the corresponding Mac sticker performance.
    private static let catalog: [(id: String, name: String, keywords: String)] = [
        ("person_waving", "Wave", "hello hi hey greetings goodbye bye welcome see you later 👋"),
        ("face_blowing_a_kiss", "Flying Kiss", "i love you miss kisses mwah affection romantic air kiss smooch 😘"),
        ("face_with_tears_of_joy", "Laugh", "laughing laughter lol lmao haha hilarious funny happy giggle crying 😂"),
        ("pouting_face", "Angry", "mad anger rage furious annoyed upset grumpy fuming 😡"),
        ("thinking_face", "Curious", "think pondering wonder hmm question puzzled wondering confused 🤔"),
        ("beKind", "Be Kind", "kindness gentle caring care compassion support sweet encouraging matters"),
        ("callMe", "Call Me", "phone ring telephone talk contact reach out shaka 🤙"),
        ("chefs_kiss", "Chef’s Kiss", "perfect perfection delicious tasty food yummy exquisite amazing excellent mwah 🤌"),
        ("crossed_fingers", "Crossed Fingers", "good luck lucky hope hoping wish wishes wishing please 🤞"),
        ("crying_face", "Crying Face", "cry sad sadness tears sob weeping hurt upset heartbreak i miss you 😢 😭"),
        ("dizzy_birds", "Dizzy Birds", "dazed stunned woozy confused spinning stars knocked out bonk 🐦 💫"),
        ("exploding_head", "Exploding Head", "mind blown mindblown shocked amazed unbelievable wow boom astonished 🤯"),
        ("face_screaming_in_fear", "Face Screaming In Fear", "scared scary frightened afraid terrified horror scream panic shocked 😱"),
        ("face_with_hand_over_mouth", "Face With Hand Over Mouth", "oops gasp shocked surprise embarrassed giggle whoops covering mouth 🤭"),
        ("face_with_party_horn", "Face With Party Horn", "party popper celebrate celebrating celebration happy birthday congratulations congrats hooray festive confetti cheers 🥳 🎉"),
        ("face_with_rolling_eyes", "Face With Rolling Eyes", "eye roll eyeroll annoyed sarcasm sarcastic whatever exasperated irritated unimpressed 🙄"),
        ("face_with_starry_eyes", "Face With Starry Eyes", "star struck starstruck excited wow amazed impressed awe admiration fan 🤩"),
        ("face_with_steam_from_nose", "Face With Steam From Nose", "angry mad anger frustrated frustration huff fuming determined triumph 😤"),
        ("face_with_symbols_over_mouth", "Face With Symbols Over Mouth", "angry mad swearing cursing curse profanity rage furious censored 🤬"),
        ("finger_heart", "Finger Heart", "i love you affection cute romantic tiny mini hearts 🫰 ❤️"),
        ("fist_bump", "Fist Bump", "fistbump bro bump knuckles pound respect solidarity nice teamwork 👊 🤜 🤛"),
        ("folded_hands", "Folded Hands", "prayer pray please thankful thank you thanks grateful gratitude namaste 🙏"),
        ("grace_face", "Grace Face", "graceful gentle smile smiling sweet coy shy pleased"),
        ("grinning_face_with_sweat", "Grinning Face With Sweat", "phew relief relieved awkward nervous laugh embarrassed hot sweaty whew 😅"),
        ("halo", "Halo", "angel angelic innocent innocence blessed good saint 😇"),
        ("happy_person_raising_one_hand", "Happy Person Raising One Hand", "raise hand volunteer me pick me question answer here high five 🙋"),
        ("head_in_clouds", "Head In Clouds", "daydream dreaming distracted absent minded foggy spaced out cloud ☁️ 😶‍🌫️"),
        ("hugging_face", "Hugging Face", "hug hugs cuddle embrace comfort i love you miss affection support arms 🤗 🫂"),
        ("hushed_face", "Hushed Face", "shocked stunned surprise surprised gasp speechless amazement oh wow 😯"),
        ("peekaboo", "Peekaboo", "peek a boo hide and seek hiding surprise playful peeking 🫣"),
        ("person_face_palm", "Person Face Palm", "facepalm embarrassed embarrassment cringe oh no mistake fail disbelief frustrated 🤦"),
        ("person_gesturing_no", "Person Gesturing No", "nope stop refuse refusal disagree forbidden crossed arms denied 🙅"),
        ("person_gossiping", "Person Gossiping", "gossip tea spill whisper secret rumor rumour tell chat chatting 🗣️"),
        ("person_meditating", "Person Meditating", "meditate meditation calm zen relax relaxed peaceful breathe mindfulness yoga 🧘"),
        ("person_nervous", "Person Nervous", "anxious anxiety worried worry uneasy tense stressed jitters scared nervousness 😬"),
        ("person_shrugging", "Person Shrugging", "shrug idk i don't know unsure uncertain confused whatever who knows 🤷"),
        ("person_tipping_hand", "Person Tipping Hand", "sassy sass explain suggestion information help presenting ta da 💁"),
        ("person_with_lightbulb", "Person With Lightbulb", "light bulb idea eureka inspiration genius clever thought aha bright 💡"),
        ("person_with_tissue", "Person With Tissue", "sneeze sneezing sick cold sniffle sniffles flu allergy allergies achoo 🤧"),
        ("shushing_face", "Shushing Face", "shush shh quiet silence silent secret hush keep it down 🤫"),
        ("sleeping_face", "Sleeping Face", "sleep asleep tired sleepy bedtime good night goodnight nap snooze zzz 😴 💤"),
        ("slightly_frowning_face", "Slightly Frowning Face", "frown unhappy sad sadness disappointed down bummed upset sorry 🙁 ☹️"),
        ("smiling_face_with_heart-shaped_eyes", "Smiling Face With Heart-Shaped Eyes", "i love you smile adore adoration affection romance romantic crush beautiful heart eyes 😍"),
        ("smiling_face_with_open_mouth_and_smiling_eyes", "Smiling Face With Open Mouth And Smiling Eyes", "happy happiness joy joyful smile smiley grin cheerful excited delighted grinning 😄 😁"),
        ("smiling_face_with_smiling_eyes_and_three_hearts", "Smiling Face With Smiling Eyes And Three Hearts", "i love you loved loving happy smile affection affectionate adoring hearts warm fuzzy romance 🥰"),
        ("smirk", "Smirk", "smirking sly smug flirt flirting cheeky mischievous 😏"),
        ("talk_to_the_hand", "Talk To The Hand", "stop nope enough dismiss dismissive back off not listening palm ✋"),
        ("technologist", "Technologist", "computer laptop work working tech coder coding programmer developer typing busy 🧑‍💻"),
        ("thumbs_down", "Thumbs Down", "thumb down dislike disapprove disapproval disagree bad nope boo negative 👎"),
        ("thumbs_up", "Thumbs Up", "thumb up like approve approval agree okay ok yes good job nice well done great 👍"),
        ("victory_hand", "Victory Hand", "peace win winner winning victory two fingers v sign success ✌️"),
        ("winking_face", "Winking Face", "wink flirt flirting playful cheeky teasing joke 😉"),
        ("winking_face_with_stuck_out_tongue", "Winking Face With Stuck Out Tongue", "wink tongue out silly goofy playful teasing kidding joking funny bleh 😜"),
        ("yawn", "Yawn", "yawning tired sleepy bored boredom exhausted bedtime 🥱"),
    ]

    public static let all = catalog.map { Self(id: $0.id, name: $0.name) }

    private static let searchLocale = Locale(identifier: "en_US_POSIX")

    private static func words(in value: String) -> [String] {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: searchLocale)
            .split { $0.isWhitespace || $0.isPunctuation }
            .map(String.init)
    }

    private struct SearchEntry {
        let id: String
        let name: [String]
        let direct: Set<String>
        let related: Set<String>

        func rank(for query: [String]) -> Int? {
            if query == name { return 0 }
            if query.allSatisfy(direct.contains) { return 1 }
            if query.allSatisfy({ word in direct.contains { $0.hasPrefix(word) } }) { return 2 }
            if query.allSatisfy(related.contains) { return 3 }
            if query.allSatisfy({ word in related.contains { $0.hasPrefix(word) } }) { return 4 }
            return nil
        }
    }

    private static let searchIndex: [SearchEntry] = catalog.map { item in
        let name = words(in: item.name)
        let direct = Set(name + words(in: item.id))
        return SearchEntry(id: item.id, name: name, direct: direct, related: direct.union(words(in: item.keywords)))
    }

    /// Returns matches for every typed word, strongest first. Catalog order breaks ties.
    public static func matchingIDs(for query: String) -> [String] {
        if query.allSatisfy(\.isWhitespace) { return all.map(\.id) }
        let tokens = words(in: query)
        guard !tokens.isEmpty else { return [] }

        var matches = [[String]](repeating: [], count: 5)
        for entry in searchIndex {
            if let rank = entry.rank(for: tokens) { matches[rank].append(entry.id) }
        }
        return matches.flatMap { $0 }
    }

    public static func name(for id: String?) -> String? {
        guard let id else { return nil }
        return all.first { $0.id == id }?.name
    }
}
