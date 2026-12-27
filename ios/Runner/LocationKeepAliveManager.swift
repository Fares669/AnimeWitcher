// Adapted from GopeedLab/gopeed
// (ui/flutter/ios/Runner/LocationKeepAliveManager.swift,
// commit 663a74bfa0395396935bd264b2a0d6861c49db2f).
// Licensed under the GNU General Public License v3.0 (GPLv3).

import CoreLocation
import Foundation

final class LocationKeepAliveManager: NSObject, CLLocationManagerDelegate {
    static let shared = LocationKeepAliveManager()

    private let locationManager = CLLocationManager()
    private var permissionCompletion: ((Bool) -> Void)?
    private(set) var isRunning = false

    private var authorizationStatus: CLAuthorizationStatus {
        if #available(iOS 14.0, *) {
            return locationManager.authorizationStatus
        }
        return CLLocationManager.authorizationStatus()
    }

    private var hasBackgroundLocationMode: Bool {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        return modes.contains("location")
    }

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.pausesLocationUpdatesAutomatically = false
        if hasBackgroundLocationMode {
            locationManager.allowsBackgroundLocationUpdates = true
        }
        if #available(iOS 14.0, *) {
            locationManager.showsBackgroundLocationIndicator = true
        }
    }

    private func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    func requestPermission(completion: @escaping (Bool) -> Void) {
        runOnMain { [weak self] in
            guard let self else {
                completion(false)
                return
            }
            switch self.authorizationStatus {
            case .authorizedAlways:
                completion(true)
            case .authorizedWhenInUse, .denied, .restricted:
                completion(false)
            case .notDetermined:
                self.permissionCompletion?(false)
                self.permissionCompletion = completion
                self.locationManager.requestAlwaysAuthorization()
            @unknown default:
                completion(false)
            }
        }
    }

    func start() {
        runOnMain { [weak self] in
            guard let self else { return }
            guard !self.isRunning, self.authorizationStatus == .authorizedAlways else { return }
            self.locationManager.startUpdatingLocation()
            self.isRunning = true
        }
    }

    func stop() {
        runOnMain { [weak self] in
            guard let self else { return }
            self.locationManager.stopUpdatingLocation()
            self.isRunning = false
        }
    }

    private func handleAuthorization(_ status: CLAuthorizationStatus) {
        switch status {
        case .authorizedAlways:
            permissionCompletion?(true)
            permissionCompletion = nil
        case .authorizedWhenInUse, .denied, .restricted:
            permissionCompletion?(false)
            permissionCompletion = nil
        case .notDetermined:
            break
        @unknown default:
            permissionCompletion?(false)
            permissionCompletion = nil
        }
    }

    @available(iOS 14.0, *)
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        handleAuthorization(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        handleAuthorization(status)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
