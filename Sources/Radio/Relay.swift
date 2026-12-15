//
//  Relay.swift
//  Bottle Petrol Lamp
//
//  Passing the radio on: when devices play together, one of them loads the stream from the internet
//  and passes it on to the others over the peer connection. Only that device uses internet,
//  and all hear the same, also the same commercials.
//
//  Which device loads: every device playing together tells the others every 2 s ("hello")
//  which station it plays and how well it can load: real Wifi first (not a hotspot, not cellular),
//  else the highest mobile limit; with equal values the device id decides. All devices compute
//  the same choice from the same hellos, so no negotiation is needed.
//
//  Fallback: a listening device that receives nothing for 3 s plays its own stream again, as before.
//  Stations sent as playlist or in an unknown format are not passed on; then each device plays its own.
//
//  The device loading also plays what it passes on, through the same decoder as the listeners.
//
//  Playing at the same time: the source gives every packet of audio frames the time it is to be heard,
//  in its own clock. Each listener learns the difference of its clock to that of the source by asking
//  the time again and again (like NTP: the answer with the shortest way counts), and plays every packet
//  at that time in its own clock, the delay of its loudspeaker or headphones included.
//  The player corrects deviations over 20 ms by a short gap or by skipping some milliseconds.
//

#if os(iOS)
import Foundation
import AVFoundation
import AudioToolbox
import MediaPlayer
import MultipeerConnectivity
import Network
import SwiftUI
import Libs


@MainActor
public final class Relay: ObservableObject, Describable {

   public static let shared = Relay()

   /** for the line below "connected with …"; empty when not passing on */
   @Published public private(set) var statusText = ""

   /**
    The radio can play: this device is in a real Wifi network (not a hotspot), or a connected device can load
    the radio and pass it on, or the radio plays. Updated every second.
    */
   @Published public private(set) var radioPossible = false

   public enum Role: Equatable {
      case none
      case source
      case listener(String) // device id of the source
   }
   private(set) var role: Role = .none

   public static let HELLO_INTERVAL: TimeInterval = 2
   public static let HELLO_EXPIRY: TimeInterval = 6
   public static let FALLBACK_AFTER: TimeInterval = 3
   /** the first data needs longer: the source must hear our hello, load and start sending */
   public static let FIRST_DATA_WITHIN: TimeInterval = 6
   /** after a fallback the listener tries the source again after this time */
   public static let RETRY_AFTER: TimeInterval = 30

   /** devices with another version of passing on do not understand each other: their hellos are ignored */
   public nonisolated static let PROTOCOL = 2

   /** the source plays a new stream or after a gap this much later than it arrives */
   public static let START_DELAY: Double = 1.5
   /** less time left until a packet is to be heard: the stream came too late, the time line is moved */
   public static let MIN_LEAD: Double = 0.5

   private struct Hello: Codable {
      /** see PROTOCOL; hellos of earlier versions lack it and are not decoded */
      var protocolVersion: Int
      var device: String
      var name: String
      /** station played together, "" if none or solo */
      var url: String
      /** how well the device can load: see score() */
      var score: Int
      /** false if the station of url can not be passed on */
      var relayable: Bool
      /** device id of the source this device listens to, "" if none */
      var listensTo: String
      /** the device the app runs on, see RadioHost.SHARED_DEVICE_ID; nil from versions up to 2.5.1 */
      var shared: String? = nil
   }
   private var hellos: [String: (hello: Hello, peer: MCPeerID, time: Date)] = [:]
   private var lastHelloSent = Date.distantPast

   /** station playing; nil when the radio is off */
   private var station: RadioStation?
   /** stations found not to be passable, by url */
   private var notRelayableSince = [String: Date]()
   /** a station found not passable is tried again after this time */
   public static let NOT_RELAYABLE_FOR: TimeInterval = 600
   /** the stream of the source broke off: loaded again, but not more often than this within a minute */
   public static let SOURCE_RESTARTS_PER_MINUTE = 3
   private var sourceFailures: [Date] = []

   /**
    This device failed to load the station again and again, e.g. with a weak mobile signal: for a while
    it does not offer to load it (score 0), but it may still listen to another device loading it.
    Unlike a station not passable, which concerns all devices.
    */
   private var loadFailedSince = [String: Date]()

   private func isLoadFailed(_ url: String) -> Bool {
      guard let SINCE = loadFailedSince[url] else {
         return false
      }
      return Date().timeIntervalSince(SINCE) < Self.NOT_RELAYABLE_FOR
   }

   /** the score for this station: 0 while loading it failed here */
   private func score(for url: String) async -> Int {
      isLoadFailed(url) ? 0 : await score()
   }

   private func isNotRelayable(_ url: String) -> Bool {
      guard let SINCE = notRelayableSince[url] else {
         return false
      }
      return Date().timeIntervalSince(SINCE) < Self.NOT_RELAYABLE_FOR
   }

   private var source: RelaySource?
   /**
    The source keeps the latest data it loaded: a listener joining gets first what the source is
    still to play, so both play the same at the same time. The server of the station sends a lot at
    once at the start, so the source plays some seconds behind what arrives.
    */
   private var history: [(target: Double, packet: Data)] = []
   private var historyBytes = 0
   public static let HISTORY_MAX_BYTES = 512 * 1024
   /** listeners who got the history already */
   private var servedListeners = Set<MCPeerID>()
   private var player: RelayPlayer?
   /** the source: finds the frames in the stream */
   private var parser: FrameParser?
   /** the source: time at which the next frames are to be heard, in its clock; nil before the first */
   private var nextTarget: Double?
   /** the listener: packets arrived before the clock is known */
   private var pending: [RelayFrames] = []
   /** the listener: the difference to the clock of the source */
   public nonisolated static let clock = RelayClock()
   private var roleSince = Date()
   private var lastAudio = Date.distantPast
   /** listening failed: playing the own stream until the role changes or RETRY_AFTER has passed */
   private var fallback = false
   private var fallbackSince = Date.distantPast
   /** the relay player is audible, the own player of RadioControl paused */
   private var relayAudible = false
   /** sound switched off on the lock screen; loading and sending go on */
   private var muted = false

   private let pathMonitor = NWPathMonitor()
   private var onRealWifi = false

   private init() {
      pathMonitor.pathUpdateHandler = { path in
         // a personal hotspot counts as expensive, like cellular
         let WIFI = path.status == .satisfied && path.usesInterfaceType(.wifi) && !path.isExpensive
         Task { @MainActor in
            Relay.shared.onRealWifi = WIFI
         }
      }
      pathMonitor.start(queue: DispatchQueue(label: "relay.path"))
      Task {
         repeat {
            await tick()
         } while await Time.wait(UInt64(Time.NANOS_PER_SECOND), Self.typeName)
      }
   }

   // MARK: calls by RadioControl

   public func radioStarted(_ radioStation: RadioStation) {
      muted = false
      if station?.url != radioStation.url {
         changeRole(to: .none)
      }
      station = radioStation
   }

   public func radioStopped() {
      station = nil
      muted = false
      changeRole(to: .none)
   }

   /**
    This device may not load the station itself (no Wifi, mobile limit "none" or no cellular),
    but a connected device passes it on: then the own player is not started at all,
    which would use mobile data and be stopped at once by the mobile limit.
    */
   public func waitsForRelay(_ url: String) async -> Bool {
      let SOLO = await MultiPeerSession.stopSendReceivePeerActor.get()
      let SCORE = await score(for: url)
      if SOLO || SCORE > 0 {
         return false
      }
      return hellos.values.contains { $0.hello.url == url && $0.hello.score > 0 && $0.hello.relayable }
   }

   /** for the probe */
   private var lastOwnScore = 0
   private var lastSolo = false

   /**
    Why the radio is not passed on, in plain words, for the "?" beside "connected with …".
    */
   public func explanation() -> String {
      guard let URL_STRING = station?.url else {
         return L("The radio of this device is off.")
      }
      if lastSolo {
         return L("This device plays solo: it plays its own station and does not take part.")
      }
      let SAME_STATION = hellos.values.filter { $0.hello.url == URL_STRING }
      if SAME_STATION.isEmpty {
         return L("No connected device plays the same station, or its radio is off.")
      }
      if let NOT_PASSABLE = SAME_STATION.first(where: { !$0.hello.relayable }) {
         return L("The station of %@ cannot be passed on just now, "
            + "e.g. because its stream broke off again and again. Each device plays the station itself.", NOT_PASSABLE.hello.name)
      }
      if isNotRelayable(URL_STRING) {
         return L("This station cannot be passed on just now, e.g. because its stream broke off again and again. "
            + "Each device plays the station itself.")
      }
      if isLoadFailed(URL_STRING) && !SAME_STATION.contains(where: { $0.hello.score > 0 }) {
         return L("The stream broke off on this device again and again, and no other device can load it. "
            + "This device plays the station itself.")
      }
      if lastOwnScore == 0 && !SAME_STATION.contains(where: { $0.hello.score > 0 }) {
         if !RadioHost.ALLOWS_CELLULAR {
            return L("No device can load the radio: none is in a Wifi network (a hotspot does not count).")
         }
         return L("No device can load the radio: none is in a Wifi network, "
            + "and the mobile limit is \"%@\" or there is no mobile data.", Cellular.MOBILE_LIMIT_NONE)
      }
      if case .listener = role, fallback {
         return L("Nothing arrived from the device passing the radio on. "
            + "This device plays the station itself and tries again in half a minute.")
      }
      return L("Passing the radio on is starting; this takes a few seconds.")
   }

   /**
    The state of passing on, for the peer probe (debug builds): where it hangs, without Xcode.
    */
   public func diagnosis() -> [String] {
      let NOW = Date()
      func short(_ url: String) -> String {
         url.isEmpty ? "-" : String(url.replacingOccurrences(of: "https://", with: "").prefix(32))
      }
      func name(_ device: String) -> String {
         device == RadioHost.DEVICE_ID ? "this device" : (hellos[device]?.hello.name ?? String(device.prefix(8)))
      }
      var roleText = "none"
      switch role {
      case .source: roleText = "source"
      case .listener(let SOURCE): roleText = "listener of " + name(SOURCE)
      case .none: break
      }
      var lines = [
         "role: " + roleText + (fallback ? ", fallback to own stream" : "") + (relayAudible ? ", audible" : "")
            + (muted ? ", muted" : ""),
         "real Wifi: \(onRealWifi), score \(lastOwnScore), station " + short(station?.url ?? ""),
         "last data: " + (lastAudio == .distantPast ? "never" : "\(Int(NOW.timeIntervalSince(lastAudio))) s ago")
            + (isNotRelayable(station?.url ?? "") ? ", station not passable" : "")
            + (isLoadFailed(station?.url ?? "") ? ", loading failed here" : "")
      ]
      if case .listener = role {
         lines.append(Self.clock.text())
      }
      if let PLAYER = player {
         lines.append(PLAYER.text())
      }
      for (DEVICE, ENTRY) in hellos.sorted(by: { $0.value.hello.name < $1.value.hello.name }) {
         let H = ENTRY.hello
         lines.append(H.name + ": station " + short(H.url) + ", score \(H.score)"
                      + (H.relayable ? "" : ", not passable")
                      + (H.listensTo.isEmpty ? "" : ", listens to " + name(H.listensTo))
                      + ", hello \(Int(NOW.timeIntervalSince(ENTRY.time))) s ago"
                      + (DEVICE == RadioHost.DEVICE_ID ? " (?)" : ""))
      }
      if hellos.isEmpty {
         lines.append("no hellos from other devices")
      }
      return lines
   }

   // MARK: every second

   private func tick() async {
      RadioHost.notePlaying(!(await RadioControl.stopRadioActor.get()))
      let SOLO = await MultiPeerSession.stopSendReceivePeerActor.get()
      lastSolo = SOLO
      let ACTIVE = station != nil && !SOLO && MultiPeerSession.instance?.connectedPeerNames().isEmpty == false

      let NOW = Date()
      hellos = hellos.filter { NOW.timeIntervalSince($0.value.time) < Self.HELLO_EXPIRY }

      changeRole(to: ACTIVE ? await chooseRole() : .none)

      // a listener receiving nothing plays its own stream again, and tries again later
      if case .listener(let SOURCE) = role {
         if !fallback, let PEER = hellos[SOURCE]?.peer {
            askTime(PEER)
         }
         let WAITING = lastAudio == .distantPast
            ? NOW.timeIntervalSince(roleSince) > Self.FIRST_DATA_WITHIN
            : NOW.timeIntervalSince(lastAudio) > Self.FALLBACK_AFTER
         if !fallback && WAITING {
            RadioHost.LOG.timed("nothing received from the source, playing own stream", Self.typeName)
            fallback = true
            fallbackSince = NOW
            // the silent relay player keeps a locked device awake until the own player plays
            let OLD_PLAYER = player
            player = nil
            relayAudible = false
            RadioControl.instance.resumePlayer(whenPlaying: { OLD_PLAYER?.stop() })
            lastHelloSent = .distantPast // tell the source at once to stop sending
         } else if fallback && NOW.timeIntervalSince(fallbackSince) > Self.RETRY_AFTER {
            RadioHost.LOG.timed("trying the source again", Self.typeName)
            fallback = false
            roleSince = NOW
            lastAudio = .distantPast
            lastHelloSent = .distantPast
         }
      }

      // after the role is decided, so a change reaches the others at once
      if NOW.timeIntervalSince(lastHelloSent) >= Self.HELLO_INTERVAL {
         lastHelloSent = NOW
         await sendHello(active: ACTIVE)
      }

      updateStatusText()

      let OWN_SCORE = await score()
      let POSSIBLE = station != nil || OWN_SCORE > 0 || hellos.values.contains { $0.hello.score > 0 }
      if radioPossible != POSSIBLE {
         radioPossible = POSSIBLE
      }
   }

   /**
    Higher is better: real Wifi above everything, else the index of the mobile limit; 0: can not load.
    */
   private func score() async -> Int {
      if onRealWifi {
         return 1000
      }
      if !Device.HAS_CELLULAR || !RadioHost.ALLOWS_CELLULAR {
         return 0
      }
      let LIMIT = await WheelView.selectedMobileLimitActor.get()
      return Cellular.MOBILE_LIMITS.firstIndex(of: LIMIT) ?? 0
   }

   private func sendHello(active: Bool) async {
      var listensTo = ""
      if case .listener(let SOURCE) = role, !fallback {
         listensTo = SOURCE
      }
      let URL_STRING = active ? (station?.url ?? "") : ""
      let HELLO = Hello(protocolVersion: Self.PROTOCOL,
                        device: RadioHost.DEVICE_ID,
                        name: MultiPeerSession.DEVICE_NAME,
                        url: URL_STRING,
                        score: await score(for: URL_STRING),
                        relayable: !isNotRelayable(URL_STRING),
                        listensTo: listensTo,
                        shared: RadioHost.SHARED_DEVICE_ID)
      guard let DATA = try? JSONEncoder().encode(HELLO), let TEXT = String(data: DATA, encoding: .utf8) else {
         return
      }
      MultiPeerSession.instance?.sendRelayHello(TEXT)
   }

   /**
    The best device among this one and all playing the same station: the same choice on all devices.
    */
   private func chooseRole() async -> Role {
      guard let URL_STRING = station?.url, !isNotRelayable(URL_STRING) else {
         return .none
      }
      // A connection may work in one direction only: this device hears the hellos of a device, but that one
      // does not hear its hellos and never sends to it. So only a device this device can send to is listened
      // to directly; else a connected device listening to it passes the radio on, see passOn.
      let REACHABLE = Set(MultiPeerSession.instance?.reachablePeers() ?? [])
      let RELAYS = hellos.values.filter {
         REACHABLE.contains($0.peer) && $0.hello.url == URL_STRING
            && !$0.hello.listensTo.isEmpty && $0.hello.listensTo != RadioHost.DEVICE_ID
      }
      var candidates: [(device: String, score: Int)] = []
      let OWN_SCORE = await score(for: URL_STRING)
      lastOwnScore = OWN_SCORE
      if OWN_SCORE > 0 {
         candidates.append((RadioHost.DEVICE_ID, OWN_SCORE))
      }
      for (DEVICE, ENTRY) in hellos where ENTRY.hello.url == URL_STRING && ENTRY.hello.score > 0 {
         if !ENTRY.hello.relayable {
            return .none // the station can not be passed on: each plays its own
         }
         // a device heard, but neither reachable nor heard through a connected device, can not be a source
         // for this device: counting it, this device would wait for it, while others wait for this device
         if REACHABLE.contains(ENTRY.peer) || RELAYS.contains(where: { $0.hello.listensTo == DEVICE }) {
            candidates.append((DEVICE, ENTRY.hello.score))
         }
      }
      // passing on only makes sense with at least one other device on the same station
      guard hellos.values.contains(where: { $0.hello.url == URL_STRING }),
            let BEST = candidates.max(by: { ($0.score, $0.device) < ($1.score, $1.device) }) else {
         return .none
      }
      if BEST.device == RadioHost.DEVICE_ID {
         // a connected device listens to a source this device does not know: better than this device
         if let RELAY = RELAYS.first(where: { hellos[$0.hello.listensTo] == nil }) {
            return .listener(RELAY.hello.device)
         }
         return .source
      }
      if let ENTRY = hellos[BEST.device], REACHABLE.contains(ENTRY.peer) {
         return .listener(BEST.device)
      }
      if let RELAY = RELAYS.min(by: { ($0.hello.listensTo != BEST.device ? 1 : 0, $0.hello.device)
                                      < ($1.hello.listensTo != BEST.device ? 1 : 0, $1.hello.device) }) {
         return .listener(RELAY.hello.device)
      }
      // devices that can not know better listen to this device: it serves them rather than letting them wait
      if OWN_SCORE > 0, listenerPeers().contains(where: { REACHABLE.contains($0) }) {
         return .source
      }
      return .none
   }

   private func changeRole(to newRole: Role) {
      if newRole == role {
         return
      }
      RadioHost.LOG.timed("relay role \(role) -> \(newRole)", Self.typeName)
      let WAS_AUDIBLE = relayAudible
      source?.stop()
      source = nil
      parser = nil
      nextTarget = nil
      pending = []
      history = []
      historyBytes = 0
      servedListeners = []
      // the relay player, playing silence now, keeps the app awake until the own player plays:
      // a locked device without sound for a moment may be suspended by iOS
      let OLD_PLAYER = player
      player = nil
      relayAudible = false
      fallback = false
      role = newRole
      roleSince = Date()
      lastAudio = .distantPast
      lastHelloSent = .distantPast // the others shall know at once, e.g. the source whom to send to

      // the own player bridges until the relay of the new role is audible
      if WAS_AUDIBLE {
         RadioControl.instance.resumePlayer(whenPlaying: { OLD_PLAYER?.stop() })
      } else {
         OLD_PLAYER?.stop()
      }
      switch newRole {
      case .none:
         break
      case .source:
         startSource()
      case .listener(let SOURCE):
         // the player is made with the first data; the clock of the source is asked at once a few times
         Self.clock.reset(source: hellos[SOURCE]?.peer)
         if let PEER = hellos[SOURCE]?.peer {
            for I in 0..<4 {
               DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(I)) {
                  if self.role == newRole {
                     self.askTime(PEER)
                  }
               }
            }
         }
      }
      updateStatusText()
   }

   public func setMuted(_ newMuted: Bool) {
      muted = newMuted
      player?.setMuted(newMuted)
   }

   /** see OutputDelayView */
   public func outputDelayChanged() {
      player?.outputDelayChanged()
   }

   // MARK: source

   private func startSource() {
      guard let STATION = station, let URL_ = URL(string: STATION.url) else {
         return
      }
      let HASH = Self.hash(STATION.url)
      let NEW_SOURCE = RelaySource(url: URL_)
      NEW_SOURCE.onFormat = { [weak self] fileType in
         Task { @MainActor in
            guard let self, self.role == .source, self.source === NEW_SOURCE else { return }
            // a new parser also after a break: the new stream does not continue the bytes of the old
            self.parser = FrameParser(fileType: fileType)
            self.makePlayer()
         }
      }
      NEW_SOURCE.onAudio = { [weak self] audio, fileType in
         Task { @MainActor in
            guard let self, self.role == .source, self.source === NEW_SOURCE, let PARSER = self.parser else { return }
            self.serveNewListeners()
            for var FRAMES in PARSER.parse(audio) {
               FRAMES.target = self.target(for: FRAMES)
               let PACKET = Self.packet(kind: Self.KIND_FRAMES, hash: HASH, fileType: fileType, payload: FRAMES.encoded())
               self.player?.play(FRAMES, at: FRAMES.target)
               self.remember(FRAMES.target, PACKET)
               self.sendToListeners(PACKET)
            }
         }
      }
      NEW_SOURCE.onTitle = { [weak self] title in
         Task { @MainActor in
            guard let self, self.role == .source, self.source === NEW_SOURCE else { return }
            RadioControl.instance.showStreamTitle(title)
            self.sendToListeners(Self.packet(kind: Self.KIND_TITLE, hash: HASH, fileType: 0, payload: Data(title.utf8)))
         }
      }
      NEW_SOURCE.onUnsupported = { [weak self] reason in
         Task { @MainActor in
            guard let self, self.source === NEW_SOURCE else { return }
            RadioHost.LOG.timed("station not passed on: \(reason)", Self.typeName)
            self.notRelayableSince[STATION.url] = Date()
            self.changeRole(to: .none)
            RadioControl.instance.resumePlayer()
         }
      }
      // a broken stream, e.g. at a change of the Wifi network, is loaded again; given up only if it
      // breaks off again and again
      NEW_SOURCE.onFailed = { [weak self] reason in
         Task { @MainActor in
            guard let self, self.source === NEW_SOURCE, self.role == .source else { return }
            let NOW = Date()
            self.sourceFailures = self.sourceFailures.filter { NOW.timeIntervalSince($0) < 60 } + [NOW]
            if self.sourceFailures.count >= Self.SOURCE_RESTARTS_PER_MINUTE {
               RadioHost.LOG.timed("stream breaks off again and again (\(reason)), "
                                             + "this device does not load it for a while", Self.typeName)
               self.sourceFailures = []
               self.loadFailedSince[STATION.url] = NOW
               self.changeRole(to: .none)
               RadioControl.instance.resumePlayer()
               return
            }
            RadioHost.LOG.timed("stream broke off (\(reason)), loading again", Self.typeName)
            NEW_SOURCE.stop()
            self.source = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
               if self.role == .source && self.source == nil && self.station?.url == STATION.url {
                  self.startSource()
               }
            }
         }
      }
      source = NEW_SOURCE
      NEW_SOURCE.start()
   }

   /**
    The time the frames are to be heard, in the clock of this device: right after the frames before.
    At the start, and when the stream came too late, START_DELAY after now.
    */
   private func target(for frames: RelayFrames) -> Double {
      let NOW = Self.now()
      var target = nextTarget ?? (NOW + Self.START_DELAY)
      if target < NOW + Self.MIN_LEAD {
         RadioHost.LOG.timed("stream came too late by \(Int((NOW + Self.MIN_LEAD - target) * 1000)) ms, "
                                       + "time line moved", Self.typeName)
         target = NOW + Self.START_DELAY
      }
      nextTarget = target + frames.duration
      return target
   }

   private func makePlayer() {
      if player != nil {
         return
      }
      let NEW_PLAYER = RelayPlayer()
      NEW_PLAYER.setMuted(muted)
      NEW_PLAYER.onStarted = { [weak self] in
         Task { @MainActor in
            guard let self, self.player === NEW_PLAYER else { return }
            RadioHost.LOG.timed("relay audible, own player paused", Self.typeName)
            self.relayAudible = true
            RadioControl.instance.pausePlayerForRelay()
            self.updateStatusText()
         }
      }
      player = NEW_PLAYER
   }

   private func remember(_ target: Double, _ packet: Data) {
      history.append((target, packet))
      historyBytes += packet.count
      while historyBytes > Self.HISTORY_MAX_BYTES, let FIRST = history.first {
         history.removeFirst()
         historyBytes -= FIRST.packet.count
      }
   }

   /**
    A new listener gets the packets of the history still to be heard, before the live data.
    */
   private func serveNewListeners() {
      let LISTENERS = Set(listenerPeers())
      servedListeners.formIntersection(LISTENERS) // one who stopped listening is new when coming back
      let NEW = Array(LISTENERS.subtracting(servedListeners))
      if NEW.isEmpty {
         return
      }
      servedListeners.formUnion(NEW)
      let FROM = Self.now() + 0.2
      let BACKLOG = history.filter { $0.target > FROM }
      RadioHost.LOG.timed("new listener: \(BACKLOG.count) packets still to be heard sent first", Self.typeName)
      for ENTRY in BACKLOG {
         MultiPeerSession.instance?.sendRelay(ENTRY.packet, to: NEW)
      }
   }

   private func listenerPeers() -> [MCPeerID] {
      hellos.values.filter { $0.hello.listensTo == RadioHost.DEVICE_ID }.map { $0.peer }
   }

   private func sendToListeners(_ data: Data) {
      let PEERS = listenerPeers()
      if !PEERS.isEmpty {
         MultiPeerSession.instance?.sendRelay(data, to: PEERS)
      }
   }

   // MARK: receiving, called by MultiPeerSession on its queue

   public nonisolated static func receivedHello(_ text: String, from peer: MCPeerID) {
      guard let DATA = text.data(using: .utf8), let HELLO = try? JSONDecoder().decode(Hello.self, from: DATA),
            HELLO.protocolVersion == PROTOCOL else {
         return
      }
      MultiPeerSession.instance?.noteSharedDevice(HELLO.shared, of: peer)
      Task { @MainActor in
         shared.hellos[HELLO.device] = (HELLO, peer, Date())
      }
   }

   public nonisolated static func receivedPacket(_ data: Data, from peer: MCPeerID) {
      guard let PACKET = unpack(data) else {
         return
      }
      Task { @MainActor in
         shared.received(PACKET, from: peer)
      }
   }

   private func received(_ packet: (kind: UInt8, hash: UInt32, fileType: AudioFileTypeID, payload: Data), from peer: MCPeerID) {
      guard case .listener(let SOURCE) = role, !fallback,
            let URL_STRING = station?.url, packet.hash == Self.hash(URL_STRING),
            hellos[SOURCE]?.peer == peer else {
         return
      }
      switch packet.kind {
      case Self.KIND_FRAMES:
         guard let FRAMES = RelayFrames.decoded(packet.payload) else {
            return
         }
         // without the clock of the source the time to play is not known yet: kept until then
         guard let OFFSET = Self.clock.offset() else {
            if pending.count < 2000 {
               pending.append(FRAMES)
            }
            return
         }
         lastAudio = Date()
         makePlayer()
         for EARLIER in pending {
            player?.play(EARLIER, at: EARLIER.target - OFFSET)
            passOn(EARLIER, at: EARLIER.target - OFFSET, packet)
         }
         pending = []
         player?.play(FRAMES, at: FRAMES.target - OFFSET)
         passOn(FRAMES, at: FRAMES.target - OFFSET, packet)
      case Self.KIND_TITLE:
         RadioControl.instance.showStreamTitle(String(decoding: packet.payload, as: UTF8.self))
         sendToListeners(Self.packet(kind: packet.kind, hash: packet.hash, fileType: packet.fileType, payload: packet.payload))
      default:
         break
      }
   }

   /**
    A listener passes the radio on to devices listening to it, e.g. a device that cannot send to the source.
    The time to be heard is changed to the clock of this device: its listeners ask this device for the time.
    */
   private func passOn(_ frames: RelayFrames, at target: Double,
                       _ packet: (kind: UInt8, hash: UInt32, fileType: AudioFileTypeID, payload: Data)) {
      // also without listeners: one joining gets first what is still to be heard, see serveNewListeners
      var own = frames
      own.target = target
      let PACKET = Self.packet(kind: Self.KIND_FRAMES, hash: packet.hash, fileType: packet.fileType, payload: own.encoded())
      serveNewListeners()
      remember(target, PACKET)
      sendToListeners(PACKET)
   }

   private func updateStatusText() {
      var text = ""
      switch role {
      case .source:
         let COUNT = listenerPeers().count
         if COUNT > 0 {
            text = COUNT == 1 ? L("sending radio stream to 1 device") : L("sending radio stream to %d devices", COUNT)
         }
      case .listener:
         if relayAudible && !fallback {
            let COUNT = listenerPeers().count
            text = COUNT == 0 ? L("receiving radio stream")
               : COUNT == 1 ? L("receiving radio stream, passing it on to 1 device")
               : L("receiving radio stream, passing it on to %d devices", COUNT)
         }
      case .none:
         break
      }
      if statusText != text {
         statusText = text
      }
   }

   // MARK: packets
   //
   // "type:relay " (so older versions ignore it as an unknown request), kind, station hash (4 bytes),
   // file type (4 bytes), payload

   public nonisolated static let PREFIX_BYTES = Data("type:relay ".utf8)
   /** audio frames with the time to be heard, see RelayFrames */
   public nonisolated static let KIND_FRAMES = UInt8(ascii: "F")
   public nonisolated static let KIND_TITLE = UInt8(ascii: "T")

   // MARK: clock
   //
   // "type:relaytime ", then "q" and the time of the asking device, or "a", that time and the time
   // of the answering device; 8 bytes each. Unreliable: a late answer is useless anyway.

   public nonisolated static let TIME_PREFIX_BYTES = Data("type:relaytime ".utf8)

   /** seconds of the host clock, the clock of the audio hardware, too */
   public nonisolated static func now() -> Double {
      AVAudioTime.seconds(forHostTime: mach_absolute_time())
   }

   private func askTime(_ peer: MCPeerID) {
      var data = Self.TIME_PREFIX_BYTES
      data.append(UInt8(ascii: "q"))
      Self.append(Self.now(), to: &data)
      MultiPeerSession.instance?.sendRelayTime(data, to: peer)
   }

   nonisolated private static func append(_ value: Double, to data: inout Data) {
      withUnsafeBytes(of: value.bitPattern.bigEndian) { data.append(contentsOf: $0) }
   }

   public nonisolated static func double(_ bytes: [UInt8], at index: Int) -> Double {
      var bits: UInt64 = 0
      for I in index ..< index + 8 {
         bits = bits << 8 | UInt64(bytes[I])
      }
      return Double(bitPattern: bits)
   }

   /**
    Called by MultiPeerSession on its queue, at once, so the time is exact.
    Returns the answer to send back to a question.
    */
   public nonisolated static func receivedTime(_ data: Data, from peer: MCPeerID) -> Data? {
      let RECEIVED = now()
      let BYTES = [UInt8](data.dropFirst(TIME_PREFIX_BYTES.count))
      guard let KIND = BYTES.first else {
         return nil
      }
      if KIND == UInt8(ascii: "q"), BYTES.count >= 9 {
         var answer = TIME_PREFIX_BYTES
         answer.append(UInt8(ascii: "a"))
         answer.append(contentsOf: BYTES[1 ..< 9])
         append(now(), to: &answer)
         return answer
      }
      if KIND == UInt8(ascii: "a"), BYTES.count >= 17 {
         let ASKED = double(BYTES, at: 1)
         let ANSWERED = double(BYTES, at: 9)
         clock.add(asked: ASKED, answered: ANSWERED, received: RECEIVED, from: peer)
      }
      return nil
   }

   public nonisolated static func hash(_ text: String) -> UInt32 {
      // FNV-1a: the same on all devices, unlike hashValue
      var hash: UInt32 = 2166136261
      for BYTE in text.utf8 {
         hash = (hash ^ UInt32(BYTE)) &* 16777619
      }
      return hash
   }

   public nonisolated static func packet(kind: UInt8, hash: UInt32, fileType: AudioFileTypeID, payload: Data) -> Data {
      var data = PREFIX_BYTES
      data.append(kind)
      withUnsafeBytes(of: hash.bigEndian) { data.append(contentsOf: $0) }
      withUnsafeBytes(of: fileType.bigEndian) { data.append(contentsOf: $0) }
      data.append(payload)
      return data
   }

   public nonisolated static func unpack(_ data: Data) -> (kind: UInt8, hash: UInt32, fileType: AudioFileTypeID, payload: Data)? {
      let HEADER = PREFIX_BYTES.count + 9
      guard data.count >= HEADER, data.starts(with: PREFIX_BYTES) else {
         return nil
      }
      let BYTES = [UInt8](data[data.startIndex + PREFIX_BYTES.count ..< data.startIndex + HEADER])
      let HASH = UInt32(BYTES[1]) << 24 | UInt32(BYTES[2]) << 16 | UInt32(BYTES[3]) << 8 | UInt32(BYTES[4])
      let TYPE = UInt32(BYTES[5]) << 24 | UInt32(BYTES[6]) << 16 | UInt32(BYTES[7]) << 8 | UInt32(BYTES[8])
      return (BYTES[0], HASH, TYPE, data.subdata(in: data.startIndex + HEADER ..< data.endIndex))
   }
}


/**
 Loads a radio stream itself instead of AVPlayer, as AVPlayer does not hand out the data.
 Separates the audio from the titles the station sends within the stream (ICY metadata).
 Callbacks come on an own serial queue.
 */
public final class RelaySource: NSObject, URLSessionDataDelegate {

   public let url: URL
   public var onFormat: ((AudioFileTypeID) -> Void)?
   public var onAudio: ((Data, AudioFileTypeID) -> Void)?
   public var onTitle: ((String) -> Void)?
   /** the format can not be passed on */
   public var onUnsupported: ((String) -> Void)?
   /** the stream broke off or ended; loading again may help */
   public var onFailed: ((String) -> Void)?

   private var session: URLSession?
   private var fileType: AudioFileTypeID = 0

   // ICY: after every metaInterval bytes of audio one length byte, then length * 16 bytes of metadata
   private enum IcyState { case audio, length, metadata }
   private var metaInterval = 0
   private var state = IcyState.audio
   private var untilMetadata = 0
   private var metadataRemaining = 0
   private var metadata = Data()

   public init(url: URL) {
      self.url = url
   }

   public func start() {
      let QUEUE = OperationQueue()
      QUEUE.maxConcurrentOperationCount = 1
      session = URLSession(configuration: .default, delegate: self, delegateQueue: QUEUE)
      var request = URLRequest(url: url)
      request.setValue("1", forHTTPHeaderField: "Icy-MetaData")
      session?.dataTask(with: request).resume()
   }

   public func stop() {
      session?.invalidateAndCancel()
      session = nil
   }

   public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                   completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
      let MIME = (response.mimeType ?? "").lowercased()
      if MIME.contains("mpeg") || MIME.contains("mp3") {
         fileType = kAudioFileMP3Type
      } else if MIME.contains("aac") {
         fileType = kAudioFileAAC_ADTSType
      } else {
         // playlists (.m3u, .pls) and other formats: each device plays its own stream
         onUnsupported?("content type " + MIME)
         completionHandler(.cancel)
         return
      }
      if let HTTP = response as? HTTPURLResponse,
         let INTERVAL = HTTP.value(forHTTPHeaderField: "icy-metaint").flatMap(Int.init), INTERVAL > 0 {
         metaInterval = INTERVAL
         untilMetadata = INTERVAL
      }
      onFormat?(fileType)
      completionHandler(.allow)
   }

   public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      if metaInterval == 0 {
         onAudio?(data, fileType)
         return
      }
      var audio = Data()
      var index = data.startIndex
      while index < data.endIndex {
         switch state {
         case .audio:
            let COUNT = min(untilMetadata, data.endIndex - index)
            audio.append(data[index ..< index + COUNT])
            index += COUNT
            untilMetadata -= COUNT
            if untilMetadata == 0 {
               state = .length
            }
         case .length:
            metadataRemaining = Int(data[index]) * 16
            index += 1
            metadata = Data()
            if metadataRemaining == 0 {
               state = .audio
               untilMetadata = metaInterval
            } else {
               state = .metadata
            }
         case .metadata:
            let COUNT = min(metadataRemaining, data.endIndex - index)
            metadata.append(data[index ..< index + COUNT])
            index += COUNT
            metadataRemaining -= COUNT
            if metadataRemaining == 0 {
               if let TITLE = Self.streamTitle(metadata) {
                  onTitle?(TITLE)
               }
               state = .audio
               untilMetadata = metaInterval
            }
         }
      }
      if !audio.isEmpty {
         onAudio?(audio, fileType)
      }
   }

   public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      if let error {
         if (error as NSError).code != NSURLErrorCancelled {
            onFailed?(error.localizedDescription)
         }
      } else {
         onFailed?("stream ended by the station")
      }
   }

   /** StreamTitle='Artist - Song'; */
   public static func streamTitle(_ metadata: Data) -> String? {
      let TEXT = String(decoding: metadata, as: UTF8.self)
      guard let START = TEXT.range(of: "StreamTitle='"),
            let END = TEXT.range(of: "';", range: START.upperBound ..< TEXT.endIndex) else {
         return nil
      }
      let TITLE = TEXT[START.upperBound ..< END.lowerBound].trimmingCharacters(in: .whitespaces)
      return TITLE.isEmpty ? nil : TITLE
   }
}


/**
 The difference of the clock of this device to that of the source, from questions and answers:
 the answer with the shortest way of the last 20 counts, as it was delayed least.
 Thread safe: answers arrive on the queue of MultiPeerSession.
 */
public final class RelayClock: @unchecked Sendable {

   private let lock = NSLock()
   private var source: MCPeerID?
   private var samples: [(roundTrip: Double, offset: Double)] = []

   public func reset(source peer: MCPeerID?) {
      lock.lock()
      defer { lock.unlock() }
      source = peer
      samples = []
   }

   public func add(asked: Double, answered: Double, received: Double, from peer: MCPeerID) {
      lock.lock()
      defer { lock.unlock() }
      guard peer == source, received >= asked else {
         return
      }
      // the answer was made about halfway of the way
      samples.append((received - asked, answered - (asked + received) / 2))
      if samples.count > 20 {
         samples.removeFirst()
      }
   }

   /** clock of the source minus clock of this device, nil until two answers came */
   public func offset() -> Double? {
      lock.lock()
      defer { lock.unlock() }
      if samples.count < 2 {
         return nil
      }
      return samples.min(by: { $0.roundTrip < $1.roundTrip })?.offset
   }

   /** for the probe */
   public func text() -> String {
      lock.lock()
      defer { lock.unlock() }
      guard let BEST = samples.min(by: { $0.roundTrip < $1.roundTrip }) else {
         return "clock of the source: not known yet"
      }
      return "clock of the source: \(samples.count) answers, shortest way \(Int(BEST.roundTrip * 1000)) ms"
   }
}


/**
 Complete audio frames of the stream (MP3 or AAC) with the time they are to be heard,
 and the format needed to decode them: a listener can start with any packet.
 */
public struct RelayFrames {

   /** in the clock of the source */
   public var target: Double = 0
   public var format: AudioStreamBasicDescription
   public var cookie: Data
   public var sizes: [UInt32]
   public var bytes: Data

   public var framesPerPacket: UInt32 {
      format.mFramesPerPacket > 0 ? format.mFramesPerPacket : (format.mFormatID == kAudioFormatMPEGLayer3 ? 1152 : 1024)
   }

   public var duration: Double {
      format.mSampleRate > 0 ? Double(sizes.count) * Double(framesPerPacket) / format.mSampleRate : 0
   }

   /** format and cookie: a change needs a new decoder */
   public var formatKey: Data {
      withUnsafeBytes(of: format) { Data($0) } + cookie
   }

   // target (8), format (40), cookie length (2), cookie, packet count (2), sizes (4 each), bytes
   // (all devices are arm64, so the format is copied as it is in memory)

   public func encoded() -> Data {
      var data = Data()
      withUnsafeBytes(of: target.bitPattern.bigEndian) { data.append(contentsOf: $0) }
      withUnsafeBytes(of: format) { data.append(contentsOf: $0) }
      withUnsafeBytes(of: UInt16(cookie.count).bigEndian) { data.append(contentsOf: $0) }
      data.append(cookie)
      withUnsafeBytes(of: UInt16(sizes.count).bigEndian) { data.append(contentsOf: $0) }
      for SIZE in sizes {
         withUnsafeBytes(of: SIZE.bigEndian) { data.append(contentsOf: $0) }
      }
      data.append(bytes)
      return data
   }

   public static func decoded(_ data: Data) -> RelayFrames? {
      let BYTES = [UInt8](data)
      let FORMAT_SIZE = MemoryLayout<AudioStreamBasicDescription>.size
      var index = 0
      func has(_ count: Int) -> Bool { index + count <= BYTES.count }
      func uint(_ count: Int) -> UInt32 {
         var value: UInt32 = 0
         for I in index ..< index + count {
            value = value << 8 | UInt32(BYTES[I])
         }
         index += count
         return value
      }
      guard has(8 + FORMAT_SIZE + 2) else {
         return nil
      }
      let TARGET = Relay.double(BYTES, at: 0)
      index = 8
      var format = AudioStreamBasicDescription()
      withUnsafeMutableBytes(of: &format) { $0.copyBytes(from: BYTES[index ..< index + FORMAT_SIZE]) }
      index += FORMAT_SIZE
      let COOKIE_SIZE = Int(uint(2))
      guard has(COOKIE_SIZE + 2) else {
         return nil
      }
      let COOKIE = Data(BYTES[index ..< index + COOKIE_SIZE])
      index += COOKIE_SIZE
      let COUNT = Int(uint(2))
      guard has(COUNT * 4) else {
         return nil
      }
      var sizes: [UInt32] = []
      for _ in 0..<COUNT {
         sizes.append(uint(4))
      }
      let TOTAL = sizes.reduce(0) { $0 + Int($1) }
      guard COUNT > 0, has(TOTAL), format.mSampleRate > 0 else {
         return nil
      }
      return RelayFrames(target: TARGET, format: format, cookie: COOKIE, sizes: sizes,
                         bytes: Data(BYTES[index ..< index + TOTAL]))
   }
}


/**
 The source: finds the complete frames in the bytes of the stream, which arrive in pieces of any size.
 Not thread safe: called by one queue.
 */
public final class FrameParser {

   private var stream: AudioFileStreamID?
   private var format: AudioStreamBasicDescription?
   private var cookie = Data()
   private var found: [RelayFrames] = []

   public init(fileType: AudioFileTypeID) {
      let PROPERTY: AudioFileStream_PropertyListenerProc = { client, stream, property, _ in
         Unmanaged<FrameParser>.fromOpaque(client).takeUnretainedValue().propertyFound(stream, property)
      }
      let PACKETS: AudioFileStream_PacketsProc = { client, bytes, packets, data, descriptions in
         Unmanaged<FrameParser>.fromOpaque(client).takeUnretainedValue().packetsFound(bytes, packets, data, descriptions)
      }
      let STATUS = AudioFileStreamOpen(Unmanaged.passUnretained(self).toOpaque(), PROPERTY, PACKETS, fileType, &stream)
      if STATUS != noErr {
         RadioHost.LOG.timedError("audio stream not opened: \(STATUS)", "FrameParser")
      }
   }

   deinit {
      if let STREAM = stream {
         AudioFileStreamClose(STREAM)
      }
   }

   /** the frames complete with these bytes; the target is set by the caller */
   public func parse(_ data: Data) -> [RelayFrames] {
      guard let STREAM = stream else {
         return []
      }
      found = []
      data.withUnsafeBytes { bytes in
         _ = AudioFileStreamParseBytes(STREAM, UInt32(bytes.count), bytes.baseAddress, [])
      }
      return found
   }

   private func propertyFound(_ stream: AudioFileStreamID, _ property: AudioFileStreamPropertyID) {
      guard property == kAudioFileStreamProperty_ReadyToProducePackets else {
         return
      }
      var description = AudioStreamBasicDescription()
      var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
      if AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &description) == noErr {
         format = description
      }
      var cookieSize: UInt32 = 0
      if AudioFileStreamGetPropertyInfo(stream, kAudioFileStreamProperty_MagicCookieData, &cookieSize, nil) == noErr,
         cookieSize > 0 {
         var bytes = [UInt8](repeating: 0, count: Int(cookieSize))
         if AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_MagicCookieData, &cookieSize, &bytes) == noErr {
            cookie = Data(bytes.prefix(Int(cookieSize)))
         }
      }
   }

   private func packetsFound(_ byteCount: UInt32, _ packetCount: UInt32, _ data: UnsafeRawPointer,
                             _ descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
      guard let FORMAT = format, let DESCRIPTIONS = descriptions, packetCount > 0 else {
         return
      }
      var sizes: [UInt32] = []
      var bytes = Data()
      for I in 0..<Int(packetCount) {
         let DESCRIPTION = DESCRIPTIONS[I]
         if DESCRIPTION.mStartOffset < 0 || DESCRIPTION.mStartOffset + Int64(DESCRIPTION.mDataByteSize) > Int64(byteCount) {
            continue // a packet beyond the data: skipped rather than read beyond
         }
         sizes.append(DESCRIPTION.mDataByteSize)
         bytes.append(data.advanced(by: Int(DESCRIPTION.mStartOffset)).assumingMemoryBound(to: UInt8.self),
                      count: Int(DESCRIPTION.mDataByteSize))
      }
      if !sizes.isEmpty {
         found.append(RelayFrames(format: FORMAT, cookie: cookie, sizes: sizes, bytes: bytes))
      }
   }
}


/**
 Plays audio frames at the time they are to be heard: decodes them with AVAudioConverter and schedules
 them on the time line of an AVAudioPlayerNode. Frames following each other are played seamlessly;
 only if the time of a packet is more than TOLERANCE away from the end of the one before (a gap of the
 stream, the clocks drifting apart), the player leaves a gap or skips the beginning.
 */
public final class RelayPlayer {

   /** smaller deviations from the time are not corrected, to play seamlessly */
   public static let TOLERANCE: Double = 0.02
   /** frames to be heard earlier than this from now are skipped: too late */
   public static let LATE_MARGIN: Double = 0.05

   public var onStarted: (() -> Void)?

   private let queue = DispatchQueue(label: "relay.player")
   private let engine = AVAudioEngine()
   private let node = AVAudioPlayerNode()
   private var formatKey = Data()
   private var inputFormat: AVAudioFormat?
   private var outputFormat: AVAudioFormat?
   private var converter: AVAudioConverter?
   private var observer: NSObjectProtocol?
   private var stopped = false

   /** the node plays */
   private var started = false
   private var announced = false
   /** a position on the time line of the node, in frames, and when it is heard, in the host clock */
   private var referencePosition: AVAudioFramePosition = 0
   private var referenceHeard: Double = 0
   /** end of the frames scheduled so far, nil if none */
   private var scheduledEnd: AVAudioFramePosition?
   /** decoded frames not heard yet: scheduled again after a restart of the engine */
   private var kept: [(target: Double, buffer: AVAudioPCMBuffer)] = []

   // for the probe
   private var corrections = 0
   private var lastDeviation: Double = 0
   private var skippedLate = 0

   /** frames to be heard at target, in the clock of this device */
   public func play(_ frames: RelayFrames, at target: Double) {
      queue.async {
         guard !self.stopped, self.prepare(frames), let PCM = self.decode(frames) else { return }
         self.schedule(PCM, at: target)
      }
   }

   public func setMuted(_ muted: Bool) {
      queue.async {
         self.node.volume = muted ? 0 : 1
      }
   }

   public func stop() {
      queue.sync {
         stopped = true
         node.stop()
         engine.stop()
         kept = []
         if let OBSERVER = observer {
            NotificationCenter.default.removeObserver(OBSERVER)
            observer = nil
         }
      }
   }

   /** for the probe */
   public func text() -> String {
      queue.sync {
         "player: deviation \(Int((lastDeviation * 1000).rounded())) ms, corrections \(corrections), "
            + "late skipped \(skippedLate), " + OutputDelay.text()
      }
   }

   /**
    The delay of the output changed, see OutputDelay: the frames kept are scheduled again at once,
    so the change can be heard at once.
    */
   public func outputDelayChanged() {
      queue.async {
         guard !self.stopped, self.started else { return }
         self.restartTimeline()
      }
   }

   /** the time from rendering to hearing: loudspeaker, headphones, Bluetooth, corrected by the user */
   private static func outputLatency() -> Double {
      OutputDelay.effective()
   }

   // MARK: on the queue

   /** decoder and engine for the format of the frames */
   private func prepare(_ frames: RelayFrames) -> Bool {
      let KEY = frames.formatKey
      if KEY == formatKey && converter != nil {
         return true
      }
      var description = frames.format
      guard let INPUT = AVAudioFormat(streamDescription: &description),
            let OUTPUT = AVAudioFormat(standardFormatWithSampleRate: description.mSampleRate,
                                       channels: max(1, description.mChannelsPerFrame)),
            let CONVERTER = AVAudioConverter(from: INPUT, to: OUTPUT) else {
         RadioHost.LOG.timedError("audio format of the stream not usable", "RelayPlayer")
         return false
      }
      if !frames.cookie.isEmpty {
         CONVERTER.magicCookie = frames.cookie
      }
      formatKey = KEY
      inputFormat = INPUT
      converter = CONVERTER
      if outputFormat == OUTPUT {
         return true
      }
      // first format, or another sample rate: the node is connected anew
      if outputFormat == nil {
         engine.attach(node)
         // after a change of the audio configuration iOS has stopped the engine: start it again
         observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                           object: engine, queue: nil) { [weak self] _ in
            self?.queue.async {
               guard let self, !self.stopped else { return }
               RadioHost.LOG.timed("audio configuration changed, relay engine restarted", "RelayPlayer")
               _ = self.engineRunning()
            }
         }
      } else {
         node.stop()
         engine.stop()
         started = false
         scheduledEnd = nil
         kept = []
      }
      outputFormat = OUTPUT
      engine.connect(node, to: engine.mainMixerNode, format: OUTPUT)
      do {
         try engine.start()
      } catch {
         RadioHost.LOG.timedError("relay engine not started: \(error)", "RelayPlayer")
      }
      return true
   }

   private func decode(_ frames: RelayFrames) -> AVAudioPCMBuffer? {
      guard let INPUT = inputFormat, let OUTPUT = outputFormat, let CONVERTER = converter else {
         return nil
      }
      let COUNT = frames.sizes.count
      let COMPRESSED = AVAudioCompressedBuffer(format: INPUT, packetCapacity: AVAudioPacketCount(COUNT),
                                               maximumPacketSize: Int(frames.sizes.max() ?? 1))
      var offset: Int64 = 0
      for I in 0..<COUNT {
         COMPRESSED.packetDescriptions?[I] = AudioStreamPacketDescription(mStartOffset: offset, mVariableFramesInPacket: 0,
                                                                          mDataByteSize: frames.sizes[I])
         offset += Int64(frames.sizes[I])
      }
      frames.bytes.withUnsafeBytes { bytes in
         if let BASE = bytes.baseAddress {
            memcpy(COMPRESSED.data, BASE, bytes.count)
         }
      }
      COMPRESSED.byteLength = UInt32(frames.bytes.count)
      COMPRESSED.packetCount = AVAudioPacketCount(COUNT)

      guard let PCM = AVAudioPCMBuffer(pcmFormat: OUTPUT, frameCapacity: AVAudioFrameCount(COUNT) * frames.framesPerPacket) else {
         return nil
      }
      var given = false
      var error: NSError?
      CONVERTER.convert(to: PCM, error: &error) { _, status in
         if given {
            status.pointee = .noDataNow // more comes with the next frames; the decoder keeps its state
            return nil
         }
         given = true
         status.pointee = .haveData
         return COMPRESSED
      }
      if let error {
         RadioHost.LOG.timedError("decoding failed: \(error)", "RelayPlayer")
         return nil
      }
      return PCM.frameLength > 0 ? PCM : nil
   }

   /**
    iOS stops the engine by itself when the audio configuration changes, e.g. when the own player
    activates the audio session; playing a node of a stopped engine would end the app.
    After a restart the time line of the node starts anew: the frames kept are scheduled again.
    */
   private func engineRunning() -> Bool {
      if engine.isRunning {
         return true
      }
      do {
         try engine.start()
      } catch {
         RadioHost.LOG.timedError("relay engine not started again: \(error)", "RelayPlayer")
         return false
      }
      if started {
         restartTimeline()
      }
      return engine.isRunning
   }

   /** the time line of the node starts anew, with the frames kept not heard yet */
   private func restartTimeline() {
      node.stop()
      started = false
      scheduledEnd = nil
      let KEPT = kept
      kept = []
      for ENTRY in KEPT {
         schedule(ENTRY.buffer, at: ENTRY.target)
      }
   }

   /** where the node is and when that is heard, from the last rendering */
   private func updateReference(_ sampleRate: Double) {
      guard let NODE_TIME = node.lastRenderTime, NODE_TIME.isHostTimeValid, NODE_TIME.isSampleTimeValid,
            let PLAYER_TIME = node.playerTime(forNodeTime: NODE_TIME), PLAYER_TIME.isSampleTimeValid,
            PLAYER_TIME.sampleTime >= 0 else {
         return // not rendering yet: the reference of the start holds
      }
      let RATE = PLAYER_TIME.sampleRate > 0 ? PLAYER_TIME.sampleRate : sampleRate
      referencePosition = AVAudioFramePosition((Double(PLAYER_TIME.sampleTime) * sampleRate / RATE).rounded())
      referenceHeard = AVAudioTime.seconds(forHostTime: NODE_TIME.hostTime) + Self.outputLatency()
   }

   private func schedule(_ pcm: AVAudioPCMBuffer, at target: Double) {
      guard engineRunning() else {
         return
      }
      let RATE = pcm.format.sampleRate
      let NOW = Relay.now()
      kept.append((target, pcm))
      kept.removeAll { $0.target + Double($0.buffer.frameLength) / RATE < NOW - 1 }

      if !started {
         // the time line of the node starts right now; all frames are placed on it by their time
         let START = NOW + 0.05
         node.play(at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: START)))
         started = true
         referencePosition = 0
         referenceHeard = START + Self.outputLatency()
         scheduledEnd = nil
      } else {
         updateReference(RATE)
      }

      func position(_ time: Double) -> AVAudioFramePosition {
         referencePosition + AVAudioFramePosition(((time - referenceHeard) * RATE).rounded())
      }
      var start = position(target)
      if let END = scheduledEnd {
         lastDeviation = Double(start - END) / RATE
         if abs(start - END) <= AVAudioFramePosition(Self.TOLERANCE * RATE) {
            start = END // seamless
         } else {
            corrections += 1
            RadioHost.LOG.timed("relay player corrected by \(Int(lastDeviation * 1000)) ms", "RelayPlayer")
         }
      }
      // not before the frames scheduled already, not before what can still be heard in time
      let EARLIEST = max(scheduledEnd ?? .min, position(NOW + Self.outputLatency() + Self.LATE_MARGIN))
      var buffer = pcm
      if start < EARLIEST {
         let SKIP = EARLIEST - start
         if SKIP >= AVAudioFramePosition(pcm.frameLength) {
            skippedLate += 1
            return
         }
         guard let REST = Self.dropping(AVAudioFrameCount(SKIP), of: pcm) else {
            return
         }
         buffer = REST
         start = EARLIEST
      }
      node.scheduleBuffer(buffer, at: AVAudioTime(sampleTime: start, atRate: RATE), options: [], completionHandler: nil)
      scheduledEnd = start + AVAudioFramePosition(buffer.frameLength)

      if !announced {
         announced = true
         let HEARD = referenceHeard + Double(start - referencePosition) / RATE
         queue.asyncAfter(deadline: .now() + max(0, HEARD - NOW)) { [weak self] in
            guard let self, !self.stopped else { return }
            self.onStarted?()
         }
      }
   }

   /** the buffer without its first frames */
   private static func dropping(_ count: AVAudioFrameCount, of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
      let REST = buffer.frameLength - count
      guard let SOURCE = buffer.floatChannelData,
            let RESULT = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: REST),
            let TARGET = RESULT.floatChannelData else {
         return nil
      }
      for CHANNEL in 0..<Int(buffer.format.channelCount) {
         memcpy(TARGET[CHANNEL], SOURCE[CHANNEL].advanced(by: Int(count)), Int(REST) * MemoryLayout<Float>.size)
      }
      RESULT.frameLength = REST
      return RESULT
   }
}


/**
 The delay from playing to hearing, as iOS tells it (AVAudioSession.outputLatency), corrected per output device
 by the user: some Bluetooth devices report far more than they have (627 ms reported, about 300 ms too much),
 then this device sounds ahead of the others. The correction is kept per output (port UID) in the user defaults.
 */
public enum OutputDelay {

   /** milliseconds to play later than iOS tells, per port UID */
   public static let KEY = "outputDelayLaterMillis"
   public static let RANGE = -700 ... 700
   public static let STEP = 10

   private static let lock = NSLock()
   nonisolated(unsafe) private static var cache: [String: Int]?

   /** the output playing now, e.g. the Bluetooth device */
   public static func currentOutput() -> AVAudioSessionPortDescription? {
      AVAudioSession.sharedInstance().currentRoute.outputs.first
   }

   public static func later(for uid: String) -> Int {
      lock.lock()
      defer { lock.unlock() }
      if cache == nil {
         cache = UserDefaults.standard.dictionary(forKey: KEY) as? [String: Int] ?? [:]
      }
      return cache?[uid] ?? 0
   }

   public static func setLater(_ millis: Int, for uid: String) {
      lock.lock()
      var all = cache ?? (UserDefaults.standard.dictionary(forKey: KEY) as? [String: Int] ?? [:])
      all[uid] = millis == 0 ? nil : millis
      cache = all
      lock.unlock()
      UserDefaults.standard.set(all, forKey: KEY)
   }

   /** the correction for the output playing now, in milliseconds */
   public static func laterNow() -> Int {
      guard let UID = currentOutput()?.uid else {
         return 0
      }
      return later(for: UID)
   }

   /** seconds from rendering to hearing */
   public static func effective() -> Double {
      AVAudioSession.sharedInstance().outputLatency - Double(laterNow()) / 1000
   }

   /** milliseconds of delay iOS reports for the output playing now */
   public static func reportedNow() -> Int {
      Int((AVAudioSession.sharedInstance().outputLatency * 1000).rounded())
   }

   /**
    E.g. in three lines, so that the formula is not broken and its "-" is not taken for a dash after "later":
    "playing 240 ms later
    if well adjusted, the actual delay is
    627 - 240 = 387 ms",
    without correction "actual delay 627 ms (as iOS reports)".
    */
   public static func text(reported: Int, later: Int) -> String {
      if later == 0 {
         return L("actual delay %d ms (as iOS reports)", reported)
      }
      if later > 0 {
         return L("playing %d ms later", later) + "\n"
         + L("if well adjusted, the actual delay is") + "\n"
         + "\(reported) - \(later) = \(reported - later) ms"
      }
      return L("playing %d ms earlier", -later) + "\n"
      + L("if well adjusted, the actual delay is") + "\n"
      + "\(reported) + \(-later) = \(reported - later) ms"
   }

   /** for the probe: in one line, the line breaks replaced by " | " */
   public static func text() -> String {
      text(reported: reportedNow(), later: laterNow()).replacingOccurrences(of: "\n", with: " | ")
   }
}


/**
 The slider for OutputDelay: opened beside "receiving radio stream" or "sending radio stream to …".
 */
public struct OutputDelayView: View {

   public let done: () -> Void
   @State private var uid = ""

   public init(done: @escaping () -> Void) {
      self.done = done
   }

   @State private var name = ""
   @State private var reported = 0
   @State private var later: Double = 0

   public var body: some View {
      NavigationView {
         Form {
            Section {
               Text(L("If this device sounds ahead of the others or behind them, e.g. with a Bluetooth loudspeaker, "
                    + "move the slider until all sound together. The setting is kept for this output.\n"
                    + "If you adjust for a group of people, keep in mind that sound travels 3.3 to 3.5 meters "
                    + "in 10 ms, depending on the temperature. To adjust exactly, listen from a position between the speakers "
                    + "and within the group."))
                  .font(.callout)
            }
            Section(header: Text(L("Output: %@", name.isEmpty ? L("unknown") : name))) {
               Text(L("iOS reports a delay of %d ms – adjust the actual delay:", reported))
               // the slider sets the delay: "+" more delay (playing earlier), "-" less delay (playing later)
               HStack {
                  Button {
                     change(by: OutputDelay.STEP)
                  } label: {
                     Image(systemName: "minus.circle")
                  }
                  .buttonStyle(.borderless)
                  .accessibilityLabel(L("less delay"))
                  Slider(value: Binding(get: { -later }, set: { later = -$0 }),
                         in: Double(OutputDelay.RANGE.lowerBound) ... Double(OutputDelay.RANGE.upperBound),
                         step: Double(OutputDelay.STEP)) { editing in
                     if !editing {
                        save()
                     }
                  }
                  .disabled(uid.isEmpty)
                  Button {
                     change(by: -OutputDelay.STEP)
                  } label: {
                     Image(systemName: "plus.circle")
                  }
                  .buttonStyle(.borderless)
                  .accessibilityLabel(L("more delay"))
               }
               Text(text())
                  .font(.headline)
               Button(L("No correction")) {
                  later = 0
                  save()
               }
               .disabled(later == 0)
            }
         }
         .navigationTitle(L("Delay of the output"))
         .navigationBarTitleDisplayMode(.inline)
         .toolbar {
            ToolbarItem(placement: .confirmationAction) {
               Button(L("Done"), action: done)
            }
         }
      }
      .onAppear(perform: load)
      // e.g. the Bluetooth device was switched on or off
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                  .receive(on: DispatchQueue.main)) { _ in
         load()
      }
   }

   private func text() -> String {
      OutputDelay.text(reported: reported, later: Int(later))
   }

   private func load() {
      let OUTPUT = OutputDelay.currentOutput()
      uid = OUTPUT?.uid ?? ""
      name = OUTPUT?.portName ?? ""
      reported = OutputDelay.reportedNow()
      later = Double(uid.isEmpty ? 0 : OutputDelay.later(for: uid))
   }

   private func change(by step: Int) {
      later = Double(min(max(Int(later) + step, OutputDelay.RANGE.lowerBound), OutputDelay.RANGE.upperBound))
      save()
   }

   private func save() {
      guard !uid.isEmpty else { return }
      OutputDelay.setLater(Int(later), for: uid)
      Relay.shared.outputDelayChanged()
   }
}

#endif
