enum LauncherCategory: String, CaseIterable, Sendable {
    case productivity = "办公效率"
    case development = "开发工具"
    case creative = "设计摄影"
    case media = "影音娱乐"
    case communication = "社交通讯"
    case browsers = "浏览器"
    case learning = "阅读学习"
    case lifestyle = "生活服务"
    case games = "游戏"
    case utilities = "实用工具"
    case other = "其他"

    static func resolve(type: String?, identifier: String) -> Self {
        // Browsers have no dedicated App Store category.
        let id = identifier.lowercased()
        switch id {
        case "com.apple.safari", "com.google.chrome", "com.microsoft.edgemac", "org.mozilla.firefox",
             "com.brave.browser", "company.thebrowser.browser": return .browsers
        default: break
        }

        let prefix = "public.app-category."
        if let type, type.hasPrefix(prefix) {
            switch type.dropFirst(prefix.count) {
            case "business", "productivity", "finance": return .productivity
            case "developer-tools": return .development
            case "graphics-design", "photography": return .creative
            case "music", "video", "entertainment": return .media
            case "social-networking": return .communication
            case "education", "reference", "books", "news": return .learning
            case "lifestyle", "travel", "weather", "healthcare-fitness", "sports", "medical": return .lifestyle
            case "utilities": return .utilities
            case let value where value == "games" || value.hasSuffix("-games"): return .games
            default: break
            }
        }

        // Non-store apps may omit the category. Never infer one from a substring of the name.
        switch id {
        case "com.apple.dt.xcode", "com.apple.terminal", "com.microsoft.vscode", "com.jetbrains.intellij",
             "com.jetbrains.intellij.ce", "com.googlecode.iterm2": return .development
        case "com.apple.mail", "com.apple.ichat", "com.apple.facetime", "com.tencent.xinwechat",
             "com.tencent.qq", "com.tinyspeck.slackmacgap": return .communication
        case "com.apple.notes", "com.apple.ical", "com.apple.reminders", "com.apple.textedit",
             "com.microsoft.word", "com.microsoft.excel", "com.microsoft.powerpoint": return .productivity
        case "com.apple.music", "com.apple.tv", "com.apple.podcasts", "com.apple.quicktimeplayerx",
             "com.netease.163music": return .media
        case "com.apple.photos", "com.apple.imagecapture", "com.figma.desktop": return .creative
        case "com.apple.maps", "com.apple.home", "com.apple.weather": return .lifestyle
        case "com.apple.ibooksx", "com.apple.dictionary", "com.apple.news": return .learning
        case "com.apple.systempreferences", "com.apple.activitymonitor", "com.apple.diskutility",
             "com.apple.calculator", "com.apple.preview", "com.apple.appstore": return .utilities
        default: return .other
        }
    }
}
