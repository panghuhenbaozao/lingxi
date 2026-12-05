import Foundation

/// 候选词条（同时承载拼音/双拼/T9/五笔86/英文直出与编码提示）。
struct PinyinCandidate: Hashable {
    enum Source: Hashable {
        case dictionary
        case userLearned
        case smartHelper
        case englishDirect
        case prediction
        case wubi
    }

    let word: String
    let py: String            // 匹配的规范全拼，用于学习词频；智能/英文/五笔辅助词可能为空
    let lp: Double
    let consumed: Int         // 消耗原始输入字符数
    let isExact: Bool
    let source: Source
    let codeHint: String      // 五笔剩余编码后缀（如「您 in」）或 z 临时拼音反查码（如「工 a/aaaa」）

    init(
        word: String,
        py: String,
        lp: Double,
        consumed: Int,
        isExact: Bool,
        source: Source,
        codeHint: String = ""
    ) {
        self.word = word
        self.py = py
        self.lp = lp
        self.consumed = consumed
        self.isExact = isExact
        self.source = source
        self.codeHint = codeHint
    }
}

/// 五笔 86 查询结果（含空码判定、四码唯一自动上屏判定与 `z` 临时拼音反查标志）。
struct WubiQueryResult {
    let candidates: [PinyinCandidate]
    let isEmptyCode: Bool
    let isUnique4: Bool
    let isTempPinyin: Bool
    let displayBuffer: String
}

/// 静态零拷贝词法与纠错映射表，从 `PinyinEngine` 拆出以保持核心引擎简洁可控。
enum PinyinEngineTables {
    /// 高频英文缩略词补全与常见拼写纠错表（零内存开销，即时生效）
    static let englishAutoCorrections: [String: String] = [
        "dont": "don't", "cant": "can't", "wont": "won't", "didnt": "didn't",
        "doesnt": "doesn't", "isnt": "isn't", "arent": "aren't", "wasnt": "wasn't",
        "werent": "weren't", "havent": "haven't", "hasnt": "hasn't", "hadnt": "hadn't",
        "wouldnt": "wouldn't", "couldnt": "couldn't", "shouldnt": "shouldn't",
        "im": "I'm", "ive": "I've", "ill": "I'll", "id": "I'd",
        "youre": "you're", "youve": "you've", "youll": "you'll",
        "theyre": "they're", "theyve": "they've", "weve": "we've",
        "thats": "that's", "whats": "what's", "heres": "here's",
        "theres": "there's", "lets": "let's", "whos": "who's",
        "hes": "he's", "shes": "she's",
        "teh": "the", "hte": "the", "taht": "that", "adn": "and",
        "recieve": "receive", "becuase": "because", "definately": "definitely",
        "seperate": "separate", "occured": "occurred", "untill": "until",
        "wich": "which", "wierd": "weird", "thier": "their", "freind": "friend",
        "tommorow": "tomorrow", "goverment": "government", "enviroment": "environment",
        "realy": "really", "accomodate": "accommodate", "acheive": "achieve",
        "arguement": "argument", "calender": "calendar", "commitee": "committee",
        "concious": "conscious", "existance": "existence", "independant": "independent",
        "knowlege": "knowledge", "necesary": "necessary", "occurence": "occurrence",
        "recomend": "recommend", "sucessful": "successful", "truely": "truly",
        "writting": "writing",
    ]

    /// 26 键邻键拓扑表，供误触纠错检索。
    static let adjacentKeys: [Character: [Character]] = [
        "q": Array("wa"), "w": Array("qes"), "e": Array("wrd"), "r": Array("etf"), "t": Array("ryg"),
        "y": Array("tuh"), "u": Array("yij"), "i": Array("uok"), "o": Array("ipl"), "p": Array("ol"),
        "a": Array("qwsz"), "s": Array("awedxz"), "d": Array("serfcx"), "f": Array("drtgvc"),
        "g": Array("ftyhbv"), "h": Array("gyujnb"), "j": Array("huikmn"), "k": Array("jiolm"),
        "l": Array("kop"), "z": Array("asx"), "x": Array("zsdc"), "c": Array("xdfv"),
        "v": Array("cfgb"), "b": Array("vghn"), "n": Array("bhjm"), "m": Array("njk"),
    ]

    /// 仅收录 3 字母以上无歧义英文缩写，彻底避免 2 字母词（ai/ui/ok/hr/pm/pr）误切正常中文拼音。
    static let embeddedEnglishTokens: [(lower: String, display: String)] = [
        ("iphone", "iPhone"), ("github", "GitHub"), ("wechat", "WeChat"), ("deepseek", "DeepSeek"),
        ("chatgpt", "ChatGPT"), ("gemini", "Gemini"), ("swift", "Swift"), ("python", "Python"),
        ("docker", "Docker"), ("macos", "macOS"), ("xcode", "Xcode"), ("wifi", "Wi-Fi"),
        ("pdf", "PDF"), ("ppt", "PPT"), ("vip", "VIP"), ("api", "API"), ("app", "App"),
        ("bug", "Bug"), ("ios", "iOS"), ("mac", "Mac"), ("sql", "SQL"), ("llm", "LLM"),
        ("ipa", "IPA"), ("url", "URL"), ("ceo", "CEO"), ("kpi", "KPI"), ("okr", "OKR"),
    ]
}
