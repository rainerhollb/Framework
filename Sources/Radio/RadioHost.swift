//
//  RadioHost.swift
//  Framework, module Radio
//
//  What the app using the radio tells it: its name, its log, its texts, and what it can do.
//  Set the values before the first view of the radio appears, e.g. in the init of the App.
//
//  Used by Bottle Petrol Lamp and DemSysDeu. Both find each other with the same Bonjour service,
//  so devices running either app play together.
//

#if os(iOS)
import Foundation
import AVFoundation
import SwiftUI
import Libs

public enum RadioHost {

   /** shown in texts, e.g. "Bottle Petrol Lamp may not use the local network" */
   nonisolated(unsafe) public static var APP_NAME = "Bottle Petrol Lamp"

   /**
    The language of the texts of the radio, e.g. "de"; nil: the language of the app.
    Set it before the radio shows its first text.
    */
   nonisolated(unsafe) public static var LANGUAGE: String? = nil

   /** the apps that play together, for texts like "no other device running … was found"; translated */
   nonisolated(unsafe) public static var PEER_APPS = "Bottle Petrol Lamp or DemSysDeu"

   /**
    The App Group shared by the apps playing the radio, e.g. for the nickname of the device; nil: kept by
    each app alone. Every app sharing it needs the App Group in its entitlements.
    */
   nonisolated(unsafe) public static var APP_GROUP: String? = nil

   /** logged from all threads */
   nonisolated(unsafe) public static var LOG = Log(true)

   nonisolated(unsafe) public static var VIEW_ELEMENT_REFRESH_NANOS = UInt64(Time.NANOS_PER_SECOND)

   /** the text of the sheet "important", which must be understood before the radio plays */
   nonisolated(unsafe) public static var IMPORTANT_INFOS = ""

   /**
    false: the radio uses Wifi only. No mobile limit wheel; the limit stays "none", so the radio stops
    when it would use mobile data, and the device does not offer to load the radio for others.
    */
   nonisolated(unsafe) public static var ALLOWS_CELLULAR = true


   /** only for the layout of long station names on old iOS versions */
   nonisolated(unsafe) public static var HAS_TORCH = false

   /** sets the category of the audio session for the whole run of the app */
   nonisolated(unsafe) public static var setAudioSessionCategory: () -> Void = {
      do {
         try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default,
                                                         options: [.allowBluetoothA2DP, .allowAirPlay])
      } catch {
         RadioHost.LOG.timedError("audio session category not set: \(error)", "RadioHost")
      }
   }

   /**
    Opens a sheet for testing the connection by a long press on the connection line, e.g. PeerProbe
    in Bottle Petrol Lamp; nil: no sheet. The parameter closes the sheet.
    */
   nonisolated(unsafe) public static var debugSheet: ((_ done: @escaping () -> Void) -> AnyView)? = nil

   /**
    Connects to other devices at the start of the app, before the radio views are shown, if this was allowed
    before: the hint about playing together was confirmed. So a device without Wifi learns that a connected
    device can pass the radio on. Bottle Petrol Lamp does not need it: its radio views are shown at the start.
    */
   @MainActor public static func connectIfAllowedBefore() {
      if UserDefaults.standard.bool(forKey: WheelView.PEERING_HINT_SHOWN_KEY) {
         MultiPeerSession.shared.start()
      }
   }

   /**
    A random identity of this device, made at the first start and kept until the app is deleted.
    Tells own recordings from received ones even between two devices of the same model,
    which have the same name. Says nothing about the device and is sent only to nearby devices.
    */
   public static let DEVICE_ID: String = {
      let KEY = "deviceID"
      if let ID = UserDefaults.standard.string(forKey: KEY) {
         return ID
      }
      let ID = UUID().uuidString
      UserDefaults.standard.set(ID, forKey: KEY)
      return ID
   }()

   // MARK: one radio per device

   private static let PLAYING_APP_KEY = "radioPlayingApp"
   private static let PLAYING_ALIVE_KEY = "radioPlayingAlive"
   /** an entry older than this is left by an app that stopped or crashed */
   public static let PLAYING_ALIVE_WITHIN: TimeInterval = 5

   private static func sharedDefaults() -> UserDefaults? {
      APP_GROUP.flatMap { UserDefaults(suiteName: $0) }
   }

   /**
    Called every second by Relay: an app playing the radio says so in the App Group, so that the other app
    on this device does not start a second radio, which would play over it and impose its station.
    */
   public static func notePlaying(_ playing: Bool) {
      guard let DEFAULTS = sharedDefaults() else {
         return
      }
      if playing {
         DEFAULTS.set(APP_NAME, forKey: PLAYING_APP_KEY)
         DEFAULTS.set(Date().timeIntervalSince1970, forKey: PLAYING_ALIVE_KEY)
      } else if DEFAULTS.string(forKey: PLAYING_APP_KEY) == APP_NAME {
         DEFAULTS.removeObject(forKey: PLAYING_APP_KEY)
         DEFAULTS.removeObject(forKey: PLAYING_ALIVE_KEY)
      }
   }

   /** the name of the other app playing the radio on this device; nil: none */
   public static func otherAppPlaying() -> String? {
      guard let DEFAULTS = sharedDefaults(), let APP = DEFAULTS.string(forKey: PLAYING_APP_KEY), APP != APP_NAME,
            Date().timeIntervalSince1970 - DEFAULTS.double(forKey: PLAYING_ALIVE_KEY) < PLAYING_ALIVE_WITHIN else {
         return nil
      }
      return APP
   }

   /**
    A random identity of this device shared by all apps playing the radio on it, kept in the App Group;
    without one, DEVICE_ID. Both apps open on one device are two peers; counted as one device by it.
    */
   public static let SHARED_DEVICE_ID: String = {
      guard let GROUP = APP_GROUP, let DEFAULTS = UserDefaults(suiteName: GROUP) else {
         return DEVICE_ID
      }
      let KEY = "sharedDeviceID"
      if let ID = DEFAULTS.string(forKey: KEY) {
         return ID
      }
      let ID = UUID().uuidString
      DEFAULTS.set(ID, forKey: KEY)
      return ID
   }()
}

#endif
