//
//  File.swift
//  Server
//
//  Created by Christian Stevanus on 28/11/26.
//

import Fluent
import SQLKit

struct AddDevicesAndNotifications: AsyncMigration {
    func prepare(on database: Database) async throws {
        let sql = database as! SQLDatabase
        for statement in Self.statements {
            try await sql.raw(SQLQueryString(statement)).run()
        }
    }

    func revert(on database: Database) async throws {
        let sql = database as! SQLDatabase
        for table in ["notifications", "cell_estimates", "devices"] {
            let statement = "drop table if exists \(table) cascade"
            try await sql.raw(SQLQueryString(statement)).run()
        }
    }

    static let statements: [String] = [
        """
        create table devices (
            id uuid primary key default gen_random_uuid(),
            secret_hash text not null,
            apns_token text,
            h3_res7 bigint not null,
            sensitive boolean not null default false,
            created_at timestamptz not null default now(),
            updated_at timestamptz not null default now()
        )
        """,
        "create index devices_h3_idx on devices (h3_res7)",
        """
        create table cell_estimates (
            h3_res7 bigint not null,
            hour timestamptz not null,
            pm25 double precision not null,
            low double precision not null,
            high double precision not null,
            sensor_count integer not null,
            method text not null,
            primary key (h3_res7, hour)
        )
        """,
        """
        create table notifications (
            id bigserial primary key,
            device_id uuid not null references devices(id) on delete cascade,
            h3_res7 bigint not null,
            category integer not null,
            kind text not null check (kind in ('worsening', 'possible_worsening', 'test')),
            sent_at timestamptz not null default now(),
            apns_result text
        )
        """,
        "create index notifications_device_idx on notifications (device_id, sent_at desc)",
        "alter table devices enable row level security",
        "alter table cell_estimates enable row level security",
        "alter table notifications enable row level security",
    ]
}
