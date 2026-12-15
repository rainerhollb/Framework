//
//  RadioView.swift
//  Bottle Petrol Lamp
//
//  Created by rainer on 02.07.2023.
//  New version in XCode Projects
//

#if os(iOS)
import SwiftUI
import AVFoundation // AVPlayer
import Libs

public struct RetSuccess: Sendable {
}

public struct RetError : Error {
   public let msg : String

   public init(msg: String) {
      self.msg = msg
   }
}


/* obsolete, only as notice:
 First try, using TextField did not work and TextField is editable.
 Its Quick Help contained some useful information.
 let onBinding : Binding<String> = Binding.constant(on)
 let offBinding : Binding<String> = Binding.constant(off)
 var textFieldBinding = offBinding
 var textfield = TextField( "Status", text: textFieldBinding)
 */

public struct RadioView: View, Describable {

   // configuration begin
   /**
    program logic:
    false => view task is used
    */
   public static let USE_ELEMENT_TASKS = true

   public static let RADIO_USAGE_NOT_UNDERSTOOD_STRING = L("please read and understand important infos first")
   public static let RADIO_OFF_STRING = L("off")
   public static let SOLO_ORIGIN = "solo: "

   public static let SPACER_FONT: Font = .title
   public static let SPACER_TEXT = " "
   
   private static func headlineWrapSize() -> Int {
      if Device.OS_RELEASE_MAJOR_NUMBER >= 16 {
         return 999999999
      }
      if Device.HAS_LARGE_SCREEN_WIDTH && RadioHost.HAS_TORCH {
         return 70
      } else if Device.HAS_SMALL_SCREEN {
         return 35
      } else {
         return 40
      }
   }
   
   public static let RADIO_STATION_WRAP_SIZE = headlineWrapSize()
   
   public static var mobileConsumptionDisplayFont : Font {
      if Device.HAS_SMALL_SCREEN {
         return .footnote
      } else {
         return .body
      }
   }
   
   // configuration end
   
   public static var checkMobileInternetTask : Task<Void, Never>? = nil
   @State private var displayedRadioStation : RadioStation? = nil
   /** the other app on this device playing the radio: this one does not start a second radio */
   @State private var otherAppPlaying: String? = nil
   @State private var radioStationOrigin : String = ""
   
   @State private var streamTitle : String = ""
   @State private var rejectedRadioStationsText : String = ""
   @State private var presentRejectedRadioStations = false
   
   @State private var mobileConsumptionDisplay : String = ""

   public static var mobileConsumptionDisplayDate: Date?
   public static var understoodImportant = false // static seems to be required to set the variable in WheelsView
   public var mobileConsumptionTextActor = TextActor("")
   public static var initialOff = true

   public static var instance : RadioView? = nil
   
   static private func mobileConsumptionTextMinHeight() -> CGFloat {
      if Device.HAS_SMALL_SCREEN {
         return 70.0
      } else {
         return 90.0
      }
   }
   static private func clockSeparator() -> String {
      if Device.HAS_SMALL_SCREEN {
         return " "
      } else {
         return "\n"
      }
   }
   
   public static let MOBILE_CONSUMPTION_TEXT_MIN_HEIGTH = mobileConsumptionTextMinHeight()
   public static let CLOCK_SEPARATOR = clockSeparator()
   
   /**
    Automatically changing depending on daylight.
    */
   public static let SYSTEM_DEFAULT_COLORSCHEME : ColorScheme? = nil
   public static let COLORSCHEME : ColorScheme? = RadioHost.HAS_TORCH
                                    ? SYSTEM_DEFAULT_COLORSCHEME
                                    : .dark

   public init() {
      RadioView.instance = self
   }

   /**
     PRE: radio stopped to avoid playing when name is already set off
    */
   public func setDisplayedRadioStationOff(){
      RadioHost.LOG.timed("setDisplayedRadioStationOff", Self.typeName)
      displayedRadioStation = nil
   }
   
   public var body: some View {

      let _ = Task{
         if !RadioView.USE_ELEMENT_TASKS {
            try await radioViewExchangeTask()
         }
      }

      // The radio part of the screen: radio button, station, mobile consumption.
      // The torch is in TorchView above, the wheels in WheelView below; MainView arranges them.
      VStack {
         
         Button(L("radio"), action: toggleRadio)
            .font(.largeTitle)
            .disabled(otherAppPlaying != nil)
         if let otherAppPlaying {
            Text(L("The radio is playing in %@. Switch it off there to listen here.", otherAppPlaying))
               .font(.footnote)
               .foregroundStyle(.secondary)
               .multilineTextAlignment(.center)
         }
         
         Text(RadioView.radioStationText(displayedRadioStation, streamTitle: streamTitle)
              // required by iPhone 8, in iPhone 11 Text is wrapping by itself:
            .wrapHardly(charsPerLine: RadioView.RADIO_STATION_WRAP_SIZE))
            .font(.headline)
            .frame(minHeight: 90.0) // maybe only space for 70. iPhone 8 device actually requires 80 but then mobile consumption is too small
            .multilineTextAlignment(.center)
            .textSelection(.enabled) // song and artist can be copied, e.g. to look them up
            .alert(L("Radio stations"),
                   isPresented: $presentRejectedRadioStations) {
               Button("OK") {
                  rejectedRadioStationsText = ""
               }
            } message: {
               Text(rejectedRadioStationsText)
            }
            .task {
               if RadioView.USE_ELEMENT_TASKS {
                  await Time.repeatUntilCancelled(every: RadioHost.VIEW_ELEMENT_REFRESH_NANOS, Self.typeName) {
                     await updateRadioStationDisplay()
                     updateRejectedRadioStationsDisplay()
                     // only while the own radio is off: it can always be switched off
                     let OTHER = await RadioControl.stopRadioActor.get() ? RadioHost.otherAppPlaying() : nil
                     if otherAppPlaying != OTHER {
                        otherAppPlaying = OTHER
                     }
                  }
               }
            }
         
         Text(mobileConsumptionDisplay)
            .frame( //minWidth: 500.0,
               minHeight: RadioView.MOBILE_CONSUMPTION_TEXT_MIN_HEIGTH)
            .multilineTextAlignment(.center)
            .font(RadioView.mobileConsumptionDisplayFont)
            // only since 16.4 and ugly:  .monospaced(true)
            .task {
               if RadioView.USE_ELEMENT_TASKS {
                  repeat {
                     RadioHost.LOG.timed("update mobileConsumptionDisplay task", Self.typeName)
                     await updateMobileConsumptionDisplay();
                  } while await Time.waitUntilNextFullSecond( // false when the view is closed
                        additional: 0.0 - Cellular.MOBILE_INTERNET_CHECK_NEXT_FULL_SECOND_SYNC_PRE / 2.0, // time til next full second must be shorter than in Cellular
                        caller: Self.typeName + ".radioViewExchangeTask ",
                        log: RadioHost.LOG)
               }
            }
         
      }
      .padding(.horizontal)
      
   }

   public static func radioStationIsInList(radioStation: RadioStation) -> Bool {
      var position: Int?
      return radioStationIsInList(radioStation: radioStation, position: &position)
   }
     
   /**
    position: if not found, nil.
    */
   public static func radioStationIsInList(radioStation: RadioStation, position: inout Int?) -> Bool {
      var found = false
      position = 0
      
      for r in RadioStation.radioStations {
         if r.url == radioStation.url {
            found = true
            print("found " + r.name + " at position \(position!)")
            break
         }
         position! += 1
      }
      if !found {
         position = nil
         print("not found " + radioStation.name + ", no position")
      }
      
      return found
   }
   
   /**
    Checked and set on the main actor without await in between, so no lock is required.
    */
   public static var radioviewTaskInstalled = false
   
   fileprivate func radioViewExchangeTask() async throws {
      if RadioView.radioviewTaskInstalled {
         return
      }
      RadioView.radioviewTaskInstalled = true
      repeat {
         
         RadioHost.LOG.timed("radioViewExchangeTask", Self.typeName)
         await updateRadioStationDisplay()
         updateRejectedRadioStationsDisplay()
         await updateMobileConsumptionDisplay() // POST: full next second is reached
         
         // wait
      } while await Time.waitUntilNextFullSecond( // false when the task is cancelled
            additional: 0.0 - Cellular.MOBILE_INTERNET_CHECK_NEXT_FULL_SECOND_SYNC_PRE / 2.0, // time til next full second must be shorter than in Cellular
            caller: Self.typeName + ".radioViewExchangeTask",
            log: RadioHost.LOG)
   }
   
   
   /**
    To be called by the display task.
    */
   public func updateRadioStationDisplay() async {
      RadioHost.LOG.timed("updateRadioStationDisplay", Self.typeName)

         if await RadioControl.stopRadioActor.get() {
            // actor -> stop radio
            RadioHost.LOG.timed("stopRadioActor is set", Self.typeName)
            if displayedRadioStation == nil {
               RadioHost.LOG.timed("radio is already off", Self.typeName)
            } else if displayedRadioStation?.name != RadioView.RADIO_USAGE_NOT_UNDERSTOOD_STRING {
               // can be requested by cellular check or by radio control interrupt
               RadioControl.instance.stopRadioSynchronously()
               setDisplayedRadioStationOff()
            }
         } else {
            // selectedRadioStationActor -> radio
            let RADIO_STATION = await RadioControl.selectedRadioStationActor.get()
            if RADIO_STATION != nil
                  && RadioView.radioStationName(displayedRadioStation) != RadioView.radioStationName(RADIO_STATION) {
               RadioHost.LOG.timed("switching radio \"" + RadioView.radioStationName(displayedRadioStation)
                                             + "\" -> \"" + RadioView.radioStationName(RADIO_STATION) + "\"", Self.typeName)
               displayedRadioStation = RADIO_STATION
               await startRadio()
            }
         }
         
         // actor -> streamTitle
         let TITLE = await RadioControl.streamTitleActor.get()
         if streamTitle != TITLE {
            streamTitle = TITLE
         }

   }
   
   /**
    Shows the messages about rejected or removed radio stations, but not before the startup dialogs are finished:
    while one of them is open, an alert could not be presented.
    */
   public func updateRejectedRadioStationsDisplay() {
      if !WheelView.startupDialogsFinished {
         return
      }
      let MESSAGES = RejectedRadioStations.shared.takeAll()
      if MESSAGES.isEmpty {
         return
      }
      let NEW_TEXT = MESSAGES.joined(separator: "\n\n")
      rejectedRadioStationsText = rejectedRadioStationsText.isEmpty
         ? NEW_TEXT
         : rejectedRadioStationsText + "\n\n" + NEW_TEXT
      presentRejectedRadioStations = true
   }
   
   public static func radioStationName(_ r: RadioStation?) -> String {
      if r == nil {
         return RadioView.RADIO_OFF_STRING
      } else {
         return r!.name
      }
   }
   
   /**
    Shows the title sent by the station instead of the URL as soon as there is one.
    */
   public static func radioStationText(_ r: RadioStation?, streamTitle: String = "") -> String {
      if r == nil {
         return RadioView.RADIO_OFF_STRING
      } else {
         // the origin "solo: " is compared, only its display is translated
         return (r!.origin == RadioView.SOLO_ORIGIN ? L(RadioView.SOLO_ORIGIN) : r!.origin) + r!.name + "\n"
         + (streamTitle.isEmpty ? r!.url : streamTitle)
      }
   }
   
   /**
      Updates time and mobile consumption display. For time the func is waiting until next second.
      PRE: Delay this call until there is small time to next full second - except the first call.
      POST: next full second is now
    */
   public func updateMobileConsumptionDisplay() async {
      
      RadioHost.LOG.timed("updateMobileConsumptionDisplay", Self.typeName)
      
      // actor -> mobileConsumptionDisplay
      let NEW_MOBILE_CONSUMPTION_TEXT = await mobileConsumptionTextActor.get()
      let SAME_SUFFIX: Bool = mobileConsumptionDisplay.hasSuffix(NEW_MOBILE_CONSUMPTION_TEXT)
      var TIME_SINCE_LAST_DISPLAY: TimeInterval?
      if RadioView.mobileConsumptionDisplayDate != nil {
         TIME_SINCE_LAST_DISPLAY = Double(RadioView.mobileConsumptionDisplayDate!.distance(to: Time.now()))
      } else {
         TIME_SINCE_LAST_DISPLAY = nil
      }

      // wait
      if RadioView.mobileConsumptionDisplayDate == nil {
         await Time.waitUntilNextFullSecond(caller: Self.typeName + " -> Time.waitUntilNextFullSecond",
                                            log: RadioHost.LOG)
      } else {
         var comment : String = ""
         if (SAME_SUFFIX){
            comment += " same text"
         } else {
            comment += " new text"
         }
         comment += " TIME_SINCE_LAST_DISPLAY=\(TIME_SINCE_LAST_DISPLAY!)s"
         await Time.waitUntilNextFullSecond(
            expectedMaximumNanos:
               UInt64(lround(Cellular.MOBILE_INTERNET_CHECK_NEXT_FULL_SECOND_SYNC_PRE * Time.NANOS_PER_SECOND)),
            caller: Self.typeName + ".updateMobileConsumptionDisplay" + comment,
            log: RadioHost.LOG)
      }
         
      // display the time
      let TIME_STRING: String = Time.timeString(Time.now(), Time.FORMAT_HHMMSS)
      mobileConsumptionDisplay =
      TIME_STRING.subString(from: 0, to:8) // using substring because sometimes there is an illegal .00x0 part added, i.e. 00:26:34.0030, when the TIME_STRING is displayed in an extra line
      + RadioView.CLOCK_SEPARATOR + RadioView.shownMobileText(NEW_MOBILE_CONSUMPTION_TEXT)
      if TIME_STRING.count > 8 {
         let errorpart = TIME_STRING.subString(from: 8)
         if errorpart != "" {
            RadioHost.LOG.timedError("TIME_STRING " + TIME_STRING + " has illegal part " + errorpart, Self.typeName)
         }
      }
      RadioHost.LOG.timed("mobileConsumptionDisplay:\n" + mobileConsumptionDisplay, Self.typeName)

      RadioView.mobileConsumptionDisplayDate = Time.now()

   }
   
   /**
    The mobile data below the station. An app playing the radio over Wifi only (RadioHost.ALLOWS_CELLULAR false)
    shows only why the radio stopped, not the mobile data used.
    */
   static func shownMobileText(_ text: String) -> String {
      if !RadioHost.ALLOWS_CELLULAR && !text.contains("Stopped playing") {
         return ""
      }
      return RadioText.cellular(text)
   }

   public func toggleRadio(){
      
      Task {
         if displayedRadioStation == nil {
            RadioHost.LOG.timed("toggleRadio: displayedRadioStation not set", Self.typeName)
         } else {
            RadioHost.LOG.timed("toggleRadio: displayedRadioStation.origin=" + displayedRadioStation!.origin, Self.typeName)
         }
         
         if !RadioView.understoodImportant {
            RadioHost.LOG.timed("important not yet understood", Self.typeName)
            displayedRadioStation = RadioStation(RadioView.RADIO_USAGE_NOT_UNDERSTOOD_STRING, "")
            return
         } else {
            RadioHost.LOG.timed("important understood, toggling radio", Self.typeName)
         }
         
         if await RadioControl.stopRadioActor.get()  {
            
            // off -> play
            if RadioHost.otherAppPlaying() != nil {
               RadioHost.LOG.timed("toggleRadio: the radio plays in another app on this device", Self.typeName)
               return
            }
            
            RadioHost.LOG.timed("toggleRadio: playRadioTask not set, play", Self.typeName)
            
            // in peer mode use the radio station sent by invitation or by this request:
            // joining a group means joining its music, so a device connected asks first, also at its first
            // start of the radio (an invitation brings the station only to the invited device, not to the
            // inviting one); only if nobody plays yet, its own station is played and announced
            if !RadioView.initialOff || MultiPeerSession.peerExists {
               RadioHost.LOG.timed("toggleRadio: requesting for current radio station -> RadioControl.selectedRadioStationActor", Self.typeName)
               await MultiPeerSession.stopSendReceivePeerActor.update(false)
               await RadioControl.stopRadioActor.update(false)
               MultiPeerSession.instance!.requestForCurrentRadioStation()
               let REQUEST_TIME = Time.now()
               repeat {
                  if !(await Time.wait(UInt64(Time.NANOS_PER_SECOND * 0.2), Self.typeName)) {
                     return
                  }
               } while await RadioControl.selectedRadioStationActor.get() == nil
                        && REQUEST_TIME.distance(to: Time.now()) < 2.0 // Mac app sometimes may be too slow to receive; several devices may take a moment
               
               // POST: RadioControl.selectedRadioStationActor is set by peer or timeout reached
            }
            
            displayedRadioStation = await RadioControl.selectedRadioStationActor.get()
            var playsOwnStation = false
            if displayedRadioStation == nil {
               // no peer mode or peer was too slow
               displayedRadioStation = await WheelView.selectedRadioStationActor.get()
               await RadioControl.selectedRadioStationActor.update(displayedRadioStation)
               playsOwnStation = true
            }
            await startRadio()

            // Tell the group which station this device starts with. Devices connect right after
            // "I understand", mostly before any radio plays, so the invitation carries no station,
            // and without this the first station would reach the others only by turning the wheel.
            if playsOwnStation && displayedRadioStation != nil {
               await MultiPeerSession.sendToPeer(displayedRadioStation!)
            }
            
            // required only in WheelView: await MultiPeerSession.sendToPeer(displayedRadioStation!, force: true)
            
            RadioView.initialOff = false
            
         } else if displayedRadioStation != nil && MultiPeerSession.peerExists && displayedRadioStation!.origin != RadioView.SOLO_ORIGIN {
            
            // peer mode -> solo mode
            
            RadioHost.LOG.timed("toggleRadio: solo play", Self.typeName)
            
            await MultiPeerSession.stopSendReceivePeerActor.update(true)
            await MultiPeerSession.instance!.deletePreviouslyReceivedRadioStation()
            displayedRadioStation = await WheelView.selectedRadioStationActor.get()
            displayedRadioStation!.origin = RadioView.SOLO_ORIGIN
            await RadioControl.selectedRadioStationActor.update(displayedRadioStation)
            RadioHost.LOG.timed("toggleRadio: play " + displayedRadioStation!.origin + displayedRadioStation!.name, Self.typeName)
            await startRadio()
            
         } else {
            
            // play -> off
            
            RadioHost.LOG.timed("toggleRadio: deactivating peer send/receive, stopping radio", Self.typeName)
            
            await MultiPeerSession.stopSendReceivePeerActor.update(true)
            await MultiPeerSession.instance!.deletePreviouslyReceivedRadioStation()
            await RadioControl.instance.stopRadio()
            setDisplayedRadioStationOff()
         }
      }

   }

   /**
    Play displayedRadioStation
    */
   public func startRadio() async {

      RadioHost.LOG.timed("startRadio", Self.typeName)

      if displayedRadioStation == nil {
         RadioHost.LOG.timedError("startRadio called but no radio station displayed", Self.typeName)
         return
      }

      // start new player
      await RadioControl.instance.playRadio( radioStation: displayedRadioStation!)
      
      // if not yet done, start checking mobile internet usage
      if Device.HAS_CELLULAR && RadioView.checkMobileInternetTask == nil {
         RadioView.checkMobileInternetTask =
         Task{
            await Cellular.checkMobileInternetUsage(
               mobileLimitActor: WheelView.selectedMobileLimitActor,
               mobileConsumptionTextActor: mobileConsumptionTextActor,
               stopConsumerActor: RadioControl.stopRadioActor,
               log: RadioHost.LOG
            )
         }
      }
      
   }
   
}


public struct RadioView_Previews: PreviewProvider {
   public static var previews: some View {
      //RadioView(document: .constant(RadioStationsDocument()))
      RadioView()
   }
}

/* Access to Music Library fails with
 error=<ICError.DeveloperTokenFetchingFailed (-8200) "Media API Token Service responded with status code: Not Found (404). This suggests that "Rainer.Holl.Bottle-Petrol-Lamp" was likely not registered as a valid client identifier."
 Membership in Developer program required to get certificate.
 
 The access to Music Library is not intended as the user can use Apple Music itself,
 can use Apple Music in background and can run this app in foreground to use the torch.
 
 import MusicKit
 
 func startMusicPlayer() {
 var playerTask = Task.detached {
 //let authStatus = await MusicAuthorization.request()
 let authStatus = await MusicAuthorization.request()
 let musicRequest = MusicCatalogSearchRequest(term: "", types: [Song.self])
 do{
 var musicResponse = try await musicRequest.response()
 } catch let error {
 let STATUSTEXT = error.localizedDescription + " in music catalog search, authStatus="
 + authStatus.description
 }
 //var player = MPMusicPlayerController
 
 ... lot of implementation for accessing songs ...
 }
 }
 */

#endif
