import Capacitor
import CoreLocation
import Foundation
import UIKit
import WebKit

/// CampusFence — geofence wake-up for the Mikata auto-attendance feature.
///
/// Design (2026-12-08, replaces the continuous background watcher on iOS):
/// - The JS side registers a few generous CLCircularRegions ("fences")
///   covering the campus. Region monitoring is done by iOS itself, so no
///   location updates run while the app is in the background and the iOS
///   location arrow does NOT stay lit.
/// - When the device enters a fence, iOS wakes (or relaunches, if the app
///   was terminated) the app; this plugin then takes ONE one-shot fix via
///   `requestLocation()` and hands it to JS as a `fenceEnter` event. The JS
///   side runs the precise judgement (`geoOnCampusAt`) and the attendance
///   gate, so the generous fence radius never decides attendance by itself.
/// - Entry events (master5, 2026-12-14 — GEO-AUDIT S1/S2/S3): a fence fix
///   is also persisted ON THIS DEVICE ONLY (UserDefaults, capped at 200)
///   as an "entry event" carrying the fix's own timestamp. The JS side
///   drains them via `getPendingFixes()` on every launch / sync and
///   judges attendance RETROACTIVELY by the fix time (which class met
///   at that time on that date), not by the processing time. Once the
///   JS side has settled an entry it calls `ackEntryEvents` and the
///   stored copy is deleted. Entry events are never sent anywhere, and
///   the attendance records the JS side keeps contain no coordinates.
/// - Duplicate-fix collapse (2026-12-19, ported from Sophia round68):
///   several entry paths can reach `handleEntry` within seconds of
///   one wake (load()'s requestState, registerFences' requestState,
///   a fence crossing, an SLC-triggered state check, a JS boot-time
///   requestCurrentFix). Each used to take its own `requestLocation()`
///   once the previous finished, and iOS counts every background fix
///   session toward its periodic background-location reminder. When
///   the newest persisted entry fix is at most 120 s old, that fix IS
///   the position evidence for this arrival and no new fix is taken;
///   a waiting `requestCurrentFix` call is resolved with the stored
///   fix instead. Evidence generation/storage/retention is untouched:
///   crossing and state events are persisted before `handleEntry` is
///   reached, and entry events are neither created nor deleted here.
/// - `startUpdatingLocation` is never called anywhere in this plugin.
/// - master26 (2026-12-21, ported from Komazawa master58): stale-web-
///   content guard. On the first launch after the app version/build
///   changes, load() removes ONLY the WKWebView HTTP caches (disk +
///   memory) from the default website data store, so a new build can
///   never be served the previous build's cached web files. No other
///   website data type is touched — local storage, cookies, IndexedDB
///   and the Firebase Auth session survive; see
///   clearWebHTTPCacheIfBuildChanged().
/// - `requestCurrentFix` (Tokyo Women master2, 2026-12-12) lets JS ask
///   for the same one-shot fix on demand — used when the map tab
///   opens, so an off-campus user (for whom no fence entry can ever
///   fire) still gets a real position for the map's status line
///   instead of "not acquired" forever. The fix is resolved to the
///   waiting call AND delivered through the normal fenceEnter path,
///   so the JS judgement is identical.
///
/// Terminated-app relaunch: region definitions + the enabled flag are kept
/// in UserDefaults. On `load()` (which also runs when iOS relaunches the
/// app for a region event) monitoring is restored and `requestState` is
/// asked for each region; an `.inside` answer is treated as an entry, the
/// resulting fix is persisted as an entry event, and the JS side drains it
/// via `getPendingFixes()` right after its boot-time `registerFences`
/// call — even if the process dies again before the WebView comes up,
/// the entry event survives on disk for the next launch.
///
/// Provenance (master7, 2026-12-14): fixes carry how their presence was
/// established, because the evidence differs.
/// - A fence CROSSING (`didEnterRegion`) is a timestamped entry: the fix
///   is a plain entry event and the JS side may match it against the
///   class window INCLUDING the 45-minute arrival lead.
/// - A `requestState` answer (manual launch, relaunch restore, or an
///   SLC wake) only proves "inside NOW"; the entry time is unknown.
///   Those fixes are tagged `viaState: true` (plus `wake: "slc"` when a
///   Significant Location Change triggered the state check), and the JS
///   side records attendance from them ONLY when the class is actually
///   in session at the fix time — never from the arrival lead window.
///   See GEO-AUDIT §10 for the reasoning.
///
/// Significant Location Change (master7): SLC monitoring runs alongside
/// region monitoring while attendance is enabled, to maximise the
/// chance iOS wakes/relaunches the app (a fence crossing can be missed;
/// a ~500 m move usually is not). An SLC delivery never judges anything
/// by itself — it only triggers `requestState` for the monitored
/// regions, which funnels into the state path above. NOTE: after a
/// user force-quit (swipe), Apple sets a documented flag that prevents
/// background relaunch; there is NO documented way around it, and this
/// plugin does not claim one. The state path on the next MANUAL launch
/// is the fallback for that case (GEO-AUDIT §10).
///
/// Stay-based judgement (master8, 2026-12-14 — GEO-AUDIT §11): being on
/// campus BEFORE a class is not attendance; attendance requires
/// presence DURING the class window. The JS side therefore judges a
/// STAY — the interval from entry to exit — against each class window.
/// For that, region EXIT crossings are persisted exactly like entries:
/// `didExitRegion` stores an exit event (region id + the time iOS
/// delivered the crossing, capped at 200, on-device only) in
/// `campusFence.exits.v1`, notifies a live WebView via `fenceExit`,
/// and unprocessed exits are returned by `getPendingFixes` (under
/// `exits`) and removed by the same `ackEntryEvents` call once the JS
/// side has taken ownership of them. No one-shot fix is taken for an
/// exit: the crossing of the generous fence is itself the evidence of
/// leaving, and the precise judgement circle only gates presence.
/// Caveat kept honest in GEO-AUDIT §11: iOS may deliver an exit some
/// minutes after the actual crossing; the JS side treats the delivery
/// time as the stay end, and never lets an exit EXTEND a stay's proven
/// presence beyond the last precise presence proof when the stay is
/// closed by an off-campus fix instead.
///
/// CLMonitor DISABLED (crash fix, 2026-12-16 — the Hosei final34
/// shape): master10 (2026-12-15, SPEC-AUDIT-4UNIV 3d) ran CLMonitor
/// (iOS 17+) ALONGSIDE the fences and SLC as an additive third
/// source. That build crashed at launch on Yasuhiro's device, and
/// every MIKATA launch crash so far has traced back to CLMonitor
/// creation: Hosei builds 33–35 died inside CLMonitor.init
/// (NSAssertionHandler failure, EXC_CRASH/SIGABRT — see the Hosei
/// final34 notes), and Hosei was fixed on a real device by
/// creating NO CLMonitor at all. Tokyo Women's creation code
/// matches the audited Sophia shape, yet the device still
/// crashes, so this build adopts the Hosei-proven form:
/// - `clMonitorEnabled` below is a compile-time `false`, and
///   every route that could reach CLMonitor creation funnels
///   through `monitorGateClosed` (the constant, OR the runtime
///   kill switch `campusFence.monitor.disabled.v1`). The
///   CLMonitor code itself (helper actor, monitor name, event
///   persistence) is kept intact and unreachable, so re-enabling
///   is a one-line flip once a creation context is proven safe
///   on a real device.
/// - `getMonitorState` never creates a monitor while the gate is
///   closed: it answers from the persisted last monitor event
///   (normally state "unknown" / date 0, which the JS reconcile
///   treats as "no data" and ignores), so the plugin API contract
///   the Web side relies on is unchanged.
/// - Attendance judgement continues entirely on the pre-CLMonitor
///   path — CLCircularRegion fence entry/exit events + SLC wakes
///   + the Web-side stay judgement (the master5/7/8 design) —
///   which is exactly the configuration Hosei ships.
@objc(CampusFencePlugin)
public class CampusFencePlugin: CAPPlugin, CAPBridgedPlugin, CLLocationManagerDelegate {
    public let identifier = "CampusFencePlugin"
    public let jsName = "CampusFence"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "registerFences", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "unregisterFences", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getPendingFixes", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ackEntryEvents", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getAuthorizationStatus", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "requestCurrentFix", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "openAppSettings", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "requestAlwaysAuthorization", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getMonitorState", returnType: CAPPluginReturnPromise)
    ]

    private let defaultsRegionsKey = "campusFence.regions.v1"
    /// master26: last launched "short (build)" string for the
    /// build-change web-cache guard (Komazawa master58, same key).
    private let defaultsLaunchedBuildKey = "mikata.launchedBuild.v1"
    private let defaultsEnabledKey = "campusFence.enabled.v1"
    /// Persisted fence entry events (master5). Unlike the old in-memory
    /// buffer, these survive process death until the JS side settles
    /// and acks them.
    private let defaultsEntriesKey = "campusFence.entries.v1"
    /// Persisted fence EXIT events (master8). Same durability contract
    /// as the entries: they survive process death until the JS side
    /// takes ownership of them (stay store) and acks them.
    private let defaultsExitsKey = "campusFence.exits.v1"
    /// Persisted fence CROSSING events (crashfix-combined audit,
    /// 2026-12-16). Hosei final34 shape: the crossing itself —
    /// enter / state-inside / state-outside, with its own timestamp —
    /// is durable evidence in its own right, independent of whether
    /// the one-shot fix that follows succeeds, comes back coarse, or
    /// never arrives. Before this store existed, an entry whose fix
    /// failed or was coarse left NO evidence at all: the JS side
    /// could neither prove presence nor prove a post-start arrival
    /// (the absence-evidence chain was broken at the recording step).
    /// Same durability contract as entries/exits: survives process
    /// death until the JS side takes ownership and acks the id.
    private let defaultsCrossingsKey = "campusFence.crossings.v1"

    private let manager = CLLocationManager()
    private var managerReady = false

    /// One-shot fix state (at most one requestLocation in flight).
    private var fixInFlight = false
    private var fixRegionId: String = ""
    /// The JS call waiting on an on-demand one-shot fix
    /// (requestCurrentFix), if any. Resolved by finishFix, rejected
    /// by finishWithoutFix, alongside the fenceEnter delivery.
    private var oneShotCall: CAPPluginCall?
    private var fixTimeoutWork: DispatchWorkItem?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// D3 (master5): when the first fix of a one-shot is too coarse
    /// (> 250 m) to judge attendance with, it is kept as a fallback
    /// candidate and ONE retry is issued after a short wait, so a
    /// precise fix that arrives moments later is not thrown away.
    private var coarseCandidate: CLLocation?
    private var coarseRetried = false
    private var coarseRetryWork: DispatchWorkItem?

    /// Provenance of the in-flight one-shot (master7): true when the
    /// fix was triggered by a `requestState` presence check rather than
    /// a fence crossing. A real crossing that joins an in-flight state
    /// fix clears this (the crossing is the stronger evidence).
    private var fixViaState = false
    /// Wake source for a state-triggered fix: "slc" when a Significant
    /// Location Change delivery led to the state check, else "state".
    /// Set just before SLC-triggered `requestState` calls and consumed
    /// by `didDetermineState`.
    private var pendingStateWake: String?
    /// Wake source captured for the in-flight one-shot (see above).
    private var fixWake: String?
    /// Whether SLC monitoring is currently started by this plugin.
    private var slcActive = false

    /// CLMonitor (master10): last monitor event persisted from the
    /// events stream (state + the event's own date), used as a
    /// fallback when the record cannot be read.
    private let defaultsMonitorStateKey = "campusFence.clmonitorState.v1"

    /// Crash fix (2026-12-16, Hosei final34 shape) — CLMonitor
    /// DISABLED at the source level. This constant is a
    /// compile-time `false`: while it stands, `monitorGateClosed`
    /// is always true and no code path in this build creates a
    /// CLMonitor. The CLMonitor code below is kept intact and
    /// unreachable so re-enabling stays a one-line flip.
    private static let clMonitorEnabled = false

    /// True whenever CLMonitor must not be created or started:
    /// the compile-time gate above is closed, or the runtime kill
    /// switch was set (same key name as the sibling apps).
    private var monitorGateClosed: Bool {
        !Self.clMonitorEnabled
            || UserDefaults.standard.bool(forKey: "campusFence.monitor.disabled.v1")
    }
    /// CLMonitor helper holder, boxed as Any because the helper type
    /// is @available(iOS 17.0) while the deployment target is 15.0.
    /// Every access is inside an `if #available(iOS 17.0, *)` branch
    /// or an @available method (the round-56 isolation shape).
    /// While the gate is closed the helper is never instantiated.
    private var monitorHelperHolder: Any?
    private var monitorActive = false
    /// Fresh monitor name (master10). Never reused from another app
    /// or build, and nothing in this file ever deletes a monitor or
    /// a record.
    private let monitorName = "tokyowomens.campus.v1"
    private let monitorConditionId = "campus-center"

    // MARK: - Lifecycle

    @objc public override func load() {
        clearWebHTTPCacheIfBuildChanged()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.manager.delegate = self
            self.manager.desiredAccuracy = kCLLocationAccuracyBest
            // Deliberately NOT set: allowsBackgroundLocationUpdates — that
            // flag is only for continuous updates, which this plugin never
            // starts. Region monitoring + one-shot fixes do not need it.
            self.managerReady = true
            self.restoreMonitoringIfNeeded(requestState: true)
        }
    }


    /// master26 (2026-12-21, ported from Komazawa master58): on the
    /// first launch after the app version/build changes, remove ONLY
    /// the WKWebView HTTP caches (disk + memory) from the default
    /// website data store, so the new build can never be served the
    /// previous build's cached web files. The removal set contains
    /// exactly those two cache types and nothing else: local storage,
    /// session storage, IndexedDB, cookies and all other website data
    /// types are left untouched, so app data and the Firebase Auth
    /// session (IndexedDB-backed web persistence) survive. Gated by a
    /// UserDefaults record of the last launched "short (build)"
    /// string; launches of the same build do nothing.
    private func clearWebHTTPCacheIfBuildChanged() {
        let info = Bundle.main.infoDictionary
        let short = (info?["CFBundleShortVersionString"] as? String) ?? ""
        let build = (info?["CFBundleVersion"] as? String) ?? ""
        let current = short + " (" + build + ")"
        let defaults = UserDefaults.standard
        if defaults.string(forKey: defaultsLaunchedBuildKey) == current { return }
        defaults.set(current, forKey: defaultsLaunchedBuildKey)
        let cacheTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        WKWebsiteDataStore.default().removeData(
            ofTypes: cacheTypes,
            modifiedSince: Date(timeIntervalSince1970: 0)) { }
    }

    // MARK: - Plugin methods (called from JS)

    @objc func registerFences(_ call: CAPPluginCall) {
        guard let raw = call.getArray("regions"), !raw.isEmpty else {
            return call.reject("registerFences: 'regions' must be a non-empty array")
        }
        var regions: [PluginCallResultData] = []
        for item in raw {
            guard let dict = item as? [String: Any],
                  let lat = Self.doubleValue(dict["latitude"] ?? dict["lat"]),
                  let lon = Self.doubleValue(dict["longitude"] ?? dict["lon"]),
                  let radius = Self.doubleValue(dict["radiusM"] ?? dict["radius"]) else {
                return call.reject("registerFences: each region needs numeric latitude/longitude/radiusM")
            }
            let id = (dict["id"] as? String) ?? "campus"
            regions.append(["id": id, "latitude": lat, "longitude": lon, "radius": radius])
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve() }
            self.ensureManager()
            // Persist so a terminated app can restore monitoring on relaunch.
            UserDefaults.standard.set(regions, forKey: self.defaultsRegionsKey)
            UserDefaults.standard.set(true, forKey: self.defaultsEnabledKey)

            let status = self.manager.authorizationStatus
            if status == .notDetermined {
                // First ask. iOS shows the permission prompt; monitoring is
                // started from locationManagerDidChangeAuthorization once
                // the user decides.
                self.manager.requestAlwaysAuthorization()
            }
            let monitoring = self.startMonitoring(regions: regions)
            // If we are already inside a fence, that counts as an entry.
            for region in self.monitoredRegions(ours: regions) {
                self.manager.requestState(for: region)
            }
            call.resolve([
                "status": Self.authString(status),
                "monitoring": monitoring
            ])
        }
    }

    @objc func unregisterFences(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve() }
            self.ensureManager()
            let ids = Set(self.persistedRegions().map { $0["id"] as? String ?? "" })
            UserDefaults.standard.set(false, forKey: self.defaultsEnabledKey)
            UserDefaults.standard.removeObject(forKey: self.defaultsRegionsKey)
            for region in self.manager.monitoredRegions where ids.contains(region.identifier) {
                self.manager.stopMonitoring(for: region)
            }
            // SLC is tied to the same enabled flag as the fences.
            self.stopSignificantLocationChanges()
            // Attendance is off: unprocessed entry events are dropped
            // with the fences, so a later re-enable never replays them.
            UserDefaults.standard.removeObject(forKey: self.defaultsEntriesKey)
            // Unprocessed exit events are dropped with them (master8):
            // an exit without its entries must never close a future stay.
            UserDefaults.standard.removeObject(forKey: self.defaultsExitsKey)
            // Unprocessed crossing events are dropped with them too:
            // they are evidence for the fences being removed.
            UserDefaults.standard.removeObject(forKey: self.defaultsCrossingsKey)
            call.resolve(["status": Self.authString(self.manager.authorizationStatus)])
        }
    }

    /// Returns the persisted fence entry events WITHOUT clearing them
    /// (master5). The JS side settles each entry (records attendance
    /// retroactively by the fix time, or decides no record) and then
    /// removes it via `ackEntryEvents`. Returning them non-destructively
    /// means a crash between drain and settle loses nothing.
    /// Master8: persisted EXIT events are returned alongside, under
    /// `exits`, with the same non-destructive contract.
    @objc func getPendingFixes(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["fixes": [], "exits": [], "crossings": []]) }
            call.resolve(["fixes": self.persistedEntryEvents(),
                          "exits": self.persistedExitEvents(),
                          "crossings": self.persistedCrossingEvents()])
        }
    }

    /// Removes entry events the JS side has settled (master5). Ids are
    /// the `id` values carried by each entry event ("regionId@timeMs").
    /// Master8: the same call also removes EXIT events ("…#exit") —
    /// the JS side acks an exit once its stay store owns it.
    @objc func ackEntryEvents(_ call: CAPPluginCall) {
        let ids = Set((call.getArray("ids") ?? []).compactMap { $0 as? String })
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve() }
            if !ids.isEmpty {
                let kept = self.persistedEntryEvents().filter {
                    !ids.contains($0["id"] as? String ?? "")
                }
                UserDefaults.standard.set(kept, forKey: self.defaultsEntriesKey)
                let keptExits = self.persistedExitEvents().filter {
                    !ids.contains($0["id"] as? String ?? "")
                }
                UserDefaults.standard.set(keptExits, forKey: self.defaultsExitsKey)
                let keptCrossings = self.persistedCrossingEvents().filter {
                    !ids.contains($0["id"] as? String ?? "")
                }
                UserDefaults.standard.set(keptCrossings, forKey: self.defaultsCrossingsKey)
            }
            call.resolve(["remaining": self.persistedEntryEvents().count
                                       + self.persistedExitEvents().count
                                       + self.persistedCrossingEvents().count])
        }
    }

    // MARK: - Entry event persistence (on-device only)

    private func persistedEntryEvents() -> [PluginCallResultData] {
        return UserDefaults.standard.array(forKey: defaultsEntriesKey) as? [PluginCallResultData] ?? []
    }

    private func persistEntryEvent(_ fix: PluginCallResultData) {
        let id = fix["id"] as? String ?? ""
        guard !id.isEmpty else { return }
        var entries = persistedEntryEvents()
        if entries.contains(where: { ($0["id"] as? String) == id }) { return }
        entries.append(fix)
        // Cap raised 50 -> 200 (chain audit 2026-12-16): eviction is
        // FIFO and does not know whether the JS side has judged an
        // event yet, so the cap must leave weeks of un-drained backlog
        // intact — unjudged evidence must never be discarded here.
        if entries.count > 200 {
            entries.removeFirst(entries.count - 200)
        }
        UserDefaults.standard.set(entries, forKey: defaultsEntriesKey)
    }

    // MARK: - Exit event persistence (master8, on-device only)

    private func persistedExitEvents() -> [PluginCallResultData] {
        return UserDefaults.standard.array(forKey: defaultsExitsKey) as? [PluginCallResultData] ?? []
    }

    private func persistExitEvent(_ event: PluginCallResultData) {
        let id = event["id"] as? String ?? ""
        guard !id.isEmpty else { return }
        var exits = persistedExitEvents()
        if exits.contains(where: { ($0["id"] as? String) == id }) { return }
        exits.append(event)
        // Cap raised 50 -> 200 (chain audit 2026-12-16): same reason
        // as the entry store — FIFO eviction must not drop unjudged
        // evidence while the app stays closed for a long stretch.
        if exits.count > 200 {
            exits.removeFirst(exits.count - 200)
        }
        UserDefaults.standard.set(exits, forKey: defaultsExitsKey)
    }

    // MARK: - Crossing event persistence (crashfix-combined audit, on-device only)

    private func persistedCrossingEvents() -> [PluginCallResultData] {
        return UserDefaults.standard.array(forKey: defaultsCrossingsKey) as? [PluginCallResultData] ?? []
    }

    /// Persists a fence crossing (or region-state answer) with its
    /// own timestamp, BEFORE any fix is attempted. Kinds: "enter"
    /// (didEnterRegion), "stateIn" / "stateOut" (didDetermineState).
    /// The crossing carries no coordinates on purpose: the fence is
    /// the campus geofence, so the crossing itself is the evidence —
    /// the JS side uses it for arrival/absence determination, never
    /// as a presence fix (that remains the one-shot fix's job).
    private func persistCrossingEvent(kind: String, regionId: String, timeMs: Int) {
        let event: PluginCallResultData = [
            "id": "\(regionId)@\(timeMs)#\(kind)",
            "kind": kind,
            "regionId": regionId,
            "time": NSNumber(value: timeMs)
        ]
        let id = event["id"] as? String ?? ""
        guard !id.isEmpty else { return }
        var crossings = persistedCrossingEvents()
        if crossings.contains(where: { ($0["id"] as? String) == id }) { return }
        crossings.append(event)
        // Cap raised 100 -> 500 (chain audit 2026-12-16): crossings
        // are also produced by every region-state answer (each launch
        // / restore / SLC wake), so this store churns fastest; the
        // higher cap keeps unjudged crossings from being evicted.
        if crossings.count > 500 {
            crossings.removeFirst(crossings.count - 500)
        }
        UserDefaults.standard.set(crossings, forKey: defaultsCrossingsKey)
    }

    @objc func getAuthorizationStatus(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["status": "unknown"]) }
            self.ensureManager()
            call.resolve(["status": Self.authString(self.manager.authorizationStatus)])
        }
    }

    /// Opens this app's page in iOS Settings (location permission etc.).
    /// Shared MIKATA implementation.
    @objc func openAppSettings(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
            call.resolve()
        }
    }

    /// Upgrade "when in use" to "always" (master44). JS calls this ONLY
    /// after the user agrees in the in-app explanation UI, because the
    /// iOS upgrade prompt can be shown just once. No-op (resolves the
    /// current status) unless the status is authorizedWhenInUse.
    @objc func requestAlwaysAuthorization(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else {
                return call.resolve(["status": "unknown"])
            }
            self.ensureManager()
            if self.manager.authorizationStatus == .authorizedWhenInUse {
                self.manager.requestAlwaysAuthorization()
            }
            call.resolve([
                "status": Self.authString(self.manager.authorizationStatus)
            ])
        }
    }

    /// On-demand one-shot fix (master42): same requestLocation flow
    /// as a fence entry, but started by JS (map tab open). Rejects
    /// with code "DENIED" when the app has no location permission,
    /// "BUSY" when another on-demand call is already waiting, and
    /// "UNAVAILABLE" when no fix could be obtained.
    @objc func requestCurrentFix(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.reject("plugin unavailable", "UNAVAILABLE") }
            self.ensureManager()
            let status = self.manager.authorizationStatus
            if status == .denied || status == .restricted {
                return call.reject("location permission denied", "DENIED")
            }
            if self.oneShotCall != nil {
                return call.reject("a one-shot fix is already in flight", "BUSY")
            }
            self.oneShotCall = call
            self.beginOneShot(regionId: "manual")
        }
    }

    // MARK: - Region monitoring setup

    private func ensureManager() {
        if !managerReady {
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyBest
            managerReady = true
        }
    }

    private func persistedRegions() -> [PluginCallResultData] {
        return UserDefaults.standard.array(forKey: defaultsRegionsKey) as? [PluginCallResultData] ?? []
    }

    private func restoreMonitoringIfNeeded(requestState: Bool) {
        guard UserDefaults.standard.bool(forKey: defaultsEnabledKey) else { return }
        let regions = persistedRegions()
        guard !regions.isEmpty else { return }
        _ = startMonitoring(regions: regions)
        if requestState {
            for region in monitoredRegions(ours: regions) {
                manager.requestState(for: region)
            }
        }
    }

    // MARK: - Significant Location Change (master7)

    /// Starts SLC monitoring when attendance is enabled and location
    /// authorization exists; stops it otherwise. SLC is a WAKE-UP
    /// source only: deliveries re-check fence state via `requestState`
    /// (see `didUpdateLocations`), they never produce a fix directly.
    /// Kept in lockstep with region monitoring: started from
    /// `startMonitoring`, from `load()`'s restore, and on authorization
    /// changes; stopped by `unregisterFences`.
    private func syncSignificantLocationChanges() {
        let enabled = UserDefaults.standard.bool(forKey: defaultsEnabledKey)
        let status = manager.authorizationStatus
        let authorized = status == .authorizedAlways || status == .authorizedWhenInUse
        if enabled && authorized
            && CLLocationManager.significantLocationChangeMonitoringAvailable() {
            if !slcActive {
                manager.startMonitoringSignificantLocationChanges()
                slcActive = true
            }
        } else {
            stopSignificantLocationChanges()
        }
    }

    private func stopSignificantLocationChanges() {
        if slcActive {
            manager.stopMonitoringSignificantLocationChanges()
            slcActive = false
        }
    }

    /// Starts monitoring the given regions. Returns how many of them are
    /// now monitored. Does nothing when authorization is denied/restricted
    /// (region monitoring cannot work then; JS is told via the status).
    @discardableResult
    private func startMonitoring(regions: [PluginCallResultData]) -> Int {
        let status = manager.authorizationStatus
        guard status == .authorizedAlways || status == .authorizedWhenInUse else { return 0 }
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return 0 }
        var count = 0
        for region in monitoredRegions(ours: regions) {
            manager.startMonitoring(for: region)
            count += 1
        }
        if count > 0 {
            // SLC runs alongside the fences while attendance is on.
            syncSignificantLocationChanges()
            // CLMonitor would run alongside as a third, additive
            // source, but the crash-fix gate keeps it off
            // (startMonitorIfAppropriate returns immediately while
            // the gate is closed).
            startMonitorIfAppropriate()
        }
        return count
    }

    private func monitoredRegions(ours regions: [PluginCallResultData]) -> [CLCircularRegion] {
        var result: [CLCircularRegion] = []
        for dict in regions {
            guard let lat = Self.doubleValue(dict["latitude"] ?? dict["lat"]),
                  let lon = Self.doubleValue(dict["longitude"] ?? dict["lon"]),
                  let radius = Self.doubleValue(dict["radius"] ?? dict["radiusM"]) else { continue }
            var r = radius
            let maxDistance = manager.maximumRegionMonitoringDistance
            if maxDistance > 0 {
                r = min(r, maxDistance)
            }
            r = max(r, 100) // iOS regions below ~100 m are unreliable
            let region = CLCircularRegion(
                center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                radius: r,
                identifier: (dict["id"] as? String) ?? "campus")
            region.notifyOnEntry = true
            // Exit crossings close the stay on the JS side (master8):
            // without them a pre-class arrival could never be told
            // apart from staying through the class.
            region.notifyOnExit = true
            result.append(region)
        }
        return result
    }

    // MARK: - One-shot fix

    private func handleEntry(regionId: String, viaState: Bool = false, wake: String? = nil) {
        beginBackgroundTask()
        // Duplicate-fix collapse (2026-12-19, Sophia round68 port):
        // when the newest persisted entry fix is at most 120 s old it
        // already evidences this arrival, so take no new fix. A fix
        // already in flight is left alone (beginOneShot joins it).
        // The crossing / state event for this arrival was persisted
        // before handleEntry was called, so skipping the fix here
        // discards no evidence.
        if !fixInFlight, let fresh = freshStoredEntryFix() {
            if let pending = oneShotCall {
                oneShotCall = nil
                pending.resolve(fresh)
            }
            endBackgroundTask()
            return
        }
        beginOneShot(regionId: regionId, viaState: viaState, wake: wake)
    }

    /// Starts (or joins) the single in-flight one-shot fix. Shared
    /// by fence entries and by requestCurrentFix.
    private func beginOneShot(regionId: String, viaState: Bool = false, wake: String? = nil) {
        if fixInFlight {
            // A fix is already on its way; it serves this request too.
            fixRegionId = regionId
            // A real fence crossing joining an in-flight state fix
            // upgrades the provenance: the crossing is timestamped
            // entry evidence, stronger than "inside now".
            if !viaState {
                fixViaState = false
                fixWake = nil
            }
            return
        }
        fixInFlight = true
        fixRegionId = regionId
        fixViaState = viaState
        fixWake = wake
        coarseCandidate = nil
        coarseRetried = false
        manager.requestLocation()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self = self, self.fixInFlight else { return }
            // D3 fallback order: the coarse candidate from this very
            // request (the JS side treats > 250 m as display-only), then
            // the system's cached location if it is fresh and precise
            // enough; otherwise give up silently (unknown = no record,
            // same policy as the web path).
            if let coarse = self.coarseCandidate {
                self.finishFix(coarse)
            } else if let cached = self.manager.location,
               cached.horizontalAccuracy >= 0, cached.horizontalAccuracy <= 250,
               Date().timeIntervalSince(cached.timestamp) <= 120 {
                self.finishFix(cached)
            } else {
                self.finishWithoutFix()
            }
        }
        fixTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }

    private func finishFix(_ location: CLLocation) {
        fixInFlight = false
        fixTimeoutWork?.cancel()
        fixTimeoutWork = nil
        coarseRetryWork?.cancel()
        coarseRetryWork = nil
        coarseCandidate = nil
        let timeMs = Int(location.timestamp.timeIntervalSince1970 * 1000)
        var fix: PluginCallResultData = [
            "id": "\(fixRegionId)@\(timeMs)",
            "regionId": fixRegionId,
            "latitude": location.coordinate.latitude,
            "longitude": location.coordinate.longitude,
            "accuracy": location.horizontalAccuracy,
            "time": NSNumber(value: timeMs)
        ]
        // Provenance (master7): state-origin fixes are tagged so the
        // JS side applies the stricter in-session-only rule. Plain
        // fence crossings carry no tag, keeping their payload (and the
        // entry-id format) exactly as before.
        if fixViaState {
            fix["viaState"] = true
            if let wake = fixWake {
                fix["wake"] = wake
            }
        }
        fixViaState = false
        fixWake = nil
        // Fence entries are persisted as entry events BEFORE delivery,
        // so the fix survives even if the process dies before the JS
        // side settles it (master5, GEO-AUDIT S2). On-demand manual
        // fixes are not entries and are never persisted.
        if fixRegionId != "manual" {
            persistEntryEvent(fix)
        }
        if hasListeners("fenceEnter") {
            notifyListeners("fenceEnter", data: fix)
        }
        if let pending = oneShotCall {
            oneShotCall = nil
            pending.resolve(fix)
        }
        endBackgroundTask()
    }

    private func finishWithoutFix() {
        fixInFlight = false
        fixViaState = false
        fixWake = nil
        fixTimeoutWork?.cancel()
        fixTimeoutWork = nil
        coarseRetryWork?.cancel()
        coarseRetryWork = nil
        coarseCandidate = nil
        if let pending = oneShotCall {
            oneShotCall = nil
            let status = manager.authorizationStatus
            if status == .denied || status == .restricted {
                pending.reject("location permission denied", "DENIED")
            } else {
                pending.reject("no location fix available", "UNAVAILABLE")
            }
        }
        endBackgroundTask()
    }

    /// The newest persisted entry-event fix as a fenceEnter-shaped
    /// dictionary, when it is at most 120 s old; nil otherwise. Entry
    /// events are fixes by construction (see persistEntryEvent) and
    /// carry their own provenance tags, which are preserved as-is.
    /// Used by handleEntry's duplicate-fix collapse.
    private func freshStoredEntryFix() -> PluginCallResultData? {
        guard let last = persistedEntryEvents().last,
              let lat = Self.doubleValue(last["latitude"]),
              let lon = Self.doubleValue(last["longitude"]),
              let acc = Self.doubleValue(last["accuracy"]),
              let ts = Self.doubleValue(last["time"]),
              Date().timeIntervalSince1970 * 1000 - ts <= 120_000 else { return nil }
        var fix: PluginCallResultData = [
            "regionId": (last["regionId"] as? String) ?? "campus",
            "latitude": lat,
            "longitude": lon,
            "accuracy": acc,
            "time": NSNumber(value: Int(ts))
        ]
        if let id = last["id"] as? String { fix["id"] = id }
        if let via = last["viaState"] as? Bool { fix["viaState"] = via }
        if let wk = last["wake"] as? String { fix["wake"] = wk }
        return fix
    }

    private func beginBackgroundTask() {
        if backgroundTask != .invalid { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CampusFenceFix") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    // MARK: - CLLocationManagerDelegate

    public func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        // A genuine crossing: timestamped entry evidence. The
        // crossing is persisted FIRST (Hosei final34 shape), so it
        // survives even if the one-shot fix below fails or comes
        // back too coarse to use — the JS side needs the crossing
        // time itself to prove a post-start arrival.
        persistCrossingEvent(kind: "enter", regionId: region.identifier,
                             timeMs: Int(Date().timeIntervalSince1970 * 1000))
        handleEntry(regionId: region.identifier)
    }

    public func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        // Stay-based judgement (master8): the exit crossing closes the
        // stay the matching entry opened. The event is persisted
        // BEFORE any delivery, with the delivery time as its timestamp
        // (iOS decides the crossing; there is no separate fix to take —
        // the fence crossing itself is the evidence of leaving). A live
        // WebView is notified via `fenceExit`; otherwise the JS side
        // drains the event from `getPendingFixes` on its next sync and
        // judges the stay retroactively.
        beginBackgroundTask()
        let timeMs = Int(Date().timeIntervalSince1970 * 1000)
        let event: PluginCallResultData = [
            "id": "\(region.identifier)@\(timeMs)#exit",
            "kind": "exit",
            "regionId": region.identifier,
            "time": NSNumber(value: timeMs)
        ]
        persistExitEvent(event)
        if hasListeners("fenceExit") {
            notifyListeners("fenceExit", data: event)
        }
        endBackgroundTask()
    }

    public func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        if state == .inside {
            // The state answer itself is persisted as crossing
            // evidence first: if the one-shot fix then fails, the
            // "inside at this time" observation is not lost.
            persistCrossingEvent(kind: "stateIn", regionId: region.identifier,
                                 timeMs: Int(Date().timeIntervalSince1970 * 1000))
            // Presence confirmation only — the entry time is unknown,
            // so the fix is tagged viaState and the JS side applies
            // the in-session-only rule (master7, GEO-AUDIT §10).
            let wake = pendingStateWake
            pendingStateWake = nil
            handleEntry(regionId: region.identifier, viaState: true, wake: wake)
        } else if state == .outside {
            // An outside answer is positive "not there" evidence for
            // the JS absence determination; persist it the same way
            // (it never closes a stay on the JS side — outS kind).
            persistCrossingEvent(kind: "stateOut", regionId: region.identifier,
                                 timeMs: Int(Date().timeIntervalSince1970 * 1000))
        }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        if !fixInFlight {
            // No one-shot is running, so this delivery can only be a
            // Significant Location Change wake (this plugin never
            // starts continuous updates). The SLC location itself is
            // far too coarse to judge with — it only triggers a fence
            // state re-check, which takes the precise one-shot through
            // the state path if the device is inside a fence.
            guard slcActive,
                  UserDefaults.standard.bool(forKey: defaultsEnabledKey),
                  location.horizontalAccuracy >= 0,
                  Date().timeIntervalSince(location.timestamp) <= 120 else { return }
            let regions = persistedRegions()
            guard !regions.isEmpty else { return }
            pendingStateWake = "slc"
            for region in monitoredRegions(ours: regions) {
                manager.requestState(for: region)
            }
            return
        }
        if location.horizontalAccuracy < 0 { return } // invalid fix; keep waiting for the timeout fallback
        if location.horizontalAccuracy <= 250 {
            finishFix(location)
            return
        }
        // D3 (master5): a coarse fix arrived first. Keep the best coarse
        // candidate as a fallback and retry ONCE after a short wait —
        // a precise fix often lands moments later (indoors / approximate
        // location), and the old behaviour ended the entry on the coarse
        // fix alone. If the retry also comes back coarse, the timeout
        // path finishes with the candidate (display-only on the JS side).
        if coarseCandidate == nil || location.horizontalAccuracy < coarseCandidate!.horizontalAccuracy {
            coarseCandidate = location
        }
        if !coarseRetried {
            coarseRetried = true
            let retry = DispatchWorkItem { [weak self] in
                guard let self = self, self.fixInFlight else { return }
                self.manager.requestLocation()
            }
            coarseRetryWork = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: retry)
        }
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError {
            switch clError.code {
            case .locationUnknown:
                return // transient; the one-shot request may still deliver
            case .denied:
                notifyListeners("fenceAuth", data: ["status": Self.authString(manager.authorizationStatus)])
                finishWithoutFix()
                return
            default:
                return
            }
        }
    }

    public func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        // A failed region simply never fires. Nothing to record or show;
        // the precise judgement is unaffected.
    }

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        notifyListeners("fenceAuth", data: ["status": Self.authString(status)])
        if status == .authorizedAlways || status == .authorizedWhenInUse {
            // Permission arrived (or was upgraded) after registration:
            // start monitoring the persisted fences now. No requestState
            // here — the JS foreground flow does its own immediate check.
            restoreMonitoringIfNeeded(requestState: false)
        }
        // Keep SLC in lockstep: starts when permission arrives, stops
        // when it is revoked (master7).
        syncSignificantLocationChanges()
        // CLMonitor starts once Always is granted (master10) —
        // currently gated off by the crash fix; this call is a
        // no-op while the gate is closed.
        if status == .authorizedAlways {
            startMonitorIfAppropriate()
        }
    }

    // MARK: - CLMonitor (master10, iOS 17+; creation gated OFF — crash fix 2026-12-16)

    private func monitorGeometry() -> (lat: Double, lon: Double, radius: Double) {
        let regions = persistedRegions()
        let center = regions.first(where: { ($0["id"] as? String) == monitorConditionId }) ?? regions.first
        let lat = center.flatMap { Self.doubleValue($0["latitude"] ?? $0["lat"]) } ?? 35.7098017
        let lon = center.flatMap { Self.doubleValue($0["longitude"] ?? $0["lon"]) } ?? 139.5913725
        let radius = center.flatMap { Self.doubleValue($0["radiusM"] ?? $0["radius"]) } ?? 560
        return (lat, lon, radius)
    }

    @available(iOS 17.0, *)
    private func monitorHelper() -> CampusMonitorHelper {
        if let existing = monitorHelperHolder as? CampusMonitorHelper {
            return existing
        }
        // The event handler is injected at init (the helper is an
        // actor; there is no mutable handler property to race on).
        // It is only ever invoked from the main queue.
        let helper = CampusMonitorHelper(name: monitorName, conditionId: monitorConditionId) { [weak self] kind, timeMs in
            guard let self = self else { return }
            self.recordMonitorEvent(kind: kind, timeMs: timeMs)
        }
        monitorHelperHolder = helper
        return helper
    }

    /// Persists the latest monitor event (state + its own date) for
    /// the getMonitorState fallback. Gated on the attendance flag:
    /// with attendance off, monitor events change nothing.
    private func recordMonitorEvent(kind: String, timeMs: Int) {
        guard UserDefaults.standard.bool(forKey: defaultsEnabledKey) else { return }
        let state = (kind == "entry") ? "inside" : "outside"
        UserDefaults.standard.set(["state": state, "date": timeMs],
                                  forKey: defaultsMonitorStateKey)
    }

    /// Starts CLMonitor alongside the fences when attendance is
    /// enabled and the app holds authorizedAlways. Safe to call
    /// repeatedly (the helper's start is itself idempotent).
    /// Crash fix (2026-12-16): while `monitorGateClosed` this
    /// returns before anything else — it is the ONLY route to the
    /// helper's start(), so with the gate closed no CLMonitor is
    /// ever created in this build (Hosei final34 shape).
    private func startMonitorIfAppropriate() {
        if monitorGateClosed { return }
        guard UserDefaults.standard.bool(forKey: defaultsEnabledKey) else { return }
        guard manager.authorizationStatus == .authorizedAlways else { return }
        guard !monitorActive else { return }
        if #available(iOS 17.0, *) {
            monitorActive = true
            let g = monitorGeometry()
            let helper = monitorHelper()
            Task { await helper.start(latitude: g.lat, longitude: g.lon, radius: g.radius) }
        }
    }

    /// CLMonitor record for the campus-center condition: the last
    /// HANDLED event's state + date, for the JS reconciliation
    /// (SPEC-AUDIT-4UNIV 3d). Note the platform semantics: an event
    /// becomes the record's lastEvent only after it has been
    /// delivered through the events stream, so a still-pending
    /// transition is covered by the events consumer (which persists
    /// it via recordMonitorEvent), not by this call — the stored
    /// fallback below returns exactly that.
    @objc func getMonitorState(_ call: CAPPluginCall) {
        // Hop to the main queue first, like every other method in
        // this plugin: the helper holder is check-then-set state and
        // must only be touched from one queue (round-58 audit shape).
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["state": "unknown", "date": 0]) }
            let stored = UserDefaults.standard.dictionary(forKey: self.defaultsMonitorStateKey)
            let storedState = stored?["state"] as? String ?? "unknown"
            let storedDate = (stored?["date"] as? NSNumber)?.intValue ?? 0
            // Crash fix (2026-12-16, Hosei final34 shape): while
            // the gate is closed, answer from the persisted
            // fallback ONLY — the helper is not even instantiated
            // and no monitor is created on demand (the same
            // contract the JS side already handles for iOS < 17:
            // normally "unknown" / 0, which the reconcile treats
            // as no data). The fence + SLC evidence path is
            // unaffected.
            if self.monitorGateClosed {
                return call.resolve(["state": storedState, "date": storedDate])
            }
            if #available(iOS 17.0, *) {
                self.startMonitorIfAppropriate()
                guard UserDefaults.standard.bool(forKey: self.defaultsEnabledKey),
                      self.manager.authorizationStatus == .authorizedAlways else {
                    return call.resolve(["state": storedState, "date": storedDate])
                }
                let g = self.monitorGeometry()
                let helper = self.monitorHelper()
                Task {
                    let result = await helper.lastState(latitude: g.lat, longitude: g.lon, radius: g.radius)
                    DispatchQueue.main.async {
                        let state = result.state == "satisfied" ? "inside"
                                  : result.state == "unsatisfied" ? "outside" : storedState
                        let date = result.timeMs > 0 ? result.timeMs : storedDate
                        call.resolve(["state": state, "date": date])
                    }
                }
            } else {
                call.resolve(["state": storedState, "date": storedDate])
            }
        }
    }

    // MARK: - Helpers

    private static func authString(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .authorizedAlways: return "always"
        case .authorizedWhenInUse: return "whenInUse"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "notDetermined"
        @unknown default: return "unknown"
        }
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        return nil
    }
}

// MARK: - CLMonitor helper (iOS 17+)

/// UNREACHABLE while the crash-fix gate is closed
/// (`clMonitorEnabled = false` / `monitorGateClosed`): both
/// funnels into this actor — `startMonitorIfAppropriate()` and
/// `getMonitorState(_:)` — return before the helper is even
/// instantiated, so no CLMonitor is created in this build. The
/// code is kept intact so re-enabling is a one-line flip
/// (Hosei final34 keeps its helper the same way).
///
/// Owns every CLMonitor interaction for CampusFencePlugin.
///
/// Isolation shape (proven in the four-university packages, rounds
/// 56–60): the whole CLMonitor surface is this one @available actor —
/// the monitor is a stored property (no Any boxing, no casts in the
/// plugin class), creation is single-flight via a stored Task, and
/// every synchronous check-and-set segment is serialized by actor
/// isolation. The plugin only ever sees plain values (coordinates
/// in, kind+timeMs / state+timeMs out, delivered on the main queue).
///
/// Tokyo Women's differences from the sibling shape, by design:
/// - there is NO stop()/remove path: nothing here ever deletes a
///   monitor or a record (the Aoyama legacy-record lesson). When
///   attendance is turned off, the plugin simply stops consuming
///   the events as evidence (its handler is gated on the enabled
///   flag); the condition itself is left registered.
@available(iOS 17.0, *)
actor CampusMonitorHelper {
    /// Called on the main queue for each monitor event: kind is
    /// "entry" (condition satisfied) or "exit" (unsatisfied), timeMs
    /// is the EVENT's own date (the actual transition time). Injected
    /// at init — there is no mutable handler property to race on.
    private let onEvent: (String, Int) -> Void

    private let name: String
    private let conditionId: String
    private var monitor: CLMonitor?
    /// Single-flight monitor creation: concurrent ensureMonitor
    /// callers all await the SAME task instead of each creating a
    /// monitor. Assigned synchronously (no suspension between the
    /// nil-check and the assignment), which the actor serializes.
    private var monitorTask: Task<CLMonitor, Never>?
    private var eventsTask: Task<Void, Never>?
    /// Incremented on every start() so a stale events consumer
    /// winding down can tell it no longer owns `eventsTask`.
    private var eventsGeneration = 0
    /// CLServiceSession (iOS 18+), boxed as Any so this iOS 17 actor
    /// needs no iOS 18-annotated stored property.
    private var sessionHolder: Any?

    init(name: String, conditionId: String, onEvent: @escaping (String, Int) -> Void) {
        self.name = name
        self.conditionId = conditionId
        self.onEvent = onEvent
    }

    /// Creates the monitor (once), registers the condition if
    /// needed, and starts consuming the events stream. Safe to call
    /// repeatedly.
    func start(latitude: Double, longitude: Double, radius: Double) {
        if eventsTask != nil { return }
        eventsGeneration += 1
        let generation = eventsGeneration
        eventsTask = Task { [weak self] in
            await self?.consumeEvents(latitude: latitude, longitude: longitude, radius: radius, generation: generation)
        }
    }

    /// Consumes the monitor's events stream. This is an
    /// actor-isolated method: running the loop inside the Task
    /// closure itself would be a NONISOLATED context (mutating
    /// `eventsTask` there is a hard compile error). Running it in
    /// an isolated method makes every state access local.
    private func consumeEvents(latitude: Double, longitude: Double, radius: Double, generation: Int) async {
        let monitor = await ensureMonitor(latitude: latitude, longitude: longitude, radius: radius)
        // CLMonitor.Events is a THROWING async sequence: iterating
        // it requires `try`, and the thrown error must be handled.
        // Whether the stream ends by error or by finishing, clear
        // eventsTask afterwards so a later start() can subscribe
        // again — but only if this consumer is still the current
        // generation.
        do {
            for try await event in await monitor.events {
                let kind: String
                switch event.state {
                case .satisfied: kind = "entry"
                case .unsatisfied: kind = "exit"
                default: continue
                }
                let timeMs = Int(event.date.timeIntervalSince1970 * 1000)
                let handler = onEvent
                DispatchQueue.main.async {
                    handler(kind, timeMs)
                }
            }
        } catch {
            // Stream is dead; fall through to the clear below.
        }
        if eventsGeneration == generation {
            eventsTask = nil
        }
    }

    /// Reads the condition's record and returns its lastEvent as
    /// (state, timeMs); ("unknown", 0) when there is no record yet.
    func lastState(latitude: Double, longitude: Double, radius: Double) async -> (state: String, timeMs: Int) {
        let monitor = await ensureMonitor(latitude: latitude, longitude: longitude, radius: radius)
        if let record = await monitor.record(for: conditionId) {
            let ev = record.lastEvent
            var state = "unknown"
            switch ev.state {
            case .satisfied: state = "satisfied"
            case .unsatisfied: state = "unsatisfied"
            default: break
            }
            return (state, Int(ev.date.timeIntervalSince1970 * 1000))
        }
        return ("unknown", 0)
    }

    /// Returns the process's single monitor, creating it (and the
    /// condition, and on iOS 18+ an Always service session) if
    /// needed. Single-flight: the nil-checks and the monitorTask
    /// assignment happen in one synchronous segment, which actor
    /// isolation serializes — concurrent callers await the same
    /// creation task. An existing condition is never re-added and
    /// never removed.
    private func ensureMonitor(latitude: Double, longitude: Double, radius: Double) async -> CLMonitor {
        if let existing = monitor { return existing }
        if let task = monitorTask {
            let created = await task.value
            if monitor == nil { monitor = created }
            return created
        }
        if #available(iOS 18.0, *) {
            // Background event delivery on iOS 18+ expects the app
            // to hold a service session for Always access.
            if sessionHolder == nil {
                sessionHolder = CLServiceSession(authorization: .always)
            }
        }
        let name = self.name
        let conditionId = self.conditionId
        let task = Task<CLMonitor, Never> {
            let created = await CLMonitor(name)
            let ids = await created.identifiers
            if !ids.contains(conditionId) {
                let condition = CLMonitor.CircularGeographicCondition(
                    center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    radius: radius)
                await created.add(condition, identifier: conditionId)
            }
            return created
        }
        monitorTask = task
        let created = await task.value
        monitor = created
        monitorTask = nil
        return created
    }
}
