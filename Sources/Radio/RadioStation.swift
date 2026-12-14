//
//  RadioStation.swift
//  Bottle Petrol Lamp
//
//  Created by rainer on 02.09.23.
//

#if os(iOS)
import Foundation
import Libs

public struct RadioStation : Describable {
   public var name : String
   public var url : String
   public var origin : String = ""
   
   public init(_ name: String, _ url: String, origin: String = ""){
      self.name = name
      self.url = url
      self.origin = origin
   }
   
   /**
    Only accessed by the views, i.e. on the main actor.
    */
   public static var radioStations : [RadioStation] = readOrWriteRadioStations()

   public actor Actor {
      let CLASS_NAME = "RadioStation Actor" // Describable.typeName only returns "Actor"
      var station : RadioStation?
      
      init(_ station: RadioStation?){
         self.station = station
      }
      
      func update(_ station: RadioStation?) {
         self.station = station
      }
      
      func get() -> RadioStation? {
         if station == nil {
            RadioHost.LOG.timed("get -> nil", CLASS_NAME)
         } else {
            RadioHost.LOG.timed("get -> " + station!.origin + station!.name, CLASS_NAME)
         }
         return station
      }
      
   }

   
   public static let DEFAULT_RADIO_STATIONS = [
      /**
       for radio URLs see https://streamurl.link/ or iOS app Cuteradio
       */
      // https://somafm.com/dubstep/ seems not paying for music: RadioStation("SomaFM: Dub Step Beyond", "http://api.somafm.com/dubstep.pls"),
      // not found anything by search "Radio City Latino https://play.global.audio/": RadioStation("City Latino", "https://play.global.audio/citylatin.aac.m3u"),
      // looks legal and is in Germany but in https://www.54house.fm nothing is written about permitted rights of streamed music: RadioStation("54house.fm Clubstream", "http://62.138.2.128:8003/stream"),
      // legal status not checked: RadioStation("UNDERGROUND.FM - Polish Underground", "https://eu7.fastcast4u.com/proxy/underground5?mp=/stream"),
      // legal status not checked: RadioStation("Underground Radio - Czech", "http://icecast2.play.cz/Underground128.mp3"),
      // legal status not checked: RadioStation("Radio ROKS Український рок Only Ukrainian Rock!", "http://online.radioroks.ua/RadioROKS_Ukr"),
      /* the stations, in file format:
"SomaFM: Dub Step Beyond", "http://api.somafm.com/dubstep.pls"
"City Latino", "https://play.global.audio/citylatin.aac.m3u"
"54house.fm Clubstream", "http://62.138.2.128:8003/stream"
"UNDERGROUND.FM - Polish Underground", "https://eu7.fastcast4u.com/proxy/underground5?mp=/stream"
"Underground Radio - Czech", "http://icecast2.play.cz/Underground128.mp3"
"Radio ROKS Український рок Only Ukrainian Rock!", "http://online.radioroks.ua/RadioROKS_Ukr"
       */
      
      // https://archiv.fluxfm.de/stream-urls-channels/, compared 2026-12-04 with https://www.fluxfm.de/flux-musik-streams:
      // the streams there (channels.fluxfm.de) mostly send MP3 with 256 kbit/s; where the old address
      // (streams.fluxfm.de, MP3 128 kbit/s) still sends the channel, it is kept, else AAC with 96 kbit/s is used;
      // higher rates are written in the name, as they use more mobile data
      RadioStation("Flux FM", "https://streams.fluxfm.de/live/mp3-128/audio/"),
      RadioStation("Flux Alternative 320 kbit/s", "https://channels.fluxfm.de/alternative/externalembedflxhp/stream.mp3"),
      RadioStation("Flux Anima Radio 256 kbit/s", "https://channels.fluxfm.de/anima-radio/externalembedflxhp/stream.aac"),
      RadioStation("Flux Berlin Beach House", "https://streams.fluxfm.de/bbeachhouse/mp3-128/audio/"),
      RadioStation("Flux B-Funk", "https://streams.fluxfm.de/event01/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux ChillHop", "https://streams.fluxfm.de/Chillhop/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux Chillout", "https://streams.fluxfm.de/chillout/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux Clubsandwich", "https://streams.fluxfm.de/clubsandwich/mp3-128/audio/"),
      RadioStation("Flux Electronic Chillout", "https://streams.fluxfm.de/klubradio/mp3-128/audio/"),
      RadioStation("Flux Elektro", "https://streams.fluxfm.de/elektro/mp3-128/audio/"),
      RadioStation("Flux Finest", "https://streams.fluxfm.de/fluxkompensator/mp3-128/audio/"),
      RadioStation("Flux HipHop Classics", "https://streams.fluxfm.de/boomfmclassics/mp3-128/audio/"),
      RadioStation("Flux Hippie Trippy Garden Pretty", "https://streams.fluxfm.de/event02/mp3-128/radiode/"),
      RadioStation("Flux Indie Disco", "https://streams.fluxfm.de/indiedisco/mp3-128/audio/"),
      RadioStation("Flux John Reed Radio", "https://streams.fluxfm.de/john-reed/mp3-128/audio/"),
      RadioStation("Flux Listen To Berlin", "https://channels.fluxfm.de/listen-to-berlin/externalembedflxhp/stream.aac"),
      RadioStation("Flux Lounge", "https://streams.fluxfm.de/lounge/mp3-128/audio/"),
      RadioStation("Flux MetalFM", "https://streams.fluxfm.de/metalfm/mp3-128/radiode/"),
      RadioStation("Flux Mini", "https://streams.fluxfm.de/kinder1/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux NeoFM", "https://streams.fluxfm.de/neofm/mp3-128/radiode/"),
      RadioStation("Flux Sound of Berlin", "https://streams.fluxfm.de/soundofberlin/mp3-128/audio/"),
      RadioStation("Flux TechnoUnderground", "https://streams.fluxfm.de/technoug/mp3-128/audio/"),
      RadioStation("Flux 2000s", "https://channels.fluxfm.de/2000er/externalembedflxhp/stream.aac"),
      RadioStation("Flux 90s", "https://channels.fluxfm.de/90s/externalembedflxhp/stream.aac"),
      RadioStation("Flux 80s", "https://streams.fluxfm.de/80er/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux 70s", "https://streams.fluxfm.de/70er/aac-64/audio/"),
      RadioStation("Flux 60s", "https://streams.fluxfm.de/60er/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux Jazzradio Schwarzenstein", "https://streams.fluxfm.de/jazzschwarz/mp3-128/audio/"),
      RadioStation("Flux XJAZZ", "https://streams.fluxfm.de/xjazz/mp3-128/audio/"),
      RadioStation("Flux Yoga Sounds", "https://streams.fluxfm.de/yogasounds/mp3-128/streams.fluxfm.de/"),
      
      // played in the Absolut Radio app and on https://absolutradio.de; checked 2026-12-06:
      // AAC (ADTS, HE-AAC), song titles in the stream (ICY)
      RadioStation("Absolut Radio Christmas", "https://edge07.live-sm.absolutradio.de/absolut-christmastime/stream/aacp"),

      // https://www.fritz.de/programm/frequenzen/ "Mit dem WLAN-Radio"
      RadioStation("Fritz RBB", "http://fritz.de/livemp3")
   ]
   
   /**
    Stations no longer offered by their provider. Delivered like DEFAULT_RADIO_STATIONS
    and used to remove them from the station file of devices that installed an earlier version,
    and to ignore them when sent by a nearby device running an earlier version.
    Matched by URL; add a station here when removing it from DEFAULT_RADIO_STATIONS.
    */
   public static let RETIRED_RADIO_STATIONS = [
      // checked 2026-11-25: forwarded to the Flux FM main stream
      RadioStation("Flux Alternative", "https://streams.fluxfm.de/alternative/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux Berlin Bohéme", "https://streams.fluxfm.de/berlinboheme/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux Dub Radio", "https://streams.fluxfm.de/dubradio/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux Hard Rock", "https://streams.fluxfm.de/hardrock/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux JägerMusicRadio", "https://streams.fluxfm.de/studio56/mp3-128/audio/"),
      RadioStation("Flux RastaRap", "https://streams.fluxfm.de/rap/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux Rasta Radio", "https://streams.fluxfm.de/rastaradio/mp3-128/streams.fluxfm.de/"),
      // checked 2026-11-25: not found (HTTP 404)
      RadioStation("Flux Pop", "https://streams.fluxfm.de/popradio/mp3-128/streams.fluxfm.de/"),
      RadioStation("Flux 90s", "https://streams.fluxfm.de/90er/aac-64/audio/")
   ]
   
   /**
    Stations added to DEFAULT_RADIO_STATIONS after the first version: added once to the station file of devices
    that installed an earlier version. A station the user removed afterwards is not added again,
    see OFFERED_KEY. Matched by URL; add the URL here when adding a station to DEFAULT_RADIO_STATIONS.
    */
   public static let ADDED_RADIO_STATION_URLS = [
      // 2.5, from https://www.fluxfm.de/flux-musik-streams
      "https://channels.fluxfm.de/alternative/externalembedflxhp/stream.mp3",
      "https://channels.fluxfm.de/anima-radio/externalembedflxhp/stream.aac",
      "https://streams.fluxfm.de/indiedisco/mp3-128/audio/",
      "https://channels.fluxfm.de/listen-to-berlin/externalembedflxhp/stream.aac",
      "https://channels.fluxfm.de/2000er/externalembedflxhp/stream.aac",
      "https://channels.fluxfm.de/90s/externalembedflxhp/stream.aac",
      // 2.5.1, for the Christmas season
      "https://edge07.live-sm.absolutradio.de/absolut-christmastime/stream/aacp"
   ]

   /** the URLs of ADDED_RADIO_STATION_URLS already added once, in the user defaults */
   public static let OFFERED_KEY = "offeredRadioStationURLs"

   /**
    Stations renamed in DEFAULT_RADIO_STATIONS, as their provider names them now: url, former name, new name.
    Renamed in the station file of earlier versions only if the user did not change the name.
    */
   public static let RENAMED_RADIO_STATIONS = [
      // 2.5, names of https://www.fluxfm.de/flux-musik-streams
      ("https://streams.fluxfm.de/boomfmclassics/mp3-128/audio/", "Flux BoomFM", "Flux HipHop Classics"),
      ("https://streams.fluxfm.de/klubradio/mp3-128/audio/", "Flux Klubradio", "Flux Electronic Chillout"),
      ("https://streams.fluxfm.de/fluxkompensator/mp3-128/audio/", "Flux Kompensator", "Flux Finest")
   ]

   /** all added stations are known now: a fresh file contains them already */
   private static func rememberAddedStationsOffered() {
      UserDefaults.standard.set(ADDED_RADIO_STATION_URLS.map { $0.lowercased() }, forKey: OFFERED_KEY)
   }

   /**
    Adds the stations new since an earlier version and renames those renamed; returns true if anything changed.
    */
   private static func updateFromEarlierVersion(_ radioStations: inout [RadioStation]) -> Bool {
      var changed = false
      for (URL_STRING, FORMER, NEW) in RENAMED_RADIO_STATIONS {
         for I in radioStations.indices
         where radioStations[I].url.lowercased() == URL_STRING.lowercased() && radioStations[I].name == FORMER {
            radioStations[I].name = NEW
            changed = true
         }
      }
      let OFFERED = Set(UserDefaults.standard.stringArray(forKey: OFFERED_KEY) ?? [])
      let PRESENT = Set(radioStations.map { $0.url.lowercased() })
      let ADDED = DEFAULT_RADIO_STATIONS.filter {
         let URL_STRING = $0.url.lowercased()
         return ADDED_RADIO_STATION_URLS.contains { $0.lowercased() == URL_STRING }
            && !OFFERED.contains(URL_STRING) && !PRESENT.contains(URL_STRING)
      }
      if !ADDED.isEmpty {
         for STATION in ADDED {
            insertSorted(STATION, into: &radioStations)
         }
         changed = true
         RadioHost.LOG.timed("added new stations: " + ADDED.map { $0.name }.joined(separator: ", "), Self.typeName)
         RejectedRadioStations.shared.addNotice(
            L("These stations are new and were added to the wheel:") + "\n"
            + ADDED.map { $0.name }.joined(separator: "\n"))
      }
      rememberAddedStationsOffered()
      return changed
   }

   /**
    Puts a new station where it stands in DEFAULT_RADIO_STATIONS: after the nearest station before it there,
    which the user still has; else before the nearest one after it; else at the end.
    The order the user made of the other stations is kept.
    */
   private static func insertSorted(_ station: RadioStation, into radioStations: inout [RadioStation]) {
      func index(_ defaultStation: RadioStation) -> Int? {
         radioStations.firstIndex { $0.url.lowercased() == defaultStation.url.lowercased() }
      }
      guard let POSITION = DEFAULT_RADIO_STATIONS.firstIndex(where: { $0.url == station.url }) else {
         radioStations.append(station)
         return
      }
      for BEFORE in DEFAULT_RADIO_STATIONS[..<POSITION].reversed() {
         if let I = index(BEFORE) {
            radioStations.insert(station, at: I + 1)
            return
         }
      }
      for AFTER in DEFAULT_RADIO_STATIONS[(POSITION + 1)...] {
         if let I = index(AFTER) {
            radioStations.insert(station, at: I)
            return
         }
      }
      radioStations.append(station)
   }

   public static func isRetired(_ radioStation: RadioStation) -> Bool {
      let URL_STRING = radioStation.url.trimmingCharacters(in: .whitespaces).lowercased()
      return RETIRED_RADIO_STATIONS.contains { $0.url.lowercased() == URL_STRING }
   }
   
   public static let INITIAL_RADIO_STATION = radioStations[0]

   /**
    Dont use blanks in file name!
    */
   public static let FILENAME = "BottlePetrolLampRadioStations.txt"
   
   public static let filepath = Files.appSandbox()!.path + "/" + FILENAME

   /**
    If no origin shall be packed,
    * set radioStation.origin = ""
    * and do not use origin parameter
    */
   public static func packedRadiostation(_ radioStation: RadioStation, origin: String? = nil) -> String {
      let SMALL_PACK = "\"" + radioStation.name + "\", \"" + radioStation.url + "\""
      if origin == nil && radioStation.origin == "" {
         return SMALL_PACK
      } else if origin != nil {
         return SMALL_PACK + ", \"" + origin! + "\""
      } else {
         return SMALL_PACK + ", \"" + radioStation.origin + "\""
      }
   }
   
   public struct InvalidRadioStation: Error {
      let reason: String
   }

   public static let MAX_FIELD_LENGTH = 500

   /**
    Unpacks a line made by packedRadiostation: "name", "url" or "name", "url", "origin".
    The fields are enclosed in quotes, so names may contain commas; quotes inside a field are not possible.
    Throws InvalidRadioStation if the line does not match or the URL is no http(s) address,
    because the line may come from a file edited by hand or from any nearby device.
    origin: use also separator to separate from name in display: origin + name
    */
   public static func unpackedRadiostation(_ line: String, origin: String = "") throws -> RadioStation {
      var fields: [String] = []
      var rest = Substring(line.trimmingCharacters(in: .whitespaces))
      while !rest.isEmpty {
         guard rest.first == "\"",
               let END = rest.dropFirst().firstIndex(of: "\"") else {
            throw InvalidRadioStation(reason: "fields must be enclosed in quotes")
         }
         fields.append(String(rest[rest.index(after: rest.startIndex)..<END]))
         rest = rest[rest.index(after: END)...].drop(while: { $0 == " " })
         if rest.isEmpty {
            break
         }
         guard rest.first == "," else {
            throw InvalidRadioStation(reason: "fields must be separated by commas")
         }
         rest = rest.dropFirst().drop(while: { $0 == " " })
         if rest.isEmpty {
            throw InvalidRadioStation(reason: "a field is missing after the last comma")
         }
      }

      guard fields.count == 2 || fields.count == 3 else {
         throw InvalidRadioStation(reason: "expected name and URL, found \(fields.count) field".sIfPlural(fields.count))
      }
      guard fields.allSatisfy({ $0.count <= MAX_FIELD_LENGTH }) else {
         throw InvalidRadioStation(reason: "a field is longer than \(MAX_FIELD_LENGTH) characters")
      }
      let NAME = fields[0]
      guard !NAME.trimmingCharacters(in: .whitespaces).isEmpty else {
         throw InvalidRadioStation(reason: "the name is empty")
      }
      let URL_STRING = fields[1].trimmingCharacters(in: .whitespaces)
      guard let RADIO_URL = URL(string: URL_STRING),
            let SCHEME = RADIO_URL.scheme?.lowercased(),
            SCHEME == "http" || SCHEME == "https",
            let HOST = RADIO_URL.host, !HOST.isEmpty else {
         throw InvalidRadioStation(reason: "\"" + URL_STRING + "\" is no http or https address")
      }

      return RadioStation(NAME, URL_STRING, origin: fields.count == 3 ? fields[2] : origin)
   }
   
   public static func writeRadioStations(radioStations : [RadioStation] = DEFAULT_RADIO_STATIONS) {
      // read not possible, write into new file
      
      // create the content
      var content : String = ""
      var i = 0
      for R in radioStations {
         if i > 0 {
            content += "\n"
         }
         content += packedRadiostation(R)
         i += 1
      }
      RadioHost.LOG.timed("Created initial file content:", Self.typeName)
      print(content)
      
      // Write content to file
      do {
         RadioHost.LOG.timed("Creating file " + filepath, Self.typeName)
         if (FileManager.default.createFile(atPath: filepath, contents: nil, attributes: nil)) {
            print("File \(filepath) created successfully.")
         } else {
            print("File \(filepath) not created.")
         }
         
         RadioHost.LOG.timed("Writing content to file", Self.typeName)
         try content.write(toFile: filepath, atomically: true, encoding: String.Encoding.utf8)
      } catch let ERROR {
         RadioHost.LOG.timed(ERROR.localizedDescription)
      }
   }
   
   public static func readOrWriteRadioStations() -> [RadioStation] {
      
      // try to read from file
      
      RadioHost.LOG.timed("Looking for file \(filepath)", Self.typeName)
      var radioStations : [RadioStation] = []
      do {
         let CONTENTS = try String(contentsOfFile: filepath)
         RadioHost.LOG.timed("Got file content:", Self.typeName)
         print(CONTENTS)
         let LINES = CONTENTS.split(separator:"\n")
         for (INDEX, LINE) in LINES.enumerated() {
            if LINE.trimmingCharacters(in: .whitespaces).isEmpty {
               continue
            }
            do {
               radioStations.append(try unpackedRadiostation(String(LINE)))
            } catch let ERROR as InvalidRadioStation {
               RadioHost.LOG.timedError("line \(INDEX + 1) rejected: " + ERROR.reason, Self.typeName)
               RejectedRadioStations.shared.add(
                  source: L("the radio station file, line %d", INDEX + 1),
                  reason: ERROR.reason,
                  data: String(LINE))
            }
         }
         RadioHost.LOG.timed("radio stations (only printed):", Self.typeName)
         for R in radioStations {
            print(R.name + ", " + R.url)
         }
         // remove the stations no longer offered and save the file, so this happens once
         let RETIRED = radioStations.filter { isRetired($0) }
         if !RETIRED.isEmpty {
            radioStations.removeAll { isRetired($0) }
            RadioHost.LOG.timed("removed retired stations: "
                                          + RETIRED.map { $0.name }.joined(separator: ", "), Self.typeName)
            if radioStations.isEmpty {
               writeRadioStations() // default stations, see below
            } else {
               writeRadioStations(radioStations: radioStations)
            }
            RejectedRadioStations.shared.addNotice(
               L("These stations are no longer offered by their provider and were removed from the wheel:") + "\n"
               + RETIRED.map { $0.name }.joined(separator: "\n"))
         }
         if radioStations.isEmpty {
            // the wheel requires at least one station
            RadioHost.LOG.timedError("no valid radio station in file, using default stations", Self.typeName)
            rememberAddedStationsOffered()
            return DEFAULT_RADIO_STATIONS
         }
         if updateFromEarlierVersion(&radioStations) {
            writeRadioStations(radioStations: radioStations)
         }
         return radioStations
         
      } catch {
         
         RadioHost.LOG.timed(error.localizedDescription)
         writeRadioStations()
         rememberAddedStationsOffered()
         return DEFAULT_RADIO_STATIONS

      }
   }

}

/**
 Collects messages about rejected or removed radio stations until RadioView displays them.
 Filled from the file reading and from the multi peer callbacks, which run on any thread, so a lock is used.
 */
public final class RejectedRadioStations: @unchecked Sendable {
   public static let shared = RejectedRadioStations()
   public static let MAX_DISPLAYED_DATA_LENGTH = 200

   private let lock = NSLock()
   private var messages: [String] = []

   /**
    A message which is no error, e.g. about removed stations.
    */
   public func addNotice(_ message: String) {
      lock.lock()
      messages.append(message)
      lock.unlock()
   }
   
   public func add(source: String, reason: String, data: String) {
      var shownData = String(data.prefix(Self.MAX_DISPLAYED_DATA_LENGTH))
      if data.count > Self.MAX_DISPLAYED_DATA_LENGTH {
         shownData += "…"
      }
      let MESSAGE = L("Ignored radio station from %@: %@.", source, L(reason)) + "\n" + shownData
      lock.lock()
      messages.append(MESSAGE)
      lock.unlock()
   }

   /**
    Returns all collected messages and forgets them.
    */
   public func takeAll() -> [String] {
      lock.lock()
      let TAKEN = messages
      messages = []
      lock.unlock()
      return TAKEN
   }
}

#endif
