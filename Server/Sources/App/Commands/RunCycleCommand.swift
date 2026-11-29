//
//  File.swift
//  Server
//
//  Created by Christian Stevanus on 06/11/26.
//

import Vapor
import Fluent
import SQLKit
import AirCore

struct RunCycleCommand: AsyncCommand {
    struct Signature: CommandSignature {}
    var help: String { "Fetch, check, and store data for this hour" }

    func run(using context: CommandContext, signature: Signature) async throws {
        let app = context.application
        let sql = app.db as! SQLDatabase
        let logger = app.logger
        let fetchedAt = Date()
        let scheduledFor = Self.hourStart(of: fetchedAt)

        guard let cycleID = try await claimCycle(sql, scheduledFor: scheduledFor) else {
            logger.info("cycle \(scheduledFor) are climed, out")
            return
        }

        do {
            var observations: [Observation] = []
            for adapter in try makeAdapters() {
                do {
                    observations += try await adapter.fetch(client: app.client, logger: logger)
                } catch {
                    logger.error("Adapter \(adapter.sourceID) error: \(error)")
                }
            }
            guard !observations.isEmpty else {
                throw Abort(.badGateway, reason: "No data from any source")
            }

            var inserted = 0
            for observation in observations {
                let stationID = try await upsertStation(sql, observation, seenAt: fetchedAt)
                let previous = try await previousValues(sql, stationID: stationID, before: observation.measuredAt)
                let quality = QualityChecker.check(observation, fetchedAt: fetchedAt, previousValues: previous)
                inserted += try await insertReading(sql, stationID: stationID, observation,
                                                    quality: quality, fetchedAt: fetchedAt, cycleID: cycleID)
            }

            try await logMissingStations(sql, fetchedAt: fetchedAt, logger: logger)
            try await updateCellEstimates(sql, hour: scheduledFor, logger: logger)
            try await finish(sql, cycleID: cycleID, status: "succeeded",
                             seen: observations.count, inserted: inserted, error: nil)
            logger.info("Cycle completed: \(observations.count) readings, \(inserted) new")
        } catch {
            try? await finish(sql, cycleID: cycleID, status: "failed",
                              seen: nil, inserted: nil, error: String(describing: error))
            throw error
        }
    }

    static func hourStart(of date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
    }

    private func makeAdapters() throws -> [any SourceAdapter] {
        guard let token = Environment.get("WAQI_TOKEN") else {
            throw Abort(.internalServerError, reason: "WAQI_TOKEN are not seted")
        }
        return [WAQIAdapter(token: token, hourlyReferenceUIDs: [8294]), AirGradientAdapter()]
    }

    private func claimCycle(_ sql: SQLDatabase, scheduledFor: Date) async throws -> Int? {
        let row = try await sql.raw("""
            insert into cycles (scheduled_for) values (\(bind: scheduledFor))
            on conflict (scheduled_for) do update
                set status = 'running', started_at = now(), finished_at = null, error = null
                where cycles.status = 'failed'
            returning id
            """).first()
        return try row?.decode(column: "id", as: Int.self)
    }

    private func upsertStation(_ sql: SQLDatabase, _ obs: Observation, seenAt: Date) async throws -> Int {
        let cell = try H3Cell(containing: obs.coordinate, resolution: 7)
        let row = try await sql.raw("""
            insert into stations (source_id, external_id, name, owner, kind, location, h3_res7, last_seen_at)
            values (\(bind: obs.sourceID), \(bind: obs.externalID), \(bind: obs.name), \(bind: obs.owner),
                    \(bind: obs.kind.rawValue),
                    ST_SetSRID(ST_MakePoint(\(bind: obs.coordinate.longitude), \(bind: obs.coordinate.latitude)), 4326)::geography,
                    \(bind: cell.postgresValue), \(bind: seenAt))
            on conflict (source_id, external_id) do update set
                name = excluded.name, owner = excluded.owner, kind = excluded.kind,
                location = excluded.location, h3_res7 = excluded.h3_res7,
                last_seen_at = excluded.last_seen_at
            returning id
            """).first()
        guard let id = try row?.decode(column: "id", as: Int.self) else {
            throw Abort(.internalServerError, reason: "Upsert stasiun tidak mengembalikan id")
        }
        return id
    }

    private func previousValues(_ sql: SQLDatabase, stationID: Int, before: Date) async throws -> [Double] {
        let limit = QualityRules.current.frozenAfterHours - 1
        let rows = try await sql.raw("""
            select pm25 from readings
            where station_id = \(bind: stationID)
              and measured_at < \(bind: before)
              and measured_at > \(bind: before.addingTimeInterval(-14 * 3600))
            order by measured_at desc
            limit \(bind: limit)
            """).all()
        return try rows.map { try $0.decode(column: "pm25", as: Double.self) }
    }

    private func insertReading(_ sql: SQLDatabase, stationID: Int, _ obs: Observation,
                               quality: Quality, fetchedAt: Date, cycleID: Int) async throws -> Int {
        let rows = try await sql.raw("""
            insert into readings (station_id, measured_at, pm25, aqi_reported, humidity,
                                  quality, fetched_at, cycle_id)
            values (\(bind: stationID), \(bind: obs.measuredAt), \(bind: obs.pm25), \(bind: obs.aqiReported),
                    \(bind: obs.humidity), \(bind: quality.rawValue), \(bind: fetchedAt), \(bind: cycleID))
            on conflict (station_id, measured_at) do nothing
            returning station_id
            """).all()
        return rows.count
    }

    private func logMissingStations(_ sql: SQLDatabase, fetchedAt: Date, logger: Logger) async throws {
        let rows = try await sql.raw("""
            select source_id, name from stations
            where last_seen_at < \(bind: fetchedAt)
              and last_seen_at > \(bind: fetchedAt.addingTimeInterval(-24 * 3600))
            """).all()
        for row in rows {
            let name = (try? row.decode(column: "name", as: String?.self)) ?? nil
            logger.warning("station not exist on this hours: \(name ?? "no name")")
        }
    }

    private func finish(_ sql: SQLDatabase, cycleID: Int, status: String,
                        seen: Int?, inserted: Int?, error: String?) async throws {
        try await sql.raw("""
            update cycles set finished_at = now(), status = \(bind: status),
                stations_seen = \(bind: seen), readings_inserted = \(bind: inserted), error = \(bind: error)
            where id = \(bind: cycleID)
            """).run()
    }
}


extension RunCycleCommand {
    private func updateCellEstimates(_ sql: SQLDatabase, hour: Date, logger: Logger) async throws {
        guard let factorRow = try await sql.raw("""
                select divide_by from calibration_factors
                where source_id = 'airgradient' and valid_from <= now()
                order by valid_from desc limit 1
                """).first() else {
            throw Abort(.internalServerError, reason: "Faktor kalibrasi AirGradient belum ada")
        }
        let factor = try factorRow.decode(column: "divide_by", as: Double.self)

        let cellRows = try await sql.raw("select distinct h3_res7 from devices").all()
        for row in cellRows {
            let cell = H3Cell(postgresValue: try row.decode(column: "h3_res7", as: Int64.self))
            let found = try await samples(sql, cell: cell, hour: hour, factor: factor)
            logger.info("Sel \(cell.hex): \(found.count) sensor ditemukan")
            guard let estimate = CellEstimator.estimate(found) else {
                logger.info("Sel \(cell.hex): tidak ada sensor dalam 5 km")
                continue
            }
            try await sql.raw("""
                insert into cell_estimates (h3_res7, hour, pm25, low, high, sensor_count, method)
                values (\(bind: cell.postgresValue), \(bind: hour), \(bind: estimate.pm25),
                        \(bind: estimate.low), \(bind: estimate.high), \(bind: estimate.sensorCount), 'idw_v1')
                on conflict (h3_res7, hour) do update set
                    pm25 = excluded.pm25, low = excluded.low, high = excluded.high,
                    sensor_count = excluded.sensor_count, method = excluded.method
                """).run()
        }
    }
    
    private func samples(_ sql: SQLDatabase, cell: H3Cell, hour: Date, factor: Double) async throws -> [SensorSample] {
        let center = try cell.center
        let rows = try await sql.raw("""
            select distinct on (s.id) r.pm25, s.kind,
                   ST_Distance(s.location,
                       ST_SetSRID(ST_MakePoint(\(bind: center.longitude), \(bind: center.latitude)), 4326)::geography) / 1000
                       as distance_km
            from readings r join stations s on s.id = r.station_id
            where r.quality = 'ok'
              and r.measured_at > \(bind: hour.addingTimeInterval(-2 * 3600))
              and s.kind in ('low_cost', 'reference_hourly')
              and ST_DWithin(s.location,
                    ST_SetSRID(ST_MakePoint(\(bind: center.longitude), \(bind: center.latitude)), 4326)::geography, 5000)
            order by s.id, r.measured_at desc
            """).all()
        return try rows.map { row in
            let raw = try row.decode(column: "pm25", as: Double.self)
            let kind = try row.decode(column: "kind", as: String.self)
            return SensorSample(
                pm25: kind == "low_cost" ? raw / factor : raw,
                distanceKm: try row.decode(column: "distance_km", as: Double.self)
            )
        }
    }
}
