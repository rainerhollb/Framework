//
//  RadioControl.swift
//  Bottle Petrol Lamp
//
//  Created by Rainer on 12.08.23.
//

#if os(iOS)
import Foundation
import AVFoundation
import MediaPlayer
import Libs

/**
   Class is used due to its requirement in
      * commandCenter.playCommand.addTarget { [unowned self] ...
      * class func audioSessionInterrupted
   Use as singleton!
 */
public class RadioControl : NSObject, Describable {
   
   /**
    The currently used tadio station or nil.
    */
   public static var selectedRadioStationActor = RadioStation.Actor(nil)
   public static var stopRadioActor = BoolActor(true)
   
   /**
    The title the radio station sends within its stream (ICY StreamTitle), usually artist and song; "" if none.
    */
   public static var streamTitleActor = TextActor("")
   
   /**
    Name of the playing station for the lock screen; only accessed on the main queue.
    */
   private var playingStationName = ""

   // Get the shared MPRemoteCommandCenter
   public static let commandCenter = MPRemoteCommandCenter.shared()
   
   public var player : AVPlayer?
   public static let instance : RadioControl = RadioControl()
   
   /**
    The station playing, also while Relay plays it instead of the own player; nil when the radio is off.
    */
   private(set) var currentStation: RadioStation?
   
   /**
    Relay plays the station, the own player is paused: the lock screen controls Relay then.
    */
   private var relayAudible = false
   
   /**
    The station playing when an interruption began, e.g. a phone call; played again when iOS
    says at its end that the app shall resume.
    */
   public static var interruptedStation: RadioStation?

   public override init(){
      super.init()

      do {
         // by Jonathan Sagorin BackgroundAudioSwift
         // Apple recommends in https://developer.apple.com/documentation/avfaudio/avaudiosession
         // to set category initially while set active should be deferred until needed
         // playing and recording, for the whole run of the app, see MusicLight.setPlaybackCategory
         RadioHost.LOG.timed("setting AV session category to play and record (in background, not mixing)", Self.typeName)
         RadioHost.setAudioSessionCategory()
      }
      
      // for the whole run of the app, not only while playing: the end of an interruption comes
      // when the radio is already off, and it may say that the radio shall play again
      NotificationCenter.default.addObserver(RadioControl.self,
                                             selector: #selector(RadioControl.audioSessionInterrupted(_:)),
                                             name: AVAudioSession.interruptionNotification,
                                             object: AVAudioSession.sharedInstance())
      // a suspended app may miss the end of an interruption: back in the app, play again
      NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                             object: nil, queue: .main) { _ in
         RadioControl.resumeAfterInterruption("app in foreground")
      }
   }
   
   /**
    POST: player is nil, stopRadioActor is set
    **/
   public func stopRadio() async {
      if player == nil && currentStation == nil {
         RadioHost.LOG.timed("radio not playing", Self.typeName)
         return
      }
      RadioHost.LOG.timed("stop playing radio", Self.typeName)

      player?.pause()
      player = nil
      currentStation = nil
      relayAudible = false
      await Relay.shared.radioStopped()
      await RadioControl.selectedRadioStationActor.update(nil)
      await RadioControl.streamTitleActor.update("")
      
      do {
         try RadioControl.systemSettingsForAV(false)
      } catch let ERROR {
         RadioHost.LOG.timed(ERROR.localizedDescription, Self.typeName)
      }

      await RadioControl.stopRadioActor.update(true)
      RadioHost.LOG.timed("stopRadioActor is set", Self.typeName)
   }
   
   public func stopRadioSynchronously() {
      Task {
         await stopRadio()
         while await !RadioControl.stopRadioActor.get() {
            if !(await Time.wait(UInt64(Time.NANOS_PER_SECOND * 0.1), Self.typeName)) {
               return
            }
         }
      }
      
   }
   
   public func playRadio(radioStation: RadioStation) async {
      
      await RadioControl.stopRadioActor.update(false)
      player?.pause()

      // for using string" or fileURLWithPath: or see https://levelup.gitconnected.com/avfoundation-audio-playing-error-2003334207-59a0c00ec0f1
      guard let RADIO_STATION_URL = URL(string: radioStation.url) else {
         // The call of this function may be too early when off is displayed
         RadioHost.LOG.timed("Error: URL of \"" + radioStation.name + "\" could not be created, maybe station is not yet updated by task.", Self.typeName)
         return
      }

      RadioHost.LOG.timed("playing " + RADIO_STATION_URL.absoluteString, Self.typeName)

      do {
         await RadioControl.streamTitleActor.update("")
         currentStation = radioStation
         let WAITS_FOR_RELAY = await Relay.shared.waitsForRelay(radioStation.url)
         if WAITS_FOR_RELAY {
            RadioHost.LOG.timed("no own internet: waiting for the radio passed on", Self.typeName)
         } else {
            startPlayer(RADIO_STATION_URL)
         }
         try RadioControl.systemSettingsForAV(true)
         
         setupRemoteControls(radioStation: radioStation)
         
         await UIApplication.shared.beginReceivingRemoteControlEvents()
         await UIApplication.shared.becomeFirstResponder()
                  
         RadioHost.LOG.timed("starting play", Self.typeName)
         player?.play()
         if player == nil && !WAITS_FOR_RELAY {
            RadioHost.LOG.timedError("player meanwhile was set nil", Self.typeName)
         } else {
            RadioHost.LOG.timed("play started", Self.typeName)
         }
         // when playing together, Relay may take over and pause the own player
         await Relay.shared.radioStarted(radioStation)

      } catch let NS_ERROR as NSError {
         player = nil
         RadioHost.LOG.timed(NS_ERROR.localizedDescription + ", code \(NS_ERROR.code)", Self.typeName)
      } catch let NON_NS_ERROR {
         player = nil
         RadioHost.LOG.timed(NON_NS_ERROR.localizedDescription, Self.typeName)
      }
      
   }
   
   private func startPlayer(_ url: URL) {
      RadioHost.LOG.timed("creating player", Self.typeName)
      // the metadata output delivers the titles sent within the stream
      let PLAYER_ITEM = AVPlayerItem(url: url)
      let METADATA_OUTPUT = AVPlayerItemMetadataOutput(identifiers: nil)
      METADATA_OUTPUT.setDelegate(self, queue: DispatchQueue.main)
      PLAYER_ITEM.add(METADATA_OUTPUT)
      player = AVPlayer(playerItem: PLAYER_ITEM)
   }
   
   /**
    Relay plays the station now; the own player would play it a second time.
    */
   public func pausePlayerForRelay() {
      RadioHost.LOG.timed("own player paused for relay", Self.typeName)
      player?.pause()
      player = nil
      relayAudible = true
   }
   
   /**
    Relay stopped playing, e.g. nothing received: the own player plays the station again.
    */
   public func resumePlayer(whenPlaying: (() -> Void)? = nil) {
      guard player == nil, let STATION = currentStation, let URL_ = URL(string: STATION.url) else {
         whenPlaying?()
         return
      }
      RadioHost.LOG.timed("own player resumed", Self.typeName)
      relayAudible = false
      startPlayer(URL_)
      player?.play()
      guard let whenPlaying else {
         return
      }
      // once only: when the player plays, or after a while if it does not manage to
      var done = false
      let FINISH = {
         DispatchQueue.main.async {
            if !done {
               done = true
               self.playingObservation = nil
               whenPlaying()
            }
         }
      }
      playingObservation = player?.observe(\.timeControlStatus, options: [.initial, .new]) { PLAYER, _ in
         if PLAYER.timeControlStatus == .playing {
            RadioHost.LOG.timed("own player plays", Self.typeName)
            FINISH()
         }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: FINISH)
   }
   
   private var playingObservation: NSKeyValueObservation?

   /**
    Lock screen: shows the play or the pause button.
    */
   private func showPlaying(_ playing: Bool) {
      var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
      nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
      MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
   }
   
   /**
    The title sent within the stream: for the display and the lock screen, song as title, station as artist.
    */
   public func showStreamTitle(_ title: String) {
      Task {
         await RadioControl.streamTitleActor.update(title)
      }
      var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
      nowPlayingInfo[MPMediaItemPropertyTitle] = title
      nowPlayingInfo[MPMediaItemPropertyArtist] = playingStationName
      MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
   }
   
   /**
    Plays the station interrupted, if there is one and the radio is still off and no other sound plays.
    */
   public static func resumeAfterInterruption(_ reason: String) {
      guard let STATION = interruptedStation, instance.currentStation == nil,
            !AVAudioSession.sharedInstance().isOtherAudioPlaying else {
         return
      }
      interruptedStation = nil
      RadioHost.LOG.timed(reason + ", radio plays " + STATION.name + " again", Self.typeName)
      // RadioView starts it as if the station had been chosen
      Task {
         await RadioControl.selectedRadioStationActor.update(STATION)
         await RadioControl.stopRadioActor.update(false)
      }
   }
   
   /**
    Interrupt caused by other audio stops radio implicitly - update of radio data and display required but difficuilt due to impossible Swift task to set actor here in objc
    Tip by Jonathan Sagorin BackgroundAudioSwift
    Only the begin of an interruption stops the radio; at its end, e.g. after a phone call, the radio is already off.
    */
   @objc public class func audioSessionInterrupted(_ notification:Notification)
   {
      RadioHost.LOG.timed("interruption received: \(notification)", Self.typeName)
      guard let TYPE_VALUE = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let TYPE = AVAudioSession.InterruptionType(rawValue: TYPE_VALUE) else {
         RadioHost.LOG.timedError("interruption without type, ignored", Self.typeName)
         return
      }
      switch TYPE {
      case .began:
         interruptedStation = instance.currentStation
         instance.stopRadioSynchronously()
      case .ended:
         // iOS says so after a phone call, Siri or an alarm, not when another app took over the sound
         let OPTIONS = AVAudioSession.InterruptionOptions(
            rawValue: notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
         if OPTIONS.contains(.shouldResume) {
            resumeAfterInterruption("interruption ended")
         } else {
            RadioHost.LOG.timed("interruption ended, radio stays off", Self.typeName)
            interruptedStation = nil
         }
      @unknown default:
         RadioHost.LOG.timed("unknown interruption type \(TYPE_VALUE), ignored", Self.typeName)
      }
   }


   /* seem to be not used:
   /**
    Pause music
    */
   public func pause() {
      RadioHost.LOG.timed("pause received", Self.typeName)
      if player != nil {
         player!.pause()
         RadioHost.LOG.timed("paused", Self.typeName)
      }
   }
   
   /**
    Play music
    */
   public func play() {
      RadioHost.LOG.timed("play received", Self.typeName)
      if player != nil {
         player!.play()
         RadioHost.LOG.timed("playing", Self.typeName)
      }
   }
    */
   
   // https://stackoverflow.com/questions/60568375/use-player-controls-on-ios-lock-screen-for-remote-control-application
   public class func systemSettingsForAV(_ activate: Bool) throws {
      // https://stackoverflow.com/questions/5312699/streaming-with-an-avaudioplayer
      
      // by Jonathan Sagorin BackgroundAudioSwift
      // the observer of interruptions is added once in init
      RadioHost.LOG.timed("setting AV session " + (activate ? "active" : "inactive"), Self.typeName)
      
      // by Jonathan Sagorin BackgroundAudioSwift
      // Apple recommends in https://developer.apple.com/documentation/avfaudio/avaudiosession
      // to set category initially - see init() - while set active should be deferred until needed
      try AVAudioSession.sharedInstance().setActive(activate)
      
      RadioControl.commandCenter.playCommand.isEnabled = activate
      RadioControl.commandCenter.pauseCommand.isEnabled = activate
   }
   
   /**
    https://developer.apple.com/documentation/mediaplayer/mpremotecommand
    https://stackoverflow.com/questions/60568375/use-player-controls-on-ios-lock-screen-for-remote-control-application
    unowned self requires class instead of struct!
    */
   public func setupRemoteControls(radioStation: RadioStation) {
      
      playingStationName = radioStation.name

      // remove the handlers of the previously played station, nil removes all
      RadioControl.commandCenter.playCommand.removeTarget(nil)
      RadioControl.commandCenter.pauseCommand.removeTarget(nil)

      // Add handler for Play Command
      RadioControl.commandCenter.playCommand.addTarget { [unowned self] event in
         // passing the radio on: only the sound is switched, loading and sending go on,
         // so the others keep their radio and this device stays in step
         if relayAudible {
            RadioHost.LOG.timed("lock screen: relay sound on", Self.typeName)
            Task { @MainActor in Relay.shared.setMuted(false) }
            showPlaying(true)
            return .success
         }
         if player == nil {
            RadioHost.LOG.timed("setupRemoteControls called when player is no longer set", Self.typeName)
            return .deviceNotFound
         }

         if player!.rate == 0.0 {
            RadioHost.LOG.timed("setupRemoteControls player.rate = 0 => play", Self.typeName)
            player!.play()
            return .success
         }
         return .commandFailed
      }
      
      // Add handler for Pause Command
      RadioControl.commandCenter.pauseCommand.addTarget { [unowned self] event in
         if relayAudible {
            RadioHost.LOG.timed("lock screen: relay sound off", Self.typeName)
            Task { @MainActor in Relay.shared.setMuted(true) }
            showPlaying(false)
            return .success
         }
         if player == nil {
            RadioHost.LOG.timed("setupRemoteControls called when player is no longer set", Self.typeName)
            return .deviceNotFound
         }

         if player!.rate == 1.0 {
            RadioHost.LOG.timed("setupRemoteControls player.rate = 1 => pause", Self.typeName)
            player!.pause()
            return .success
         }
         return .commandFailed
      }
      
      // using these commands for the radio stations is not correct and
      // using for radio station selection would require wheel adaption:
      RadioControl.commandCenter.nextTrackCommand.isEnabled = false
      RadioControl.commandCenter.previousTrackCommand.isEnabled = false

      let image = UIImage(named: "AppIcon")
      var artwork: MPMediaItemArtwork? = nil
      if image != nil {
         RadioHost.LOG.timed("setupRemoteControls image set", Self.typeName)
         artwork = MPMediaItemArtwork(boundsSize: image!.size, requestHandler: { (_ size : CGSize) -> UIImage in
            return image!
         })
      } else {
         RadioHost.LOG.timed("setupRemoteControls image not set", Self.typeName)
      }
      
      //display now playing info on control center
      if artwork != nil {
         RadioHost.LOG.timed("setupRemoteControls artwork set", Self.typeName)
         MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyArtwork: artwork!,
            MPMediaItemPropertyTitle: radioStation.name]
      } else {
         RadioHost.LOG.timed("setupRemoteControls artwork not set", Self.typeName)
         MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: radioStation.name]
      }
   }

   
    
}

/**
 Receives the titles sent within the stream.
 Most stations send artist and song, some send only their name or a slogan when no music is playing.
 */
extension RadioControl: AVPlayerItemMetadataOutputPushDelegate {
   
   public func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                       didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                       from track: AVPlayerItemTrack?) {
      // a previous station may still send while the next one is starting
      guard player?.currentItem?.outputs.contains(output) == true else {
         return
      }
      for GROUP in groups {
         for ITEM in GROUP.items
         where ITEM.identifier == .icyMetadataStreamTitle || ITEM.commonKey == .commonKeyTitle {
            guard let TITLE = ITEM.stringValue?.trimmingCharacters(in: .whitespaces),
                  !TITLE.isEmpty else {
               continue
            }
            RadioHost.LOG.timed("stream title: " + TITLE, Self.typeName)
            showStreamTitle(TITLE)
            return
         }
      }
   }
}

#endif
