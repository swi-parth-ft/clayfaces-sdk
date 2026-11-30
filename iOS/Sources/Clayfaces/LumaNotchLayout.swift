import Foundation

enum LumaNotchLayout: String, Sendable { case headAndHands }

@MainActor enum ClayfacesStageDefaults {
    static let storage: UserDefaults = {
        let storage = UserDefaults(suiteName: "studio.clayfaces.stage")!
        if let url = Bundle.module.url(forResource: "StageDefaults", withExtension: "plist"),
           let bytes = try? Data(contentsOf: url),
           let values = (try? PropertyListSerialization.propertyList(from: bytes, format: nil)) as? [String: Any] {
            storage.register(defaults: values)
        }
        return storage
    }()
}
