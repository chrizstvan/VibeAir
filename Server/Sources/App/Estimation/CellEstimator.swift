//
//  File.swift
//  Server
//
//  Created by Christian Stevanus on 28/11/26.
//

import Foundation

struct SensorSample {
    let pm25: Double        // sudah dikalibrasi
    let distanceKm: Double
}

struct CellEstimate: Equatable {
    let pm25: Double
    let low: Double
    let high: Double
    let sensorCount: Int
}

enum CellEstimator {
    static let calibratedMAE = 10.5
    static let radiusKm = 5.0

    static func estimate(_ samples: [SensorSample]) -> CellEstimate? {
        let usable = samples.filter { $0.distanceKm <= radiusKm }
        guard let nearest = usable.map(\.distanceKm).min() else { return nil }
        
        let weights = usable.map { 1 / pow(max($0.distanceKm, 0.5), 2) }
        let weightedSum = zip(usable, weights).map { $0.pm25 * $1 }.reduce(0, +)
        let pm25 = weightedSum / weights.reduce(0, +)
        
        let halfWidth = calibratedMAE * (1 + nearest / radiusKm)
        return CellEstimate(
            pm25: pm25,
            low: max(0, pm25 - halfWidth),
            high: pm25 + halfWidth,
            sensorCount: usable.count
        )
    }
}
