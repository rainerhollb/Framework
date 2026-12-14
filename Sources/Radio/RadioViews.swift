//
//  RadioViews.swift
//  Framework, module Radio
//
//  The line about the connected devices and passing the radio on, and two small sheets.
//  Moved from MainView of Bottle Petrol Lamp.
//

#if os(iOS)
import SwiftUI
import Libs


/**
 "connected with <device>" while devices are connected, otherwise empty.
 Above the pages, so it is seen with the radio and with singing.
 "connected" and not "together": in solo mode the devices stay connected but play on their own.
 */
public struct ConnectionLineView: View, Describable {

   @State private var connectedPeersText = ""
   @State private var presentProbe = false
   /** peering has started, but no device is connected */
   @State private var notConnected = false
   @State private var presentReason = false
   @State private var reasonText = ""
   @State private var reasonTitle = ""
   @State private var presentOutputDelay = false
   /** the name of this device as other devices see it: nickname or model name */
   @State private var ownName = MultiPeerSession.savedName
   @State private var presentNickname = false

   public init() {}

   public static func text(_ names: [String]) -> String {
      switch names.count {
      case 0:
         return ""
      case 1:
         return L("connected with %@", names[0])
      default:
         return L("connected with %d devices", names.count)
      }
   }

   /** the line below: passing the radio on, see Relay */
   @ObservedObject private var relay = Relay.shared

   /**
    Three lines, always present, so the layout does not jump: the name of this device alone in the
    topmost used line, below it the connected devices, below them passing the radio on.
    Without passing on, the texts take the lower lines, nearer to the radio they belong to,
    and the top line stays empty. On their own lines, long names like "iPad Pro 12.9'' 3rd Gen or Mac" fit.
    */
   public var body: some View {
      VStack(spacing: 0) {
         if relay.statusText.isEmpty {
            Text(" ")
               .font(.footnote)
            nameLine
            connectionLine
         } else {
            nameLine
            connectionLine
            HStack(spacing: 6) {
               Text(relay.statusText)
                  .lineLimit(1)
               // the delay of a Bluetooth loudspeaker, see OutputDelay
               Button {
                  presentOutputDelay = true
               } label: {
                  Image(systemName: "slider.horizontal.3")
               }
               .accessibilityLabel(L("delay of the output"))
            }
            .font(.footnote)
            .foregroundColor(.secondary)
         }
      }
      .sheet(isPresented: $presentOutputDelay) {
         OutputDelayView(done: { presentOutputDelay = false })
      }
   }

   /** the own name: tapped, it can be replaced by a nickname */
   private var nameLine: some View {
      Button {
         presentNickname = true
      } label: {
         Label(ownName, systemImage: "person.crop.circle")
      }
      .accessibilityLabel(L("name of this device: %@", ownName))
      .font(.footnote)
      .lineLimit(1)
      .sheet(isPresented: $presentNickname) {
         RenameSheet(title: MultiPeerSession.nickname() ?? "",
                     placeholder: MultiPeerSession.deviceName(),
                     heading: L("Name of this device"),
                     maxLength: MultiPeerSession.MAX_NICKNAME_LENGTH,
                     note: L("Other devices see this name, also as the singer of your recordings. "
                        + "Leave it empty for the device model name.\n\n"
                        + "A new name is used after the app is started again."),
                     done: { name in
                        if let name {
                           MultiPeerSession.setNickname(name)
                           ownName = MultiPeerSession.savedName
                        }
                        presentNickname = false
                     })
      }
   }

   private var connectionLine: some View {
      // always present, so the layout does not jump when devices connect or disconnect
      HStack(spacing: 6) {
         if !connectedPeersText.isEmpty {
            Text(connectedPeersText)
            // connected, but the radio is not passed on: why
            if relay.statusText.isEmpty {
               Button {
                  reasonText = Relay.shared.explanation() + "\n\nDetails:\n"
                     + Relay.shared.diagnosis().joined(separator: "\n")
                  reasonTitle = L("Radio not passed on")
                  presentReason = true
               } label: {
                  Image(systemName: "questionmark.circle")
               }
               .accessibilityLabel(L("why the radio is not passed on"))
            }
         } else if notConnected {
            // only a short line: for a device played solo the reason would be a nuisance
            Text(L("not connected to other devices"))
            Button {
               reasonText = PeeringCheck.text(PeeringCheck.shared.reason())
               reasonTitle = L("Not connected")
               presentReason = true
            } label: {
               Image(systemName: "questionmark.circle")
            }
            .accessibilityLabel(L("why not connected"))
         } else {
            Text(" ")
         }
      }
         .font(.footnote)
         .foregroundColor(.secondary)
         .multilineTextAlignment(.center)
         .lineLimit(1)
         .alert(reasonTitle, isPresented: $presentReason) {
            Button("OK") {}
         } message: {
            Text(reasonText)
         }
         // a sheet for testing the connection, e.g. PeerProbe of Bottle Petrol Lamp in debug builds
         .frame(maxWidth: .infinity)
         .contentShape(Rectangle())
         .onLongPressGesture(minimumDuration: 1.5) {
            if RadioHost.debugSheet != nil {
               presentProbe = true
            }
         }
         .sheet(isPresented: $presentProbe) {
            RadioHost.debugSheet?({ presentProbe = false })
         }
         .task {
            await Time.repeatUntilCancelled(every: RadioHost.VIEW_ELEMENT_REFRESH_NANOS, Self.typeName) {
               let NAMES = MultiPeerSession.instance?.connectedPeerNames() ?? []
               let TEXT = Self.text(NAMES)
               if connectedPeersText != TEXT {
                  connectedPeersText = TEXT
               }
               let NOT_CONNECTED = WheelView.startupDialogsFinished && NAMES.isEmpty
               if notConnected != NOT_CONNECTED {
                  notConnected = NOT_CONNECTED
               }
            }
         }
   }
}


/**
 The "important" infos of a page, with "I understand" and "cancel".
 A sheet instead of a confirmationDialog: since the iOS 26 SDK the dialog is narrow
 and floating, which does not suit this long text.
 */
public struct ImportantSheet: View {
   
   public let text: String
   public let understood: () -> Void
   public let cancelled: () -> Void

   public init(text: String, understood: @escaping () -> Void, cancelled: @escaping () -> Void) {
      self.text = text
      self.understood = understood
      self.cancelled = cancelled
   }
   
   public var body: some View {
      VStack(spacing: 16) {
         Text(L("Important"))
            .font(.title2.bold())
            .padding(.top)
         
         ScrollView {
            Text(text)
               .font(.body)
               .multilineTextAlignment(.center)
               .frame(maxWidth: .infinity)
               .padding(.horizontal)
         }
         
         Button(role: .destructive, action: understood) {
            Text(L("I understand"))
               .font(.headline)
               .frame(maxWidth: .infinity)
         }
         .buttonStyle(.bordered)
         .controlSize(.large)
         
         Button(role: .cancel, action: cancelled) {
            Text(L("cancel"))
               .frame(maxWidth: .infinity)
         }
         .buttonStyle(.bordered)
         .controlSize(.large)
      }
      .padding()
      .interactiveDismissDisabled() // one of the buttons must be chosen
   }
}


/**
 Gives a recording a name, e.g. the song. An empty name brings back the time or device name.
 iOS 15 has no text field in alerts, therefore a small sheet.
 */
public struct RenameSheet: View {
   
   @State public var title: String
   public let placeholder: String
   public var heading = L("Name of the recording")
   public var maxLength = 24
   /** below the field, e.g. what an empty name means */
   public var note: String? = nil
   /** nil when cancelled */
   public let done: (String?) -> Void

   public init(title: String, placeholder: String, heading: String? = nil, maxLength: Int = 24,
               note: String? = nil, done: @escaping (String?) -> Void) {
      _title = State(initialValue: title)
      self.placeholder = placeholder
      self.heading = heading ?? L("Name of the recording")
      self.maxLength = maxLength
      self.note = note
      self.done = done
   }
   
   @FocusState private var focused: Bool
   
   public var body: some View {
      VStack(spacing: 16) {
         Text(heading)
            .font(.title2.bold())
            .padding(.top)
         
         TextField(placeholder, text: $title)
            .textFieldStyle(.roundedBorder)
            .font(.title3)
            .submitLabel(.done)
            .focused($focused)
            .onSubmit { done(title) }
            .onChange(of: title) { newTitle in
               if newTitle.count > maxLength {
                  title = String(newTitle.prefix(maxLength))
               }
            }
         
         if let note {
            Text(note)
               .font(.callout)
               .foregroundColor(.secondary)
               .multilineTextAlignment(.center)
         }
         
         Button {
            done(title)
         } label: {
            Text("OK")
               .font(.headline)
               .frame(maxWidth: .infinity)
         }
         .buttonStyle(.bordered)
         .controlSize(.large)
         
         Button(role: .cancel) {
            done(nil)
         } label: {
            Text(L("cancel"))
               .frame(maxWidth: .infinity)
         }
         .buttonStyle(.bordered)
         .controlSize(.large)
         
         Spacer()
      }
      .padding()
      .onAppear { focused = true }
   }
}

#endif
