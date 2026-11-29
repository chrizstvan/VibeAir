//
//  File.swift
//  Server
//
//  Created by Christian Stevanus on 28/11/26.
//

import Testing
@testable import App

@Test func noSensorNearbyGivesNoEstimate() {
    #expect(CellEstimator.estimate([]) == nil)
    #expect(CellEstimator.estimate([SensorSample(pm25: 40, distanceKm: 7)]) == nil)
}

@Test func singleCloseSensorHasNarrowRange() throws {
    let result = try #require(CellEstimator.estimate([SensorSample(pm25: 40, distanceKm: 0)]))
    #expect(result.pm25 == 40)
    #expect(result.low == 29.5)
    #expect(result.high == 50.5)
}

@Test func rangeWidensWithDistance() throws {
    let near = try #require(CellEstimator.estimate([SensorSample(pm25: 40, distanceKm: 1)]))
    let far = try #require(CellEstimator.estimate([SensorSample(pm25: 40, distanceKm: 4)]))
    #expect(far.high - far.low > near.high - near.low)
}

@Test func closerSensorDominates() throws {
    let result = try #require(CellEstimator.estimate([
        SensorSample(pm25: 30, distanceKm: 1),
        SensorSample(pm25: 90, distanceKm: 4),
    ]))
    #expect(result.pm25 < 40)
    #expect(result.sensorCount == 2)
}
