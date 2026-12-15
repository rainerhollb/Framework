//
//  MultiPeerSession.swift
//  Bottle Petrol Lamp
//
//  Created by rainer on 31.08.23.
//  using
// * https://developer.apple.com/documentation/multipeerconnectivity
// * https://www.ralfebert.de/ios-app-entwicklung/multipeer-connectivity/
//
// Check Bonjour services with
// dns-sd -B _services._dns-sd._udp
//

// The network consumption in debugger shows only network consumption for simulators.
// TODO:
// To reduce internet consumption it would be useful if only one device of the peer group
// is receiving the stream by internet and shares the stream to the others.
// This seems to be not possible for the AVPlayer here because it is directly using the stream via URL.
// Instead we need to have something low level where we can fetch the loaded stream
// and send it to the peers which also use low level playing.
// This maybe is possible with
// https://github.com/dimitris-c/AudioStreaming
// or
// https://stackoverflow.com/questions/42031790/ios-streaming-and-receiving-audio-from-a-device-to-another-ends-in-one-only-se
// or
// AVAudioEngine and AVAudioInputNode
// or
// https://stackoverflow.com/questions/39505888/trying-to-stream-audio-from-microphone-to-another-phone-via-multipeer-connectivi


#if os(iOS)
import Foundation

@preconcurrency import MultipeerConnectivity
import Network
import Libs
import AVKit

/**
 This multi peer session:
 * sends the current radio station when it receives an invitation
 * registers received radio station for playing if send/receive is activated
 */
public class MultiPeerSession: NSObject, ObservableObject, Describable {
   
   /**
    For name limitations see https://stackoverflow.com/questions/25332934/multipeer-connectivity-invalid-service-type
    The name limitations are neither documented in https://developer.apple.com/documentation/multipeerconnectivity/mcnearbyservicebrowser
    nor in https://developer.apple.com/documentation/multipeerconnectivity/mcnearbyservicebrowser/1407110-servicetype
    The name must be defined in info.plist in Bonjour services twice as _<name>._tcp and _<name>._udp
    */
   private let multiPeerServiceType = "bottlepetrollmp"
   
   public static var stopSendReceivePeerActor = BoolActor(false)
   /**
    A device is connected now. Was a flag set at the first connection and never reset,
    so "radio" offered solo also after all devices had gone.
    */
   public static var peerExists: Bool {
      instance?.session.connectedPeers.isEmpty == false
   }

   public static func deviceName() -> String {
      var ret = Device.MODEL_NAME
         .split(separator: "(")[0] // Mac appears as iPad Pro 12.9 inch 3rd Gen (1TB, WiFi)
         .trimmingCharacters(in: [" "])
         .replacingOccurrences(of: " inch", with: "''")
      if Device.MAY_BE_MAC {
         ret += " or Mac"
      }
      return ret
     
   }
   /**
    The name other devices see: the nickname given in the app, else the model name.
    Fixed while the app runs: the peer ID of Multipeer Connectivity cannot be renamed,
    so a changed nickname is used from the next start, see savedName.
    */
   public static let DEVICE_NAME = nickname() ?? deviceName()

   public static let NICKNAME_KEY = "nickname"
   public static let MAX_NICKNAME_LENGTH = 24
   /** Multipeer Connectivity refuses longer display names */
   public static let MAX_NAME_BYTES = 63

   /** the nickname given in the app; nil: none, the model name is used */
   public static func nickname() -> String? {
      let NAME = storedNickname().trimmingCharacters(in: .whitespacesAndNewlines)
      return NAME.isEmpty ? nil : fitted(NAME)
   }

   /** empty or nil: back to the model name */
   public static func setNickname(_ name: String?) {
      let NAME = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      // "" in the shared defaults: no nickname, the nickname kept by an app before is not taken over again
      sharedDefaults()?.set(NAME.isEmpty ? "" : fitted(NAME), forKey: NICKNAME_KEY)
      if NAME.isEmpty {
         UserDefaults.standard.removeObject(forKey: NICKNAME_KEY)
      } else {
         UserDefaults.standard.set(fitted(NAME), forKey: NICKNAME_KEY)
      }
   }

   /** the defaults of the App Group shared by the apps playing the radio, see RadioHost.APP_GROUP */
   private static func sharedDefaults() -> UserDefaults? {
      RadioHost.APP_GROUP.flatMap { UserDefaults(suiteName: $0) }
   }

   /**
    The nickname of all apps playing the radio on this device. Before there was one, each app kept its own:
    the first app starting takes its own nickname over.
    */
   private static func storedNickname() -> String {
      let OWN = UserDefaults.standard.string(forKey: NICKNAME_KEY) ?? ""
      guard let SHARED = sharedDefaults() else {
         return OWN
      }
      if let NAME = SHARED.string(forKey: NICKNAME_KEY) {
         return NAME
      }
      SHARED.set(OWN, forKey: NICKNAME_KEY)
      return OWN
   }

   /** the name as saved, shown in the app; differs from DEVICE_NAME until the next start after a change */
   public static var savedName: String { nickname() ?? deviceName() }

   /** at most MAX_NICKNAME_LENGTH characters and MAX_NAME_BYTES bytes, e.g. with emojis */
   private static func fitted(_ name: String) -> String {
      var ret = String(name.prefix(MAX_NICKNAME_LENGTH))
      while ret.utf8.count > MAX_NAME_BYTES {
         ret.removeLast()
      }
      return ret
   }
   public static let CLASS_AND_DEVICE: String = typeName + " " + DEVICE_NAME
   public static let SOUND_RECEIVE : SystemSoundID = 1103 // tink
   /**
    Played on both devices when a connection is made. Was 1106 (connected to power), played only for a received invitation.
    */
   public static let SOUND_CONNECTED : SystemSoundID = 1104 // tock, as for sending a station
   public static let SOUND_SEND : SystemSoundID = 1104 // tock

   private let myPeerId = MCPeerID(displayName: DEVICE_NAME)
   // var: replaced by new ones when searching anew, see restartSearch; only changed on the main queue
   private var serviceAdvertiser: MCNearbyServiceAdvertiser
   private var serviceBrowser: MCNearbyServiceBrowser
   private let session: MCSession
   private let LOG = RadioHost.LOG
   public static var instance : MultiPeerSession? = nil
   /**
    The one session of the app, kept for the whole run: the views of the radio may come and go,
    e.g. in a sheet, but the connections stay.
    */
   public static let shared = MultiPeerSession()
   
   private static let SEND_TYPE_PREFIX = "type:"
   private static let SENDTYPE_REQUEST_CURRENT_STATION = SEND_TYPE_PREFIX + "requestCurrentStation"
   private static let SENDTYPE_CURRENT_STATION = SEND_TYPE_PREFIX + "currentStation "
   /** Hellos of passing the radio on, see Relay; older versions ignore them. */
   private static let SENDTYPE_RELAY_HELLO = SEND_TYPE_PREFIX + "relayhello "
   private static let RELAY_HELLO_BYTES = Data(SENDTYPE_RELAY_HELLO.utf8)
   /**
    Messages of the app, e.g. singing together in Bottle Petrol Lamp: "type:<name> <body>".
    Registered with handleMessages; devices without a handler ignore them.
    */
   nonisolated(unsafe) private static var messageHandlers: [String: @Sendable (String, MCPeerID) -> Void] = [:]

   /**
    name: e.g. "sing"; the handler gets the body of messages "type:sing <body>", on any queue.
    Register before the session starts.
    */
   public static func handleMessages(_ name: String, _ handler: @escaping @Sendable (_ body: String, _ from: MCPeerID) -> Void) {
      messageHandlers[SEND_TYPE_PREFIX + name + " "] = handler
   }

   /** Data of the app with an own prefix, e.g. probe data; true: handled. Called on any queue. */
   nonisolated(unsafe) public static var dataHandler: ((Data, MCPeerID) -> Bool)? = nil
   /** Changes of the connection state, e.g. for a probe; on any queue. */
   nonisolated(unsafe) public static var stateHandler: ((String, Int) -> Void)? = nil
   /**
    Files received from another device, e.g. recordings; the file is a copy that the handler owns.
    Called on the main actor. Without a handler received files are deleted.
    */
   nonisolated(unsafe) public static var resourceHandler: (@MainActor (_ file: URL, _ name: String, _ device: String) -> Void)? = nil
   
   /**
    Not implemented as actor because a DispatchQueue is required for longer locking.
    */
   public class ReceivedRadiostation {
      var radiostation: RadioStation?
      var date: Date?
      
      init(radiostation: RadioStation?, date: Date?) {
         self.radiostation = radiostation
         self.date = date
      }
      
      func getRadioStation() -> RadioStation? {
         return radiostation
      }
      
      func getDate() -> Date? {
         return date
      }
      
      func update(radiostation: RadioStation?, date: Date?) {
         self.radiostation = radiostation
         self.date = date
      }
   }
   
   /**
    Access only via withReceivedLock: the multi peer callbacks run on any thread.
    */
   private var previouslyReceivedRadiostation : ReceivedRadiostation = ReceivedRadiostation(radiostation: nil, date: nil)
   private let receivedLock = NSLock()
   
   /**
    Peers reported by the browser and not yet lost; the delegate callbacks run on any thread.
    */
   private var foundPeers = Set<MCPeerID>()
   private let foundPeersLock = NSLock()
   
   /**
    What a found peer told about itself in its discovery info: the device and when the app started there.
    After a restart of the app a device appears with a new MCPeerID, and the browser does not always
    report the old one as lost; inviting the old one fails again and again, every 14 s.
    Access with foundPeersLock.
    */
   private var foundInstances = [MCPeerID: (device: String, launch: Double)]()
   /** the device a peer runs on, shared by the apps there, see RadioHost.SHARED_DEVICE_ID. Access with foundPeersLock. */
   private var sharedDevices = [MCPeerID: String]()
   
   /**
    Invitations again after a lost connection, counted since the peer was found or connected;
    an invitation that keeps failing is not repeated for ever. Access with foundPeersLock.
    */
   private var reinvitations = [MCPeerID: Int]()
   public static let MAX_REINVITATIONS = 3
   
   /** start of this app instance, sent in the discovery info */
   public static let LAUNCH = Date().timeIntervalSince1970
   public static let DISCOVERY_INFO = [DISCOVERY_DEVICE_KEY: RadioHost.DEVICE_ID,
                                DISCOVERY_LAUNCH_KEY: String(LAUNCH),
                                DISCOVERY_SHARED_DEVICE_KEY: RadioHost.SHARED_DEVICE_ID]
   public static let DISCOVERY_DEVICE_KEY = "device"
   /** the same for all apps on a device, see RadioHost.SHARED_DEVICE_ID; versions up to 2.5.1 send none */
   public static let DISCOVERY_SHARED_DEVICE_KEY = "shared"
   public static let DISCOVERY_LAUNCH_KEY = "launch"
   public static let REINVITE_DELAY: TimeInterval = 2
   
   /**
    Time of the last invitation received from each peer; the delegate callbacks run on any thread.
    */
   private var invitationsReceived = [MCPeerID: Date]()
   private let invitationsReceivedLock = NSLock()
   
   /**
    Pause before inviting: a device running version 2.2 or earlier invites at once,
    and its invitation shall arrive before ours, so the two do not cross.
    */
   public static let INVITE_DELAY: TimeInterval = 2
   
   /**
    An invitation received within this time is still being processed (its timeout is 10 s).
    */
   public static let RECENT_INVITATION: TimeInterval = 15

   /**
    The lock must not be held across an await, so body is synchronous.
    */
   private func withReceivedLock<T>(_ body: (ReceivedRadiostation) -> T) -> T {
      receivedLock.lock()
      defer { receivedLock.unlock() }
      return body(previouslyReceivedRadiostation)
   }

   @Published public var connectedPeers: [MCPeerID] = []
   
   /**
    Names of the currently connected devices, for the display.
    */
   /**
    The device a peer runs on, from its relay hello. The discovery info tells it too, but only for a peer this
    device found itself; a peer inviting this device first may never be found.
    */
   public func noteSharedDevice(_ device: String?, of peer: MCPeerID) {
      guard let device else {
         return
      }
      foundPeersLock.lock()
      sharedDevices[peer] = device
      foundPeersLock.unlock()
   }

   public func connectedPeerNames() -> [String] {
      foundPeersLock.lock()
      let SHARED_DEVICES = sharedDevices
      foundPeersLock.unlock()
      // both apps open on one device are two peers: shown as one device, the own device not at all
      var seen: Set<String> = [RadioHost.SHARED_DEVICE_ID]
      var names: [String] = []
      for PEER in session.connectedPeers {
         if let DEVICE = SHARED_DEVICES[PEER], !seen.insert(DEVICE).inserted {
            continue
         }
         names.append(PEER.displayName)
      }
      return names
   }

   /** the devices this device can send to; a device may still receive from others, see Relay.chooseRole */
   public func reachablePeers() -> [MCPeerID] {
      return session.connectedPeers
   }

   public override init() {
      session = MCSession(peer: myPeerId, securityIdentity: nil, encryptionPreference: .none)
      LOG.timed("\(multiPeerServiceType) session created", Self.CLASS_AND_DEVICE)
      // device and start of the app: the browsers of the other devices can tell an old instance of this
      // device from the current one; versions up to 2.3 send no discovery info and ignore it
      serviceAdvertiser = MCNearbyServiceAdvertiser(
         peer: myPeerId,
         discoveryInfo: Self.DISCOVERY_INFO,
         serviceType: multiPeerServiceType)
      LOG.timed("\(multiPeerServiceType) service advertiser created", Self.CLASS_AND_DEVICE)
      serviceBrowser = MCNearbyServiceBrowser(peer: myPeerId, serviceType: multiPeerServiceType)
      LOG.timed("\(multiPeerServiceType) nearby browser created", Self.CLASS_AND_DEVICE)

      super.init()
      LOG.timed("\(multiPeerServiceType) self initialized", Self.CLASS_AND_DEVICE)

      if (MultiPeerSession.instance != nil) {
         LOG.timedError("Instance previously created!", Self.typeName)
      }
      MultiPeerSession.instance = self
      session.delegate = self
      serviceAdvertiser.delegate = self
      serviceBrowser.delegate = self
      LOG.timed("peer type \(multiPeerServiceType) object reference to this object \"\(Self.CLASS_AND_DEVICE)\" set", Self.CLASS_AND_DEVICE)
   }
   
   private var started = false
   
   /**
    Starts advertising and browsing; further calls do nothing.
    Not done in init: the first use of the local network makes iOS ask for permission,
    which shall happen after the app has explained the feature, see WheelView.
    */
   public func start() {
      if started {
         return
      }
      started = true
      serviceAdvertiser.startAdvertisingPeer()
      LOG.timed("\(multiPeerServiceType) service advertiser started", Self.CLASS_AND_DEVICE)
      serviceBrowser.startBrowsingForPeers()
      LOG.timed("\(multiPeerServiceType) nearby browser started", Self.CLASS_AND_DEVICE)
      PeeringCheck.shared.start()
      keepSearching()
   }
   
   /**
    The browser reports a device once; after a change of the network, or when it never reported a device
    as lost, the invitations may have stopped for good (see MAX_REINVITATIONS). Starting the search
    anew makes the browser report all devices again, and the invitations start again.
    */
   public static let RESTART_SEARCH_INTERVAL: TimeInterval = 30
   /** only accessed on the main queue */
   private var lastSearchStart = Date()
   private let pathMonitor = NWPathMonitor()
   
   private func keepSearching() {
      lastSearchStart = Date()
      // while alone, search anew every 30 s
      Task { @MainActor in
         repeat {
            if self.session.connectedPeers.isEmpty
                  && Date().timeIntervalSince(self.lastSearchStart) > Self.RESTART_SEARCH_INTERVAL {
               self.restartSearch("nobody connected")
            }
         } while await Time.wait(UInt64(Time.NANOS_PER_SECOND * 5), Self.CLASS_AND_DEVICE)
      }
      NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                             object: nil, queue: .main) { [weak self] _ in
         self?.restartSearch("app in foreground")
      }
      // e.g. Wifi disconnected in the Control Center, or a Wifi network joined
      pathMonitor.pathUpdateHandler = { [weak self] _ in
         DispatchQueue.main.async {
            self?.restartSearch("network changed")
         }
      }
      pathMonitor.start(queue: DispatchQueue(label: "peering.path"))
   }
   
   /**
    Call on the main queue. Connections are kept; only finding devices starts anew.
    */
   private func restartSearch(_ reason: String) {
      // only while alone: connecting itself changes the network (direct Wifi), and a connected device
      // needs no new search; a change of the network is often reported several times in a row
      if !started || !session.connectedPeers.isEmpty || Date().timeIntervalSince(lastSearchStart) < 3 {
         return
      }
      lastSearchStart = Date()
      LOG.timed("searching anew: " + reason, Self.CLASS_AND_DEVICE)
      // New objects, not stop and start of the old ones: stopping ends the internal Bonjour search
      // only later on the main queue, and that crashed the app when the same browser had been started
      // again meanwhile (CFNetServiceBrowser, CFRunLoopSourceInvalidate). The old ones are kept a while,
      // so their late ending finds them still there.
      let OLD_BROWSER = serviceBrowser
      let OLD_ADVERTISER = serviceAdvertiser
      OLD_BROWSER.delegate = nil
      OLD_ADVERTISER.delegate = nil
      OLD_BROWSER.stopBrowsingForPeers()
      OLD_ADVERTISER.stopAdvertisingPeer()
      retiredSearches.append((OLD_BROWSER, OLD_ADVERTISER))
      DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
         self?.retiredSearches.removeFirst()
      }
      foundPeersLock.lock()
      foundPeers.removeAll()
      foundInstances.removeAll()
      reinvitations.removeAll()
      foundPeersLock.unlock()
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
         guard let self else { return }
         self.serviceAdvertiser = MCNearbyServiceAdvertiser(peer: self.myPeerId, discoveryInfo: Self.DISCOVERY_INFO,
                                                            serviceType: self.multiPeerServiceType)
         self.serviceBrowser = MCNearbyServiceBrowser(peer: self.myPeerId, serviceType: self.multiPeerServiceType)
         self.serviceAdvertiser.delegate = self
         self.serviceBrowser.delegate = self
         self.serviceAdvertiser.startAdvertisingPeer()
         self.serviceBrowser.startBrowsingForPeers()
      }
   }
   
   /** stopped browsers and advertisers, kept 30 s; only accessed on the main queue */
   private var retiredSearches: [(MCNearbyServiceBrowser, MCNearbyServiceAdvertiser)] = []
      
   /**
    Send radioStation to peer group if sending is activated.
    If send is allowed and has to be activated, set force = true.
    */
   public static func sendToPeer(_ radioStation: RadioStation, force: Bool = false) async {
      if instance == nil {
         return
      }
      if force {
         RadioHost.LOG.timed("peer send activated by sendToPeer force", Self.typeName)
         await stopSendReceivePeerActor.update(false)
      }
      var send = force
      if !force {
         send = await !MultiPeerSession.stopSendReceivePeerActor.get()
      }
      if send  {
         instance!.withReceivedLock { $0.update(radiostation: radioStation, date: Time.now()) }

         RadioHost.LOG.timed("peer send is active, sending " + radioStation.name, Self.typeName)
         var radioStation1 = radioStation
         radioStation1.origin = DEVICE_NAME + ": "
         instance!.send(radioStation: radioStation1)
      }
   }
   
   /**
    except: the peer the station came from; forwarding it back would only echo it,
    with an extra send sound here and receive sound there.
    */
   private func send(radioStation: RadioStation, except: MCPeerID? = nil) {
      LOG.timed("sending radio station \(radioStation.name) \(radioStation.url) \(radioStation.origin)", Self.CLASS_AND_DEVICE)
      
      send(request:
            MultiPeerSession.SENDTYPE_CURRENT_STATION // not backward compatible to 2.0 <= build 4
            + RadioStation.packedRadiostation(radioStation),
           except: except)
   }
   
   private func send(request: String, except: MCPeerID? = nil) {
      // session.connectedPeers, not the published copy: it is updated later on the main queue
      let RECEIVERS = session.connectedPeers.filter { $0 != except }
      LOG.timed("sending request \"\(request)\" to \(RECEIVERS.count) "
                + "peer member".sIfPlural(RECEIVERS.count),
                Self.CLASS_AND_DEVICE)
      
      if !RECEIVERS.isEmpty {
         for _ in 1...RECEIVERS.count {
            AudioServicesPlaySystemSound(MultiPeerSession.SOUND_SEND)
            Thread.sleep(forTimeInterval: 0.1)
         }
         do {
            try session.send(
               request.data(using: .utf8)!, toPeers: RECEIVERS, with: .reliable)
         } catch {
            LOG.timedError("Error for sending: \(String(describing: error))", Self.CLASS_AND_DEVICE)
         }
      }
   }
   
   /**
    Messages for singing together: no sound, they are part of one action.
    peers: nil for all connected devices.
    */
   /**
    See Relay: every 2 s to all connected devices, without sound.
    */
   public func sendRelayHello(_ text: String) {
      let RECEIVERS = session.connectedPeers
      if RECEIVERS.isEmpty {
         return
      }
      sendEach((MultiPeerSession.SENDTYPE_RELAY_HELLO + text).data(using: .utf8)!, to: RECEIVERS, "relay hello")
   }

   /**
    Sends to all peers at once; if that fails, to each peer alone. A failing send to several peers
    reaches none of them: a stale connection, e.g. of an earlier instance of the app on a device
    installed again, would otherwise cut off all devices.
    */
   private func sendEach(_ data: Data, to peers: [MCPeerID], _ what: String) {
      do {
         try session.send(data, toPeers: peers, with: .reliable)
         return
      } catch {
         if peers.count == 1 {
            LOG.timedError("Error for sending \(what) to \(peers[0].displayName): \(String(describing: error))", Self.CLASS_AND_DEVICE)
            return
         }
         LOG.timedError("Error for sending \(what) to \(peers.count) peers, sending to each: \(String(describing: error))",
                        Self.CLASS_AND_DEVICE)
      }
      for PEER in peers {
         do {
            try session.send(data, toPeers: [PEER], with: .reliable)
         } catch {
            LOG.timedError("Error for sending \(what) to \(PEER.displayName): \(String(describing: error))", Self.CLASS_AND_DEVICE)
         }
      }
   }
   
   /**
    Radio data passed on, see Relay; reliable, as the decoder needs the data complete and in order.
    */
   public func sendRelay(_ data: Data, to peers: [MCPeerID]) {
      let RECEIVERS = peers.filter { session.connectedPeers.contains($0) }
      if RECEIVERS.isEmpty {
         return
      }
      sendEach(data, to: RECEIVERS, "radio passed on")
   }
   
   /**
    Asking the clock of the source, see Relay; unreliable: a late answer is useless.
    */
   public func sendRelayTime(_ data: Data, to peer: MCPeerID) {
      if !session.connectedPeers.contains(peer) {
         return
      }
      try? session.send(data, toPeers: [peer], with: .unreliable)
   }

   /**
    Data of the app to all connected devices, e.g. probe data, see dataHandler. Returns the number of devices.
    */
   public func sendData(_ data: Data) -> Int {
      let RECEIVERS = session.connectedPeers
      if RECEIVERS.isEmpty {
         return 0
      }
      do {
         try session.send(data, toPeers: RECEIVERS, with: .reliable)
      } catch {
         LOG.timedError("Error for sending data: \(String(describing: error))", Self.CLASS_AND_DEVICE)
         return 0
      }
      return RECEIVERS.count
   }

   /**
    A message of the app, see handleMessages; no sound. peers: nil for all connected devices.
    */
   public func sendMessage(_ name: String, _ body: String, to peers: [MCPeerID]? = nil) {
      let RECEIVERS = peers ?? session.connectedPeers
      if RECEIVERS.isEmpty {
         return
      }
      do {
         try session.send((Self.SEND_TYPE_PREFIX + name + " " + body).data(using: .utf8)!,
                          toPeers: RECEIVERS, with: .reliable)
      } catch {
         LOG.timedError("Error for sending \(name) message: \(String(describing: error))", Self.CLASS_AND_DEVICE)
      }
   }

   /**
    Sends a file to all connected devices, e.g. a recording; name carries its data. Returns the number of devices.
    See resourceHandler.
    */
   public func sendResource(at url: URL, name: String) -> Int {
      let RECEIVERS = session.connectedPeers
      for PEER in RECEIVERS {
         session.sendResource(at: url, withName: name, toPeer: PEER) { [LOG] error in
            if let error {
               LOG.timedError("file not sent to \(PEER.displayName): \(error)", Self.CLASS_AND_DEVICE)
            }
         }
      }
      if !RECEIVERS.isEmpty {
         AudioServicesPlaySystemSound(MultiPeerSession.SOUND_SEND)
      }
      return RECEIVERS.count
   }

   deinit {
      serviceAdvertiser.stopAdvertisingPeer()
      serviceBrowser.stopBrowsingForPeers()
   }
}

// receive invitations, request for current radio station
extension MultiPeerSession: MCNearbyServiceAdvertiserDelegate {
   public func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
      LOG.timedError("ServiceAdvertiser didNotStartAdvertisingPeer: \(String(describing: error))", Self.CLASS_AND_DEVICE)
   }
   
   /**
    invitation
    TODO:
    Ralf Ebert:
    "Also, this code accepts all incoming connections automatically.
    This would be like a public chat and you need to be very careful to check and sanitize any data you receive over the network as you cannot trust the peers.
    To keep sessions private the user should be notified and asked to confirm incoming connections.
    This can be implemented using the MCAdvertiserAssistant class."
    */
   public func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
      LOG.timed("received invitation from peer \(peerID)", Self.CLASS_AND_DEVICE)
      invitationsReceivedLock.lock()
      invitationsReceived[peerID] = Date()
      invitationsReceivedLock.unlock()
      invitationHandler(true, session)

      // look for current station in the invitation
      if context != nil {
         if let RECEIVED_STRING = String(data: context!, encoding: .utf8) {
            LOG.timed("received " + RECEIVED_STRING, Self.CLASS_AND_DEVICE)
            if RECEIVED_STRING.starts(with: Self.SENDTYPE_CURRENT_STATION) {
               // radio station is included, the sending device is already playing, maybe as part of the peer
               // because users of starting devices are not as fast to set a radio station before inviting.
               let RADIO_STATION_STRING: String = RECEIVED_STRING.subString(Self.SENDTYPE_CURRENT_STATION.count)
               LOG.timed("extracted " + RADIO_STATION_STRING, Self.CLASS_AND_DEVICE)
               registerRadioStation(RECEIVED_STRING: RADIO_STATION_STRING, peerID: peerID, forward: false)
            }
         } else {
            LOG.timedError("received no string data", Self.CLASS_AND_DEVICE)
         }
      }
   }
   
   /**
    PRE: stopSendReceivePeerActor set false
    */
   public func requestForCurrentRadioStation() {
      send(request: MultiPeerSession.SENDTYPE_REQUEST_CURRENT_STATION)
   }
   
}

extension MultiPeerSession: MCNearbyServiceBrowserDelegate {
   public func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
      LOG.timedError("ServiceBrowser didNotStartBrowsingForPeers: \(String(describing: error))", Self.CLASS_AND_DEVICE)
   }
   
   public func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
      LOG.timed("ServiceBrowser found peer \(peerID), inviting", Self.CLASS_AND_DEVICE)
      if info != nil {
         for s in info! {
            LOG.timed("discovery info: " + s.value, Self.CLASS_AND_DEVICE)
         }
      } else {
         LOG.timed("no discovery info", Self.CLASS_AND_DEVICE)
      }
      
      foundPeersLock.lock()
      if let SHARED_DEVICE = info?[Self.DISCOVERY_SHARED_DEVICE_KEY] {
         sharedDevices[peerID] = SHARED_DEVICE
      }
      if let DEVICE = info?[Self.DISCOVERY_DEVICE_KEY],
         let LAUNCH = info?[Self.DISCOVERY_LAUNCH_KEY].flatMap(Double.init) {
         // the same device found before: only the instance of the latest start is the current one
         let SAME_DEVICE = foundInstances.filter { $0.value.device == DEVICE }
         if SAME_DEVICE.contains(where: { $0.value.launch > LAUNCH }) {
            foundPeersLock.unlock()
            LOG.timed("\(peerID) is an old instance of a device found already, ignored", Self.CLASS_AND_DEVICE)
            return
         }
         for OLD in SAME_DEVICE.keys where OLD != peerID {
            foundPeers.remove(OLD)
            foundInstances[OLD] = nil
            // sharedDevices[OLD] is kept: the old instance may stay connected for a while and is then
            // counted as the device it runs on, not as one more device
            reinvitations[OLD] = nil
            LOG.timed("\(OLD) is an old instance of \(peerID.displayName), forgotten", Self.CLASS_AND_DEVICE)
         }
         foundInstances[peerID] = (DEVICE, LAUNCH)
      }
      foundPeers.insert(peerID)
      reinvitations[peerID] = 0
      foundPeersLock.unlock()
      
      invite(peerID)
   }
   
   public func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
      LOG.timed("ServiceBrowser lost peer: \(peerID)", Self.CLASS_AND_DEVICE)
      foundPeersLock.lock()
      foundPeers.remove(peerID)
      foundInstances[peerID] = nil
      reinvitations[peerID] = nil
      foundPeersLock.unlock()
   }
   
   /**
    Both devices browse and find each other. If both invite, the two invitations cross,
    and the connection hangs until the invitation times out after 10 s.
    So only the device with the greater name invites; with equal names both do, as before.
    A device running version 2.2 or earlier always invites; see invite() for that case.
    */
   private func shallInvite(_ peerID: MCPeerID) -> Bool {
      return myPeerId.displayName >= peerID.displayName
   }
   
   /**
    Invites the peer, with the current station in the context.
    TODO: ask the user about invitation of this peer (on the peered device the user will be asked by iOS)
    */
   private func invite(_ peerID: MCPeerID) {
      if !shallInvite(peerID) {
         LOG.timed("waiting for the invitation of \(peerID.displayName)", Self.CLASS_AND_DEVICE)
         return
      }
      // wait whether the peer invites by itself, as version 2.2 and earlier do
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.INVITE_DELAY) { [weak self] in
         guard let self = self else {
            return
         }
         if self.session.connectedPeers.contains(peerID) {
            self.LOG.timed("already connected to \(peerID.displayName), no invitation", Self.CLASS_AND_DEVICE)
            return
         }
         self.invitationsReceivedLock.lock()
         let LAST_INVITATION = self.invitationsReceived[peerID]
         self.invitationsReceivedLock.unlock()
         if let LAST_INVITATION, Date().timeIntervalSince(LAST_INVITATION) < Self.RECENT_INVITATION {
            self.LOG.timed("invited by \(peerID.displayName), no invitation", Self.CLASS_AND_DEVICE)
            return
         }
         self.sendInvitation(peerID)
      }
   }
   
   private func sendInvitation(_ peerID: MCPeerID) {
      Task {
         let RADIO_STATION = await RadioControl.selectedRadioStationActor.get()
         var context : Data?
         if RADIO_STATION == nil {
            context = nil
         } else if await Self.stopSendReceivePeerActor.get() {
            context = nil
         } else {
            // origin as in sendToPeer, so the receiver shows where the station comes from
            var radioStation = RADIO_STATION!
            radioStation.origin = Self.DEVICE_NAME + ": "
            context = (Self.SENDTYPE_CURRENT_STATION + RadioStation.packedRadiostation(radioStation)).data(using: .utf8)
         }
         let CONTEXT = context
         // on the main queue, where the browser may be replaced; a peer found by a replaced browser
         // is no longer in foundPeers and is not invited
         DispatchQueue.main.async {
            self.foundPeersLock.lock()
            let STILL_FOUND = self.foundPeers.contains(peerID)
            self.foundPeersLock.unlock()
            if !STILL_FOUND {
               self.LOG.timed("\(peerID.displayName) found by a former search, not invited", Self.CLASS_AND_DEVICE)
               return
            }
            self.LOG.timed("inviting \(peerID.displayName)", Self.CLASS_AND_DEVICE)
            self.serviceBrowser.invitePeer(
               peerID,
               to: self.session,
               withContext: CONTEXT,
               timeout: 10)
         }
      }
   }
   
}

/**
 Receive
 */
extension MultiPeerSession: MCSessionDelegate {
   
   public func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
      LOG.timed("peer \(peerID) didChangeState: \(state.rawValue) (0 not connected, 1 connecting, 2 connected)", Self.CLASS_AND_DEVICE)
      Self.stateHandler?(peerID.displayName, state.rawValue)
      
      if state == .connected {
         foundPeersLock.lock()
         reinvitations[peerID] = 0
         foundPeersLock.unlock()
         // here and not for a received invitation: since only one device invites, both shall hear it;
         // on the main queue: this callback comes on an internal queue of MultipeerConnectivity
         DispatchQueue.main.async {
            AudioServicesPlaySystemSound(MultiPeerSession.SOUND_CONNECTED)
         }
      }

      // connection lost while the peer is still nearby: invite again after a short pause
      if state == .notConnected {
         // a received invitation has failed now and must not prevent our own one
         invitationsReceivedLock.lock()
         invitationsReceived[peerID] = nil
         invitationsReceivedLock.unlock()

         foundPeersLock.lock()
         let STILL_FOUND = foundPeers.contains(peerID)
         let REINVITATIONS = (reinvitations[peerID] ?? 0) + 1
         reinvitations[peerID] = REINVITATIONS
         foundPeersLock.unlock()
         if STILL_FOUND && shallInvite(peerID) && REINVITATIONS > Self.MAX_REINVITATIONS {
            LOG.timed("\(peerID.displayName) not reached \(Self.MAX_REINVITATIONS) times, no more invitations until found again", Self.CLASS_AND_DEVICE)
         } else if STILL_FOUND && shallInvite(peerID) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.REINVITE_DELAY) { [weak self] in
               guard let self = self, !self.session.connectedPeers.contains(peerID) else {
                  return
               }
               self.LOG.timed("connection to \(peerID.displayName) lost, inviting again", Self.CLASS_AND_DEVICE)
               self.invite(peerID)
            }
         }
      }

      DispatchQueue.main.async {
         self.connectedPeers = session.connectedPeers
      }
   }

   public func deletePreviouslyReceivedRadioStation() async {
      withReceivedLock { $0.radiostation = nil }
   }

   /**
    forward: Set this in the case of receiving a radio station which was currently set to the new station.
          This is required to forward the radio station to peer group members not directly connected to origin.
    */
   fileprivate func registerRadioStation(
      RECEIVED_STRING: String,
      peerID: MCPeerID,
      forward: Bool
   ) {
      // must be a radio station - but any nearby device may send anything

      let RADIO_STATION : RadioStation
      do {
         RADIO_STATION = try RadioStation.unpackedRadiostation(RECEIVED_STRING)
      } catch let ERROR as RadioStation.InvalidRadioStation {
         LOG.timedError("rejected radio station from \(peerID.displayName): " + ERROR.reason, Self.CLASS_AND_DEVICE)
         RejectedRadioStations.shared.add(source: peerID.displayName, reason: ERROR.reason, data: RECEIVED_STRING)
         return
      } catch {
         LOG.timedError("rejected radio station from \(peerID.displayName): " + error.localizedDescription, Self.CLASS_AND_DEVICE)
         return
      }

      // a nearby device running an earlier version may still offer a removed station
      if RadioStation.isRetired(RADIO_STATION) {
         LOG.timed("ignored retired radio station \(RADIO_STATION.name) from \(peerID.displayName)", Self.CLASS_AND_DEVICE)
         RejectedRadioStations.shared.addNotice(
            L("%@ offered \"%@\", which is no longer offered by its provider. It was ignored.",
              peerID.displayName, RADIO_STATION.name))
         return
      }
      
      // check and register in one step, so the same station received twice is processed once
      let IS_NEW: Bool = withReceivedLock { received in
         if received.getRadioStation() == nil
               || received.getRadioStation()!.name != RADIO_STATION.name {
            received.update(radiostation: RADIO_STATION, date: Time.now())
            return true
         }
         return false
      }
      if !IS_NEW {
         return
      }

      Task {
         // send the received to peer members without connections to the previous sender(s)
         await WheelView.peerSetsNewRadioStation(RADIO_STATION)
         if forward {
            send(radioStation: RADIO_STATION, except: peerID)
         }
      }
   }
   
   /**
    Receive data.
    */
   public func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
      // radio passed on: many packets a second, no logging, no sound
      if data.starts(with: Relay.PREFIX_BYTES) {
         Relay.receivedPacket(data, from: peerID)
         return
      }
      // the clock: answered at once, so the time is exact
      if data.starts(with: Relay.TIME_PREFIX_BYTES) {
         if let ANSWER = Relay.receivedTime(data, from: peerID) {
            try? session.send(ANSWER, toPeers: [peerID], with: .unreliable)
         }
         return
      }
      if data.starts(with: Self.RELAY_HELLO_BYTES) {
         Relay.receivedHello(String(decoding: data.dropFirst(Self.RELAY_HELLO_BYTES.count), as: UTF8.self), from: peerID)
         return
      }
      // data of the app, e.g. probe data: no logging of its content, no sound
      if let HANDLER = Self.dataHandler, HANDLER(data, peerID) {
         return
      }
      LOG.timed("received \(data.count) bytes from " + peerID.displayName, Self.CLASS_AND_DEVICE)

      if let RECEIVED_STRING = String(data: data, encoding: .utf8) {
         LOG.timed("= string \(RECEIVED_STRING)", Self.CLASS_AND_DEVICE)
         
         for (PREFIX, HANDLER) in Self.messageHandlers where RECEIVED_STRING.starts(with: PREFIX) {
            HANDLER(RECEIVED_STRING.subString(previousStartString: PREFIX), peerID)
            return // no sound: these messages are part of one action
         }
         
         if RECEIVED_STRING.starts(with: MultiPeerSession.SENDTYPE_REQUEST_CURRENT_STATION){
            // look for the current station if we are part of the peer group
            Task {
               if await MultiPeerSession.stopSendReceivePeerActor.get() {
                  // not part of peer group
                  return
               }
               
               // part of the peer group: send the radio station
               // not implemented: if the answer is not yet sent by anybody else
               if let PREVIOUS = withReceivedLock({ $0.radiostation }) {
                  send(radioStation: PREVIOUS)
               }
            }
            
         } else if RECEIVED_STRING.starts(with: MultiPeerSession.SENDTYPE_CURRENT_STATION) {
            
            registerRadioStation(
               RECEIVED_STRING: RECEIVED_STRING.subString(previousStartString: MultiPeerSession.SENDTYPE_CURRENT_STATION),
               peerID: peerID,
               forward: true)
            
         }
         
      } else {
         LOG.timedError("received no string data", Self.CLASS_AND_DEVICE)
      }

      // if you want to hear the difference between send and receive: Thread.sleep(forTimeInterval: 0.3)
      AudioServicesPlaySystemSound(MultiPeerSession.SOUND_RECEIVE)
   }
   
   /**
    Accepts the peer's certificate during the connection handshake.
    Without an explicit answer, connections were seen hanging in "connecting" until the invitation timed out after 10 s,
    several times before one succeeded. The session uses no encryption, so there is nothing to check here.
    */
   public func session(_ session: MCSession, didReceiveCertificate certificate: [Any]?, fromPeer peerID: MCPeerID, certificateHandler: @escaping (Bool) -> Void) {
      LOG.timed("certificate of \(peerID.displayName) accepted", Self.CLASS_AND_DEVICE)
      certificateHandler(true)
   }
   
   public func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {
      LOG.timedError("Receiving streams is not supported", Self.CLASS_AND_DEVICE)
   }
   
   /**
    Resources are files of the app, e.g. recordings, see resourceHandler.
    */
   public func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {
      LOG.timed("receiving a file from \(peerID.displayName)", Self.CLASS_AND_DEVICE)
   }
   
   public func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
      guard error == nil, let localURL else {
         LOG.timedError("file from \(peerID.displayName) not received: \(String(describing: error))", Self.CLASS_AND_DEVICE)
         return
      }
      guard Self.resourceHandler != nil else {
         LOG.timed("file from \(peerID.displayName) ignored: no handler", Self.CLASS_AND_DEVICE)
         return
      }
      // the file is removed when this function returns
      let COPY = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
      do {
         try FileManager.default.moveItem(at: localURL, to: COPY)
      } catch {
         LOG.timedError("received file not kept: \(error)", Self.CLASS_AND_DEVICE)
         return
      }
      let DEVICE = peerID.displayName
      Task { @MainActor in
         Self.resourceHandler?(COPY, resourceName, DEVICE)
      }
      AudioServicesPlaySystemSound(MultiPeerSession.SOUND_RECEIVE)
   }
}


/**
 Why this device is not connected, for the "?" beside "not connected to other devices".
 iOS has no question for these; the answers are found indirectly.
 */
public final class PeeringCheck: Describable {

   public static let shared = PeeringCheck()

   public enum Reason {
      case localNetworkDenied
      case wifiOff
      case nobodyFound
   }

   /** only accessed on the main queue */
   private var localNetworkDenied = false
   private var browser: NWBrowser?
   private var started = false

   /**
    After the peering has started: before, iOS has not yet asked for the local network.
    */
   public func start() {
      DispatchQueue.main.async {
         if self.started {
            return
         }
         self.started = true
         self.browse()
         // the permission may have been changed in the settings meanwhile
         NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                object: nil, queue: .main) { _ in
            self.browse()
         }
      }
   }

   /**
    A Bonjour search of the own service: without permission for the local network it fails with
    "policy denied", which is the only way to learn about the permission.
    */
   private func browse() {
      browser?.cancel()
      let PARAMETERS = NWParameters()
      PARAMETERS.includePeerToPeer = true
      let BROWSER = NWBrowser(for: .bonjour(type: "_bottlepetrollmp._tcp", domain: nil), using: PARAMETERS)
      BROWSER.stateUpdateHandler = { [weak self] state in
         switch state {
         case .ready:
            self?.localNetworkDenied = false
         case .waiting(let error), .failed(let error):
            if case .dns(let CODE) = error, CODE == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
               self?.localNetworkDenied = true
            }
         default:
            break
         }
      }
      BROWSER.start(queue: .main)
      browser = BROWSER
   }

   /**
    Wifi switched off in the settings, not only disconnected in the Control Center:
    then also the interface for direct Wifi between devices (awdl0) is down.
    Not documented by Apple; if the interface is not found, Wifi is taken as switched on.
    */
   public static func wifiSwitchedOn() -> Bool {
      var list: UnsafeMutablePointer<ifaddrs>?
      guard getifaddrs(&list) == 0, let FIRST = list else {
         return true
      }
      defer { freeifaddrs(list) }
      var entry: UnsafeMutablePointer<ifaddrs>? = FIRST
      while let ENTRY = entry {
         if String(cString: ENTRY.pointee.ifa_name) == "awdl0" {
            return (Int32(ENTRY.pointee.ifa_flags) & IFF_UP) != 0
         }
         entry = ENTRY.pointee.ifa_next
      }
      return true
   }

   /**
    Call on the main queue.
    */
   public func reason() -> Reason {
      if localNetworkDenied {
         return .localNetworkDenied
      }
      if !Self.wifiSwitchedOn() {
         return .wifiOff
      }
      return .nobodyFound
   }

   public static func text(_ reason: Reason) -> String {
      switch reason {
      case .localNetworkDenied:
         // the iPad app on a Mac: macOS lists only apps added by hand, its settings look different
         if ProcessInfo.processInfo.isiOSAppOnMac {
            return L("%@ may not use the local network, so it cannot connect to other devices.\n\n"
               + "Allow it in System Settings › Privacy & Security › Local Network. "
               + "If %@ is not in the list, add it first with \"+\" and choose it in the dialog, "
               + "e.g. in Applications. Then switch it on. If the devices still do not connect, "
               + "quit the app and start it again.", RadioHost.APP_NAME, RadioHost.APP_NAME)
         }
         return L("%@ may not use the local network, so it cannot connect to other devices.\n\n"
            + "Allow it in Settings › Apps › %@ › Local Network.", RadioHost.APP_NAME, RadioHost.APP_NAME)
      case .wifiOff:
         if ProcessInfo.processInfo.isiOSAppOnMac {
            return L("Wi-Fi is switched off, so this Mac cannot connect to other devices.\n\n"
               + "Switch it on in System Settings › Wi-Fi. If you do not want to use a Wi-Fi network, "
               + "e.g. one with a login page, disconnect it instead: hold the Option key, click the Wi-Fi icon "
               + "in the menu bar and choose \"Disconnect\". The devices then connect directly.")
         }
         return L("Wifi is switched off, so this device cannot connect to other devices.\n\n"
            + "Switch it on in Settings › Wifi. If you do not want to use a Wifi network, "
            + "e.g. one with a login page, disconnect it in the Control Center instead: "
            + "the devices then connect directly.")
      case .nobodyFound:
         return L("No other device running %@ was found nearby. "
            + "On the other devices the app must be open and \"I understand\" tapped. "
            + "Establishing the connection may require 1 minute.\n\n"
            + "Public Wifi networks with a login page, e.g. in hotels or trains, often keep devices "
            + "from finding each other: see \"important\" section \"Playing together\" part \"Troubleshooting\".",
                  L(RadioHost.PEER_APPS))
      }
   }
}


/**
 Shared across the queues of MultipeerConnectivity and the main queue: its shared data are guarded
 by the locks above, the browser and advertiser are only replaced on the main queue.
 */
extension MultiPeerSession: @unchecked Sendable {}

#endif
