import Foundation
import PulseCore
import Testing
@testable import PulseServices

let gpxFile = Data("""
    <?xml version="1.0"?>
    <gpx creator="Strava" xmlns:t="http://example.org">
      <trk><name>Out &amp; back</name><type>Trail_Running</type>
        <trkseg>
          <trkpt lat="10" lon="11"><time>2025-05-01T00:00:00.250Z</time><ele>100</ele>
            <extensions><t:TrackPointExtension><t:hr>100</t:hr><t:speed>2.4</t:speed></t:TrackPointExtension></extensions>
          </trkpt>
          <trkpt lat="11" lon="12"><time>2025-05-01T00:00:00.500Z</time><heartrate>200</heartrate></trkpt>
        </trkseg>
        <trkseg><trkpt lat="12" lon="11"><time>2025-05-01T08:00:30.250+08:00</time><heartrate>155</heartrate></trkpt></trkseg>
      </trk>
    </gpx>
    """.utf8)

let tcxFile = Data("""
    <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
      <Activities><Activity Sport="Biking">
        <Lap StartTime="2025-05-02T08:00:00+08:00">
          <TotalTimeSeconds>10</TotalTimeSeconds><DistanceMeters>50</DistanceMeters><Calories>8</Calories>
          <Track>
            <Trackpoint><Time>2025-05-02T00:00:00Z</Time><Position><LatitudeDegrees>10</LatitudeDegrees>
              <LongitudeDegrees>11</LongitudeDegrees></Position><AltitudeMeters>12</AltitudeMeters>
              <DistanceMeters>5000</DistanceMeters><HeartRateBpm><Value>125</Value></HeartRateBpm></Trackpoint>
            <Trackpoint><Time>2025-05-02T00:00:10Z</Time><HeartRateBpm><Value>135</Value></HeartRateBpm></Trackpoint>
          </Track>
        </Lap>
        <Lap StartTime="2025-05-02T00:00:20Z">
          <TotalTimeSeconds>15.5</TotalTimeSeconds><DistanceMeters>60</DistanceMeters>
          <Track><Trackpoint><Time>2025-05-02T00:00:20Z</Time><Position><LatitudeDegrees>12</LatitudeDegrees>
            <LongitudeDegrees>13</LongitudeDegrees></Position><Extensions><TPX><Speed>3</Speed></TPX></Extensions>
          </Trackpoint></Track>
        </Lap>
        <Notes>Private</Notes><Creator><Name>Wahoo ELEMNT</Name></Creator>
      </Activity></Activities>
    </TrainingCenterDatabase>
    """.utf8)

struct WorkoutFileXMLTests {
    @Test func `TCX uses laps for distance and gaps and ignores notes and calories`() throws {
        let item = try #require(decode(tcxFile).first)
        let w = item.workout
        #expect(w.activity == .cycling && item.source.kind == .wahoo)
        #expect(w.elapsedDuration == 35.5 && w.distanceMeters == 110 && w.activeEnergyKilocalories == nil)
        #expect(w.title == nil && w.notes == nil)
        #expect(w.pauses == [DateInterval(start: w.start + 10, duration: 10)])
        #expect(item.route.first?.altitude == 12 && item.route.last?.speed == 3)
        #expect(item.route.map(\.startsSegment) == [nil, true])
        #expect(item.heartRate.map(\.bpm) == [125, 135])
    }

    @Test func `GPX reads fractional times any extension prefix and segment breaks`() throws {
        let item = try #require(decode(gpxFile).first)
        #expect(item.workout.activity == .trailRun && item.workout.title == "Out & back")
        #expect(item.workout.distanceMeters == nil && item.workout.elapsedDuration == 30)
        #expect(item.workout.pauses.isEmpty && item.source.kind == .file)
        #expect(item.route.map(\.startsSegment) == [nil, nil, true])
        #expect(item.route.first?.speed == 2.4 && item.route.first?.altitude == 100)
        #expect(item.heartRate.map(\.bpm) == [100, 155])
        #expect(item.workout.averageHeartRate == 105 && item.workout.maximumHeartRate == 155)
    }

    @Test func `GPX joins close tracks of the same type and keeps other workouts separate`() throws {
        func track(_ type: String, _ minute: String) -> String {
            """
            <trk><type>\(type)</type><trkseg>
            <trkpt lat="10" lon="12"><time>2025-05-01T00:\(minute):00Z</time><distance>0</distance></trkpt>
            <trkpt lat="11" lon="12"><time>2025-05-01T00:\(minute):10Z</time><distance>30</distance></trkpt>
            </trkseg></trk>
            """
        }
        let tracks = track("hiking", "00") + track("Hike", "01") + track("Hiking", "04") + track("strange", "05")
        let items = try decode(Data("<gpx creator='Zepp'>\(tracks)</gpx>".utf8))
        #expect(items.map(\.workout.activity) == [.hiking, .hiking, .custom])
        #expect(items.first?.route.map(\.startsSegment) == [nil, nil, true, nil])
        #expect(items.first?.source.kind == .amazfit && items.last?.isActivityKnown == false)
        #expect(items.first?.workout.distanceMeters == 60 && items.last?.workout.distanceMeters == 30)
        #expect(throws: WorkoutFileError.tooLarge) {
            try decode(Data("<gpx>\(String(repeating: tracks, count: 8))</gpx>".utf8))
        }
    }

    @Test func `planned routes missing times malformed XML and entities are rejected`() {
        for xml in ["<gpx><rte/><wpt/></gpx>", "<gpx><trk><trkseg><trkpt lat='1' lon='2'/></trkseg></trk></gpx>",
                    "<TrainingCenterDatabase><Courses><Course/></Courses></TrainingCenterDatabase>"] {
            #expect(throws: WorkoutFileError.noWorkout) { try decode(Data(xml.utf8)) }
        }
        for xml in ["<gpx><trk>", "<!DOCTYPE gpx [<!ENTITY name 'a'>]><gpx>&name;</gpx>"] {
            #expect(throws: WorkoutFileError.damaged) { try decode(Data(xml.utf8)) }
        }
        #expect(throws: WorkoutFileError.unsupported) { try decode(Data("<html/>".utf8)) }
    }

    @Test func `a stray date neither stretches a workout nor hides that it is broken`() throws {
        func track(_ offsets: [Int]) -> Data {
            let start = Date(timeIntervalSince1970: 1_746_057_600)
            let points = offsets.map { "<trkpt lat='10' lon='12'><time>\((start + Double($0)).formatted(.iso8601))</time></trkpt>" }
            return Data("<gpx><trk><type>running</type><trkseg>\(points.joined())</trkseg></trk></gpx>".utf8)
        }
        let run = Array(stride(from: 0, through: 600, by: 10)), day = 86_400
        // Years away, a day away, and before the start.
        for stray in [900 * day / 10, day, -5 * day] {
            let workout = try #require(decode(track(run + [stray])).first)
            #expect(workout.workout.elapsedDuration == 600)
            #expect(workout.route.count == run.count)
        }
        // An overnight break stays part of one long recording.
        let night = try decode(track(run + run.map { $0 + 14 * 3600 }))
        #expect(night.map(\.workout.elapsedDuration) == [14 * 3600 + 600])
        // No part is clearly the workout.
        #expect(throws: WorkoutFileError.damaged) { try decode(track(run + run.map { $0 + 5 * day })) }
        let endless = track(Array(stride(from: 0, through: 3 * day, by: 600)))
        #expect(throws: WorkoutFileError.tooLong) { try decode(endless) }
        let archive = try WorkoutFile.read(zip([endless, track(run)]), timeZone: .gmt)
        #expect(archive.workouts.count == 1 && archive.unreadable == 1)
    }

    @Test func `thinning keeps segment boundaries and endpoints`() throws {
        var points: [FilePoint] = []
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for i in 0...40_000 {
            points.append(FilePoint(time: base + Double(i), latitude: 5, longitude: 6, segment: i == 791))
        }
        let reader = WorkoutReader(timeZone: .gmt)
        try FileRecording().save(to: reader, start: base, end: base + 40_000, points: points[...])
        let route = try #require(reader.items.first?.route)
        #expect(route.count == 20_000 && route.first?.timestamp == base && route.last?.timestamp == base + 40_000)
        #expect(route.first(where: { $0.startsSegment == true })?.timestamp == base + 791)
    }

    @Test func `unknown TCX activities and GPX tracks without a type can still match any family`() throws {
        let other = String(decoding: tcxFile, as: UTF8.self).replacingOccurrences(of: "Biking", with: "Other")
        #expect(try decode(Data(other.utf8)).first?.isActivityKnown == false)
        let xml = String(decoding: gpxFile, as: UTF8.self).replacingOccurrences(of: "<type>Trail_Running</type>", with: "")
        for (name, brand): (String, SourceKind) in [("Apple", .file), ("Apple Watch", .appleWatch), ("Mi Fitness", .xiaomi),
                                                   ("COROS", .coros), ("Fitbit", .fitbit), ("Samsung", .samsung)] {
            let item = try #require(decode(Data(xml.replacingOccurrences(of: "Strava", with: name).utf8)).first)
            #expect(!item.isActivityKnown && item.source.kind == brand)
        }
    }
}
