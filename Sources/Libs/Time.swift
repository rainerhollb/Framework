//
//  Time.swift
//  Bottle Petrol Lamp
//
//  Created by Rainer on 04.08.23.
//

import Foundation

public struct Time : Describable {
   
   public static let FORMAT_HHMMSS = "HH:mm:ss"
   public static let FORMAT_HH_MM_SS_MILLIS = "HH:mm:ss.SSS"
   
   /**
    Type Double is used due to frequent usage for multiplication with Doubles to get parts of a second.
    For other usage convert to required type!
    */
   public static let NANOS_PER_SECOND : Double = 1000000000
   
   public static func now() -> Date {
      return Date()
   }
   
   
   /**
    * nanoseconds between date1 and date2. 0 if date2 is before date1.
    */
   public static func nanosecondsTo(date1: Date, date2: Date,
                             caller: String? = "") -> UInt64 {
      //Log.timed(caller! + "nanosecondsTo (" + timeString(date1,FORMAT_HH_MM_SS_MILLIS) + ", " + timeString(date2,FORMAT_HH_MM_SS_MILLIS) + ") = \(date1.distance(to: date2)) s", Self.typeName)
      return UInt64(
         lround(
            max(0.0, Double(date1.distance(to: date2)) * NANOS_PER_SECOND))
      )
   }
   
   static let CLOCK_FORMATTER = DateFormatter()
   
   /** Not thread safe! If thread safety is required, add a new method using its own clock formatter!
    */
   public static func timeString(_ date: Date, _ format: String) -> String {
      CLOCK_FORMATTER.dateFormat = format
      return CLOCK_FORMATTER.string(from: date)
   }
   
   enum TimeError: Error {
      case invalidDateComponents // "invalid Date components"
   }
   
   static let CALENDAR = Calendar.current
   
   public static func fullSecondDate(_ date: Date,
                              _ caller: String? = "") throws -> Date {
      let COMPONENTS = CALENDAR.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
      let D : Date? = CALENDAR.date(from: COMPONENTS)
      if D == nil {
         throw TimeError.invalidDateComponents
      }
      // Log.timed(caller! + "fullSecondDate " + timeString(date,FORMAT_HH_MM_SS_MILLIS) + " -> " + timeString(D!,FORMAT_HH_MM_SS_MILLIS), typeName)
      return D!
   }
   
   static let ONE_SECOND : TimeInterval = 1.0
   
   /**
    Waits, unless the task is cancelled, e.g. by closing the SwiftUI view whose .task runs it.
    Returns false if cancelled: a loop calling it must then end, else it runs on without pause.
    For loops refreshing a view see repeatUntilCancelled.
    */
   public static func wait(_ nanos: UInt64, _ callerDescripton: String = "") async -> Bool {
      do {
         try await Task.sleep(nanoseconds: nanos)
         return true
      } catch {
         Log.timed("waiting cancelled " + callerDescripton, Self.typeName)
         return false
      }
   }

   /**
    Runs body, waits, runs it again ... until the task is cancelled.
    The pattern for refreshing a view:  .task { await Time.repeatUntilCancelled(every: NANOS) { ... } }
    */
   public static func repeatUntilCancelled(every nanos: UInt64, _ callerDescripton: String = "",
                                           _ body: @MainActor () async -> Void) async {
      while !Task.isCancelled {
         await body()
         if !(await wait(nanos, callerDescripton)) {
            return
         }
      }
   }

   /**
    Returns false if the task is cancelled: a loop calling it must then end.
    */
   @discardableResult
   public static func waitUntilNextFullSecond(
      additional: TimeInterval? = 0.0,
      expectedMaximumNanos: UInt64? = nil,
      expectedMinimumNanos: UInt64? = nil,
      caller: String = "",
      log: Log? = nil
   ) async -> Bool {
      let NOW = now()
      do {
         let NANOS_TO_WAIT = nanosecondsTo(
            date1: NOW,
            date2: try Time.fullSecondDate(NOW, caller)
               .addingTimeInterval(ONE_SECOND)
               .addingTimeInterval(additional!),
            caller: caller)
         let TEXT : String = caller + " Time.waitUntilNextFullSecond is waiting \(Double(NANOS_TO_WAIT) / Time.NANOS_PER_SECOND) s"
         if log == nil {
            Log.timed(TEXT, typeName)
         } else {
            log!.timed(TEXT, typeName)
         }
         if expectedMaximumNanos != nil && NANOS_TO_WAIT > expectedMaximumNanos! {
            let TEXT1 = "Time.NANOSECONDS_TO_WAIT = \(NANOS_TO_WAIT) > expectedMaximumNanoseconds = \(expectedMaximumNanos!)"
            if log == nil {
               Log.timedError(TEXT1, typeName)
            } else {
               log!.timedError(TEXT1, typeName)
            }
         }
         
         if expectedMinimumNanos != nil && NANOS_TO_WAIT < expectedMinimumNanos! {
            let TEXT2 = "Time.NANOSECONDS_TO_WAIT = \(NANOS_TO_WAIT) < expectedMinimumNanos = \(expectedMinimumNanos!)"
            if log == nil {
               Log.timedError(TEXT2, typeName)
            } else {
               log!.timedError(TEXT2, typeName)
            }
         }
         return await wait(NANOS_TO_WAIT, caller)
      } catch let ERROR {
         if log == nil {
            Log.timed(ERROR.localizedDescription + " " + caller, Self.typeName)
         } else {
            log!.timed(ERROR.localizedDescription + " " + caller, Self.typeName)
         }
         return !Task.isCancelled
      }
   }
   
}

