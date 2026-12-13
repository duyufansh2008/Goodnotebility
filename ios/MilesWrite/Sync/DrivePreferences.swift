import Foundation

/// Separate from the web board namespace. Only explicit, non-sensitive UI
/// settings may cross devices. Never serialize the full defaults dictionary.
struct DrivePreferences: Codable, Equatable {
    var version = 1
    var appearance: String
    var fingerDrawing: Bool
    var shapes: Bool
    var hover: Bool
    var prediction: Bool
    var lowPower: Bool

    init(defaults: UserDefaults = .standard) {
        appearance = defaults.string(forKey: "writeAppearance") ?? "system"
        fingerDrawing = defaults.bool(forKey: "fingerDrawing")
        shapes = defaults.object(forKey: "shapeAssist") as? Bool ?? true
        hover = defaults.object(forKey: "hover") as? Bool ?? true
        prediction = defaults.object(forKey: "prediction") as? Bool ?? true
        lowPower = defaults.bool(forKey: "lowPower")
    }

    func validate() throws {
        guard version == 1, ["light", "dark", "system"].contains(appearance) else { throw CloudFailure.invalid }
    }

    func install(defaults: UserDefaults = .standard) throws {
        try validate()
        defaults.set(appearance, forKey: "writeAppearance")
        defaults.set(fingerDrawing, forKey: "fingerDrawing")
        defaults.set(shapes, forKey: "shapeAssist")
        defaults.set(hover, forKey: "hover")
        defaults.set(prediction, forKey: "prediction")
        defaults.set(lowPower, forKey: "lowPower")
    }
}
