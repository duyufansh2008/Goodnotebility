import Foundation

/// Separate from the web board namespace. Only explicit, non-sensitive UI
/// settings may cross devices. Never serialize the full defaults dictionary.
struct DrivePreferences: Codable, Equatable {
    struct Writing: Codable, Equatable {
        var pencilTap: String
        var pencilSqueeze: String
        var pressure: String
        var focusPrompt: Bool
        var summonAssistant: Bool
        var metalInk: Bool
        var performanceMeter: Bool
        var readerFontSize: Double
        var journalLanguage: String

        init(defaults: UserDefaults) {
            pencilTap = defaults.string(forKey: "pencilTap") ?? PencilChoice.system.rawValue
            pencilSqueeze = defaults.string(forKey: "pencilSqueeze") ?? PencilChoice.system.rawValue
            pressure = defaults.string(forKey: "pencilPressure") ?? PencilPressure.standard.rawValue
            focusPrompt = defaults.bool(forKey: "focusMode")
            summonAssistant = defaults.object(forKey: "summonAssistant") as? Bool ?? true
            metalInk = defaults.bool(forKey: "metalInk")
            performanceMeter = defaults.bool(forKey: "meter")
            readerFontSize = defaults.object(forKey: "readerFontSize") as? Double ?? 19
            journalLanguage = defaults.string(forKey: "journal-language") ?? JournalLanguage.system.rawValue
        }

        func validate() throws {
            guard PencilChoice(rawValue: pencilTap) != nil, PencilChoice(rawValue: pencilSqueeze) != nil,
                  PencilPressure(rawValue: pressure) != nil, (12...36).contains(readerFontSize),
                  JournalLanguage(rawValue: journalLanguage) != nil else { throw CloudFailure.invalid }
        }

        func install(defaults: UserDefaults) {
            defaults.set(pencilTap, forKey: "pencilTap")
            defaults.set(pencilSqueeze, forKey: "pencilSqueeze")
            defaults.set(pressure, forKey: "pencilPressure")
            defaults.set(focusPrompt, forKey: "focusMode")
            defaults.set(summonAssistant, forKey: "summonAssistant")
            defaults.set(metalInk, forKey: "metalInk")
            defaults.set(performanceMeter, forKey: "meter")
            defaults.set(readerFontSize, forKey: "readerFontSize")
            defaults.set(journalLanguage, forKey: "journal-language")
        }
    }

    var version = 1
    var appearance: String
    var fingerDrawing: Bool
    var shapes: Bool
    var hover: Bool
    var prediction: Bool
    var lowPower: Bool
    var writing: Writing?

    init(defaults: UserDefaults = .standard) {
        appearance = defaults.string(forKey: "writeAppearance") ?? "system"
        fingerDrawing = defaults.bool(forKey: "fingerDrawing")
        shapes = defaults.object(forKey: "shapeAssist") as? Bool ?? true
        hover = defaults.object(forKey: "hover") as? Bool ?? true
        prediction = defaults.object(forKey: "prediction") as? Bool ?? true
        lowPower = defaults.bool(forKey: "lowPower")
        writing = Writing(defaults: defaults)
    }

    func validate() throws {
        guard version == 1, ["light", "dark", "system"].contains(appearance) else { throw CloudFailure.invalid }
        try writing?.validate()
    }

    func install(defaults: UserDefaults = .standard) throws {
        try validate()
        defaults.set(appearance, forKey: "writeAppearance")
        defaults.set(fingerDrawing, forKey: "fingerDrawing")
        defaults.set(shapes, forKey: "shapeAssist")
        defaults.set(hover, forKey: "hover")
        defaults.set(prediction, forKey: "prediction")
        defaults.set(lowPower, forKey: "lowPower")
        writing?.install(defaults: defaults)
    }
}
