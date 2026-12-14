//
//  WheelView.swift
//  Bottle Petrol Lamp
//
//  Created by Rainer on 31.07.23.
//

#if os(iOS)
import Foundation
import SwiftUI
import Libs


/* not possible to decide about the picker style
 let PICKER_STYLE = {
 if UIDevice.modelIdentifier().lexicographicallyPrecedes("iPhone12,3") {
 return MenuPickerStyle
 } else {
 return WheelPickerStyle
 }
 } */

// jump back problem in https://developer.apple.com/forums/thread/127218
// => using extra View for the wheel to be not affected by frequently changed components
// and also it seems to be good practice to use small views
public struct WheelView: View, Describable {
   
   public static let LIMIT_WHEEL_NAME = L("mobile limit")
   
   public static var instance : WheelView?
   
   public init(){
      print("\(RadioStation.radioStations.count) radio stations are set up.")
      
      WheelView.instance = self
   }
      
   public static func radioStationNames() -> [String] {
      var stations : [String] = []
      for station in RadioStation.radioStations {
         stations.append(station.name)
      }
      return stations
   }
   
   /**
    The currently set radio station in the wheel.
    */
   public static var selectedRadioStationActor = RadioStation.Actor(RadioStation.INITIAL_RADIO_STATION)
   
   @State private var selectedRadioStationName : String = RadioStation.INITIAL_RADIO_STATION.name
   @State private var radioStationIsInList : Bool = true

   public static let INITIAL_MOBILE_LIMIT = Cellular.MOBILE_LIMITS[0]
   @State private var selectedMobileLimit : String = INITIAL_MOBILE_LIMIT
   public static var selectedMobileLimitActor = TextActor(INITIAL_MOBILE_LIMIT)

   /** once understood, not again while the app runs, e.g. when the radio views are shown again */
   @State private var presentImportantInfos = !RadioView.understoodImportant
   @State private var presentReallyAdd = false
   @State private var presentReallyDelete = false
   @State private var presentPeeringHint = false
   
   /**
    Set when the hint about playing together has been shown once, before iOS asks for the local network.
    */
   public static let PEERING_HINT_SHOWN_KEY = "peeringHintShown"

   /**
    The hint about playing together. On a Mac the app must often be added to the list
    in the System Settings by hand before it can be allowed.
    */
   public static func peeringHint() -> String {
      let INTRO = L("Nearby devices running %@ can play the same radio station together.", L(RadioHost.PEER_APPS)) + "\n\n"
      if ProcessInfo.processInfo.isiOSAppOnMac {
         return INTRO
            + L("macOS may now ask whether the app is allowed to find devices on your local network. "
                + "Allow it if you want to play together.\n\n"
                + "If you are not asked, or to change it later, go to System Settings › Privacy & Security › Local Network. "
                + "If %@ is not in the list, add it first with \"+\" and choose it in the dialog, "
                + "e.g. in Applications. Then switch it on.", RadioHost.APP_NAME)
      }
      return INTRO
         + L("iOS may now ask whether the app is allowed to find devices on your local network. "
             + "Allow it if you want to play together.\n\n"
             + "You can change this later in Settings › Apps › %@ › Local Network.", RadioHost.APP_NAME)
   }

   /**
    True when the important infos are understood and the peering hint is confirmed or not required;
    before, other alerts would collide with these dialogs and get lost.
    */
   public static var startupDialogsFinished = false

   /**
    required to be part of a View object, else multiPeerSession may die fastly
    https://developer.apple.com/documentation/swiftui/stateobject recommends private
    */
   @ObservedObject private var multiPeerSession = MultiPeerSession.shared

   /**
    Checked and set on the main actor without await in between, so no lock is required.
    */
   public static var wheelViewTaskInstalled = false
   
   /**
    returns .body for iPhones <= 8, else the default wheel font
    */
   private static func wheelFont() -> Font {
      if Device.HAS_SMALL_SCREEN {
         RadioHost.LOG.timed("iPhone size detection: using body size", Self.typeName)
         return .body
      }
      RadioHost.LOG.timed("iPhone size detection: using default size", Self.typeName)
      return Device.PICKER_DEFAULT_WHEEL_FONT
   }
   static private let WHEEL_FONT = wheelFont()
   
   static private func wheelHeight() -> CGFloat {
      if Device.HAS_SMALL_SCREEN {
         RadioHost.LOG.timed("iPhone size detection: using small size", Self.typeName)
         return UIScreen.main.bounds.height * 0.2
      }
      RadioHost.LOG.timed("iPhone size detection: using normal size", Self.typeName)
      return UIScreen.main.bounds.height * 0.25
   }
   static private let WHEEL_HEIGHT = wheelHeight()
   
   public let ADD_WARNING : Text = Text(L("Are you sure to add the currently played radio station?\n"
                                 + "Only add if you can trust the user of the sending device.\n"
                                 + "Do NOT add if you have any doubts about the radio station provided content\n"
                                 + "* that it is granted by the artists\n"
                                 + "* that it contains legal texts without exception."))
      .font(.body) // ignored
      // The compiler is unable to type-check this expression in reasonable time; try breaking up the expression into distinct sub-expressions: .multilineTextAlignment(.left)
   
   public var body: some View {
      
      let _ = Task{
         if !RadioView.USE_ELEMENT_TASKS {
            await wheelViewExchangeTask()
         }
      }
      
      HStack {
         
         // here is lot of space on the screen due to the large wheel
         // Picker idea by https://www.hackingwithswift.com/quick-start/swiftui/pickers-in-forms
         
         VStack {
            Section(header: Text(L("radio"))
               .textCase(Text.Case.lowercase) // <= CELLULAR_LIMIT_WHEEL_STRING contains completely lowercase
            ) {
               
               HStack {
                  
                  Button(L("add")){presentReallyAdd = true}
                     .font(.body)
                     .disabled(radioStationIsInList)
                     .task {
                        repeat {
                           let RADIOSTATION : RadioStation? = await RadioControl.selectedRadioStationActor.get()
                           if RADIOSTATION == nil {
                              radioStationIsInList = true
                           } else {
                              radioStationIsInList = RadioView.radioStationIsInList(radioStation: RADIOSTATION!)
                           }
                        } while await Time.wait(UInt64(Time.NANOS_PER_SECOND * 5.0), Self.typeName) // false when the view is closed
                     }
                     // an alert, not a confirmationDialog: since the iOS 26 SDK the dialog hides its cancel button
                     .alert(
                        L("really add?"),
                        isPresented: $presentReallyAdd
                     ) {
                        Button(L("yes"), role: .destructive) {
                           presentReallyAdd = false
                           RadioHost.LOG.timed("really add pressed", Self.typeName)
                           Task {
                              // check again
                              var radioStation : RadioStation? = await RadioControl.selectedRadioStationActor.get()
                              if radioStation != nil {
                                 if !RadioView.radioStationIsInList(radioStation: radioStation!){
                                    RadioHost.LOG.timed("add " + radioStation!.name + " to wheel", Self.typeName)
                                    // actually not in list
                                    radioStation!.origin = ""
                                    RadioStation.radioStations.append(radioStation!)
                                    RadioStation.writeRadioStations(radioStations: RadioStation.radioStations)
                                 }
                              }
                           }
                        }
                        Button(L("cancel"), role: .cancel) {
                           presentReallyAdd = false
                           RadioHost.LOG.timed("cancel add pressed", Self.typeName)
                        }
                     } message: { ADD_WARNING }
                  
                  Button(L("delete")){presentReallyDelete = true}
                     .font(.body)
                     .disabled(!radioStationIsInList)
                  // using .task result of "add" button
                     .alert(
                        L("really delete?"),
                        isPresented: $presentReallyDelete
                     ) {
                        Button(L("yes"), role: .destructive) {
                           presentReallyDelete = false
                           RadioHost.LOG.timed("really delete pressed", Self.typeName)
                           Task {
                              // check again
                              let RADIOSTATION : RadioStation? = await WheelView.selectedRadioStationActor.get()
                              if RADIOSTATION != nil {
                                 var pos: Int?
                                 if RadioView.radioStationIsInList(radioStation: RADIOSTATION!, position: &pos){
                                    // actually in list
                                    RadioHost.LOG.timed("delete " + RADIOSTATION!.name + " from wheel", Self.typeName)
                                    if pos == nil {
                                       RadioHost.LOG.timedError("delete " + RADIOSTATION!.name + " not possible due to missing position", Self.typeName)
                                    } else {
                                       RadioStation.radioStations.remove(at: pos!)
                                       RadioStation.writeRadioStations(radioStations: RadioStation.radioStations)
                                    }
                                 }
                              }
                           }
                        }
                        Button(L("cancel"), role: .cancel) {
                           presentReallyDelete = false
                           RadioHost.LOG.timed("cancel delete pressed", Self.typeName)
                        }
                     } message: {
                        Text(L("Are you sure to delete the selected wheel radio station?"))
                           .font(.body) // ignored
                     }
                  
               }
               
               Picker("radio", // label is not visible
                      selection: $selectedRadioStationName
               ) {
                  ForEach(WheelView.radioStationNames(), id: \.self) {
                     Text($0)
                        .font(WheelView.WHEEL_FONT)
                  }
               }
               .pickerStyle(.wheel)
               .frame(maxWidth: UIScreen.main.bounds.width * 0.6, maxHeight: WheelView.WHEEL_HEIGHT) // maxWidth required by iPhone 7
               .task {
                  
                  if RadioView.USE_ELEMENT_TASKS {
                     
                     await Time.repeatUntilCancelled(every: RadioHost.VIEW_ELEMENT_REFRESH_NANOS, Self.typeName) {
                        await updateSelectedRadioStationName()
                     }
                  }
                  
               }
            }
         }
         
         if Device.HAS_CELLULAR && RadioHost.ALLOWS_CELLULAR {
            VStack {
               Section(header: Text(WheelView.LIMIT_WHEEL_NAME)
                  .textCase(Text.Case.lowercase) // <= CELLULAR_LIMIT_WHEEL_STRING contains completely lowercase
               ) {
                  Text(" ") // compensate add/delete buttons below radio
                  
                  Picker("cellular limit", // label is not visible
                         selection: $selectedMobileLimit
                  ) { ForEach(
                     !Device.HAS_CELLULAR ? ["no cellular"] : Cellular.MOBILE_LIMITS,
                     id: \.self) {
                        Text($0)
                           .font(WheelView.WHEEL_FONT)
                     }
                  }
                  .pickerStyle(.wheel)
                  .frame(maxWidth: UIScreen.main.bounds.width * 0.4, maxHeight: WheelView.WHEEL_HEIGHT) // maxWidth required by iPhone 7
                  .task {
                     if RadioView.USE_ELEMENT_TASKS {
                        
                        await Time.repeatUntilCancelled(every: RadioHost.VIEW_ELEMENT_REFRESH_NANOS, Self.typeName) {
                           await updateSelectedMobileLimit()
                        }
                     }
                  }
               }
            }
            .padding()
            
         }

      }
      
      Button(L("important")) {
         // If someone presses the button he wants to see infos again
         presentImportantInfos = true
         RadioHost.LOG.timed("important button pressed", Self.typeName)
      }
      .font(.headline)
      .sheet(isPresented: $presentImportantInfos, onDismiss: importantInfosDismissed) {
         importantInfosSheet
      }
      .alert(L("Playing together"), isPresented: $presentPeeringHint) {
         Button(L("Continue")) {
            UserDefaults.standard.set(true, forKey: WheelView.PEERING_HINT_SHOWN_KEY)
            RadioHost.LOG.timed("peering hint confirmed", Self.typeName)
            multiPeerSession.start()
            WheelView.startupDialogsFinished = true
         }
      } message: {
         Text(Self.peeringHint())
      }
      
      // Text(SPACER_TEXT).font(SPACER_FONT)
      
   }
   
   private var importantInfosSheet: some View {
      ImportantSheet(text: RadioHost.IMPORTANT_INFOS,
                     understood: {
                        presentImportantInfos = false
                        RadioView.understoodImportant = true
                        RadioHost.LOG.timed("understand button pressed", Self.typeName)
                     },
                     cancelled: {
                        presentImportantInfos = false
                        RadioView.understoodImportant = false
                        RadioHost.LOG.timed("cancel button pressed", Self.typeName)
                     })
   }

   /**
    The local network is used only after the important infos are understood;
    the first time, a hint explains the following question of iOS.
    Called after the sheet has disappeared: an alert cannot be presented while it is still open.
    */
   private func importantInfosDismissed() {
      if !RadioView.understoodImportant {
         return
      }
      if UserDefaults.standard.bool(forKey: WheelView.PEERING_HINT_SHOWN_KEY) {
         multiPeerSession.start()
         WheelView.startupDialogsFinished = true
      } else {
         presentPeeringHint = true
      }
   }
   
   fileprivate func wheelViewExchangeTask() async {
      // run task only once, all others return immediately
      if WheelView.wheelViewTaskInstalled {
         return
      }
      WheelView.wheelViewTaskInstalled = true
      await Time.repeatUntilCancelled(every: RadioHost.VIEW_ELEMENT_REFRESH_NANOS, Self.typeName) {
         await updateSelectedRadioStationName()
         await updateSelectedMobileLimit()
      }
   }
   
   public static var lastSelectedRadioStationName : String? = nil

   /**
    Parameter must be constant to avoid "Reference to captured var 'RADIO_STATION' in concurrently-executing code""
    Static: in DemSysDeu devices connect before the radio views are shown for the first time.
    */
   public static func peerSetsNewRadioStation(_ radioStation: RadioStation) async {
      /* actor may be set in wrong state and later updated
      if await RadioView.stopRadioActor.get() {
         RadioHost.LOG.timed("radio deactivated", Self.typeName)
         return
      }*/
      if await MultiPeerSession.stopSendReceivePeerActor.get(){
         RadioHost.LOG.timed("receiving deactivated", Self.typeName)
         return
      }
      RadioHost.LOG.timed("peerSetsNewRadioStation -> " + radioStation.name, Self.typeName)
      await RadioControl.selectedRadioStationActor.update(radioStation)
   }
   
   public func updateSelectedRadioStationName() async {
      RadioHost.LOG.timed("updateSelectedRadioStationName", Self.typeName)
      
      // selectedRadioStationName -> selectedRadioStationNameActor
      if ( WheelView.lastSelectedRadioStationName == nil || WheelView.lastSelectedRadioStationName! != selectedRadioStationName ) {
         RadioHost.LOG.timed(selectedRadioStationName + " -> selectedRadioStationActor", Self.typeName)
         
         // find radio station of selectedRadioStationName
         var radioFound = false
         for radioStation in RadioStation.radioStations {
            if radioStation.name == selectedRadioStationName {
               // radio station found
               radioFound = true
               RadioHost.LOG.timed("-> " + selectedRadioStationName, Self.typeName)
               await WheelView.selectedRadioStationActor.update(radioStation)
               if await !RadioControl.stopRadioActor.get() {
                  // radio is active, set also RadioControl.selectedRadioStationActor and radio station origin
                  let IS_SOLO_ORIGIN = await RadioControl.selectedRadioStationActor.get()?.origin == RadioView.SOLO_ORIGIN
                  var modifiedRadioStation = radioStation
                  if IS_SOLO_ORIGIN {
                     modifiedRadioStation.origin = RadioView.SOLO_ORIGIN
                  } else {
                     await MultiPeerSession.sendToPeer(modifiedRadioStation)
                  }
                  if WheelView.lastSelectedRadioStationName != nil {
                     await RadioControl.selectedRadioStationActor.update(modifiedRadioStation)
                  }
               }
               WheelView.lastSelectedRadioStationName = selectedRadioStationName
               break
            }
         }
         if !radioFound {
            RadioHost.LOG.timedError("Fatal: radio station " + selectedRadioStationName + " not found in the radio stations!", Self.typeName)
         }
      }
   }
   
   public static var lastSelectedMobileLimit : String? = nil
   public func updateSelectedMobileLimit() async {
      RadioHost.LOG.timed("lastSelectedMobileLimit", Self.typeName)
      
      // selectedMobileLimit -> actor
      if WheelView.lastSelectedMobileLimit == nil || WheelView.lastSelectedMobileLimit! != selectedMobileLimit {
         RadioHost.LOG.timed(selectedMobileLimit + " -> selectedMobileLimitActor", Self.typeName)
         await WheelView.selectedMobileLimitActor.update(selectedMobileLimit)
         WheelView.lastSelectedMobileLimit = selectedMobileLimit
      }

   }
   
   public func showValue(){
      RadioHost.LOG.timed(selectedMobileLimit, Self.typeName)
   }
      
}

public struct WheelView_Previews: PreviewProvider {
   public static var previews: some View {
      WheelView()
   }
}

#endif
