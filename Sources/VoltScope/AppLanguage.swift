import SwiftUI
import MeterCore

enum AppLanguage: String, CaseIterable, Sendable {
    case chinese = "zh-Hans"
    case english = "en"

    static let preferenceKey = "interfaceLanguage"
    static func preferred(_ languages: [String] = Locale.preferredLanguages) -> Self {
        languages.first?.split(separator: "-").first == "zh" ? .chinese : .english
    }

    var name: String { self == .english ? "English" : "简体中文" }

    // The packaged .app installs the tables in Contents/Resources. SwiftPM
    // provides the same resources in a module bundle for swift run and tests.
    static let englishTable: [String: String] = {
        func table(in bundle: Bundle) -> URL? {
            bundle.url(forResource: "VoltScope", withExtension: "strings",
                       subdirectory: nil, localization: "en")
        }
        guard let url = table(in: .main) ?? table(in: .module),
              let data = try? Data(contentsOf: url),
              let result = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String:String]
        else { return [:] }
        return result
    }()

    // Chinese is the source language. Device names, filenames and protocol
    // identifiers are passed through as values, never used as format strings.
    subscript(key: String) -> String {
        self == .english ? Self.englishTable[key] ?? key : key
    }

    func text(_ key: String, _ values: Any...) -> String {
        String(format: self[key], arguments: values.map { String(describing: $0) })
    }
}

extension EnvironmentValues {
    @Entry var appLanguage: AppLanguage = .chinese
}

// Keep the values, rather than the displayed text, for messages that outlive
// the view which produced them (alerts, timers and import results).
struct DisplayMessage: ExpressibleByStringLiteral {
    let render: (AppLanguage) -> String

    init(_ render: @escaping (AppLanguage) -> String) { self.render = render }
    init(_ key: String) { render = { $0[key] } }
    init(stringLiteral value: String) { self.init(value) }

    static func cooldown(_ seconds: Int) -> Self {
        Self { $0.text("自动检测保护剩余 %@ 秒", seconds) }
    }
}

extension AppLanguage {
    // The USB transport supplies a diagnostic string with a return code or
    // a model name. Preserve the original value across language switches.
    func status(_ message: String) -> String {
        guard self == .english else { return message }
        if message.hasPrefix("USB 发送失败（"), message.hasSuffix("）") {
            return "USB write failed (" + message.dropFirst("USB 发送失败（".count).dropLast() + ")"
        }
        if message.hasPrefix("USB 读取中断（"), message.hasSuffix("），请检查连接。") {
            let code = message.dropFirst("USB 读取中断（".count).dropLast("），请检查连接。".count)
            return "USB read interrupted (\(code)). Check the connection."
        }
        if message.hasPrefix("型号不匹配：") {
            return "Unexpected model: " + message.dropFirst("型号不匹配：".count)
        }
        return self[message]
    }
}

extension AppLanguage {
    func profile(_ word: UInt32) -> String {
        PDPacket.profile(word, localize: { self[$0] })
    }
}
