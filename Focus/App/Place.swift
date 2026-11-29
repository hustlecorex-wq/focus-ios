import CoreLocation
import Foundation

/// Where he is, which decides how strict the browser is. At home it is strict; away from home
/// curiosity passes. Anything unsure counts as home. The position is compared on the phone and
/// never sent anywhere: the model is only told which rules to use.
@MainActor
final class Place: NSObject, ObservableObject {
    static let shared = Place()

    enum Status: Equatable {
        case home
        case away
        case noHome       // no home saved yet
        case notAsked     // the location question has not been asked
        case denied       // location is off for Focus
        case approximate  // Precise Location is off
        case finding      // no position yet
    }

    /// This close to home is home. Leaving takes 100 m more, so the edge does not flicker.
    static let radius: CLLocationDistance = 150
    static let leaveMargin: CLLocationDistance = 100
    static let roughest: CLLocationAccuracy = 500
    static let freshFor: TimeInterval = 300
    /// A new home counts after a day: otherwise moving it is the way to switch strict off.
    static let moveWait: TimeInterval = 24 * 3600

    @Published private(set) var status: Status = .finding
    /// When a saved new home starts to count.
    @Published private(set) var movesAt: Date?

    var away: Bool { status == .away }

    private let manager = CLLocationManager()
    private var last: CLLocation?

    private var store: Store { Store.shared }

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        #if DEBUG
        // CI screenshots: `-fxHome lat,lon` saves a home at once. Not in the TestFlight build.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "-fxHome"), i + 1 < args.count {
            let parts = args[i + 1].split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 {
                Store.shared.update {
                    $0.home = Spot(lat: parts[0], lon: parts[1])
                    $0.nextHome = nil
                }
            }
        }
        #endif
        evaluate()
    }

    private var allowed: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }

    /// The app came to the front.
    func resume() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        if allowed { manager.startUpdatingLocation() }
        evaluate()
    }

    /// The app left the front: the browser is not judging anything, so no position is needed.
    func pause() {
        manager.stopUpdatingLocation()
    }

    func ask() {
        manager.requestWhenInUseAuthorization()
    }

    /// The answer for a decision about to be made. Waits up to three seconds for a position.
    func settledAway() async -> Bool {
        evaluate()
        if status == .finding {
            manager.stopUpdatingLocation()
            manager.startUpdatingLocation()
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if status != .finding { break }
            }
        }
        return away
    }

    /// Makes this place home: at once the first time, after a day when home already exists.
    /// False when there is no exact position yet.
    func setHomeHere() -> Bool {
        guard let fix = last, Date().timeIntervalSince(fix.timestamp) < Self.freshFor,
              fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= Self.radius else {
            if allowed { manager.startUpdatingLocation() }
            return false
        }
        let spot = Spot(lat: fix.coordinate.latitude, lon: fix.coordinate.longitude)
        store.update { data in
            if data.home == nil {
                data.home = spot
                data.nextHome = nil
            } else {
                data.nextHome = PendingSpot(spot: spot, from: Date().addingTimeInterval(Self.moveWait))
            }
        }
        evaluate()
        return true
    }

    func cancelMove() {
        store.update { $0.nextHome = nil }
        evaluate()
    }

    private func take(_ fix: CLLocation) {
        last = fix
        evaluate()
    }

    func evaluate() {
        if let next = store.data.nextHome, Date() >= next.from {
            store.update { data in
                data.home = next.spot
                data.nextHome = nil
            }
        }
        if movesAt != store.data.nextHome?.from { movesAt = store.data.nextHome?.from }
        set(current())
    }

    private func current() -> Status {
        switch manager.authorizationStatus {
        case .notDetermined: return .notAsked
        case .denied, .restricted: return .denied
        default: break
        }
        if manager.accuracyAuthorization == .reducedAccuracy { return .approximate }
        guard let home = store.data.home else { return .noHome }
        guard let fix = last, Date().timeIntervalSince(fix.timestamp) < Self.freshFor,
              fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= Self.roughest else { return .finding }
        // As close as the position allows: if he may be at home, he is at home.
        let distance = fix.distance(from: CLLocation(latitude: home.lat, longitude: home.lon)) - fix.horizontalAccuracy
        let limit = status == .away ? Self.radius : Self.radius + Self.leaveMargin
        return distance <= limit ? .home : .away
    }

    private func set(_ next: Status) {
        guard next != status else { return }
        let wasAway = away
        status = next
        if wasAway != away { Browser.shared.placeChanged() }
    }
}

extension Place: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last else { return }
        Task { @MainActor in self.take(fix) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.resume() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.evaluate() }
    }
}
