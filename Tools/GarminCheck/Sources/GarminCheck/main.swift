import FITSwiftSDK
import Foundation

// Usage: garmin-check --key-file <path> [--activity <id>] [--days <n>]
// Downloads files into local-data/garmin-check/ (git-ignored: real rides contain your locations).
// Never prints the API key, the bearer token or any GPS coordinates.

let baseURL = URL(string: "https://personal.connectapi.garmin.com")!
let arguments = CommandLine.arguments
func argument(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}

guard let keyFile = argument("--key-file") else {
    print("usage: garmin-check --key-file <path> [--activity <id>] [--days <n>]")
    exit(2)
}
let apiKey = try String(contentsOfFile: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
let outputDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: "local-data/garmin-check", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

struct HTTPFailure: Error, CustomStringConvertible {
    var status: Int
    var body: String
    var description: String { "HTTP \(status): \(body.prefix(300))" }
}

func send(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
        throw HTTPFailure(status: status, body: String(decoding: data, as: UTF8.self))
    }
    return data
}

// 1. Exchange the API key for a bearer token (a JWT).
print("== Token")
var tokenRequest = URLRequest(url: baseURL.appending(path: "/personalapitoken-service/personal-api/personal-api-key/token"))
tokenRequest.httpMethod = "POST"
tokenRequest.setValue("*/*", forHTTPHeaderField: "Accept")
tokenRequest.setValue("ApiKey \(apiKey)", forHTTPHeaderField: "Authorization")
let token = String(decoding: try await send(tokenRequest), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
if let payloadPart = token.split(separator: ".").dropFirst().first {
    var base64 = payloadPart.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
    if let data = Data(base64Encoded: base64),
       let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let exp = claims["exp"] as? Double {
        let lifetime = Date(timeIntervalSince1970: exp).timeIntervalSinceNow
        print("ok, expires in \(Int(lifetime / 3600)) h")
    }
}

func get(_ path: String, query: [URLQueryItem] = [], accept: String = "application/json") async throws -> Data {
    var components = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
    if !query.isEmpty { components.queryItems = query }
    var request = URLRequest(url: components.url!)
    request.setValue(accept, forHTTPHeaderField: "Accept")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return try await send(request)
}

// 2. List recent activities.
let days = Int(argument("--days") ?? "30") ?? 30
let isoDay = Date.ISO8601FormatStyle().year().month().day()
let listData = try await get("/activitylist-service/activities/search/activities", query: [
    URLQueryItem(name: "start", value: "0"),
    URLQueryItem(name: "limit", value: "20"),
    URLQueryItem(name: "startDate", value: Date.now.addingTimeInterval(-Double(days) * 86_400).formatted(isoDay)),
    URLQueryItem(name: "endDate", value: Date.now.formatted(isoDay)),
])
try listData.write(to: outputDirectory.appending(path: "activities.json"))
let activities = (try JSONSerialization.jsonObject(with: listData) as? [[String: Any]]) ?? []

print("\n== Activities, last \(days) days (\(activities.count))")
func typeKey(_ activity: [String: Any]) -> String {
    (activity["activityType"] as? [String: Any])?["typeKey"] as? String ?? "?"
}
for activity in activities {
    let id = activity["activityId"].map { "\($0)" } ?? "?"
    let start = activity["startTimeLocal"] as? String ?? "?"
    let power = activity["avgPower"].map { "\($0) W" } ?? "no power"
    print("\(id)  \(start)  \(typeKey(activity))  \(activity["activityName"] as? String ?? "")  [\(power)]")
}
if let first = activities.first {
    print("\nFields in an activity summary: \(first.keys.sorted().joined(separator: ", "))")
}

// 3. Choose a ride: --activity, else the newest cycling activity with power.
let chosen: [String: Any]?
if let id = argument("--activity") {
    chosen = activities.first { "\($0["activityId"] ?? "")" == id } ?? ["activityId": id]
} else {
    chosen = activities.first { typeKey($0).contains("cycling") && $0["avgPower"] != nil }
        ?? activities.first { typeKey($0).contains("cycling") }
}
guard let chosen, let activityID = chosen["activityId"].map({ "\($0)" }) else {
    print("\nNo cycling activity found. Re-run with --activity <id> or a larger --days.")
    exit(1)
}

// 4. Download the original file (a ZIP) and extract it.
print("\n== Download \(activityID)")
let zipData = try await get("/download-service/files/activity/\(activityID)",
                            accept: "application/zip, application/x-zip-compressed, application/octet-stream")
let zipURL = outputDirectory.appending(path: "\(activityID).zip")
try zipData.write(to: zipURL)
let extractDirectory = outputDirectory.appending(path: activityID, directoryHint: .isDirectory)
try? FileManager.default.removeItem(at: extractDirectory)
let unzip = Process()
unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
unzip.arguments = ["-x", "-k", zipURL.path, extractDirectory.path]
try unzip.run()
unzip.waitUntilExit()
let extracted = try FileManager.default.contentsOfDirectory(at: extractDirectory, includingPropertiesForKeys: [.fileSizeKey])
print("zip \(zipData.count / 1024) KB → \(extracted.map { "\($0.lastPathComponent) (\((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0).map { $0 / 1024 } ?? 0) KB)" }.joined(separator: ", "))")

// 5. Decode each FIT file and report what it contains.
for file in extracted where file.pathExtension.lowercased() == "fit" {
    print("\n== \(file.lastPathComponent)")
    let decoder = Decoder(stream: FITSwiftSDK.InputStream(data: try Data(contentsOf: file)))
    let listener = FitListener()
    decoder.addMesgListener(listener)
    try decoder.read()
    let messages = listener.fitMessages

    for fileID in messages.fileIdMesgs {
        let product = (try? fileID.getGarminProduct()).flatMap { $0 }.map { "\($0)" } ?? fileID.getProduct().map { "\($0)" } ?? "?"
        print("file_id: type \(fileID.getType().map { "\($0)" } ?? "?"), manufacturer \(fileID.getManufacturer().map { "\($0)" } ?? "?"), product \(product)")
    }
    let devices = Set(messages.deviceInfoMesgs.compactMap { $0.getProductName() })
    if !devices.isEmpty { print("devices: \(devices.sorted().joined(separator: ", "))") }
    for session in messages.sessionMesgs {
        print("session: \(session.getSport().map { "\($0)" } ?? "?") / \(session.getSubSport().map { "\($0)" } ?? "?"), "
              + "\(Int((session.getTotalTimerTime() ?? 0) / 60)) min, \(String(format: "%.1f", (session.getTotalDistance() ?? 0) / 1000)) km, "
              + "avg power \(session.getAvgPower().map { "\($0) W" } ?? "none")")
    }

    let records = messages.recordMesgs
    let times = records.compactMap { $0.getTimestamp()?.date }
    let intervals = zip(times.dropFirst(), times).map { $0.timeIntervalSince($1) }.sorted()
    let median = intervals.isEmpty ? 0 : intervals[intervals.count / 2]
    print("records: \(records.count), median interval \(median) s")

    func coverage(_ name: String, _ has: (RecordMesg) -> Bool) {
        let count = records.filter(has).count
        let percent = records.isEmpty ? 0 : Double(count) / Double(records.count) * 100
        print("  \(name.padding(toLength: 18, withPad: " ", startingAt: 0)) \(String(format: "%5.1f", percent))%  (\(count))")
    }
    coverage("power", { $0.getPower() != nil })
    coverage("cadence", { $0.getCadence() != nil })
    coverage("heart rate", { $0.getHeartRate() != nil })
    coverage("speed", { $0.getEnhancedSpeed() != nil || $0.getSpeed() != nil })
    coverage("GPS", { $0.getPositionLat() != nil })
    coverage("altitude", { $0.getEnhancedAltitude() != nil || $0.getAltitude() != nil })
    coverage("temperature", { $0.getTemperature() != nil })
    coverage("L/R balance", { $0.getLeftRightBalance() != nil })

    let powers = records.compactMap { $0.getPower() }.map(Double.init)
    if !powers.isEmpty {
        print("  power from records: avg \(Int(powers.reduce(0, +) / Double(powers.count))) W, max \(Int(powers.max()!)) W")
    }
    if let apiPower = chosen["avgPower"] { print("  power from activity list: avg \(apiPower) W") }
}
print("\nFiles saved in \(outputDirectory.path) (git-ignored).")
