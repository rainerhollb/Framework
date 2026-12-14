//
//  RadioText.swift
//  Framework, module Radio
//
//  The texts of the radio in the language of the app using it: German in DemSysDeu, English in
//  Bottle Petrol Lamp. The key is the English text; translations are in Resources/<language>.lproj.
//  A text without translation is shown in English.
//

#if os(iOS)
import Foundation

public enum RadioText {

   /** the translations for the language of the app, see RadioHost.LANGUAGE */
   nonisolated(unsafe) static var bundle: Bundle = makeBundle()

   static func makeBundle() -> Bundle {
      let LANGUAGE = RadioHost.LANGUAGE ?? Bundle.main.preferredLocalizations.first ?? "en"
      if let PATH = Bundle.module.path(forResource: LANGUAGE, ofType: "lproj"), let BUNDLE = Bundle(path: PATH) {
         return BUNDLE
      }
      return Bundle.module
   }

   /** the language was changed: texts asked later use it */
   public static func languageChanged() {
      bundle = makeBundle()
   }

   /** true when the texts are German, e.g. for texts of other modules */
   public static var isGerman: Bool {
      L("en") == "de"
   }

   /**
    The mobile data shown below the station, made by Cellular of the module Libs in English.
    */
   static func cellular(_ text: String) -> String {
      if !isGerman {
         return text
      }
      var t = text
      for (EN, DE) in [
         ("Mobile internet usage since session startup is ", "Mobile Daten seit dem Start: "),
         (" MB. It has reached allowed limit none.\nStopped playing.", " MB. Ohne WLAN spielt das Radio nicht.\nRadio gestoppt."),
         (" MB. It has reached allowed limit ", " MB. Das erlaubte Limit ist erreicht: "),
         (".\nStopped playing.", ".\nRadio gestoppt."),
         ("mobile ", "mobil "),
         (" MB total\n", " MB insgesamt\n"),
         (" MB while session, ", " MB in dieser Sitzung, "),
         ("\nlow mobile traffic ", "\nwenig mobile Daten: "),
         (" B in the last minute", " B in der letzten Minute"),
      ] {
         t = t.replacingOccurrences(of: EN, with: DE)
      }
      return t
   }
}

/** the text in the language of the app */
func L(_ english: String) -> String {
   RadioText.bundle.localizedString(forKey: english, value: english, table: nil)
}

/** the text in the language of the app, with %@ and %d filled in */
func L(_ english: String, _ arguments: CVarArg...) -> String {
   String(format: L(english), arguments: arguments)
}
#endif
