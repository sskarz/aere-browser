//
//  PageLanguages.swift
//  Aere Browser (iPhone)
//
//  What pages are translated into, and from what always (`PageTranslation`). For this phone, as the Mac keeps its own.
//

import Foundation
import Observation

@Observable
final class PageLanguages {
    private static let targetKey = "translation.target", alwaysKey = "translation.always"
    /// Nil: the person's first language.
    private var chosen = UserDefaults.standard.string(forKey: PageLanguages.targetKey).flatMap(TranslationLanguage.normalized)
    private(set) var always = Set(UserDefaults.standard.stringArray(forKey: PageLanguages.alwaysKey) ?? [])

    var target: String {
        get { chosen ?? TranslationLanguage.systemPreferred }
        set {
            chosen = newValue == TranslationLanguage.systemPreferred ? nil : newValue
            UserDefaults.standard.set(chosen, forKey: Self.targetKey)
        }
    }

    func setAlways(_ language: String, _ on: Bool) {
        if on { always.insert(language) } else { always.remove(language) }
        UserDefaults.standard.set(always.sorted(), forKey: Self.alwaysKey)
    }

    /// The languages Apple translates into, and the person's own.
    var choices: [SettingsMenu.Choice] {
        Set(TranslationLanguage.pickerLanguages + [TranslationLanguage.systemPreferred, target]).map { .init(id: $0, name: TranslationLanguage.name($0)) }.sorted { $0.name < $1.name }
    }
}
