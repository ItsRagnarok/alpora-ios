import Foundation
import CoreLocation

/// One accepted GPS point of a recording.
struct TrackingPoint: Codable, Hashable {
    let lat: Double
    let lon: Double
    let ele: Double?
    let time: Date
    /// First point after the start, a pause or an interruption (new GPX segment).
    let startsSegment: Bool

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

// MARK: - Finished recordings

/// A finished recording: `Application Support/AlporaRecordings/<id>.json`.
/// Kept only on this phone (there is no server copy).
struct TrackingRecording: Codable, Identifiable, Hashable {
    let id: UUID
    let routeId: UUID
    let routeName: String
    let mountainGroup: String?
    let startDate: Date
    let endDate: Date
    let movingSeconds: TimeInterval
    let distanceMeters: Double
    let elevationGain: Double
    let maxAltitude: Double?
    let points: [TrackingPoint]

    static func == (a: TrackingRecording, b: TrackingRecording) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    var segments: [[TrackingPoint]] {
        var out: [[TrackingPoint]] = []
        for p in points {
            if p.startsSegment || out.isEmpty { out.append([]) }
            out[out.count - 1].append(p)
        }
        return out
    }
}

/// Reads and writes finished recordings. Safe from any thread.
enum TrackingRecordingStore {
    private static let directory: URL = TrackingFiles.directory("AlporaRecordings", backedUp: true)

    private static func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    static func save(_ recording: TrackingRecording) -> Bool {
        do {
            try JSONEncoder().encode(recording).write(to: fileURL(recording.id), options: .atomic)
            return true
        } catch {
            print("[Tracking] save failed: \(error)")
            return false
        }
    }

    /// Every recording, newest first.
    static func loadAll() -> [TrackingRecording] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(TrackingRecording.self, from: data)
            }
            .sorted { $0.startDate > $1.startDate }
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: fileURL(id))
    }

    /// Writes a GPX 1.1 file in the temporary directory, for the share sheet.
    static func writeGPX(_ recording: TrackingRecording) -> URL? {
        let day = CommunityFormat.isoDay.string(from: recording.startDate)
        let safeName = recording.routeName
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|\n"))
            .joined(separator: "-")
            .prefix(80)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Alpora \(safeName) \(day).gpx")
        do {
            try Data(gpx(recording).utf8).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    static func gpx(_ recording: TrackingRecording) -> String {
        let iso = ISO8601DateFormatter()
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Alpora" xmlns="http://www.topografix.com/GPX/1/1">
        <metadata><time>\(iso.string(from: recording.startDate))</time></metadata>
        <trk><name>\(xmlEscaped(recording.routeName))</name>

        """
        for segment in recording.segments {
            out += "<trkseg>\n"
            for p in segment {
                let ele = p.ele.map { String(format: "<ele>%.1f</ele>", $0) } ?? ""
                out += "<trkpt lat=\"\(p.lat)\" lon=\"\(p.lon)\">\(ele)<time>\(iso.string(from: p.time))</time></trkpt>\n"
            }
            out += "</trkseg>\n"
        }
        return out + "</trk>\n</gpx>\n"
    }

    private static func xmlEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

// MARK: - Recording in progress

/// Everything besides the points that is needed to continue a recording.
struct TrackingCheckpointState: Codable {
    var savedAt: Date
    var startDate: Date
    var pausedTotal: TimeInterval
    /// Set while the recording is paused.
    var pauseStart: Date?
    var distanceMeters: Double
    var elevationGain: Double
    var maxAltitude: Double?
    var progressMeters: Double
    var hasBeenOnRoute: Bool
    var pointCount: Int
}

/// The recording in progress, in `Application Support/AlporaActiveRecording`,
/// so a crash, a dead battery or a force-quit doesn't lose the hike:
/// `route.json` is written once, `track.csv` only grows, `state.json` is small.
enum TrackingCheckpointStore {
    private static var directory: URL { TrackingFiles.directory("AlporaActiveRecording", backedUp: false) }
    private static var routeURL: URL { directory.appendingPathComponent("route.json") }
    private static var trackURL: URL { directory.appendingPathComponent("track.csv") }
    private static var stateURL: URL { directory.appendingPathComponent("state.json") }

    static func begin(route: Route, state: TrackingCheckpointState) {
        clear()
        do {
            try JSONEncoder().encode(route).write(to: routeURL, options: .atomic)
            rewrite(points: [], state: state)
        } catch {
            print("[Tracking] checkpoint failed: \(error)")
        }
    }

    /// Replaces the points of the current recording. The old files stay until the
    /// new ones are complete, so a failure here never loses the recording.
    static func rewrite(points: [TrackingPoint], state: TrackingCheckpointState) {
        do {
            try Data(points.map(line).joined().utf8).write(to: trackURL, options: .atomic)
            write(state)
        } catch {
            print("[Tracking] checkpoint failed: \(error)")
        }
    }

    static func append(_ points: [TrackingPoint], state: TrackingCheckpointState) {
        do {
            if !points.isEmpty {
                let handle = try FileHandle(forWritingTo: trackURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(points.map(line).joined().utf8))
            }
            write(state)
        } catch {
            print("[Tracking] checkpoint failed: \(error)")
        }
    }

    static func load() -> (route: Route, state: TrackingCheckpointState, points: [TrackingPoint])? {
        guard let stateData = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(TrackingCheckpointState.self, from: stateData),
              let routeData = try? Data(contentsOf: routeURL),
              let route = try? JSONDecoder().decode(Route.self, from: routeData),
              let track = try? String(contentsOf: trackURL, encoding: .utf8) else { return nil }
        // Points past `pointCount` were written after the last complete state.
        let points = track.split(separator: "\n").prefix(state.pointCount).compactMap(parse)
        return (route, state, points)
    }

    static func clear() {
        // The state goes first: without it nothing is resumed.
        for url in [stateURL, routeURL, trackURL] { try? FileManager.default.removeItem(at: url) }
    }

    private static func write(_ state: TrackingCheckpointState) {
        try? JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    }

    /// "lat,lon,ele,unixTime,startsSegment"
    private static func line(_ p: TrackingPoint) -> String {
        "\(p.lat),\(p.lon),\(p.ele.map { "\($0)" } ?? ""),\(p.time.timeIntervalSince1970),\(p.startsSegment ? 1 : 0)\n"
    }

    private static func parse(_ line: Substring) -> TrackingPoint? {
        let f = line.split(separator: ",", omittingEmptySubsequences: false)
        guard f.count == 5, let lat = Double(f[0]), let lon = Double(f[1]), let time = Double(f[3]) else { return nil }
        return TrackingPoint(lat: lat, lon: lon, ele: Double(f[2]),
                             time: Date(timeIntervalSince1970: time), startsSegment: f[4] == "1")
    }
}

private enum TrackingFiles {
    static func directory(_ name: String, backedUp: Bool) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        var url = base.appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if !backedUp {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? url.setResourceValues(values)
            }
        }
        return url
    }
}
